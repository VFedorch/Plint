#import "OutlookCalendarView.h"
#import "PreviewHeader.h"
#import "Foundation.h"
#import "LauncherShared.h"  // shared scroll-hover suppression guard
#import "MPHoverRowView.h"
#include <sys/fcntl.h>

static const CGFloat kCalWidth = 320;

// store.json epoch: seconds since 2001-01-01 (NSDate reference date).
static NSDate *DateFromStoreEpoch(double epoch) {
    return [NSDate dateWithTimeIntervalSinceReferenceDate:epoch];
}

static NSString *StoreJSONPath(void) {
    NSString *home = NSHomeDirectory();
    return [home stringByAppendingPathComponent:
        @"Library/Group Containers/UBF8T346G9.Office/"
        @"Library/Application Support/Calendar Widget/store.json"];
}

// responseStatus mapping from store.json:
//   0 = accepted, 3 = accepted (organizer), 4 = tentative/not responded
typedef NS_ENUM(NSInteger, MeetingResponse) {
    MeetingResponseAccepted  = 0,
    MeetingResponseOrganizer = 3,
    MeetingResponseTentative = 4,
};

// Parsed meeting entry.
@interface CalendarMeeting : NSObject
@property (nonatomic, copy)   NSString *subject;
@property (nonatomic, strong) NSDate *startTime;
@property (nonatomic, strong) NSDate *endTime;
@property (nonatomic)         BOOL isCancelled;
@property (nonatomic)         MeetingResponse response;
@property (nonatomic)         NSInteger durationMinutes;
@end

@implementation CalendarMeeting
@end

// ─── Color helpers (semantic, auto light/dark) ───────────────
static NSColor *CAL_ACCENT(void)  { return MPColorAccent(); }
// System palette adapts to light/dark and Increase Contrast automatically.
static NSColor *CAL_GREEN(void)   { return [NSColor systemGreenColor]; }
static NSColor *CAL_ORANGE(void)  { return [NSColor systemOrangeColor]; }
static NSColor *CAL_DIM(void)     { return [NSColor tertiaryLabelColor]; }
static NSColor *CAL_SEP(void)     { return [[NSColor labelColor] colorWithAlphaComponent:0.06]; }

// ─── MeetingRowView — single meeting row ─────────────────────
@interface MeetingRowView : MPHoverRowView
@property (nonatomic, strong) CalendarMeeting *meeting;
@property (nonatomic) BOOL isPast;
@property (nonatomic) BOOL isActive;
@property (nonatomic, copy) void (^onClick)(void);
@end

@implementation MeetingRowView {
    NSTextField *_startLabel;
    NSTextField *_endLabel;
    NSTextField *_titleLabel;
    NSTextField *_respLabel;
    NSTextField *_durationLabel;
    NSView      *_activeIndicator;
}

- (instancetype)initWithMeeting:(CalendarMeeting *)meeting {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _meeting = meeting;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self buildSubviews];
    }
    return self;
}

