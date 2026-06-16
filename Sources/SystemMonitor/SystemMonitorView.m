#import "SystemMonitorView.h"
#import "SystemMetrics.h"
#import "Foundation.h"

static const CGFloat kWidgetWidth  = 320;
static const CGFloat kPad          = 18;

typedef NS_ENUM(NSInteger, SMTab) {
    SMTabCPU = 0,
    SMTabRAM,
    SMTabNetwork,
    SMTabBattery,
    SMTabCount
};

// ─── Color palette — semantic NSColors so light & dark themes "just work".
// All accent colors use the system variants which auto-adapt to the current
// appearance (slightly desaturated on light, vivid on dark).
static NSColor *TXT(void)    { return [NSColor labelColor]; }
static NSColor *TXT2(void)   { return [NSColor secondaryLabelColor]; }
static NSColor *TXT3(void)   { return [NSColor tertiaryLabelColor]; }
static NSColor *SEP(void)    { return [NSColor separatorColor]; }

// Accent palette — uses the shared MPDynColor helper from Foundation so
// the same dark/light decision is centralized. Light values are noticeably
// darker than the macOS system variants so orange/yellow/green don't
// disappear on a near-white menu.
static NSColor *ACCENT(void) { return MPColorAccent(); }
static NSColor *GREEN(void)  { return MPDynColor(0x1F8F3A, 0x4FD66E); }
static NSColor *ORANGE(void) { return MPDynColor(0xC76A00, 0xFFB04A); }
static NSColor *RED(void)    { return MPDynColor(0xC8261F, 0xFF6B61); }
static NSColor *PURPLE(void) { return MPDynColor(0x8E3CC4, 0xCF89F2); }
static NSColor *CYAN(void)   { return MPDynColor(0x178DB6, 0x64D2FF); }
static NSColor *PINK(void)   { return MPDynColor(0xC6184B, 0xFF6F8C); }

// Smoothly interpolates GREEN → ORANGE → RED based on a 0..1 "load" value,
// using darker shades on light appearance and brighter ones on dark.
// Returns a dynamic NSColor so it reacts to theme changes automatically.
typedef struct { CGFloat r, g, b; } SMRGB;

static inline SMRGB SMRGBLerp(SMRGB a, SMRGB b, CGFloat k) {
    return (SMRGB){ a.r + (b.r - a.r) * k,
                    a.g + (b.g - a.g) * k,
                    a.b + (b.b - a.b) * k };
}

static NSColor *LoadColor(double t) {
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    // Stops: 0.0 green, 0.6 orange, 1.0 red. Two segments, linearly blended.
    // Hoisted out of the function body as `static const` so the compiler
    // emits the literals once per process instead of re-initialising six
    // structs and a `mix` block every refresh tick.
    static const SMRGB lightG = {0x1F/255.0, 0x8F/255.0, 0x3A/255.0};
    static const SMRGB lightO = {0xC7/255.0, 0x6A/255.0, 0x00/255.0};
    static const SMRGB lightR = {0xC8/255.0, 0x26/255.0, 0x1F/255.0};
    static const SMRGB darkG  = {0x4F/255.0, 0xD6/255.0, 0x6E/255.0};
    static const SMRGB darkO  = {0xFF/255.0, 0xB0/255.0, 0x4A/255.0};
    static const SMRGB darkR  = {0xFF/255.0, 0x6B/255.0, 0x61/255.0};

    SMRGB light = (t < 0.6) ? SMRGBLerp(lightG, lightO, t / 0.6)
                            : SMRGBLerp(lightO, lightR, (t - 0.6) / 0.4);
    SMRGB dark  = (t < 0.6) ? SMRGBLerp(darkG,  darkO,  t / 0.6)
                            : SMRGBLerp(darkO,  darkR,  (t - 0.6) / 0.4);

    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
        SMRGB c = MPIsDarkAppearance(a) ? dark : light;
        return [NSColor colorWithSRGBRed:c.r green:c.g blue:c.b alpha:1.0];
    }];
}

// Graph backgrounds — fully transparent. The menu's own translucent backing
// is the surface, and grid lines drawn inside the chart provide the scale
// reference instead of a solid card color.
static NSColor *GRID(void)   { return [[NSColor labelColor] colorWithAlphaComponent:0.08]; }
// Used by stacked bar / capacity bar / core bars for the un-filled track —
// must remain visible against the menu surface in both themes.
static NSColor *TRACK(void)  { return [[NSColor labelColor] colorWithAlphaComponent:0.10]; }

// ─── SparklineView — draws a filled SVG-style area graph ─────
@interface SparklineView : NSView
@property (nonatomic, strong) NSColor *lineColor;
@property (nonatomic) double maxVal;
@property (nonatomic) BOOL   dual;       // dual-axis (net)
@property (nonatomic, strong) NSColor *line2Color;
@end

@implementation SparklineView {
    double _vals[SM_HISTORY];
    double _vals2[SM_HISTORY];
}

- (void)setValues:(const double *)v {
    memcpy(_vals, v, sizeof(_vals));
    [self setNeedsDisplay:YES];
}

- (void)setValues2:(const double *)v {
    memcpy(_vals2, v, sizeof(_vals2));
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    CGFloat w = b.size.width, h = b.size.height;

    // Transparent surface — relies on the menu's own backing. Grid lines below
    // give the chart its sense of scale without a solid card behind it.
    [self drawGridIn:b w:w h:h];

    if (_dual) {
        [self drawDualIn:b w:w h:h];
    } else {
        [self drawSingleIn:b w:w h:h];
    }
}

- (void)drawGridIn:(NSRect)__unused b w:(CGFloat)w h:(CGFloat)h {
    [GRID() setStroke];
    NSBezierPath *grid = [NSBezierPath bezierPath];
    grid.lineWidth = 0.5;
    // Single-axis sparklines: 3 evenly-spaced horizontal lines (25/50/75%).
    // Dual-axis: midline only — drawn separately in drawDualIn:.
    int lines = _dual ? 0 : 3;
    for (int i = 1; i <= lines; i++) {
        CGFloat y = h * (CGFloat)i / (CGFloat)(lines + 1);
        [grid moveToPoint:NSMakePoint(0, y)];
        [grid lineToPoint:NSMakePoint(w, y)];
    }
    [grid stroke];
}

