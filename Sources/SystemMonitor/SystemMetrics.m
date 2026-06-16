#import "SystemMetrics.h"
#import "Foundation.h"
#import <mach/mach.h>
#import <mach/processor_info.h>
#import <sys/sysctl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <arpa/inet.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/IOKitLib.h>
#import <CoreWLAN/CoreWLAN.h>
#import <SystemConfiguration/SystemConfiguration.h>

// ─── Ring buffer helper ──────────────────────────────────────
static void RingPush(double *buf, int *head, double value) {
    buf[*head] = value;
    *head = (*head + 1) % SM_HISTORY;
}
static void RingCopyOrdered(const double *buf, int head, double *dst) {
    for (int i = 0; i < SM_HISTORY; i++)
        dst[i] = buf[(head + i) % SM_HISTORY];
}

@implementation SystemMetrics {
    dispatch_source_t _timer;

    // CPU bookkeeping (delta between ticks)
    natural_t           _prevCPUInfo_count;
    processor_info_array_t _prevCPUInfo;
    uint64_t           *_prevPerCPU;  // [user+sys ticks] per core
    NSUInteger          _coreCount;
    double             *_perCoreLoad; // latest % per core
    NSUInteger          _eCoreCount;

    // Network bookkeeping
    uint64_t _prevNetDown;
    uint64_t _prevNetUp;
    CFAbsoluteTime _prevNetTime;

    // History ring buffers
    double _cpuHist[SM_HISTORY];       int _cpuHead;
    double _memHist[SM_HISTORY];       int _memHead;
    double _netDownHist[SM_HISTORY];   int _netDownHead;
    double _netUpHist[SM_HISTORY];     int _netUpHead;
    double _batHist[SM_HISTORY];       int _batHead;

    // Ordered copies returned by public accessors
    double _cpuHistOut[SM_HISTORY];
    double _memHistOut[SM_HISTORY];
    double _netDownHistOut[SM_HISTORY];
    double _netUpHistOut[SM_HISTORY];
    double _batHistOut[SM_HISTORY];

    // Snapshots
    SMCPUSnapshot     _cpu;
    SMMemorySnapshot  _memory;
    SMNetworkSnapshot _network;
    SMBatterySnapshot _battery;

    NSString *_ifName;
    NSString *_ifType;
    NSString *_localIP;
    NSString *_ssid;
    NSString *_publicIP;
    NSString *_wifiInterfaceName;  // e.g. "en0" — from CWWiFiClient
}

+ (instancetype)shared {
    static SystemMetrics *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[SystemMetrics alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    memset(_cpuHist, 0, sizeof(_cpuHist));
    memset(_memHist, 0, sizeof(_memHist));
    memset(_netDownHist, 0, sizeof(_netDownHist));
    memset(_netUpHist, 0, sizeof(_netUpHist));
    memset(_batHist, 0, sizeof(_batHist));
    [self _detectCoreTopology];

    CWWiFiClient *wifi = [CWWiFiClient sharedWiFiClient];
    _wifiInterfaceName = wifi.interface.interfaceName;

    [self _fetchPublicIP];
    return self;
}

- (void)dealloc {
    [self stopSampling];
    free(_perCoreLoad);
    free(_prevPerCPU);
}

#pragma mark - Start / Stop

- (void)startSampling {
    if (_timer) return;

    // Seed network baseline
    [self _seedNetCounters];

    // Take initial samples so UI has data immediately
    [self _sampleAll];

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                     dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC),
                              1 * NSEC_PER_SEC,
                              50 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_timer, ^{ [self _sampleAll]; });
    dispatch_resume(_timer);
}

- (void)stopSampling {
    if (!_timer) return;
    dispatch_source_cancel(_timer);
    _timer = nil;
}

#pragma mark - Public accessors

- (SMCPUSnapshot)cpu       { return _cpu; }
- (SMMemorySnapshot)memory { return _memory; }
- (SMNetworkSnapshot)network { return _network; }
- (SMBatterySnapshot)battery { return _battery; }