- (void)buildSubviews {
    _activeIndicator = [[NSView alloc] init];
    _activeIndicator.wantsLayer = YES;
    _activeIndicator.layer.backgroundColor = MPResolvedCGColor(CAL_ACCENT(), self);
    _activeIndicator.layer.cornerRadius = 1.5;
    _activeIndicator.translatesAutoresizingMaskIntoConstraints = NO;
    _activeIndicator.hidden = YES;
    [self addSubview:_activeIndicator];

    NSDateFormatter *tf = [[NSDateFormatter alloc] init];
    tf.dateFormat = @"HH:mm";

    _startLabel = [NSTextField labelWithString:[tf stringFromDate:_meeting.startTime]];
    _startLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _startLabel.textColor = [NSColor secondaryLabelColor];
    _startLabel.alignment = NSTextAlignmentCenter;
    _startLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_startLabel];

    _endLabel = [NSTextField labelWithString:[tf stringFromDate:_meeting.endTime]];
    _endLabel.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];
    _endLabel.textColor = [NSColor tertiaryLabelColor];
    _endLabel.alignment = NSTextAlignmentCenter;
    _endLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_endLabel];

    NSView *infoContainer = [[NSView alloc] init];
    infoContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:infoContainer];

    _titleLabel = [NSTextField labelWithString:_meeting.subject ?: @"(No subject)"];
    _titleLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _titleLabel.textColor = [NSColor labelColor];
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.maximumNumberOfLines = 1;
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [infoContainer addSubview:_titleLabel];

    NSString *respText;
    NSColor *respColor;
    switch (_meeting.response) {
        case MeetingResponseAccepted:
        case MeetingResponseOrganizer:
            respText = @"Accepted";
            respColor = CAL_GREEN();
            break;
        case MeetingResponseTentative:
            respText = @"Tentative";
            respColor = CAL_ORANGE();
            break;
        default:
            respText = @"No response";
            respColor = CAL_DIM();
            break;
    }

    _respLabel = [NSTextField labelWithString:respText];
    _respLabel.font = [NSFont systemFontOfSize:9 weight:NSFontWeightMedium];
    _respLabel.textColor = respColor;
    _respLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [infoContainer addSubview:_respLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_titleLabel.topAnchor constraintEqualToAnchor:infoContainer.topAnchor constant:2],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:infoContainer.leadingAnchor],
        [_titleLabel.trailingAnchor constraintEqualToAnchor:infoContainer.trailingAnchor],
        [_respLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:1],
        [_respLabel.leadingAnchor constraintEqualToAnchor:infoContainer.leadingAnchor],
        [_respLabel.bottomAnchor constraintLessThanOrEqualToAnchor:infoContainer.bottomAnchor],
    ]];

    NSString *durStr = [NSString stringWithFormat:@"%ldm", (long)_meeting.durationMinutes];
    _durationLabel = [NSTextField labelWithString:durStr];
    _durationLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _durationLabel.textColor = [NSColor secondaryLabelColor];
    _durationLabel.alignment = NSTextAlignmentCenter;
    _durationLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_durationLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:42],

        [_activeIndicator.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_activeIndicator.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
        [_activeIndicator.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-6],
        [_activeIndicator.widthAnchor constraintEqualToConstant:3],

        [_startLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
        [_startLabel.bottomAnchor constraintEqualToAnchor:self.centerYAnchor constant:0],
        [_startLabel.widthAnchor constraintEqualToConstant:42],

        [_endLabel.leadingAnchor constraintEqualToAnchor:_startLabel.leadingAnchor],
        [_endLabel.topAnchor constraintEqualToAnchor:_startLabel.bottomAnchor constant:1],
        [_endLabel.widthAnchor constraintEqualToConstant:42],

        [infoContainer.leadingAnchor constraintEqualToAnchor:_startLabel.trailingAnchor constant:6],
        [infoContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [infoContainer.trailingAnchor constraintEqualToAnchor:_durationLabel.leadingAnchor constant:-6],

        [_durationLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        [_durationLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_durationLabel.widthAnchor constraintEqualToConstant:36],
    ]];
}

- (void)setIsPast:(BOOL)isPast {
    _isPast = isPast;
    if (isPast) {
        _startLabel.textColor = CAL_DIM();
        _endLabel.textColor = CAL_DIM();
        _titleLabel.textColor = CAL_DIM();
        _respLabel.textColor = CAL_DIM();
        _durationLabel.textColor = CAL_DIM();
    }
}

- (void)setIsActive:(BOOL)isActive {
    _isActive = isActive;
    _activeIndicator.hidden = !isActive;
    if (isActive) {
        _startLabel.textColor = CAL_ACCENT();
        _startLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
        _endLabel.textColor = [CAL_ACCENT() colorWithAlphaComponent:0.6];
    }
    [self refreshBackground];
}

- (void)mouseDown:(NSEvent *__unused)e {
    if (self.onClick) self.onClick();
}

// Tracking inherited from MPHoverRowView. The active ("now") meeting keeps
// its selection wash regardless of hover.
- (NSColor *)currentBackgroundColor {
    if (_isActive)    return MPColorSelection();
    if (self.hovered) return MPColorHover();
    return nil;
}

- (void)refreshBackground {
    [super refreshBackground];
    _activeIndicator.layer.backgroundColor = MPResolvedCGColor(CAL_ACCENT(), self);
}

@end

// ─── store.json parser + file watcher ────────────────────────

static NSArray<CalendarMeeting *> *ParseStoreJSON(void);

// In-memory cache refreshed automatically via VNODE dispatch source
// whenever Outlook writes new data. The file is read once on first
// access (triggering a single TCC dialog); subsequent reads happen
// only when the OS notifies us the file changed.
static NSArray<CalendarMeeting *> *_cachedMeetings = nil;
static BOOL _cacheLoaded = NO;
static dispatch_source_t _fileWatcher = nil;
static int _watchedFD = -1;

static void StartFileWatcher(void) {
    if (_fileWatcher) return;
    NSString *path = StoreJSONPath();
    int fd = open(path.fileSystemRepresentation, O_EVTONLY);
    if (fd < 0) return;
    _watchedFD = fd;
    _fileWatcher = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE,
        dispatch_get_main_queue());
    dispatch_source_set_event_handler(_fileWatcher, ^{
        unsigned long flags = dispatch_source_get_data(_fileWatcher);
        if (flags & (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME)) {
            // File replaced — reopen watcher on next access. The fd is closed
            // by the cancel handler (closing it here too would double-close).
            dispatch_source_cancel(_fileWatcher);
            _fileWatcher = nil;
            _watchedFD = -1;
        }
        _cachedMeetings = ParseStoreJSON();
    });
    dispatch_source_set_cancel_handler(_fileWatcher, ^{
        close(fd);
    });
    dispatch_resume(_fileWatcher);
}