- (void)drawSingleIn:(NSRect __unused)b w:(CGFloat)w h:(CGFloat)h {
    double mx = _maxVal > 0 ? _maxVal : 100;
    NSBezierPath *line = [NSBezierPath bezierPath];
    NSBezierPath *fill = [NSBezierPath bezierPath];
    CGFloat pad = 2;
    for (int i = 0; i < SM_HISTORY; i++) {
        CGFloat x = (CGFloat)i / (SM_HISTORY - 1) * w;
        CGFloat y = pad + (1.0 - _vals[i] / mx) * (h - pad * 2);
        if (i == 0) { [line moveToPoint:NSMakePoint(x, y)]; [fill moveToPoint:NSMakePoint(x, y)]; }
        else        { [line lineToPoint:NSMakePoint(x, y)]; [fill lineToPoint:NSMakePoint(x, y)]; }
    }
    [fill lineToPoint:NSMakePoint(w, h)];
    [fill lineToPoint:NSMakePoint(0, h)];
    [fill closePath];

    NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[_lineColor colorWithAlphaComponent:0.5]
                                                      endingColor:[_lineColor colorWithAlphaComponent:0.0]];
    [grad drawInBezierPath:fill angle:90];

    [_lineColor setStroke];
    line.lineWidth = 1.4;
    [line stroke];
}

- (void)drawDualIn:(NSRect __unused)b w:(CGFloat)w h:(CGFloat)h {
    CGFloat mid = h / 2.0;
    double mx = _maxVal > 0 ? _maxVal : 100;

    // Midline — uses GRID() so it matches the single-axis chart grid weight.
    [GRID() setStroke];
    NSBezierPath *sep = [NSBezierPath bezierPath];
    [sep moveToPoint:NSMakePoint(0, mid)];
    [sep lineToPoint:NSMakePoint(w, mid)];
    sep.lineWidth = 0.5;
    [sep stroke];

    // Top half — download
    {
        NSBezierPath *line = [NSBezierPath bezierPath];
        NSBezierPath *fill = [NSBezierPath bezierPath];
        for (int i = 0; i < SM_HISTORY; i++) {
            CGFloat x = (CGFloat)i / (SM_HISTORY - 1) * w;
            CGFloat y = mid - (_vals[i] / mx) * (mid - 2);
            if (i == 0) { [line moveToPoint:NSMakePoint(x, y)]; [fill moveToPoint:NSMakePoint(x, y)]; }
            else        { [line lineToPoint:NSMakePoint(x, y)]; [fill lineToPoint:NSMakePoint(x, y)]; }
        }
        [fill lineToPoint:NSMakePoint(w, mid)];
        [fill lineToPoint:NSMakePoint(0, mid)];
        [fill closePath];
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[_lineColor colorWithAlphaComponent:0.45]
                                                        endingColor:[_lineColor colorWithAlphaComponent:0.0]];
        [g drawInBezierPath:fill angle:90];
        [_lineColor setStroke];
        line.lineWidth = 1.3;
        [line stroke];
    }
    // Bottom half — upload
    {
        NSBezierPath *line = [NSBezierPath bezierPath];
        NSBezierPath *fill = [NSBezierPath bezierPath];
        for (int i = 0; i < SM_HISTORY; i++) {
            CGFloat x = (CGFloat)i / (SM_HISTORY - 1) * w;
            CGFloat y = mid + (_vals2[i] / mx) * (mid - 2);
            if (i == 0) { [line moveToPoint:NSMakePoint(x, y)]; [fill moveToPoint:NSMakePoint(x, y)]; }
            else        { [line lineToPoint:NSMakePoint(x, y)]; [fill lineToPoint:NSMakePoint(x, y)]; }
        }
        [fill lineToPoint:NSMakePoint(w, mid)];
        [fill lineToPoint:NSMakePoint(0, mid)];
        [fill closePath];
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[_line2Color colorWithAlphaComponent:0.45]
                                                        endingColor:[_line2Color colorWithAlphaComponent:0.0]];
        [g drawInBezierPath:fill angle:-90];
        [_line2Color setStroke];
        line.lineWidth = 1.3;
        [line stroke];
    }
}

@end

// ─── CoreBarsView — vertical bars for P/E cores ─────────────
@interface CoreBarsView : NSView
@end

@implementation CoreBarsView {
    NSUInteger _count;
    NSUInteger _eCores;
    double *_loads;
}

- (void)setCoreCount:(NSUInteger)n eCores:(NSUInteger)e loads:(const double *)l {
    _count  = n;
    _eCores = e;
    free(_loads);
    _loads = malloc(n * sizeof(double));
    memcpy(_loads, l, n * sizeof(double));
    [self setNeedsDisplay:YES];
}

- (void)dealloc { free(_loads); }
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (_count == 0) return;
    NSRect b = self.bounds;
    CGFloat barH = b.size.height;
    CGFloat gap = 3;
    CGFloat divW = 1;

    BOOL hasDivider = (_eCores > 0 && _eCores < _count);
    CGFloat totalGaps = (_count - 1) * gap + (hasDivider ? gap + divW : 0);
    CGFloat barW = (b.size.width - totalGaps) / _count;
    if (barW < 2) barW = 2;

    CGFloat x = 0;
    for (NSUInteger i = 0; i < _count; i++) {
        if (hasDivider && i == _eCores) {
            [SEP() setFill];
            NSRectFill(NSMakeRect(x, 0, divW, barH));
            x += divW + gap;
        }
        NSRect barRect = NSMakeRect(x, 0, barW, barH);
        [TRACK() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:barRect xRadius:2 yRadius:2] fill];

        double pct = _loads[i] / 100.0;
        if (pct > 0.01) {
            CGFloat fillH = pct * barH;
            NSRect fillRect = NSMakeRect(x, barH - fillH, barW, fillH);
            BOOL isP = (hasDivider && i >= _eCores);
            [(isP ? PURPLE() : CYAN()) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:2 yRadius:2] fill];
        }
        x += barW + gap;
    }
}

