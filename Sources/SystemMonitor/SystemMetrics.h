// SystemMetrics.h — live system stats for the Activity Monitor preview.
//   Samples CPU, RAM, network and battery once per second while active.
//   Ring-buffers keep the last 60 samples for sparkline history.
#pragma once
#import <Cocoa/Cocoa.h>

#define SM_HISTORY 60

typedef struct {
    double user;        // 0..100
    double system;      // 0..100
    double idle;        // 0..100
    double total;       // user+system
    double loadAvg1;
    NSUInteger coreCount;
    double *perCore;    // array[coreCount], caller must NOT free
    NSUInteger eCores;  // efficiency core count (0 on Intel)
    NSTimeInterval uptime;
} SMCPUSnapshot;

typedef struct {
    uint64_t physical;   // bytes
    uint64_t used;       // bytes
    uint64_t appMem;     // bytes
    uint64_t wired;      // bytes
    uint64_t compressed; // bytes
    uint64_t free;       // bytes
    uint64_t swapUsed;   // bytes
    double   usedPct;    // 0..100
    double   pressure;   // 0..100 derived from pageins/outs rate
} SMMemorySnapshot;

typedef struct {
    double downBytesPerSec;
    double upBytesPerSec;
    uint64_t sessionDown;  // total bytes since boot
    uint64_t sessionUp;
    NSString *__unsafe_unretained ifName;   // e.g. "en0"
    NSString *__unsafe_unretained ifType;   // "Wi-Fi", "Ethernet", …
    NSString *__unsafe_unretained localIP;
    NSString *__unsafe_unretained ssid;      // nil if wired or no permission
    NSString *__unsafe_unretained publicIP;  // async-fetched, may lag
    int       rssi;                          // dBm, 0 if unavailable
    BOOL      isUp;
} SMNetworkSnapshot;

typedef struct {
    BOOL    hasBattery;
    double  level;          // 0..100
    BOOL    isCharging;
    BOOL    onAC;
    double  watts;          // current draw
    int     minutesLeft;    // -1 if calculating
    int     health;         // 0..100
    int     cycleCount;
} SMBatterySnapshot;

@interface SystemMetrics : NSObject

+ (instancetype)shared;

- (void)startSampling;
- (void)stopSampling;

@property (nonatomic, readonly) SMCPUSnapshot     cpu;
@property (nonatomic, readonly) SMMemorySnapshot   memory;
@property (nonatomic, readonly) SMNetworkSnapshot   network;
@property (nonatomic, readonly) SMBatterySnapshot   battery;

- (const double *)cpuHistory;       // SM_HISTORY doubles (oldest first)
- (const double *)memPressureHistory;
- (const double *)netDownHistory;   // KB/s
- (const double *)netUpHistory;     // KB/s
- (const double *)batteryHistory;   // charge %

@end
