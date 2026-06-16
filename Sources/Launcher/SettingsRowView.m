// SettingsRowView.m — see SettingsRowView.h.
#import "SettingsRowView.h"
#import "MPThemeSwitch.h"
#import "Foundation.h"
@import QuartzCore;

@implementation MPSettingsRowView {
    NSImageView   *_iconView;
    NSTextField   *_titleLabel;
    NSTextField   *_descLabel;
    MPThemeSwitch *_switch;
}

- (instancetype)initWithType:(MPPreviewType)type {
    return [self _initWithSymbol:MPPreviewTypeSymbolName(type)
                           title:MPPreviewTypeDisplayName(type)
                     description:MPPreviewTypeDescription(type)];
}

- (instancetype)initWithLauncherFeature:(MPLauncherFeatureType)feature {
    return [self _initWithSymbol:MPLauncherFeatureSymbolName(feature)
                           title:MPLauncherFeatureDisplayName(feature)
                     description:MPLauncherFeatureDescription(feature)];
}

- (instancetype)_initWithSymbol:(NSString *)symbol
                          title:(NSString *)title
                    description:(NSString *)description {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.wantsLayer = YES;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.contentTintColor = [NSColor secondaryLabelColor];
        _iconView.image = MPSymbolImage(symbol, 18, NSFontWeightRegular);
        [self addSubview:_iconView];

        _titleLabel = [NSTextField labelWithString:title];
        _titleLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _titleLabel.textColor = [NSColor labelColor];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        _descLabel = [NSTextField wrappingLabelWithString:description];
        _descLabel.font = [NSFont systemFontOfSize:11];
        _descLabel.textColor = [NSColor secondaryLabelColor];
        _descLabel.selectable = NO;
        _descLabel.translatesAutoresizingMaskIntoConstraints = NO;
        // Wrapping label defaults to a low hugging priority and a tendency
        // to grow vertically — exactly what we want, but let's pin the
        // priorities explicitly so it never tries to expand horizontally
        // past its trailing constraint.
        [_descLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                             forOrientation:NSLayoutConstraintOrientationHorizontal];
        [self addSubview:_descLabel];

        _switch = [[MPThemeSwitch alloc] init];
        _switch.translatesAutoresizingMaskIntoConstraints = NO;
        _switch.target = self;
        _switch.action = @selector(_switchChanged:);
        [self addSubview:_switch];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:4],
            [_iconView.topAnchor     constraintEqualToAnchor:_titleLabel.topAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:24],
            [_iconView.heightAnchor  constraintEqualToConstant:24],

            [_titleLabel.topAnchor      constraintEqualToAnchor:self.topAnchor constant:8],
            [_titleLabel.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_switch.leadingAnchor constant:-8],

            [_descLabel.topAnchor       constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
            [_descLabel.leadingAnchor   constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_descLabel.trailingAnchor  constraintEqualToAnchor:_switch.leadingAnchor constant:-8],
            [_descLabel.bottomAnchor    constraintEqualToAnchor:self.bottomAnchor constant:-10],

            [_switch.trailingAnchor     constraintEqualToAnchor:self.trailingAnchor constant:-4],
            [_switch.centerYAnchor      constraintEqualToAnchor:_titleLabel.centerYAnchor constant:2],
        ]];
    }
    return self;
}

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    [_switch setOn:on animated:animated];
}

- (void)setBusy:(BOOL)busy {
    _switch.enabled = !busy;
    self.alphaValue = busy ? 0.6 : 1.0;
}

- (void)_switchChanged:(MPThemeSwitch *)sender {
    if (self.onToggle) self.onToggle(sender.isOn);
}
@end