@end

// ─── StackedBarView — horizontal stacked bar ─────────────────
@interface StackedBarView : NSView
@end

@implementation StackedBarView {
    NSArray<NSColor *> *_colors;
    NSArray<NSNumber *> *_fractions;
}

- (void)setColors:(NSArray<NSColor *> *)c fractions:(NSArray<NSNumber *> *)f {
    _colors = c;
    _fractions = f;
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    [TRACK() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:3 yRadius:3] fill];

    CGFloat x = 0;
    for (NSUInteger i = 0; i < _colors.count && i < _fractions.count; i++) {
        CGFloat w = _fractions[i].doubleValue * b.size.width;
        if (w < 0.5) continue;
        [_colors[i] setFill];
        NSRectFill(NSMakeRect(x, 0, w, b.size.height));
        x += w;
    }
}

@end

// ─── CapacityBarView — simple capacity bar ───────────────────
@interface CapacityBarView : NSView
@property (nonatomic) double fraction;
@property (nonatomic, strong) NSColor *fillColor;
@end

@implementation CapacityBarView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    [TRACK() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:3 yRadius:3] fill];
    CGFloat w = _fraction * b.size.width;
    if (w > 0.5) {
        [_fillColor setFill];
        NSRectFill(NSMakeRect(0, 0, w, b.size.height));
    }
}

@end