static NSArray<CalendarMeeting *> *CachedTodayMeetings(void) {
    if (!_cacheLoaded) {
        _cacheLoaded = YES;
        _cachedMeetings = ParseStoreJSON();
    }
    StartFileWatcher();
    return _cachedMeetings;
}

static void StopFileWatcher(void) {
    if (_fileWatcher) {
        dispatch_source_cancel(_fileWatcher);
        _fileWatcher = nil;
        // The cancel handler closes the fd; clear our copy.
        _watchedFD = -1;
    }
    _cacheLoaded = NO;
    _cachedMeetings = nil;
}

static NSArray<CalendarMeeting *> *ParseStoreJSON(void) {
    NSString *path = StoreJSONPath();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;

    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:[NSDictionary class]]) return nil;

    NSArray *dayToAppointments = root[@"dayToAppointments"];
    if (![dayToAppointments isKindOfClass:[NSArray class]]) return nil;

    // Find today's entry. The array alternates: [dayEpoch, [events], dayEpoch, [events], ...]
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *now = [NSDate date];
    NSDateComponents *todayComps = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:now];

    NSMutableArray<CalendarMeeting *> *result = [NSMutableArray array];

    for (NSUInteger i = 0; i + 1 < dayToAppointments.count; i++) {
        id epochVal = dayToAppointments[i];
        if (![epochVal isKindOfClass:[NSNumber class]]) continue;

        NSDate *dayDate = DateFromStoreEpoch([epochVal doubleValue]);
        NSDateComponents *dayComps = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:dayDate];

        if (dayComps.year != todayComps.year || dayComps.month != todayComps.month || dayComps.day != todayComps.day) {
            // Skip events array if next element is an array
            if (i + 1 < dayToAppointments.count && [dayToAppointments[i + 1] isKindOfClass:[NSArray class]])
                i++;
            continue;
        }

        // Found today — parse events
        id eventsVal = dayToAppointments[i + 1];
        if (![eventsVal isKindOfClass:[NSArray class]]) break;

        for (NSDictionary *evt in (NSArray *)eventsVal) {
            if (![evt isKindOfClass:[NSDictionary class]]) continue;
            if ([evt[@"isCancelled"] boolValue]) continue;

            CalendarMeeting *m = [[CalendarMeeting alloc] init];
            m.subject = evt[@"subject"] ?: @"(No subject)";
            m.startTime = DateFromStoreEpoch([evt[@"startTime"] doubleValue]);
            m.endTime = DateFromStoreEpoch([evt[@"endTime"] doubleValue]);
            m.isCancelled = [evt[@"isCancelled"] boolValue];
            m.response = [evt[@"responseStatus"] integerValue];
            m.durationMinutes = (NSInteger)([m.endTime timeIntervalSinceDate:m.startTime] / 60.0);
            [result addObject:m];
        }
        break;
    }

    [result sortUsingComparator:^NSComparisonResult(CalendarMeeting *a, CalendarMeeting *b) {
        return [a.startTime compare:b.startTime];
    }];

    return result;
}

// ─── OutlookCalendarView ─────────────────────────────────────

