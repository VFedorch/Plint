#import "MediaControlView.h"
#import "PreviewHeader.h"
#import "MediaHelperClient.h"
#import "MarqueeLabel.h"
#import "Foundation.h"

// Fixed widget size. Layout: header / [artwork-left | title+subtitle / transport]
// / full-width slider / time labels. Artwork is intentionally smaller than the
// previous 120pt so the slider can span the entire 320pt content width — the
// older two-column layout cramped the slider into ~190pt next to the artwork.
static const CGFloat kWidgetWidth  = 320;
static const CGFloat kArtworkSide  = 80;
// 6(top) + 14(header) + 10 + 80(artwork) + 12 + 12(slider) + 4 + 12(times) + 4(bottom) = 154
static const CGFloat kWidgetHeight = 154;

#pragma mark - Custom slider cell

// MPProgressSliderCell — three jobs:
//   1. Paints a thin pill-shaped track with an accent-tinted fill that
//      reflects floatValue / maxValue (Music.app "current position" look).
//   2. Toggles knob visibility based on `drawsKnob` — set by the host view
//      from its NSTrackingArea so the knob appears only on hover.
//   3. Always remains seekable: even when the knob is hidden, the cell
//      reports the correct hit-test rect, so click-and-drag still works.
@interface MPProgressSliderCell : NSSliderCell
@property (nonatomic) BOOL drawsKnob;
@end

@implementation MPProgressSliderCell

- (instancetype)init {
    if ((self = [super init])) {
        _drawsKnob = NO;
    }
    return self;
}

- (void)drawBarInside:(NSRect)rect flipped:(BOOL __unused)flipped {
    CGFloat trackH = 4.0;
    NSRect bar = NSMakeRect(rect.origin.x,
                            NSMidY(rect) - trackH * 0.5,
                            rect.size.width,
                            trackH);
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:bar
                                                              xRadius:trackH * 0.5
                                                              yRadius:trackH * 0.5];
    [[NSColor colorWithWhite:1.0 alpha:0.16] setFill];
    [trackPath fill];

    double value = self.doubleValue;
    double maxV  = self.maxValue;
    if (maxV <= 0) return;
    CGFloat ratio = (CGFloat)MAX(0.0, MIN(1.0, value / maxV));
    if (ratio <= 0) return;

    NSRect fillRect = bar;
    fillRect.size.width = floor(bar.size.width * ratio);
    if (fillRect.size.width < trackH) fillRect.size.width = trackH;
    NSBezierPath *fillPath = [NSBezierPath bezierPathWithRoundedRect:fillRect
                                                             xRadius:trackH * 0.5
                                                             yRadius:trackH * 0.5];
    [MPColorAccent() setFill];
    [fillPath fill];
}

- (void)drawKnob:(NSRect)knobRect {
    if (!_drawsKnob) return;
    // Defer to AppKit's own knob renderer — keeps the native pill shape,
    // size, and hover/press states (Music.app, Volume HUD style).
    [super drawKnob:knobRect];
}

@end

@implementation MediaControlView {
    // Latest known state.
    pid_t          _pid;
    NSString      *_bundle;
    NSTimeInterval _duration;
    NSTimeInterval _elapsed;        // last reported by helper
    NSTimeInterval _lastUpdateAt;   // CFAbsoluteTimeGetCurrent() at report
    double         _rate;
    BOOL           _playing;
    BOOL           _seeking;        // user is dragging the slider

    NSImageView  *_artworkView;
    MarqueeLabel *_titleLabel;
    MarqueeLabel *_subtitleLabel;
    NSButton    *_prevBtn;
    NSButton    *_playPauseBtn;
    NSButton    *_nextBtn;
    NSSlider    *_progressSlider;
    NSTextField *_elapsedLabel;
    NSTextField *_remainingLabel;

    PreviewHeader *_header;

    // Hover tracking — only show the slider knob while the cursor is inside
    // the widget. NSMenu modal tracking still routes mouse-entered/exited
    // to the menu's host view (NSMenuItem's view), so a regular tracking
    // area attached here works fine.
    NSTrackingArea *_hoverArea;

    // Live tick for elapsed-time interpolation.
    NSTimer *_tickTimer;

    // After a play/pause click we optimistically flip the icon. Cache
    // updates that arrive in the next ~800ms might still carry stale
    // pre-click state (helper's fetch already in flight). We ignore the
    // `playing` field of such updates if it contradicts the user's choice.
    NSTimeInterval _optimisticUntil;
    BOOL           _optimisticPlaying;
}