// ─── Helper: quick label factory ─────────────────────────────
static NSTextField *MakeLabel(NSString *text, CGFloat size, NSColor *color, NSFont *font) {
    NSTextField *l = [NSTextField labelWithString:text ?: @""];
    l.font = font ?: [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightRegular];
    l.textColor = color;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

static NSTextField *Bold(NSString *text, CGFloat size, NSColor *color) {
    return MakeLabel(text, size, color, [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightSemibold]);
}

static NSView *HSpacer(void) {
    NSView *v = [[NSView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return v;
}

static NSStackView *HRow(NSArray<NSView *> *views) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    s.alignment = NSLayoutAttributeCenterY;
    s.spacing = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    return s;
}

// Hairline separator drawn via NSColor so it tracks the active appearance.
// A plain NSView with a CGColor layer would not update on theme switch.
@interface SMSeparator : NSView
@end
@implementation SMSeparator
- (void)drawRect:(NSRect)__unused dr { [SEP() setFill]; NSRectFill(self.bounds); }
@end

static NSView *SepLine(void) {
    SMSeparator *v = [[SMSeparator alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v.heightAnchor constraintEqualToConstant:0.5].active = YES;
    return v;
}

static NSString *FormatBytes(uint64_t b) {
    if (b < 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.0f KB", b / 1024.0];
    if (b < 1024ULL * 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f MB", b / (1024.0*1024.0)];
    return [NSString stringWithFormat:@"%.1f GB", b / (1024.0*1024.0*1024.0)];
}

static NSString *FormatRate(double bytesPerSec) {
    double kb = bytesPerSec / 1024.0;
    if (kb < 1) return @"0 B/s";
    if (kb < 1024) return [NSString stringWithFormat:@"%.0f KB/s", kb];
    return [NSString stringWithFormat:@"%.1f MB/s", kb / 1024.0];
}

static NSString *FormatUptime(NSTimeInterval secs) {
    int d = (int)(secs / 86400);
    int h = (int)(fmod(secs, 86400) / 3600);
    if (d > 0) return [NSString stringWithFormat:@"%dd %dh", d, h];
    int m = (int)(fmod(secs, 3600) / 60);
    return [NSString stringWithFormat:@"%dh %dm", h, m];
}

// Pill-shaped, tinted background drawn by NSColor so the system color
// referenced by `tintColor` adapts on appearance change.
@interface SMBadge : NSView
@property (nonatomic, strong) NSColor *tintColor;
@end
@implementation SMBadge
- (void)drawRect:(NSRect)__unused dr {
    [[_tintColor colorWithAlphaComponent:0.15] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:10 yRadius:10] fill];
}
- (void)setTintColor:(NSColor *)c { _tintColor = c; [self setNeedsDisplay:YES]; }
@end

// Rounded horizontal bar drawn with the system accent color.
@interface SMAccentBar : NSView
@end
@implementation SMAccentBar
- (void)drawRect:(NSRect)__unused dr {
    [ACCENT() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:1 yRadius:1] fill];
}
@end

// ─── Tab button ──────────────────────────────────────────────
@interface SMTabButton : NSView
@property (nonatomic) BOOL active;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) void (^onTap)(void);
@end

@implementation SMTabButton {
    NSTextField *_label;
    NSView *_indicator;
    NSTrackingArea *_tracking;
}

- (instancetype)initWithTitle:(NSString *)title {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _title = title;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _label = Bold(title, 12, TXT2());
        [self addSubview:_label];

        // Custom drawn so the accent color tracks the active appearance.
        _indicator = [[SMAccentBar alloc] init];
        _indicator.translatesAutoresizingMaskIntoConstraints = NO;
        _indicator.hidden = YES;
        [self addSubview:_indicator];

        [NSLayoutConstraint activateConstraints:@[
            [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_label.topAnchor     constraintEqualToAnchor:self.topAnchor constant:10],
            [_indicator.topAnchor constraintEqualToAnchor:_label.bottomAnchor constant:10],
            [_indicator.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_indicator.widthAnchor constraintEqualToConstant:24],
            [_indicator.heightAnchor constraintEqualToConstant:2],
            [_indicator.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    }
    return self;
}

- (void)setActive:(BOOL)active {
    _active = active;
    _label.textColor = active ? TXT() : TXT2();
    _indicator.hidden = !active;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *__unused)e { if (!_active) _label.textColor = TXT(); }
- (void)mouseExited:(NSEvent *__unused)e  { if (!_active) _label.textColor = TXT2(); }
- (void)mouseDown:(NSEvent *__unused)e    { if (_onTap) _onTap(); }

@end

// ─── LegendRow — colored swatch + label + value ─────────────
// Colored 9×9 rounded swatch drawn via NSColor so semantic system colors
// (which differ between light/dark) update on appearance change.
@interface SMSwatch : NSView
@property (nonatomic, strong) NSColor *color;
@end
@implementation SMSwatch
- (void)drawRect:(NSRect)__unused dr {
    [_color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:2 yRadius:2] fill];
}
- (void)setColor:(NSColor *)c { _color = c; [self setNeedsDisplay:YES]; }
@end

static NSStackView *LegendRow(NSColor *color, NSString *name, NSTextField *__strong *valOut) {
    SMSwatch *swatch = [[SMSwatch alloc] init];
    swatch.color = color;
    swatch.translatesAutoresizingMaskIntoConstraints = NO;
    [swatch.widthAnchor  constraintEqualToConstant:9].active = YES;
    [swatch.heightAnchor constraintEqualToConstant:9].active = YES;

    NSTextField *nameL = MakeLabel(name, 12, TXT2(), nil);
    [nameL setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSTextField *val = MakeLabel(@"—", 12, TXT(), nil);
    if (valOut) *valOut = val;

    return HRow(@[swatch, ({
        NSView *sp = [[NSView alloc] init];
        sp.translatesAutoresizingMaskIntoConstraints = NO;
        [sp.widthAnchor constraintEqualToConstant:8].active = YES;
        sp;
    }), nameL, HSpacer(), val]);
}

// ─── SystemMonitorView ──────────────────────────────────────
@implementation SystemMonitorView {
    // NSTimer on the main run loop in NSRunLoopCommonModes so the preview
    // keeps ticking while NSMenu is in modal event tracking (where plain
    // dispatch timers on the main queue are starved).
    NSTimer *_refreshTimer;
    SMTab _activeTab;

    // Tab bar
    NSView *_tabBar;
    NSArray<SMTabButton *> *_tabButtons;
    NSView *_tabSep;

    // Panel container (swapped per tab)
    NSView *_panelContainer;

    // CPU panel widgets
    NSTextField *_cpuHeadline;
    NSTextField *_cpuLoadLabel;
    SparklineView *_cpuSpark;
    CoreBarsView  *_coreBars;
    NSTextField *_coreLegendE;
    NSTextField *_coreLegendP;
    NSTextField *_cpuSysVal, *_cpuUsrVal, *_cpuIdleVal;
    NSTextField *_cpuUptime;

    // RAM panel widgets
    NSTextField *_ramHeadline;
    NSTextField *_ramSubLine;
    SparklineView *_ramSpark;
    StackedBarView *_ramStack;
    NSTextField *_ramAppVal, *_ramWiredVal, *_ramCompVal, *_ramFreeVal;
    NSTextField *_ramSwapVal;

    // Network panel widgets
    NSTextField *_netDownVal;
    NSTextField *_netUpVal;
    SparklineView *_netSpark;
    NSTextField *_netType, *_netStatus, *_netIP, *_netPublicIP, *_netSSID;
    NSTextField *_netSessionDown, *_netSessionUp;

    // Battery panel widgets
    NSTextField *_batHeadline;
    NSView      *_batBadge;
    NSTextField *_batBadgeLabel;
    NSTextField *_batSubLine;
    SparklineView *_batSpark;
    CapacityBarView *_batCapBar;
    NSTextField *_batHealthVal;
    NSTextField *_batCyclesVal;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kWidgetWidth, 400)])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self.widthAnchor constraintEqualToConstant:kWidgetWidth].active = YES;

        self.wantsLayer = YES;

        [self buildTabBar];
        [self buildPanelContainer];
        [self buildCPUPanel];
        [self buildRAMPanel];
        [self buildNetworkPanel];
        [self buildBatteryPanel];

        _activeTab = SMTabCPU;
        [self switchToTab:SMTabCPU];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

#pragma mark - Tab bar

- (void)buildTabBar {
    NSArray *titles = @[@"CPU", @"RAM", @"Network", @"Battery"];
    NSMutableArray<SMTabButton *> *btns = [NSMutableArray array];
    for (NSString *t in titles) {
        SMTabButton *b = [[SMTabButton alloc] initWithTitle:t];
        [btns addObject:b];
    }
    _tabButtons = btns;

    NSStackView *bar = [NSStackView stackViewWithViews:btns];
    bar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    bar.distribution = NSStackViewDistributionFillEqually;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    _tabBar = bar;
    [self addSubview:bar];

    _tabSep = SepLine();
    [self addSubview:_tabSep];

    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor      constraintEqualToAnchor:self.topAnchor constant:0],
        [bar.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:12],
        [bar.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
        [_tabSep.topAnchor      constraintEqualToAnchor:bar.bottomAnchor],
        [_tabSep.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
        [_tabSep.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    ]];

    __weak typeof(self) ws = self;
    for (NSUInteger i = 0; i < btns.count; i++) {
        NSInteger idx = (NSInteger)i;
        btns[i].onTap = ^{
            __strong typeof(ws) self2 = ws;
            if (self2) [self2 switchToTab:(SMTab)idx];
        };
    }
}

- (void)switchToTab:(SMTab)tab {
    _activeTab = tab;
    for (NSUInteger i = 0; i < _tabButtons.count; i++)
        _tabButtons[i].active = ((NSInteger)i == tab);

    for (NSView *v in _panelContainer.subviews)
        v.hidden = YES;
    if (tab < (SMTab)_panelContainer.subviews.count)
        _panelContainer.subviews[tab].hidden = NO;

    [self refreshData];
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout:YES];
}

#pragma mark - Panel container

- (void)buildPanelContainer {
    _panelContainer = [[NSView alloc] init];
    _panelContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_panelContainer];
    [NSLayoutConstraint activateConstraints:@[
        [_panelContainer.topAnchor      constraintEqualToAnchor:_tabSep.bottomAnchor],
        [_panelContainer.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
        [_panelContainer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_panelContainer.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],
    ]];
}

