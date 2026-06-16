#import "DockerContainerView.h"
#import "PreviewHeader.h"
#import "Foundation.h"
#import "LauncherShared.h"  // shared scroll-hover suppression guard
#import "MPHoverRowView.h"

static const CGFloat kDockerWidth = 320;

// ─── Parsed container entry ─────────────────────────────────
@interface DockerContainer : NSObject
@property (nonatomic, copy) NSString *containerId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *image;
@property (nonatomic, copy) NSString *state;
@property (nonatomic, copy) NSString *ports;
@property (nonatomic, copy) NSString *status;
@end

@implementation DockerContainer
@end

// ─── Color helpers ──────────────────────────────────────────
// Semantic status colors — system palette adapts to light/dark and
// accessibility (Increase Contrast) automatically.
static NSColor *DK_GREEN(void)  { return [NSColor systemGreenColor]; }
static NSColor *DK_YELLOW(void) { return [NSColor systemYellowColor]; }
static NSColor *DK_RED(void)    { return [NSColor systemRedColor]; }
static NSColor *DK_BLUE(void)   { return MPColorAccent(); }
static NSColor *DK_DIM(void)    { return [NSColor tertiaryLabelColor]; }
static NSColor *DK_SEP(void)    { return [[NSColor labelColor] colorWithAlphaComponent:0.06]; }

// ─── ContainerRowView ───────────────────────────────────────
@interface ContainerRowView : MPHoverRowView
@property (nonatomic, strong) DockerContainer *container;
@property (nonatomic, copy) void (^onClick)(void);
@end

@implementation ContainerRowView {
    NSView      *_statusDot;
    NSTextField *_nameLabel;
    NSTextField *_imageLabel;
    NSTextField *_portLabel;
    NSTextField *_uptimeLabel;
}

- (instancetype)initWithContainer:(DockerContainer *)container {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _container = container;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self buildSubviews];
    }
    return self;
}

