#import "PreviewHeader.h"

@implementation PreviewHeader {
    NSStackView *_buttonsStack;
    NSTextField *_label;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;

        NSButton *closeBtn = [self makeButton:@"xmark.circle.fill"
                                        color:[NSColor systemRedColor]
                                       action:@selector(closeFired:)];
        NSButton *minBtn   = [self makeButton:@"minus.circle.fill"
                                        color:[NSColor systemYellowColor]
                                       action:@selector(minimizeFired:)];
        NSButton *maxBtn   = [self makeButton:@"plus.circle.fill"
                                        color:[NSColor systemGreenColor]
                                       action:@selector(maximizeFired:)];

        _buttonsStack = [NSStackView stackViewWithViews:@[closeBtn, minBtn, maxBtn]];
        _buttonsStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        _buttonsStack.spacing = 4;
        _buttonsStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_buttonsStack];

        _label = [NSTextField labelWithString:@""];
        _label.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _label.maximumNumberOfLines = 1;
        _label.font = [NSFont systemFontOfSize:11];
        _label.alignment = NSTextAlignmentLeft;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        [NSLayoutConstraint activateConstraints:@[
            [_buttonsStack.topAnchor      constraintEqualToAnchor:self.topAnchor],
            [_buttonsStack.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_buttonsStack.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],

            [_label.centerYAnchor  constraintEqualToAnchor:_buttonsStack.centerYAnchor],
            [_label.leadingAnchor  constraintEqualToAnchor:_buttonsStack.trailingAnchor constant:8],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
    }
    return self;
}

- (NSButton *)makeButton:(NSString *)sfSymbol
                    color:(NSColor *)tint
                   action:(SEL)action {
    NSButton *btn = [[NSButton alloc] init];
    btn.bezelStyle = NSBezelStyleInline;
    btn.bordered = NO;
    btn.target = self;
    btn.action = action;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.imageScaling = NSImageScaleProportionallyDown;
    // Suppress AppKit's focus ring. The traffic-light buttons are mouse-only;
    // a stray ring appears on Close right after closing the launcher because
    // AppKit auto-focuses the first responder in the next popup menu window
    // and the app is still in "keyboard mode" from the launcher's nav.
    btn.focusRingType = NSFocusRingTypeNone;
    NSImage *img = [NSImage imageWithSystemSymbolName:sfSymbol accessibilityDescription:nil];
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration
        configurationWithPaletteColors:@[[NSColor blackColor], tint]];
    btn.image = [img imageWithSymbolConfiguration:cfg];
    [btn.widthAnchor  constraintEqualToConstant:14].active = YES;
    [btn.heightAnchor constraintEqualToConstant:14].active = YES;
    return btn;
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = t ?: @"";
}

- (void)closeFired:(id __unused)sender    { if (self.onClose)    self.onClose(); }
- (void)minimizeFired:(id __unused)sender { if (self.onMinimize) self.onMinimize(); }
- (void)maximizeFired:(id __unused)sender { if (self.onMaximize) self.onMaximize(); }

@end