// Utility: create a vertical NSStackView for a panel, add to container.
- (NSStackView *)makePanelStack {
    NSStackView *s = [[NSStackView alloc] initWithFrame:NSZeroRect];
    s.orientation = NSUserInterfaceLayoutOrientationVertical;
    s.alignment = NSLayoutAttributeLeading;
    s.spacing = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.hidden = YES;
    [_panelContainer addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor      constraintEqualToAnchor:_panelContainer.topAnchor constant:kPad],
        [s.leadingAnchor  constraintEqualToAnchor:_panelContainer.leadingAnchor constant:kPad],
        [s.trailingAnchor constraintEqualToAnchor:_panelContainer.trailingAnchor constant:-kPad],
        [s.bottomAnchor   constraintEqualToAnchor:_panelContainer.bottomAnchor constant:-16],
    ]];
    return s;
}

// Spacer of fixed height for panel layout
- (NSView *)vSpace:(CGFloat)h {
    NSView *v = [[NSView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v.heightAnchor constraintEqualToConstant:h].active = YES;
    [v.widthAnchor  constraintEqualToConstant:0].active = YES;
    return v;
}

// Section label (uppercase, small)
- (NSTextField *)sectionLabel:(NSString *)text {
    NSTextField *l = [NSTextField labelWithString:text];
    l.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
    l.textColor = TXT3();
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

- (void)pinWidthOf:(NSView *)v in:(NSStackView *)stack {
    [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
}

#pragma mark - CPU Panel

- (void)buildCPUPanel {
    NSStackView *s = [self makePanelStack];

    _cpuHeadline = Bold(@"0%", 36, TXT());
    [s addArrangedSubview:_cpuHeadline];
    [s addArrangedSubview:[self vSpace:6]];

    _cpuLoadLabel = MakeLabel(@"load 0.00", 12, TXT2(), nil);
    [s addArrangedSubview:_cpuLoadLabel];
    [s addArrangedSubview:[self vSpace:18]];

    [s addArrangedSubview:[self sectionLabel:@"USAGE HISTORY (60S)"]];
    [s addArrangedSubview:[self vSpace:6]];

    _cpuSpark = [[SparklineView alloc] init];
    _cpuSpark.lineColor = ACCENT();
    _cpuSpark.maxVal = 100;
    _cpuSpark.translatesAutoresizingMaskIntoConstraints = NO;
    [_cpuSpark.heightAnchor constraintEqualToConstant:48].active = YES;
    [s addArrangedSubview:_cpuSpark];
    [self pinWidthOf:_cpuSpark in:s];
    [s addArrangedSubview:[self vSpace:14]];

    [s addArrangedSubview:[self sectionLabel:@"CORES"]];
    [s addArrangedSubview:[self vSpace:6]];

    _coreBars = [[CoreBarsView alloc] init];
    _coreBars.translatesAutoresizingMaskIntoConstraints = NO;
    [_coreBars.heightAnchor constraintEqualToConstant:32].active = YES;
    [s addArrangedSubview:_coreBars];
    [self pinWidthOf:_coreBars in:s];
    [s addArrangedSubview:[self vSpace:4]];

    _coreLegendE = MakeLabel(@"", 11, CYAN(), nil);
    _coreLegendP = MakeLabel(@"", 11, PURPLE(), nil);
    NSStackView *coreLeg = HRow(@[_coreLegendE, HSpacer(), _coreLegendP]);
    [s addArrangedSubview:coreLeg];
    [self pinWidthOf:coreLeg in:s];
    [s addArrangedSubview:[self vSpace:8]];

    NSStackView *sysRow = LegendRow(RED(),  @"System", &_cpuSysVal);
    NSStackView *usrRow = LegendRow(ACCENT(), @"User", &_cpuUsrVal);
    NSStackView *idlRow = LegendRow(TRACK(), @"Idle", &_cpuIdleVal);
    [s addArrangedSubview:sysRow]; [self pinWidthOf:sysRow in:s];
    [s addArrangedSubview:usrRow]; [self pinWidthOf:usrRow in:s];
    [s addArrangedSubview:idlRow]; [self pinWidthOf:idlRow in:s];

    NSView *footSep = SepLine();
    [s addArrangedSubview:[self vSpace:14]];
    [s addArrangedSubview:footSep]; [self pinWidthOf:footSep in:s];
    [s addArrangedSubview:[self vSpace:12]];

    _cpuUptime = MakeLabel(@"", 11.5, TXT2(), nil);
    NSStackView *footRow = HRow(@[MakeLabel(@"Uptime", 11.5, TXT2(), nil), HSpacer(), _cpuUptime]);
    [s addArrangedSubview:footRow]; [self pinWidthOf:footRow in:s];
}

#pragma mark - RAM Panel

- (void)buildRAMPanel {
    NSStackView *s = [self makePanelStack];

    _ramHeadline = Bold(@"0%", 36, TXT());
    [s addArrangedSubview:_ramHeadline];
    [s addArrangedSubview:[self vSpace:6]];

    _ramSubLine = MakeLabel(@"", 12, TXT2(), nil);
    [s addArrangedSubview:_ramSubLine];
    [s addArrangedSubview:[self vSpace:18]];

    [s addArrangedSubview:[self sectionLabel:@"PRESSURE HISTORY (60S)"]];
    [s addArrangedSubview:[self vSpace:6]];

    _ramSpark = [[SparklineView alloc] init];
    _ramSpark.lineColor = GREEN();
    _ramSpark.maxVal = 100;
    _ramSpark.translatesAutoresizingMaskIntoConstraints = NO;
    [_ramSpark.heightAnchor constraintEqualToConstant:48].active = YES;
    [s addArrangedSubview:_ramSpark];
    [self pinWidthOf:_ramSpark in:s];
    [s addArrangedSubview:[self vSpace:14]];

    [s addArrangedSubview:[self sectionLabel:@"BREAKDOWN"]];
    [s addArrangedSubview:[self vSpace:6]];

    _ramStack = [[StackedBarView alloc] init];
    _ramStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_ramStack.heightAnchor constraintEqualToConstant:6].active = YES;
    [s addArrangedSubview:_ramStack];
    [self pinWidthOf:_ramStack in:s];
    [s addArrangedSubview:[self vSpace:10]];

    NSStackView *appRow   = LegendRow(ACCENT(), @"App",        &_ramAppVal);
    NSStackView *wiredRow = LegendRow(ORANGE(), @"Wired",      &_ramWiredVal);
    NSStackView *compRow  = LegendRow(PINK(),   @"Compressed", &_ramCompVal);
    NSStackView *freeRow  = LegendRow(TRACK(),  @"Free",       &_ramFreeVal);
    for (NSStackView *r in @[appRow, wiredRow, compRow, freeRow]) {
        [s addArrangedSubview:r]; [self pinWidthOf:r in:s];
    }

    NSView *footSep = SepLine();
    [s addArrangedSubview:[self vSpace:14]];
    [s addArrangedSubview:footSep]; [self pinWidthOf:footSep in:s];
    [s addArrangedSubview:[self vSpace:12]];

    _ramSwapVal = MakeLabel(@"", 11.5, TXT2(), nil);
    NSStackView *footRow = HRow(@[MakeLabel(@"Swap", 11.5, TXT2(), nil), HSpacer(), _ramSwapVal]);
    [s addArrangedSubview:footRow]; [self pinWidthOf:footRow in:s];
}

#pragma mark - Network Panel

- (void)buildNetworkPanel {
    NSStackView *s = [self makePanelStack];

    // Dual-headline: ↓ Down / ↑ Up
    NSStackView *netHead = [[NSStackView alloc] init];
    netHead.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    netHead.distribution = NSStackViewDistributionFillEqually;
    netHead.spacing = 24;
    netHead.translatesAutoresizingMaskIntoConstraints = NO;

    NSStackView *downCol = [[NSStackView alloc] init];
    downCol.orientation = NSUserInterfaceLayoutOrientationVertical;
    downCol.alignment = NSLayoutAttributeLeading;
    downCol.spacing = 2;
    NSTextField *downLbl = [self sectionLabel:@"↓ DOWN"];
    downLbl.textColor = ACCENT();
    _netDownVal = Bold(@"0 B/s", 22, TXT());
    [downCol addArrangedSubview:downLbl];
    [downCol addArrangedSubview:_netDownVal];

    NSStackView *upCol = [[NSStackView alloc] init];
    upCol.orientation = NSUserInterfaceLayoutOrientationVertical;
    upCol.alignment = NSLayoutAttributeLeading;
    upCol.spacing = 2;
    NSTextField *upLbl = [self sectionLabel:@"↑ UP"];
    upLbl.textColor = RED();
    _netUpVal = Bold(@"0 B/s", 22, TXT());
    [upCol addArrangedSubview:upLbl];
    [upCol addArrangedSubview:_netUpVal];

    [netHead addArrangedSubview:downCol];
    [netHead addArrangedSubview:upCol];
    [s addArrangedSubview:netHead];
    [self pinWidthOf:netHead in:s];
    [s addArrangedSubview:[self vSpace:18]];

    [s addArrangedSubview:[self sectionLabel:@"THROUGHPUT (60S)"]];
    [s addArrangedSubview:[self vSpace:6]];

    _netSpark = [[SparklineView alloc] init];
    _netSpark.lineColor = ACCENT();
    _netSpark.line2Color = RED();
    _netSpark.dual = YES;
    _netSpark.maxVal = 100;
    _netSpark.translatesAutoresizingMaskIntoConstraints = NO;
    [_netSpark.heightAnchor constraintEqualToConstant:64].active = YES;
    [s addArrangedSubview:_netSpark];
    [self pinWidthOf:_netSpark in:s];
    [s addArrangedSubview:[self vSpace:14]];

    [s addArrangedSubview:[self sectionLabel:@"INTERFACE"]];
    [s addArrangedSubview:[self vSpace:6]];

    _netType     = MakeLabel(@"—", 12, TXT(), nil);
    _netStatus   = MakeLabel(@"—", 12, TXT(), nil);
    _netIP       = MakeLabel(@"—", 12, TXT(), nil);
    _netPublicIP = MakeLabel(@"—", 12, TXT(), nil);
    _netSSID     = MakeLabel(@"—", 12, TXT(), nil);

    for (NSArray *pair in @[
        @[@"Type",      _netType],
        @[@"Status",    _netStatus],
        @[@"Local IP",  _netIP],
        @[@"Public IP", _netPublicIP],
        @[@"SSID",      _netSSID],
    ]) {
        NSStackView *row = HRow(@[MakeLabel(pair[0], 12, TXT2(), nil), HSpacer(), pair[1]]);
        [s addArrangedSubview:row]; [self pinWidthOf:row in:s];
    }

    NSView *footSep = SepLine();
    [s addArrangedSubview:[self vSpace:14]];
    [s addArrangedSubview:footSep]; [self pinWidthOf:footSep in:s];
    [s addArrangedSubview:[self vSpace:12]];

    _netSessionDown = MakeLabel(@"", 11.5, TXT2(), nil);
    _netSessionUp   = MakeLabel(@"", 11.5, TXT2(), nil);
    NSStackView *footRow = HRow(@[_netSessionDown, HSpacer(), _netSessionUp]);
    [s addArrangedSubview:footRow]; [self pinWidthOf:footRow in:s];
}

#pragma mark - Battery Panel

- (void)buildBatteryPanel {
    NSStackView *s = [self makePanelStack];

    _batHeadline = Bold(@"—%", 36, GREEN());
    [s addArrangedSubview:_batHeadline];
    [s addArrangedSubview:[self vSpace:6]];

    // Source badge — SMBadge tracks its tint color through drawRect.
    _batBadge = [[SMBadge alloc] init];
    _batBadge.translatesAutoresizingMaskIntoConstraints = NO;
    [_batBadge.heightAnchor constraintEqualToConstant:20].active = YES;
    _batBadgeLabel = Bold(@"", 10.5, GREEN());
    [_batBadge addSubview:_batBadgeLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_batBadgeLabel.centerYAnchor constraintEqualToAnchor:_batBadge.centerYAnchor],
        [_batBadgeLabel.leadingAnchor constraintEqualToAnchor:_batBadge.leadingAnchor constant:8],
        [_batBadgeLabel.trailingAnchor constraintEqualToAnchor:_batBadge.trailingAnchor constant:-8],
    ]];
    [s addArrangedSubview:_batBadge];
    [s addArrangedSubview:[self vSpace:6]];

    _batSubLine = MakeLabel(@"", 12, TXT2(), nil);
    [s addArrangedSubview:_batSubLine];
    [s addArrangedSubview:[self vSpace:18]];

    [s addArrangedSubview:[self sectionLabel:@"CHARGE HISTORY"]];
    [s addArrangedSubview:[self vSpace:6]];

    _batSpark = [[SparklineView alloc] init];
    _batSpark.lineColor = GREEN();
    _batSpark.maxVal = 100;
    _batSpark.translatesAutoresizingMaskIntoConstraints = NO;
    [_batSpark.heightAnchor constraintEqualToConstant:48].active = YES;
    [s addArrangedSubview:_batSpark];
    [self pinWidthOf:_batSpark in:s];
    [s addArrangedSubview:[self vSpace:14]];

    [s addArrangedSubview:[self sectionLabel:@"CAPACITY"]];
    [s addArrangedSubview:[self vSpace:6]];

    _batCapBar = [[CapacityBarView alloc] init];
    _batCapBar.fillColor = GREEN();
    _batCapBar.translatesAutoresizingMaskIntoConstraints = NO;
    [_batCapBar.heightAnchor constraintEqualToConstant:6].active = YES;
    [s addArrangedSubview:_batCapBar];
    [self pinWidthOf:_batCapBar in:s];
    [s addArrangedSubview:[self vSpace:4]];

    _batHealthVal = MakeLabel(@"—", 12, TXT(), nil);
    NSStackView *healthRow = HRow(@[MakeLabel(@"Health", 12, TXT2(), nil), HSpacer(), _batHealthVal]);
    [s addArrangedSubview:healthRow]; [self pinWidthOf:healthRow in:s];

    NSView *footSep = SepLine();
    [s addArrangedSubview:[self vSpace:14]];
    [s addArrangedSubview:footSep]; [self pinWidthOf:footSep in:s];
    [s addArrangedSubview:[self vSpace:12]];

    _batCyclesVal = MakeLabel(@"", 11.5, TXT2(), nil);
    NSStackView *footRow = HRow(@[MakeLabel(@"Cycles", 11.5, TXT2(), nil), HSpacer(), _batCyclesVal]);
    [s addArrangedSubview:footRow]; [self pinWidthOf:footRow in:s];
}