- (void)buildSubviews {
    _statusDot = [[NSView alloc] init];
    _statusDot.wantsLayer = YES;
    _statusDot.layer.cornerRadius = 3.5;
    _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_statusDot];

    BOOL isRunning = [_container.state isEqualToString:@"running"];
    BOOL isPaused  = [_container.state isEqualToString:@"paused"];

    if (isRunning) {
        _statusDot.layer.backgroundColor = DK_GREEN().CGColor;
        _statusDot.shadow = [[NSShadow alloc] init];
        _statusDot.shadow.shadowColor = [DK_GREEN() colorWithAlphaComponent:0.4];
        _statusDot.shadow.shadowBlurRadius = 4;
        _statusDot.shadow.shadowOffset = NSZeroSize;
    } else if (isPaused) {
        _statusDot.layer.backgroundColor = DK_YELLOW().CGColor;
    } else {
        _statusDot.layer.backgroundColor = [DK_RED() colorWithAlphaComponent:0.6].CGColor;
    }

    NSView *infoContainer = [[NSView alloc] init];
    infoContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:infoContainer];

    _nameLabel = [NSTextField labelWithString:_container.name ?: @"—"];
    _nameLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _nameLabel.textColor = isRunning || isPaused ? [NSColor labelColor] : DK_DIM();
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _nameLabel.maximumNumberOfLines = 1;
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [infoContainer addSubview:_nameLabel];

    _imageLabel = [NSTextField labelWithString:_container.image ?: @""];
    _imageLabel.font = [NSFont systemFontOfSize:10 weight:NSFontWeightRegular];
    _imageLabel.textColor = isRunning || isPaused ? [NSColor tertiaryLabelColor] : DK_DIM();
    _imageLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _imageLabel.maximumNumberOfLines = 1;
    _imageLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [infoContainer addSubview:_imageLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_nameLabel.topAnchor constraintEqualToAnchor:infoContainer.topAnchor constant:2],
        [_nameLabel.leadingAnchor constraintEqualToAnchor:infoContainer.leadingAnchor],
        [_nameLabel.trailingAnchor constraintEqualToAnchor:infoContainer.trailingAnchor],
        [_imageLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:1],
        [_imageLabel.leadingAnchor constraintEqualToAnchor:infoContainer.leadingAnchor],
        [_imageLabel.trailingAnchor constraintEqualToAnchor:infoContainer.trailingAnchor],
        [_imageLabel.bottomAnchor constraintLessThanOrEqualToAnchor:infoContainer.bottomAnchor],
    ]];

    NSView *rightContainer = [[NSView alloc] init];
    rightContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:rightContainer];

    NSString *portStr = [self firstHostPort:_container.ports] ?: @"";
    _portLabel = [NSTextField labelWithString:portStr];
    _portLabel.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightMedium];
    _portLabel.textColor = isRunning ? DK_BLUE() : DK_DIM();
    _portLabel.alignment = NSTextAlignmentRight;
    _portLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [rightContainer addSubview:_portLabel];

    _uptimeLabel = [NSTextField labelWithString:[self shortStatus:_container.status]];
    _uptimeLabel.font = [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular];
    _uptimeLabel.textColor = DK_DIM();
    _uptimeLabel.alignment = NSTextAlignmentRight;
    _uptimeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [rightContainer addSubview:_uptimeLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_portLabel.topAnchor constraintEqualToAnchor:rightContainer.topAnchor constant:2],
        [_portLabel.leadingAnchor constraintEqualToAnchor:rightContainer.leadingAnchor],
        [_portLabel.trailingAnchor constraintEqualToAnchor:rightContainer.trailingAnchor],
        [_uptimeLabel.topAnchor constraintEqualToAnchor:_portLabel.bottomAnchor constant:1],
        [_uptimeLabel.leadingAnchor constraintEqualToAnchor:rightContainer.leadingAnchor],
        [_uptimeLabel.trailingAnchor constraintEqualToAnchor:rightContainer.trailingAnchor],
        [_uptimeLabel.bottomAnchor constraintLessThanOrEqualToAnchor:rightContainer.bottomAnchor],
    ]];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:42],

        [_statusDot.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
        [_statusDot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_statusDot.widthAnchor constraintEqualToConstant:7],
        [_statusDot.heightAnchor constraintEqualToConstant:7],

        [infoContainer.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:8],
        [infoContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [infoContainer.trailingAnchor constraintEqualToAnchor:rightContainer.leadingAnchor constant:-6],

        [rightContainer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [rightContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [rightContainer.widthAnchor constraintGreaterThanOrEqualToConstant:50],
    ]];
}

- (NSString *)firstHostPort:(NSString *)portsStr {
    if (!portsStr.length) return nil;
    // "0.0.0.0:8080->80/tcp, ..." → ":8080"
    NSRange arrow = [portsStr rangeOfString:@"->"];
    if (arrow.location == NSNotFound) return nil;
    NSString *hostPart = [portsStr substringToIndex:arrow.location];
    NSRange lastColon = [hostPart rangeOfString:@":" options:NSBackwardsSearch];
    if (lastColon.location == NSNotFound) return nil;
    return [NSString stringWithFormat:@":%@",
            [hostPart substringFromIndex:lastColon.location + 1]];
}

- (NSString *)shortStatus:(NSString *)status {
    if (!status.length) return @"";
    // "Up 3 minutes (healthy)" → "Up 3m"
    // "Exited (0) 2 weeks ago" → "Exited (0) 2w"
    NSString *s = status;
    s = [s stringByReplacingOccurrencesOfString:@" (healthy)" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@" (unhealthy)" withString:@" ⚠"];
    s = [s stringByReplacingOccurrencesOfString:@" (health: starting)" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@" ago" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@" seconds" withString:@"s"];
    s = [s stringByReplacingOccurrencesOfString:@" second" withString:@"s"];
    s = [s stringByReplacingOccurrencesOfString:@" minutes" withString:@"m"];
    s = [s stringByReplacingOccurrencesOfString:@" minute" withString:@"m"];
    s = [s stringByReplacingOccurrencesOfString:@" hours" withString:@"h"];
    s = [s stringByReplacingOccurrencesOfString:@" hour" withString:@"h"];
    s = [s stringByReplacingOccurrencesOfString:@" days" withString:@"d"];
    s = [s stringByReplacingOccurrencesOfString:@" day" withString:@"d"];
    s = [s stringByReplacingOccurrencesOfString:@" weeks" withString:@"w"];
    s = [s stringByReplacingOccurrencesOfString:@" week" withString:@"w"];
    s = [s stringByReplacingOccurrencesOfString:@" months" withString:@"mo"];
    s = [s stringByReplacingOccurrencesOfString:@" month" withString:@"mo"];
    s = [s stringByReplacingOccurrencesOfString:@"About a" withString:@"~1"];
    s = [s stringByReplacingOccurrencesOfString:@"About an" withString:@"~1"];
    return s;
}

- (void)mouseDown:(NSEvent *__unused)e {
    if (self.onClick) self.onClick();
}

// Hover tracking + background painting inherited from MPHoverRowView.

@end

// ─── docker ps runner ───────────────────────────────────────

static NSArray<DockerContainer *> *_cachedContainers = nil;
static BOOL _dockerCacheLoaded = NO;

static NSString *DockerCLIPath(void) {
    for (NSString *p in @[@"/usr/local/bin/docker",
                          @"/opt/homebrew/bin/docker",
                          @"/usr/bin/docker"]) {
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

static NSArray<DockerContainer *> *RunDockerPS(void) {
    NSString *cli = DockerCLIPath();
    if (!cli) return nil;

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:cli];
    task.arguments = @[@"ps", @"-a",
                       @"--format", @"{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Ports}}\t{{.Status}}"];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSPipe pipe];

    NSError *err = nil;
    [task launchAndReturnError:&err];
    if (err) return nil;

    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0) return nil;
    NSString *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!output.length) return @[];

    NSMutableArray<DockerContainer *> *result = [NSMutableArray array];
    for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\t"];
        if (parts.count < 6) continue;

        DockerContainer *c = [[DockerContainer alloc] init];
        c.containerId = parts[0];
        c.name   = parts[1];
        c.image  = parts[2];
        c.state  = parts[3];
        c.ports  = parts[4];
        c.status = parts[5];
        [result addObject:c];
    }
    return result;
}