#pragma mark - Init / layout

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kWidgetWidth, kWidgetHeight)])) {
        [self buildSubviews];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(cacheUpdated:)
                name:MediaHelperCacheDidUpdateNotification
              object:nil];
    }
    return self;
}

- (void)dealloc {
    [_tickTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSButton *)controlButton:(NSString *)sf action:(SEL)action {
    NSButton *b = [[NSButton alloc] init];
    b.bezelStyle = NSBezelStyleInline;
    b.bordered = NO;
    b.target = self;
    b.action = action;
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.imageScaling = NSImageScaleProportionallyUpOrDown;
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:sf accessibilityDescription:nil];
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration
            configurationWithPointSize:20 weight:NSFontWeightMedium scale:NSImageSymbolScaleMedium];
        b.image = [img imageWithSymbolConfiguration:cfg];
        b.contentTintColor = [NSColor labelColor];
    }
    [b.widthAnchor  constraintEqualToConstant:32].active = YES;
    [b.heightAnchor constraintEqualToConstant:32].active = YES;
    return b;
}

- (void)buildSubviews {
    _header = [[PreviewHeader alloc] init];
    __weak typeof(self) ws = self;
    _header.onClose    = ^{ if (ws.onClose)    ws.onClose(); };
    _header.onMinimize = ^{ if (ws.onMinimize) ws.onMinimize(); };
    _header.onMaximize = ^{ if (ws.onMaximize) ws.onMaximize(); };
    [self addSubview:_header];

    _artworkView = [[NSImageView alloc] init];
    _artworkView.imageScaling = NSImageScaleProportionallyUpOrDown;
    _artworkView.wantsLayer = YES;
    _artworkView.layer.cornerRadius = 6;
    _artworkView.layer.masksToBounds = YES;
    _artworkView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_artworkView];
    NSClickGestureRecognizer *artClick = [[NSClickGestureRecognizer alloc]
        initWithTarget:self action:@selector(artworkClicked:)];
    [_artworkView addGestureRecognizer:artClick];

    _titleLabel = [[MarqueeLabel alloc] init];
    _titleLabel.font      = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    _titleLabel.textColor = [NSColor labelColor];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_titleLabel];

    _subtitleLabel = [[MarqueeLabel alloc] init];
    _subtitleLabel.font      = [NSFont systemFontOfSize:11];
    _subtitleLabel.textColor = [NSColor secondaryLabelColor];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_subtitleLabel];

    _prevBtn      = [self controlButton:@"backward.fill"  action:@selector(prevTapped:)];
    _playPauseBtn = [self controlButton:@"play.fill"      action:@selector(playPauseTapped:)];
    _nextBtn      = [self controlButton:@"forward.fill"   action:@selector(nextTapped:)];
    NSStackView *transport = [NSStackView stackViewWithViews:@[_prevBtn, _playPauseBtn, _nextBtn]];
    transport.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    transport.spacing = 16;
    transport.alignment = NSLayoutAttributeCenterY;
    transport.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:transport];

    _progressSlider = [[NSSlider alloc] init];
    MPProgressSliderCell *cell = [[MPProgressSliderCell alloc] init];
    cell.minValue = 0;
    cell.maxValue = 1;
    _progressSlider.cell = cell;
    _progressSlider.minValue = 0;
    _progressSlider.maxValue = 1;
    _progressSlider.doubleValue = 0;
    _progressSlider.continuous = YES;  // we throttle ourselves via mouse-down/up
    _progressSlider.target = self;
    _progressSlider.action = @selector(seekChanged:);
    _progressSlider.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_progressSlider];

    _elapsedLabel   = [NSTextField labelWithString:@"00:00"];
    _remainingLabel = [NSTextField labelWithString:@"-00:00"];
    for (NSTextField *l in @[_elapsedLabel, _remainingLabel]) {
        l.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];
        l.textColor = [NSColor secondaryLabelColor];
        l.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:l];
    }
    _remainingLabel.alignment = NSTextAlignmentRight;

    // Hard size constraints — widget never grows or shrinks based on content.
    // Layout (top → bottom):
    //   row 1: header (traffic lights + window title)
    //   row 2: artwork (left, 80pt) | title + subtitle (top) / transport (bottom)
    //   row 3: progress slider — spans the full content width (8pt insets)
    //   row 4: elapsed (left) / remaining (right) under the slider
    [NSLayoutConstraint activateConstraints:@[
        [self.widthAnchor  constraintEqualToConstant:kWidgetWidth],
        [self.heightAnchor constraintEqualToConstant:kWidgetHeight],

        [_header.topAnchor      constraintEqualToAnchor:self.topAnchor      constant:6],
        [_header.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor  constant:6],
        [_header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],

        [_artworkView.topAnchor     constraintEqualToAnchor:_header.bottomAnchor constant:10],
        [_artworkView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor   constant:8],
        [_artworkView.widthAnchor   constraintEqualToConstant:kArtworkSide],
        [_artworkView.heightAnchor  constraintEqualToConstant:kArtworkSide],

        // Right column: title near top of artwork, transport pinned to its
        // bottom — so meta + transport vertically span the full artwork side.
        [_titleLabel.topAnchor       constraintEqualToAnchor:_artworkView.topAnchor],
        [_titleLabel.leadingAnchor   constraintEqualToAnchor:_artworkView.trailingAnchor constant:10],
        [_titleLabel.trailingAnchor  constraintEqualToAnchor:self.trailingAnchor         constant:-10],
        [_titleLabel.heightAnchor    constraintEqualToConstant:18],

        [_subtitleLabel.topAnchor      constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
        [_subtitleLabel.leadingAnchor  constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_subtitleLabel.trailingAnchor constraintEqualToAnchor:_titleLabel.trailingAnchor],
        [_subtitleLabel.heightAnchor   constraintEqualToConstant:14],

        [transport.centerXAnchor constraintEqualToAnchor:_titleLabel.centerXAnchor],
        [transport.bottomAnchor  constraintEqualToAnchor:_artworkView.bottomAnchor],

        // Slider spans the entire content width — the whole point of this
        // layout. 8pt insets match the artwork's leading inset on both sides.
        // Slider gets a generous height so the knob (when visible on hover)
        // doesn't get clipped, even though the painted track is only 4pt.
        [_progressSlider.topAnchor      constraintEqualToAnchor:_artworkView.bottomAnchor constant:12],
        [_progressSlider.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor        constant:8],
        [_progressSlider.trailingAnchor constraintEqualToAnchor:self.trailingAnchor       constant:-8],
        [_progressSlider.heightAnchor   constraintEqualToConstant:12],

        [_elapsedLabel.topAnchor        constraintEqualToAnchor:_progressSlider.bottomAnchor constant:4],
        [_elapsedLabel.leadingAnchor    constraintEqualToAnchor:_progressSlider.leadingAnchor],
        [_elapsedLabel.heightAnchor     constraintEqualToConstant:12],
        [_remainingLabel.topAnchor      constraintEqualToAnchor:_elapsedLabel.topAnchor],
        [_remainingLabel.trailingAnchor constraintEqualToAnchor:_progressSlider.trailingAnchor],
        [_remainingLabel.heightAnchor   constraintEqualToConstant:12],
    ]];
}