// Half-screen-ish cap for the scrollable meeting list. Matches the
// ½-visible-frame heuristic applied to all preview types.
static const CGFloat kMaxMeetingsListH = 420.0;

@interface MPCalStackHost : NSView
@end
@implementation MPCalStackHost
- (BOOL)isFlipped { return YES; }
@end

@implementation OutlookCalendarView {
    PreviewHeader *_header;
    NSScrollView *_scrollView;
    NSStackView  *_stack;
    NSLayoutConstraint *_scrollHeightConstraint;
    CGFloat _externalMaxH;
    CGFloat _naturalListH;
}

+ (BOOL)hasCalendarData {
    if (_cacheLoaded) return _cachedMeetings.count > 0;
    NSString *path = StoreJSONPath();
    return [[NSFileManager defaultManager] fileExistsAtPath:path];
}

+ (void)stopMonitoring {
    StopFileWatcher();
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kCalWidth, 300)])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self.widthAnchor constraintEqualToConstant:kCalWidth].active = YES;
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

        MPCalStackHost *docHost = [[MPCalStackHost alloc] init];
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
               selector:@selector(_calClipBoundsChanged:)
                   name:NSViewBoundsDidChangeNotification
                 object:_scrollView.contentView];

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

        [self loadMeetings];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)_calClipBoundsChanged:(NSNotification *__unused)note {
    MPOnScrollClearHoverInStack(_stack, [MeetingRowView class]);
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _header.titleText = t;
}

- (BOOL)isFlipped { return YES; }

- (void)loadMeetings {
    NSArray<CalendarMeeting *> *meetings = CachedTodayMeetings();
    if (!meetings || meetings.count == 0) {
        NSTextField *empty = [NSTextField labelWithString:@"No meetings today"];
        empty.font = [NSFont systemFontOfSize:12];
        empty.textColor = [NSColor secondaryLabelColor];
        empty.alignment = NSTextAlignmentCenter;
        empty.translatesAutoresizingMaskIntoConstraints = NO;
        [_stack addArrangedSubview:empty];
        [empty.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
        [empty.heightAnchor constraintEqualToConstant:40].active = YES;
        _scrollHeightConstraint.constant = 40;
        return;
    }

    NSDate *now = [NSDate date];

    for (CalendarMeeting *m in meetings) {
        MeetingRowView *row = [[MeetingRowView alloc] initWithMeeting:m];

        BOOL isPast = [m.endTime compare:now] == NSOrderedAscending;
        BOOL isActive = !isPast && [m.startTime compare:now] != NSOrderedDescending;

        row.isPast = isPast;
        row.isActive = isActive;
        row.onClick = ^{
            [[NSWorkspace sharedWorkspace] openURL:
                [NSURL URLWithString:@"ms-outlook://calendar"]];
        };

        [_stack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;

        NSView *sep = [[NSView alloc] init];
        sep.wantsLayer = YES;
        sep.layer.backgroundColor = CAL_SEP().CGColor;
        sep.translatesAutoresizingMaskIntoConstraints = NO;
        [_stack addArrangedSubview:sep];
        [sep.heightAnchor constraintEqualToConstant:0.5].active = YES;
        [sep.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
    }

    [_stack layoutSubtreeIfNeeded];
    _naturalListH = _stack.fittingSize.height;
    [self _recomputeScrollHeight];
}

- (void)setListMaxHeight:(CGFloat)maxH {
    _externalMaxH = maxH;
    [self _recomputeScrollHeight];
}

- (void)_recomputeScrollHeight {
    if (_naturalListH <= 0) return;  // empty state already pinned at 40pt
    CGFloat hardCap = (_externalMaxH > 0)
        ? MAX(80.0, _externalMaxH - kMPPreviewListHeaderChromeH)
        : kMaxMeetingsListH;
    _scrollHeightConstraint.constant = MIN(_naturalListH, hardCap);
    _scrollView.hasVerticalScroller = (_naturalListH > hardCap);
}

- (void)mouseDown:(NSEvent *__unused)event {
    if (self.onClick) self.onClick();
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    // Meeting rows repaint themselves (MPHoverRowView); refresh separators.
    for (NSView *v in _stack.arrangedSubviews) {
        if (![v isKindOfClass:[MeetingRowView class]] && v.wantsLayer) {
            v.layer.backgroundColor = MPResolvedCGColor(CAL_SEP(), v);
        }
    }
}

@end