// ─── DockerContainerView ────────────────────────────────────

// Max height for the scrollable container list. Header + footer-less rows
// cap at ~½ screen on a typical 1080p+ display; the outer PreviewMenuView
// scroll never engages because the header stays fixed and the list scrolls
// inside its own viewport. Mirrors BrowserTabsRowView's kMaxTabsHeight.
static const CGFloat kMaxContainersListH = 420.0;

// Flipped wrapper so NSScrollView lays its document view top-down (matches
// macOS scroll direction expectations). NSStackView itself is never flipped,
// so we host it inside a flipped NSView and pin all four edges.
@interface MPDockerStackHost : NSView
@end
@implementation MPDockerStackHost
- (BOOL)isFlipped { return YES; }
@end

@implementation DockerContainerView {
    PreviewHeader *_header;
    NSScrollView *_scrollView;
    NSStackView  *_stack;
    NSLayoutConstraint *_scrollHeightConstraint;
    CGFloat _externalMaxH;
    CGFloat _naturalListH;   // measured after loadContainers
}

+ (BOOL)hasContainerData {
    if (!_dockerCacheLoaded) {
        _dockerCacheLoaded = YES;
        _cachedContainers = RunDockerPS();
    }
    return _cachedContainers.count > 0;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kDockerWidth, 300)])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self.widthAnchor constraintEqualToConstant:kDockerWidth].active = YES;
        self.wantsLayer = YES;
        self.layer.cornerRadius = 6;

        _header = [[PreviewHeader alloc] init];
        __weak typeof(self) ws = self;
        _header.onClose    = ^{ if (ws.onClose)    ws.onClose(); };
        _header.onMinimize = ^{ if (ws.onMinimize) ws.onMinimize(); };
        _header.onMaximize = ^{ if (ws.onMaximize) ws.onMaximize(); };
        [self addSubview:_header];

        _stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        _stack.orientation = NSUserInterfaceLayoutOrientationVertical;
        _stack.alignment = NSLayoutAttributeLeading;
        _stack.spacing = 1;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;

        MPDockerStackHost *docHost = [[MPDockerStackHost alloc] init];
        docHost.translatesAutoresizingMaskIntoConstraints = NO;
        [docHost addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [_stack.topAnchor      constraintEqualToAnchor:docHost.topAnchor],
            [_stack.leadingAnchor  constraintEqualToAnchor:docHost.leadingAnchor],
            [_stack.trailingAnchor constraintEqualToAnchor:docHost.trailingAnchor],
            [_stack.bottomAnchor   constraintEqualToAnchor:docHost.bottomAnchor],
        ]];

        _scrollView = [[NSScrollView alloc] init];
        _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
        _scrollView.hasHorizontalScroller = NO;
        _scrollView.hasVerticalScroller = YES;
        _scrollView.autohidesScrollers = YES;
        _scrollView.drawsBackground = NO;
        _scrollView.borderType = NSNoBorder;
        _scrollView.documentView = docHost;
        [self addSubview:_scrollView];

        // Clear latched hover + arm suppression on every scroll tick so rows
        // sliding under a stationary cursor don't multi-highlight.
        _scrollView.contentView.postsBoundsChangedNotifications = YES;
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_dockerClipBoundsChanged:)
                   name:NSViewBoundsDidChangeNotification
                 object:_scrollView.contentView];

        // Document host fills the clip view horizontally; vertical size
        // grows with the stack content.
        [NSLayoutConstraint activateConstraints:@[
            [docHost.widthAnchor constraintEqualToAnchor:_scrollView.contentView.widthAnchor],
        ]];

        _scrollHeightConstraint = [_scrollView.heightAnchor constraintEqualToConstant:0];
        _scrollHeightConstraint.active = YES;

        [NSLayoutConstraint activateConstraints:@[
            [_header.topAnchor     constraintEqualToAnchor:self.topAnchor     constant:6],
            [_header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [_header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],

            [_scrollView.topAnchor      constraintEqualToAnchor:_header.bottomAnchor constant:4],
            [_scrollView.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_scrollView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_scrollView.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor constant:-6],
        ]];

        [self loadContainers];
    }
    return self;
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _header.titleText = t;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)_dockerClipBoundsChanged:(NSNotification *__unused)note {
    MPOnScrollClearHoverInStack(_stack, [ContainerRowView class]);
}