#pragma mark - Configure (initial paint)

- (void)configureWithInfo:(MediaInfo *)info {
    _pid      = info.pid;
    [self applyInfo:info];
    [self startTickIfNeeded];
}

// Look up bundle ID for our PID once — used by cache-update filter.
- (NSString *)bundleForPID:(pid_t)pid {
    if (_bundle) return _bundle;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    _bundle = app.bundleIdentifier;
    return _bundle;
}

- (void)applyInfo:(MediaInfo *)info {
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    _duration     = info.duration;
    _elapsed      = info.elapsed;
    _lastUpdateAt = now;

    // Skip the `playing` field if cache still has stale pre-click state
    // (helper's fetch was in flight before user click). Once the cache
    // catches up to the optimistic value OR the window expires, accept it.
    BOOL inOptimisticWindow = now < _optimisticUntil;
    if (inOptimisticWindow && info.playing != _optimisticPlaying) {
        // Keep optimistic state visible.
    } else {
        _rate    = info.playing ? 1.0 : 0.0;
        _playing = info.playing;
        _optimisticUntil = 0;
        [self refreshPlayPauseIcon];
        if (_rate == 0 && _tickTimer.valid) {
            [_tickTimer invalidate];
            _tickTimer = nil;
        }
    }

    if (info.artwork) _artworkView.image = info.artwork;
    _titleLabel.stringValue    = info.title  ?: @"";
    NSString *sub = info.artist.length ? info.artist : @"";
    if (info.album.length) {
        sub = info.artist.length ? [NSString stringWithFormat:@"%@ — %@", info.artist, info.album] : info.album;
    }
    _subtitleLabel.stringValue = sub;

    _progressSlider.maxValue = info.duration > 0 ? info.duration : 1;
    if (!_seeking) {
        _progressSlider.doubleValue = info.elapsed;
    }
    _elapsedLabel.stringValue   = [self formatTime:info.elapsed sign:NO];
    _remainingLabel.stringValue = [self formatTime:MAX(0, info.duration - info.elapsed) sign:YES];
}

