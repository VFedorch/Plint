// MPHoverRowView.m — see MPHoverRowView.h.
#import "MPHoverRowView.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;

@implementation MPHoverRowView {
    NSTrackingArea *_tracking;
    BOOL            _fadeNextRefresh;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 4;
        // Accent/Highlight changes don't flip the appearance, so observe the
        // system-colors notification too (appearance flips are covered by
        // -viewDidChangeEffectiveAppearance).
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_systemColorsChanged:)
                   name:NSSystemColorsDidChangeNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark State

- (void)setHovered:(BOOL)hovered {
    if (_hovered == hovered) return;
    _hovered = hovered;
    // Highlight appears instantly (like NSMenu rows) but fades out softly, so
    // sweeping the cursor across a list doesn't strobe.
    _fadeNextRefresh = !hovered;
    [self hoverStateChanged];
    [self refreshBackground];
}

- (void)setIsSelected:(BOOL)selected {
    if (_isSelected == selected) return;
    _isSelected = selected;
    [self refreshBackground];
}

- (void)forceClearHover {
    if (_hovered) self.hovered = NO;
}

#pragma mark Painting

- (void)refreshBackground {
    NSColor *c = [self currentBackgroundColor];
    CGColorRef target = MPResolvedCGColor(c ?: [NSColor clearColor], self);
    if (_fadeNextRefresh) {
        _fadeNextRefresh = NO;
        CALayer *presentation = self.layer.presentationLayer ?: self.layer;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"backgroundColor"];
        fade.fromValue = (__bridge id)presentation.backgroundColor;
        fade.duration = 0.15;
        fade.timingFunction =
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [self.layer addAnimation:fade forKey:@"mpHoverFade"];
    }
    self.layer.backgroundColor = target;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshBackground];
}

- (void)_systemColorsChanged:(NSNotification *__unused)note {
    [self refreshBackground];
}

#pragma mark Tracking

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [self makeTrackingArea];
    [self addTrackingArea:_tracking];
}

- (NSTrackingArea *)makeTrackingArea {
    return [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:(NSTrackingMouseEnteredAndExited |
                 NSTrackingActiveAlways |
                 NSTrackingInVisibleRect)
        owner:self userInfo:nil];
}

- (void)mouseEntered:(NSEvent *__unused)e {
    if (![self hoverShouldBegin]) return;
    self.hovered = YES;
}

- (void)mouseExited:(NSEvent *__unused)e {
    self.hovered = NO;
}

#pragma mark Default hooks

- (BOOL)hoverShouldBegin {
    return !MPHoverSuppressActive();
}

- (NSColor *)currentBackgroundColor {
    if (_isSelected) return MPColorSelection();
    if (_hovered)    return MPColorHover();
    return nil;
}

- (void)hoverStateChanged {}

@end