#pragma mark - Data refresh

- (void)refreshData {
    SystemMetrics *m = [SystemMetrics shared];
    switch (_activeTab) {
        case SMTabCPU:     [self refreshCPU:m]; break;
        case SMTabRAM:     [self refreshRAM:m]; break;
        case SMTabNetwork: [self refreshNet:m]; break;
        case SMTabBattery: [self refreshBat:m]; break;
        default: break;
    }
}

- (void)refreshCPU:(SystemMetrics *)m {
    SMCPUSnapshot cpu = m.cpu;
    int pct = (int)round(cpu.total);
    _cpuHeadline.stringValue = [NSString stringWithFormat:@"%d%%", pct];
    _cpuHeadline.textColor = LoadColor(pct / 100.0);
    _cpuLoadLabel.stringValue = [NSString stringWithFormat:@"load %.2f", cpu.loadAvg1];

    [_cpuSpark setValues:[m cpuHistory]];

    if (cpu.coreCount > 0 && cpu.perCore)
        [_coreBars setCoreCount:cpu.coreCount eCores:cpu.eCores loads:cpu.perCore];

    if (cpu.eCores > 0 && cpu.coreCount > cpu.eCores) {
        double eAvg = 0, pAvg = 0;
        for (NSUInteger i = 0; i < cpu.eCores; i++) eAvg += cpu.perCore[i];
        eAvg /= cpu.eCores;
        for (NSUInteger i = cpu.eCores; i < cpu.coreCount; i++) pAvg += cpu.perCore[i];
        pAvg /= (cpu.coreCount - cpu.eCores);
        _coreLegendE.stringValue = [NSString stringWithFormat:@"■ E-cores %.0f%%", eAvg];
        _coreLegendP.stringValue = [NSString stringWithFormat:@"■ P-cores %.0f%%", pAvg];
    } else {
        _coreLegendE.stringValue = [NSString stringWithFormat:@"%lu cores", (unsigned long)cpu.coreCount];
        _coreLegendP.stringValue = @"";
    }

    _cpuSysVal.stringValue  = [NSString stringWithFormat:@"%.0f%%", cpu.system];
    _cpuUsrVal.stringValue  = [NSString stringWithFormat:@"%.0f%%", cpu.user];
    _cpuIdleVal.stringValue = [NSString stringWithFormat:@"%.0f%%", cpu.idle];
    _cpuUptime.stringValue  = FormatUptime(cpu.uptime);
}