- (const double *)cpuHistory {
    RingCopyOrdered(_cpuHist, _cpuHead, _cpuHistOut);
    return _cpuHistOut;
}
- (const double *)memPressureHistory {
    RingCopyOrdered(_memHist, _memHead, _memHistOut);
    return _memHistOut;
}
- (const double *)netDownHistory {
    RingCopyOrdered(_netDownHist, _netDownHead, _netDownHistOut);
    return _netDownHistOut;
}
- (const double *)netUpHistory {
    RingCopyOrdered(_netUpHist, _netUpHead, _netUpHistOut);
    return _netUpHistOut;
}
- (const double *)batteryHistory {
    RingCopyOrdered(_batHist, _batHead, _batHistOut);
    return _batHistOut;
}

#pragma mark - Sample all

- (void)_sampleAll {
    [self _sampleCPU];
    [self _sampleMemory];
    [self _sampleNetwork];
    [self _sampleBattery];
}

#pragma mark - CPU

- (void)_detectCoreTopology {
    host_t host = mach_host_self();
    natural_t count = 0;
    processor_info_array_t info = NULL;
    kern_return_t kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO,
                                           &count, &info, &(mach_msg_type_number_t){0});
    if (kr == KERN_SUCCESS) {
        _coreCount = count;
        if (info)
            vm_deallocate(mach_task_self(), (vm_address_t)info,
                          count * sizeof(processor_cpu_load_info_data_t));
    }
    if (_coreCount == 0) _coreCount = (NSUInteger)sysconf(_SC_NPROCESSORS_ONLN);
    _perCoreLoad = calloc(_coreCount, sizeof(double));
    _prevPerCPU  = calloc(_coreCount, sizeof(uint64_t));

    // Detect E-core count on Apple Silicon via sysctl
    int eCores = 0;
    size_t sz = sizeof(eCores);
    if (sysctlbyname("hw.perflevel1.logicalcpu", &eCores, &sz, NULL, 0) == 0 && eCores > 0)
        _eCoreCount = (NSUInteger)eCores;
    else
        _eCoreCount = 0;
}

- (void)_sampleCPU {
    host_t host = mach_host_self();
    natural_t count = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t infoCount = 0;

    kern_return_t kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO,
                                           &count, &info, &infoCount);
    if (kr != KERN_SUCCESS) return;

    double totalUser = 0, totalSys = 0, totalIdle = 0;

    // Both per-core utilisation and the global user/sys/idle aggregate
    // need the same prev/current tick deltas, so we compute them once
    // per core and reuse — was two separate `if (_prevCPUInfo)` blocks.
    for (natural_t i = 0; i < count && i < _coreCount; i++) {
        processor_cpu_load_info_data_t *core =
            &((processor_cpu_load_info_data_t *)info)[i];

        double corePct = 0;
        if (_prevCPUInfo) {
            processor_cpu_load_info_data_t *prev =
                &((processor_cpu_load_info_data_t *)_prevCPUInfo)[i];
            uint64_t dUser = core->cpu_ticks[CPU_STATE_USER]   - prev->cpu_ticks[CPU_STATE_USER];
            uint64_t dSys  = core->cpu_ticks[CPU_STATE_SYSTEM] - prev->cpu_ticks[CPU_STATE_SYSTEM];
            uint64_t dNice = core->cpu_ticks[CPU_STATE_NICE]   - prev->cpu_ticks[CPU_STATE_NICE];
            uint64_t dIdle = core->cpu_ticks[CPU_STATE_IDLE]   - prev->cpu_ticks[CPU_STATE_IDLE];
            uint64_t dBusy = dUser + dSys + dNice;
            uint64_t dTotal = dBusy + dIdle;
            if (dTotal > 0) corePct = (double)dBusy / dTotal * 100.0;

            // Global aggregate intentionally excludes NICE so that the
            // percentages in the legend (User/System/Idle) sum to 100 —
            // matches Activity Monitor's headline figures.
            totalUser += dUser;
            totalSys  += dSys;
            totalIdle += dIdle;
        }
        _perCoreLoad[i] = corePct;
    }

    if (_prevCPUInfo)
        vm_deallocate(mach_task_self(), (vm_address_t)_prevCPUInfo,
                      _prevCPUInfo_count * sizeof(processor_cpu_load_info_data_t));
    _prevCPUInfo = info;
    _prevCPUInfo_count = count;

    double total = totalUser + totalSys + totalIdle;
    if (total > 0) {
        _cpu.user   = totalUser / total * 100.0;
        _cpu.system = totalSys  / total * 100.0;
        _cpu.idle   = totalIdle / total * 100.0;
    }
    _cpu.total     = _cpu.user + _cpu.system;
    _cpu.coreCount = _coreCount;
    _cpu.perCore   = _perCoreLoad;
    _cpu.eCores    = _eCoreCount;

    double loadAvg[1] = {0};
    getloadavg(loadAvg, 1);
    _cpu.loadAvg1 = loadAvg[0];

    // Uptime
    struct timeval boottime;
    size_t sz = sizeof(boottime);
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    if (sysctl(mib, 2, &boottime, &sz, NULL, 0) == 0) {
        _cpu.uptime = [[NSDate date] timeIntervalSince1970] - boottime.tv_sec;
    }

    RingPush(_cpuHist, &_cpuHead, _cpu.total);
}

