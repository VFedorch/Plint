#import "NewTabFooterView.h"
#import "Foundation.h"

static const CGFloat kFooterHeight = 22.0;

@implementation NewTabFooterView {
    NSTextField *_plusLabel;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _plusLabel = [NSTextField labelWithString:@"+"];
        _plusLabel.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
        _plusLabel.textColor = [NSColor secondaryLabelColor];
        _plusLabel.alignment = NSTextAlignmentCenter;
        _plusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_plusLabel];

        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor         constraintEqualToConstant:kFooterHeight],
            [_plusLabel.centerXAnchor  constraintEqualToAnchor:self.centerXAnchor],
            [_plusLabel.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
        ]];

        [self refreshBackground];
    }
    return self;
}

- (instancetype)init { return [self initWithFrame:NSZeroRect]; }

// Idle keeps a faint theme wash so the footer reads as a button; hover
// deepens to the shared hover tint. Tracking inherited from MPHoverRowView.
- (NSColor *)currentBackgroundColor {
    return self.hovered ? MPColorHover()
                        : [MPColorAccent() colorWithAlphaComponent:0.06];
}

- (void)mouseDown:(NSEvent * __unused)event {
    if (self.onClick) self.onClick();
}

@end