- (void)refreshRAM:(SystemMetrics *)m {
    SMMemorySnapshot mem = m.memory;
    int pct = (int)round(mem.usedPct);
    _ramHeadline.stringValue = [NSString stringWithFormat:@"%d%%", pct];
    _ramHeadline.textColor = LoadColor(pct / 100.0);

    _ramSubLine.stringValue = [NSString stringWithFormat:@"%@ / %@",
        FormatBytes(mem.used), FormatBytes(mem.physical)];

    [_ramSpark setValues:[m memPressureHistory]];

    double total = (double)mem.physical;
    if (total > 0) {
        [_ramStack setColors:@[ACCENT(), ORANGE(), PINK()]
                   fractions:@[
            @(mem.appMem / total),
            @(mem.wired / total),
            @(mem.compressed / total),
        ]];
    }

    _ramAppVal.stringValue   = FormatBytes(mem.appMem);
    _ramWiredVal.stringValue = FormatBytes(mem.wired);
    _ramCompVal.stringValue  = FormatBytes(mem.compressed);
    _ramFreeVal.stringValue  = FormatBytes(mem.free);
    _ramSwapVal.stringValue  = FormatBytes(mem.swapUsed);
}

- (void)refreshNet:(SystemMetrics *)m {
    SMNetworkSnapshot net = m.network;
    _netDownVal.stringValue = FormatRate(net.downBytesPerSec);
    _netUpVal.stringValue   = FormatRate(net.upBytesPerSec);

    const double *dh = [m netDownHistory];
    const double *uh = [m netUpHistory];

    // Auto-scale: find peak across both
    double peak = 1;
    for (int i = 0; i < SM_HISTORY; i++) {
        if (dh[i] > peak) peak = dh[i];
        if (uh[i] > peak) peak = uh[i];
    }
    _netSpark.maxVal = peak * 1.2;
    [_netSpark setValues:dh];
    [_netSpark setValues2:uh];

    NSString *typeStr = net.ifType ? [NSString stringWithFormat:@"%@ (%@)", net.ifType, net.ifName] : @"—";
    _netType.stringValue = typeStr;
    _netStatus.stringValue = net.isUp ? @"● UP" : @"○ DOWN";
    _netStatus.textColor   = net.isUp ? GREEN() : RED();
    _netIP.stringValue       = net.localIP ?: @"—";
    _netPublicIP.stringValue = net.publicIP ?: @"…";

    if (net.ssid) {
        _netSSID.stringValue = net.rssi != 0
            ? [NSString stringWithFormat:@"%@ · %d dBm", net.ssid, net.rssi]
            : net.ssid;
        _netSSID.textColor = TXT();
    } else if ([net.ifType isEqualToString:@"Wi-Fi"] && net.rssi != 0) {
        _netSSID.stringValue = [NSString stringWithFormat:@"Connected · %d dBm", net.rssi];
        _netSSID.textColor = TXT2();
    } else {
        _netSSID.stringValue = @"—";
        _netSSID.textColor = TXT();
    }

    _netSessionDown.stringValue = [NSString stringWithFormat:@"Session ↓ %@", FormatBytes(net.sessionDown)];
    _netSessionUp.stringValue   = [NSString stringWithFormat:@"↑ %@", FormatBytes(net.sessionUp)];
}