#pragma mark - Memory

- (void)_sampleMemory {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    kern_return_t kr = host_statistics64(mach_host_self(), HOST_VM_INFO64,
                                         (host_info64_t)&vm, &count);
    if (kr != KERN_SUCCESS) return;

    uint64_t pageSize = (uint64_t)vm_kernel_page_size;
    _memory.appMem     = (vm.internal_page_count - vm.purgeable_count) * pageSize;
    _memory.wired      = vm.wire_count * pageSize;
    _memory.compressed = vm.compressor_page_count * pageSize;
    _memory.used       = _memory.appMem + _memory.wired + _memory.compressed;
    _memory.free       = vm.free_count * pageSize + vm.purgeable_count * pageSize;

    int64_t total = 0;
    size_t sz = sizeof(total);
    sysctlbyname("hw.memsize", &total, &sz, NULL, 0);
    _memory.physical = (uint64_t)total;

    if (_memory.physical > 0)
        _memory.usedPct = (double)_memory.used / _memory.physical * 100.0;

    // Swap
    struct xsw_usage swap = {0};
    sz = sizeof(swap);
    sysctlbyname("vm.swapusage", &swap, &sz, NULL, 0);
    _memory.swapUsed = swap.xsu_used;

    // Pressure approximation: used% scaled by compressor activity
    double pressure = _memory.usedPct;
    if (_memory.compressed > _memory.physical / 4) pressure = fmin(100, pressure * 1.3);
    _memory.pressure = pressure;

    RingPush(_memHist, &_memHead, _memory.pressure);
}

#pragma mark - Network

- (void)_seedNetCounters {
    struct ifaddrs *ifs = NULL;
    if (getifaddrs(&ifs) != 0) return;
    uint64_t down = 0, up = 0;
    for (struct ifaddrs *i = ifs; i; i = i->ifa_next) {
        if (i->ifa_addr->sa_family != AF_LINK) continue;
        const struct if_data *d = (const struct if_data *)i->ifa_data;
        if (!d) continue;
        down += d->ifi_ibytes;
        up   += d->ifi_obytes;
    }
    freeifaddrs(ifs);
    _prevNetDown = down;
    _prevNetUp   = up;
    _prevNetTime = CFAbsoluteTimeGetCurrent();
}