- (BOOL)isFlipped { return YES; }

- (void)loadContainers {
    _cachedContainers = RunDockerPS();
    _dockerCacheLoaded = YES;
    NSArray<DockerContainer *> *containers = _cachedContainers;
    if (!containers || containers.count == 0) return;

    for (NSUInteger i = 0; i < containers.count; i++) {
        DockerContainer *c = containers[i];
        ContainerRowView *row = [[ContainerRowView alloc] initWithContainer:c];
        __weak typeof(self) ws = self;
        row.onClick = ^{ if (ws.onClick) ws.onClick(); };

        [_stack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;

        if (i < containers.count - 1) {
            NSView *sep = [[NSView alloc] init];
            sep.wantsLayer = YES;
            sep.layer.backgroundColor = DK_SEP().CGColor;
            sep.translatesAutoresizingMaskIntoConstraints = NO;
            [_stack addArrangedSubview:sep];
            [sep.heightAnchor constraintEqualToConstant:0.5].active = YES;
            [sep.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
        }
    }

    static const CGFloat kRowH = 42.0;
    static const CGFloat kSepH = 0.5;
    _naturalListH = containers.count * kRowH
                  + MAX(0.0, (CGFloat)(containers.count - 1)) * (kSepH + 1.0); // stack spacing 1pt
    [self _recomputeScrollHeight];
}

- (void)setListMaxHeight:(CGFloat)maxH {
    _externalMaxH = maxH;
    [self _recomputeScrollHeight];
}

// Header (~14pt) + outer paddings (top:6 + gap:4 + bottom:6).
- (void)_recomputeScrollHeight {
    CGFloat hardCap = (_externalMaxH > 0)
        ? MAX(80.0, _externalMaxH - kMPPreviewListHeaderChromeH)
        : kMaxContainersListH;
    _scrollHeightConstraint.constant = MIN(_naturalListH, hardCap);
    _scrollView.hasVerticalScroller = (_naturalListH > hardCap);
}

- (void)mouseDown:(NSEvent *__unused)event {
    if (self.onClick) self.onClick();
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    // Container rows repaint themselves (MPHoverRowView); refresh separators.
    for (NSView *v in _stack.arrangedSubviews) {
        if (v.wantsLayer && ![v isKindOfClass:[ContainerRowView class]]) {
            v.layer.backgroundColor = MPResolvedCGColor(DK_SEP(), v);
        }
    }
}

@end