- (void)refreshPlayPauseIcon {
    NSString *sym = _playing ? @"pause.fill" : @"play.fill";
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration
            configurationWithPointSize:20 weight:NSFontWeightMedium scale:NSImageSymbolScaleMedium];
        _playPauseBtn.image = [img imageWithSymbolConfiguration:cfg];
    }
}

#pragma mark - Live updates

- (void)cacheUpdated:(NSNotification *)note {
    NSString *changedBundle = note.userInfo[@"bundle"];
    MediaInfo *info         = note.userInfo[@"info"];

    NSString *myBundle = [self bundleForPID:_pid];
    if (!myBundle.length) return;
    if (!changedBundle.length) {
        // app-gone — no widget data anymore. Leave UI as-is; menu will dismiss.
        return;
    }
    if (![changedBundle isEqualToString:myBundle]) return;
    if (!info) return;

    [self applyInfo:info];
    [self startTickIfNeeded];
}

- (void)startTickIfNeeded {
    if (_tickTimer.valid) return;
    // Tick at 4Hz — smooth enough for the second-resolution time label.
    _tickTimer = [NSTimer timerWithTimeInterval:0.25
                                         target:self
                                       selector:@selector(tick:)
                                       userInfo:nil
                                        repeats:YES];
    // Scheduled in both modes so the timer fires while NSMenu is in modal
    // tracking AND if we ever move out of menu modal.
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addTimer:_tickTimer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_tickTimer forMode:NSEventTrackingRunLoopMode];
}

- (void)tick:(NSTimer * __unused)t {
    if (_rate == 0) {
        [_tickTimer invalidate];
        _tickTimer = nil;
        return;
    }
    if (_seeking) return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    NSTimeInterval interpolated = _elapsed + (now - _lastUpdateAt) * _rate;
    if (_duration > 0 && interpolated > _duration) interpolated = _duration;
    if (interpolated < 0) interpolated = 0;

    _progressSlider.doubleValue = interpolated;
    _elapsedLabel.stringValue   = [self formatTime:interpolated sign:NO];
    _remainingLabel.stringValue = [self formatTime:MAX(0, _duration - interpolated) sign:YES];
}