- (void)_sampleNetwork {
    struct ifaddrs *ifs = NULL;
    if (getifaddrs(&ifs) != 0) return;

    uint64_t down = 0, up = 0;
    NSString *activeIF = nil;
    NSString *ipAddr = nil;

    for (struct ifaddrs *i = ifs; i; i = i->ifa_next) {
        if (i->ifa_addr->sa_family == AF_LINK) {
            const struct if_data *d = (const struct if_data *)i->ifa_data;
            if (!d) continue;
            down += d->ifi_ibytes;
            up   += d->ifi_obytes;
        }
        if (i->ifa_addr->sa_family == AF_INET && !(i->ifa_flags & IFF_LOOPBACK)
            && (i->ifa_flags & IFF_UP)) {
            char buf[INET_ADDRSTRLEN];
            struct sockaddr_in *sa = (struct sockaddr_in *)i->ifa_addr;
            inet_ntop(AF_INET, &sa->sin_addr, buf, sizeof(buf));
            NSString *name = @(i->ifa_name);
            if ([name hasPrefix:@"en"]) {
                activeIF = name;
                ipAddr = @(buf);
            }
        }
    }
    freeifaddrs(ifs);

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = now - _prevNetTime;
    if (dt > 0.1 && _prevNetTime > 0) {
        _network.downBytesPerSec = (double)(down - _prevNetDown) / dt;
        _network.upBytesPerSec   = (double)(up - _prevNetUp)     / dt;
    }
    _prevNetDown = down;
    _prevNetUp   = up;
    _prevNetTime = now;

    _network.sessionDown = down;
    _network.sessionUp   = up;

    _ifName  = activeIF ?: @"—";
    _localIP = ipAddr   ?: @"—";
    _network.ifName  = _ifName;
    _network.localIP = _localIP;
    _network.isUp    = (activeIF != nil);

    // Detect interface type via SystemConfiguration (same approach as exelban/stats)
    BOOL isWiFiType = NO;
    NSArray *allInterfaces = (__bridge_transfer NSArray *)SCNetworkInterfaceCopyAll();
    for (id iface in allInterfaces) {
        SCNetworkInterfaceRef scIf = (__bridge SCNetworkInterfaceRef)iface;
        NSString *bsd = (__bridge NSString *)SCNetworkInterfaceGetBSDName(scIf);
        if (![bsd isEqualToString:activeIF]) continue;
        CFStringRef type = SCNetworkInterfaceGetInterfaceType(scIf);
        if (type && CFEqual(type, kSCNetworkInterfaceTypeIEEE80211)) {
            isWiFiType = YES;
        }
        break;
    }

    if (isWiFiType) {
        _ifType = @"Wi-Fi";
        [self _resolveWiFiSSID];
        _network.ssid = _ssid;
        CWWiFiClient *wifi = [CWWiFiClient sharedWiFiClient];
        _network.rssi = (int)wifi.interface.rssiValue;
    } else {
        _ifType = activeIF ? @"Ethernet" : @"—";
        _ssid = nil;
        _network.ssid = nil;
        _network.rssi = 0;
    }
    _network.ifType = _ifType;

    _network.publicIP = _publicIP;

    RingPush(_netDownHist, &_netDownHead, _network.downBytesPerSec / 1024.0);
    RingPush(_netUpHist,   &_netUpHead,   _network.upBytesPerSec   / 1024.0);
}

// SSID fallback chain (same as exelban/stats):
//  1. CWInterface.ssid (needs wifi-info entitlement on Sonoma+)
//  2. CWInterface.configuration → networkProfiles → first profile's ssid
//  3. system_profiler SPAirPortDataType -json → parse _name
- (void)_resolveWiFiSSID {
    CWWiFiClient *wifi = [CWWiFiClient sharedWiFiClient];
    CWInterface *iface = [wifi interfaceWithName:_wifiInterfaceName];
    if (!iface) { _ssid = nil; return; }

    // Attempt 1: direct SSID (works when entitlement is present)
    NSString *s = iface.ssid;
    if (s.length > 0) { _ssid = s; return; }

    // Attempt 2: CWConfiguration networkProfiles
    @try {
        CWConfiguration *cfg = iface.configuration;
        if (cfg) {
            NSOrderedSet *profiles = [cfg valueForKey:@"networkProfiles"];
            CWNetworkProfile *first = profiles.firstObject;
            if (first && first.ssid.length > 0) {
                _ssid = first.ssid;
                return;
            }
        }
    } @catch (NSException *__unused e) { }

    // Attempt 3: system_profiler SPAirPortDataType -json (heavy, run sparingly)
    static CFAbsoluteTime lastProfilerRun = 0;
    static NSString *cachedSSID = nil;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (cachedSSID && (now - lastProfilerRun) < 30) {
        _ssid = cachedSSID;
        return;
    }

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/sbin/system_profiler";
    task.arguments = @[@"SPAirPortDataType", @"-json"];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try { [task launch]; } @catch (NSException *__unused e) { _ssid = nil; return; }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    lastProfilerRun = CFAbsoluteTimeGetCurrent();

    if (!data.length) { _ssid = nil; return; }
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray *airport = json[@"SPAirPortDataType"];
    for (NSDictionary *entry in airport) {
        NSArray *interfaces = entry[@"spairport_airport_interfaces"];
        for (NSDictionary *ifDict in interfaces) {
            if (![ifDict[@"_name"] isEqualToString:_wifiInterfaceName]) continue;
            NSDictionary *netInfo = ifDict[@"spairport_current_network_information"];
            NSString *name = netInfo[@"_name"];
            if (name.length > 0) {
                cachedSSID = name;
                _ssid = name;
                return;
            }
        }
    }
    _ssid = nil;
}