- (void)refreshBat:(SystemMetrics *)m {
    SMBatterySnapshot bat = m.battery;
    if (!bat.hasBattery) {
        _batHeadline.stringValue = @"No Battery";
        _batHeadline.textColor = TXT2();
        _batBadge.hidden = YES;
        _batSubLine.stringValue = @"Desktop Mac";
        return;
    }

    int pct = (int)round(bat.level);
    _batHeadline.stringValue = [NSString stringWithFormat:@"%d%%", pct];
    _batHeadline.textColor = LoadColor(1.0 - pct / 100.0);

    _batBadge.hidden = NO;
    if (bat.isCharging || bat.onAC) {
        ((SMBadge *)_batBadge).tintColor = GREEN();
        _batBadgeLabel.stringValue = @"⚡ AC POWER";
        _batBadgeLabel.textColor = GREEN();
    } else {
        ((SMBadge *)_batBadge).tintColor = ORANGE();
        _batBadgeLabel.stringValue = @"🔋 BATTERY POWER";
        _batBadgeLabel.textColor = ORANGE();
    }

    NSMutableString *sub = [NSMutableString string];
    if (bat.minutesLeft > 0)
        [sub appendFormat:@"%d:%02d remaining", bat.minutesLeft / 60, bat.minutesLeft % 60];
    else if (bat.minutesLeft == -1)
        [sub appendString:@"Calculating…"];
    if (bat.watts > 0) {
        if (sub.length) [sub appendString:@" · "];
        [sub appendFormat:@"%.1f W", bat.watts];
    }
    _batSubLine.stringValue = sub;

    [_batSpark setValues:[m batteryHistory]];

    _batCapBar.fraction = bat.health / 100.0;
    _batCapBar.fillColor = bat.health > 80 ? GREEN() : (bat.health > 50 ? ORANGE() : RED());
    [_batCapBar setNeedsDisplay:YES];

    _batHealthVal.stringValue = [NSString stringWithFormat:@"%d%%", bat.health];
    _batCyclesVal.stringValue = [NSString stringWithFormat:@"%d", bat.cycleCount];
}

#pragma mark - Timer

- (void)startUpdating {
    [[SystemMetrics shared] startSampling];
    [self refreshData];

    if (_refreshTimer) return;
    _refreshTimer = [NSTimer timerWithTimeInterval:1.0
                                            target:self
                                          selector:@selector(_tick:)
                                          userInfo:nil
                                           repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_refreshTimer forMode:NSRunLoopCommonModes];
}

- (void)_tick:(NSTimer *__unused)t {
    [self refreshData];
}

- (void)stopUpdating {
    [_refreshTimer invalidate];
    _refreshTimer = nil;
    [[SystemMetrics shared] stopSampling];
}

- (void)viewDidMoveToWindow {
    if (!self.window) [self stopUpdating];
}

// Theme switch — semantic NSColors auto-update, but our custom-drawn subviews
// (sparklines, swatches, bars) need an explicit redraw so they pick up the
// new resolved colors. Walks our subtree and marks every NSView dirty.
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _markSubtreeDirty:self];
}

- (void)_markSubtreeDirty:(NSView *)v {
    [v setNeedsDisplay:YES];
    for (NSView *child in v.subviews) [self _markSubtreeDirty:child];
}

#pragma mark - Click

- (void)mouseDown:(NSEvent *__unused)event {
    if (self.onClick) self.onClick();
}

@end