- (NSString *)formatTime:(NSTimeInterval)t sign:(BOOL)negative {
    if (t < 0 || !isfinite(t)) t = 0;
    int total = (int)round(t);
    int m = total / 60;
    int s = total % 60;
    return [NSString stringWithFormat:@"%@%02d:%02d", negative ? @"-" : @"", m, s];
}

#pragma mark - Actions

- (void)artworkClicked:(id __unused)g {
    if (self.onArtworkClick) self.onArtworkClick();
}

- (void)playPauseTapped:(id __unused)s {
    // Optimistic local flip — UI feels instant.
    _playing = !_playing;
    _rate    = _playing ? 1.0 : 0.0;
    _elapsed = _progressSlider.doubleValue;
    _lastUpdateAt = CFAbsoluteTimeGetCurrent();
    [self refreshPlayPauseIcon];

    // Hold off applying contradicting cache updates for ~800ms — gives
    // the in-flight stale fetch (started before this click) time to expire.
    _optimisticPlaying = _playing;
    _optimisticUntil   = _lastUpdateAt + 0.8;

    // Send absolute Play/Pause, not Toggle — if the command gets
    // duplicated somewhere downstream (mediaremoted ↔ Spotify), two
    // identical play/pause calls are idempotent. Toggle gets reverted.
    MediaSendCommand(_playing ? MediaCmdPlay : MediaCmdPause, _pid, 0);
}

- (void)nextTapped:(id __unused)s {
    MediaSendCommand(MediaCmdNext, _pid, 0);
}

- (void)prevTapped:(id __unused)s {
    MediaSendCommand(MediaCmdPrevious, _pid, 0);
}

- (void)seekChanged:(NSSlider *)s {
    // [NSEvent pressedMouseButtons] reflects the actual mouse-button state
    // and works inside NSMenu modal tracking; NSApp.currentEvent.type does
    // NOT — under menu tracking it can be ApplicationDefined/PeriodicEvent
    // even during a real drag, so the previous detector misfired and we
    // committed a seek on every drag step (~40 cmd/s during a slow drag).
    BOOL mouseStillDown = ([NSEvent pressedMouseButtons] & 0x1) != 0;
    if (mouseStillDown) {
        _seeking = YES;
        _elapsedLabel.stringValue   = [self formatTime:s.doubleValue sign:NO];
        _remainingLabel.stringValue = [self formatTime:MAX(0, _duration - s.doubleValue) sign:YES];
        return;
    }
    // mouseUp — commit the seek once.
    _seeking = NO;
    double pos = s.doubleValue;
    // Optimistic — assume the target accepts; the next cache refresh will correct.
    _elapsed      = pos;
    _lastUpdateAt = CFAbsoluteTimeGetCurrent();
    MediaSendCommand(MediaCmdSeek, _pid, pos);
}

#pragma mark - Hover tracking (knob visibility)

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hoverArea) [self removeTrackingArea:_hoverArea];
    _hoverArea = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited
                    | NSTrackingActiveAlways
                    | NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:_hoverArea];
}

- (void)setKnobVisible:(BOOL)visible {
    MPProgressSliderCell *cell = (MPProgressSliderCell *)_progressSlider.cell;
    if (![cell isKindOfClass:[MPProgressSliderCell class]]) return;
    if (cell.drawsKnob == visible) return;
    cell.drawsKnob = visible;
    [_progressSlider setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent * __unused)event {
    [self setKnobVisible:YES];
}

- (void)mouseExited:(NSEvent * __unused)event {
    // Keep the knob visible while a drag is in progress — the user lifted
    // off the widget but still holds the mouse button down.
    if (_seeking) return;
    [self setKnobVisible:NO];
}


@end
