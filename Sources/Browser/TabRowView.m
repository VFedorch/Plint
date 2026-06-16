#import "TabRowView.h"
#import "MarqueeLabel.h"
#import "Foundation.h"
#import "LauncherShared.h"  // MPHoverSuppressActive/Arm — shared scroll-hover guard

// Active-tab accent — same hue as Plint's other accents (Outlook meeting
// time, Docker port label). MPDynColor handles light/dark automatically.
static NSColor *MPTabAccent(void) { return MPColorAccent(); }

@implementation TabRowView {
    NSImageView   *_iconView;
    MarqueeLabel  *_titleLabel;
    NSButton      *_closeBtn;
    NSView        *_activeBar;        // 2pt vertical accent bar, hidden until active
    NSView        *_topSeparator;      // hairline at top edge, hidden on first row
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _topSeparator = [[NSView alloc] init];
        _topSeparator.wantsLayer = YES;
        _topSeparator.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_topSeparator];

        _activeBar = [[NSView alloc] init];
        _activeBar.wantsLayer = YES;
        _activeBar.layer.cornerRadius = 1;
        _activeBar.hidden = YES;
        _activeBar.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_activeBar];

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        // Default = inactive tab (empty circle). setIsActive: swaps to filled.
        // We use SF Symbols `circle` / `circle.fill` because real per-tab
        // favicons aren't reachable through any public Chrome API on macOS.
        if (@available(macOS 11.0, *)) {
            _iconView.image = [NSImage imageWithSystemSymbolName:@"circle"
                                        accessibilityDescription:nil];
        }
        _iconView.contentTintColor = [NSColor secondaryLabelColor];
        [self addSubview:_iconView];

        _titleLabel = [[MarqueeLabel alloc] init];
        _titleLabel.font = [NSFont systemFontOfSize:11];
        _titleLabel.textColor = [NSColor labelColor];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        _closeBtn = [[NSButton alloc] init];
        _closeBtn.bezelStyle = NSBezelStyleInline;
        _closeBtn.bordered = NO;
        _closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
        _closeBtn.target = self;
        _closeBtn.action = @selector(closeClicked:);
        _closeBtn.imageScaling = NSImageScaleProportionallyDown;
        if (@available(macOS 11.0, *)) {
            _closeBtn.image = [NSImage imageWithSystemSymbolName:@"xmark"
                                        accessibilityDescription:@"Close tab"];
        }
        _closeBtn.contentTintColor = [NSColor secondaryLabelColor];
        _closeBtn.hidden = YES;
        [self addSubview:_closeBtn];

        [NSLayoutConstraint activateConstraints:@[
            [_topSeparator.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:22],
            [_topSeparator.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [_topSeparator.topAnchor      constraintEqualToAnchor:self.topAnchor],
            [_topSeparator.heightAnchor   constraintEqualToConstant:0.5],

            [_activeBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_activeBar.topAnchor     constraintEqualToAnchor:self.topAnchor    constant:5],
            [_activeBar.bottomAnchor  constraintEqualToAnchor:self.bottomAnchor constant:-5],
            [_activeBar.widthAnchor   constraintEqualToConstant:2],

            [_iconView.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:6],
            [_iconView.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
            [_iconView.widthAnchor    constraintEqualToConstant:14],
            [_iconView.heightAnchor   constraintEqualToConstant:14],

            [_titleLabel.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:6],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_closeBtn.leadingAnchor constant:-4],
            [_titleLabel.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
            [_titleLabel.heightAnchor   constraintEqualToConstant:14],

            [_closeBtn.trailingAnchor   constraintEqualToAnchor:self.trailingAnchor constant:-4],
            [_closeBtn.centerYAnchor    constraintEqualToAnchor:self.centerYAnchor],
            [_closeBtn.widthAnchor      constraintEqualToConstant:12],
            [_closeBtn.heightAnchor     constraintEqualToConstant:12],

            [self.heightAnchor          constraintEqualToConstant:22],
        ]];

        [self refreshBackground];  // resolve separator/bar colors
    }
    return self;
}

#pragma mark - Properties

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _titleLabel.stringValue = t ?: @"";
}

- (void)setShowsTopSeparator:(BOOL)showsTopSeparator {
    _showsTopSeparator = showsTopSeparator;
    _topSeparator.hidden = !showsTopSeparator;
}

- (void)setIsActive:(BOOL)active {
    _isActive = active;
    _titleLabel.font = active
        ? [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold]
        : [NSFont systemFontOfSize:11];
    _titleLabel.textColor = [NSColor labelColor];
    if (@available(macOS 11.0, *)) {
        _iconView.image = [NSImage imageWithSystemSymbolName:(active ? @"circle.fill" : @"circle")
                                    accessibilityDescription:nil];
    }
    _iconView.contentTintColor = active ? MPTabAccent()
                                        : [NSColor secondaryLabelColor];
    _activeBar.hidden = !active;
    [self refreshBackground];
}

#pragma mark - Hover (tracking inherited from MPHoverRowView)

- (void)hoverStateChanged {
    _closeBtn.hidden = !self.hovered;
}

- (NSColor *)currentBackgroundColor {
    // Layered states (priority: hover > active > idle):
    //   • hover  — shared hover wash
    //   • active — selection wash + left accent bar (kept under the wash)
    //   • idle   — fully transparent
    if (self.hovered) return MPColorHover();
    if (_isActive)    return MPColorSelection();
    return nil;
}

- (void)refreshBackground {
    [super refreshBackground];
    // Re-resolve chrome that lives on sublayers too.
    _topSeparator.layer.backgroundColor = MPResolvedCGColor(
        [[NSColor labelColor] colorWithAlphaComponent:0.06], self);
    _activeBar.layer.backgroundColor = MPResolvedCGColor(MPTabAccent(), self);
}

#pragma mark - Actions

- (void)mouseDown:(NSEvent * __unused)event {
    if (self.onClick) self.onClick();
}

- (void)closeClicked:(id __unused)sender {
    if (self.onClose) self.onClose();
}

@end