#pragma mark - Battery

- (void)_sampleBattery {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) { _battery.hasBattery = NO; return; }
    CFArrayRef sources = IOPSCopyPowerSourcesList(info);
    if (!sources || CFArrayGetCount(sources) == 0) {
        _battery.hasBattery = NO;
        if (sources) CFRelease(sources);
        CFRelease(info);
        return;
    }

    CFDictionaryRef ps = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(sources, 0));
    if (!ps) {
        _battery.hasBattery = NO;
        CFRelease(sources);
        CFRelease(info);
        return;
    }

    _battery.hasBattery = YES;

    NSDictionary *d = (__bridge NSDictionary *)ps;
    _battery.level = [d[@kIOPSCurrentCapacityKey] doubleValue];
    _battery.isCharging = [d[@kIOPSIsChargingKey] boolValue];

    NSString *src = d[@kIOPSPowerSourceStateKey];
    _battery.onAC = [src isEqualToString:@kIOPSACPowerValue];

    NSNumber *timeLeft = d[@kIOPSTimeToEmptyKey];
    _battery.minutesLeft = timeLeft ? timeLeft.intValue : -1;

    // Watts: CurrentCapacity / MaxCapacity * DesignCapacity * Voltage approximation
    // Simpler: just report from IOKit if available
    _battery.watts = 0;

    // Health + cycles from IOKit registry
    io_service_t batService = IOServiceGetMatchingService(kIOMainPortDefault,
                                   IOServiceMatching("AppleSmartBattery"));
    if (batService) {
        CFNumberRef cyc = IORegistryEntryCreateCFProperty(batService,
                            CFSTR("CycleCount"), kCFAllocatorDefault, 0);
        if (cyc) {
            int c = 0;
            CFNumberGetValue(cyc, kCFNumberIntType, &c);
            _battery.cycleCount = c;
            CFRelease(cyc);
        }
        // AppleRawMaxCapacity is the actual mAh capacity (not the % that "MaxCapacity" reports).
        CFNumberRef rawMaxCap = IORegistryEntryCreateCFProperty(batService,
                                  CFSTR("AppleRawMaxCapacity"), kCFAllocatorDefault, 0);
        CFNumberRef desCap = IORegistryEntryCreateCFProperty(batService,
                               CFSTR("DesignCapacity"), kCFAllocatorDefault, 0);
        if (rawMaxCap && desCap) {
            int mx = 0, ds = 0;
            CFNumberGetValue(rawMaxCap, kCFNumberIntType, &mx);
            CFNumberGetValue(desCap, kCFNumberIntType, &ds);
            if (ds > 0) _battery.health = (int)((double)mx / ds * 100.0);
        }
        if (rawMaxCap) CFRelease(rawMaxCap);
        if (desCap) CFRelease(desCap);

        CFNumberRef amps = IORegistryEntryCreateCFProperty(batService,
                             CFSTR("InstantAmperage"), kCFAllocatorDefault, 0);
        CFNumberRef volts = IORegistryEntryCreateCFProperty(batService,
                              CFSTR("Voltage"), kCFAllocatorDefault, 0);
        if (amps && volts) {
            int a = 0, v = 0;
            CFNumberGetValue(amps, kCFNumberIntType, &a);
            CFNumberGetValue(volts, kCFNumberIntType, &v);
            _battery.watts = fabs((double)a * v / 1000000.0);
        }
        if (amps) CFRelease(amps);
        if (volts) CFRelease(volts);

        IOObjectRelease(batService);
    }

    CFRelease(sources);
    CFRelease(info);

    RingPush(_batHist, &_batHead, _battery.level);
}

#pragma mark - Public IP

- (void)_fetchPublicIP {
    NSURL *url = [NSURL URLWithString:@"https://api.ipify.org"];
    NSURLRequest *req = [NSURLRequest requestWithURL:url
                                         cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                     timeoutInterval:5];
    [[NSURLSession.sharedSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *__unused resp, NSError *err) {
        if (err || !data) {
            return;
        }
        NSString *ip = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        ip = [ip stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (ip.length > 0 && ip.length < 46) {
            self->_publicIP = ip;
            self->_network.publicIP = self->_publicIP;
        }
    }] resume];
}

@end
