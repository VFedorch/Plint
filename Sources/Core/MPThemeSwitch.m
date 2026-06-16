// MPThemeSwitch.m — see MPThemeSwitch.h.
#import "MPThemeSwitch.h"
#import "Foundation.h"
@import QuartzCore;

// Matches NSSwitch at NSControlSizeSmall so it lines up with the rest of the
// settings panel without relayout.
static const CGFloat kTrackWidth  = 32.0;
static const CGFloat kTrackHeight = 18.0;
static const CGFloat kKnobInset   = 2.0;

@implementation MPThemeSwitch {
    CALayer *_trackLayer;
    CALayer *_knobLayer;
    BOOL     _on;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        self.wantsLayer = YES;

        _trackLayer = [CALayer layer];
        _trackLayer.cornerRadius = kTrackHeight * 0.5;
        [self.layer addSublayer:_trackLayer];

        _knobLayer = [CALayer layer];
        // NSSwitch's knob is white in both appearances; black shadow is the
        // intended fixed art, not a theme color.
        _knobLayer.backgroundColor = [NSColor whiteColor].CGColor;
        _knobLayer.shadowColor = [NSColor blackColor].CGColor;
        _knobLayer.shadowOpacity = 0.25;
        _knobLayer.shadowOffset = CGSizeMake(0, -0.5);
        _knobLayer.shadowRadius = 1.0;
        [self.layer addSublayer:_knobLayer];

        // Accent changes don't flip the appearance — observe them separately.
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_systemColorsChanged:)
                   name:NSSystemColorsDidChangeNotification
                 object:nil];

        [self _applyState:NO];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)_systemColorsChanged:(NSNotification *__unused)note {
    [self _applyState:NO];
}

- (NSSize)intrinsicContentSize { return NSMakeSize(kTrackWidth, kTrackHeight); }

- (BOOL)isFlipped { return NO; }

- (void)layout {
    [super layout];
    [self _applyState:NO];
}

#pragma mark - State

- (BOOL)isOn { return _on; }

- (void)setOn:(BOOL)on { [self setOn:on animated:NO]; }

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    if (_on == on) { [self _applyState:NO]; return; }
    _on = on;
    [self _applyState:animated];
}

- (NSControlStateValue)state {
    return _on ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)setState:(NSControlStateValue)state {
    [self setOn:(state == NSControlStateValueOn) animated:NO];
}

// Center the track within the control bounds and position the knob for the
// current state. `animated` cross-fades the track color and slides the knob.
- (void)_applyState:(BOOL)animated {
    CGFloat midY = NSMidY(self.bounds);
    NSRect track = NSMakeRect(NSMidX(self.bounds) - kTrackWidth * 0.5,
                              midY - kTrackHeight * 0.5,
                              kTrackWidth, kTrackHeight);

    CGFloat knobSide = kTrackHeight - kKnobInset * 2.0;
    CGFloat knobX = _on ? NSMaxX(track) - kKnobInset - knobSide
                        : NSMinX(track) + kKnobInset;
    NSRect knob = NSMakeRect(knobX, NSMinY(track) + kKnobInset, knobSide, knobSide);

    // Resolve against the view's CURRENT appearance — a plain .CGColor would
    // freeze whatever theme/accent was active at assignment time.
    CGColorRef onColor  = MPResolvedCGColor(MPColorAccent(), self);
    CGColorRef offColor = MPResolvedCGColor(
        [[NSColor labelColor] colorWithAlphaComponent:0.18], self);

    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    if (animated) [CATransaction setAnimationDuration:0.18];
    _trackLayer.frame = track;
    _trackLayer.backgroundColor = _on ? onColor : offColor;
    _knobLayer.frame = knob;
    _knobLayer.cornerRadius = knobSide * 0.5;
    [CATransaction commit];
}

// Re-resolve theme/appearance colors when the system accent or light/dark
// mode changes underneath us.
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _applyState:NO];
}

#pragma mark - Interaction

- (void)mouseDown:(NSEvent *__unused)event {
    if (!self.isEnabled) return;
    [self setOn:!_on animated:YES];
    [self sendAction:self.action to:self.target];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alphaValue = enabled ? 1.0 : 0.5;
}

- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent *)event {
    NSString *chars = event.charactersIgnoringModifiers;
    if ([chars isEqualToString:@" "] && self.isEnabled) {
        [self setOn:!_on animated:YES];
        [self sendAction:self.action to:self.target];
        return;
    }
    [super keyDown:event];
}

@end
