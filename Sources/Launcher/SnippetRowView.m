// SnippetRowView.m — see SnippetRowView.h.
#import "SnippetRowView.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;

@implementation MPSnippetRow {
    NSImageView    *_iconView;
    NSTextField    *_titleLabel;
    NSTextField    *_bodyLabel;
    NSTextField    *_metaLabel;
    NSButton       *_pinButton;
    NSButton       *_deleteButton;
    dispatch_block_t _flashReset;
}

- (instancetype)initWithSnippet:(MPSnippet *)snippet {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _snippet = snippet;
        self.translatesAutoresizingMaskIntoConstraints = NO;

        // Leading category glyph — same 36×36 slot as the other tool rows.
        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.imageAlignment = NSImageAlignCenter;
        [self addSubview:_iconView];

        _titleLabel = [NSTextField labelWithString:@""];
        _titleLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        _titleLabel.textColor = [NSColor labelColor];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        // Body preview — up to 2 wrapped lines, tail-truncated.
        _bodyLabel = [NSTextField labelWithString:@""];
        _bodyLabel.font = [NSFont systemFontOfSize:11];
        _bodyLabel.textColor = [NSColor secondaryLabelColor];
        _bodyLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _bodyLabel.usesSingleLineMode = NO;
        _bodyLabel.maximumNumberOfLines = 2;
        _bodyLabel.cell.wraps = YES;
        _bodyLabel.cell.scrollable = NO;
        [_bodyLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                             forOrientation:NSLayoutConstraintOrientationHorizontal];
        _bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_bodyLabel];

        _metaLabel = [NSTextField labelWithString:@""];
        // 11pt minimum for readable secondary text; tertiary color keeps it
        // visually below the 11pt secondary body line above.
        _metaLabel.font = [NSFont systemFontOfSize:11];
        _metaLabel.textColor = [NSColor tertiaryLabelColor];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_metaLabel];

        // Trailing controls — pin (always visible, reflects state) + delete
        // (revealed on hover). Both are borderless image buttons.
        _pinButton = [self _iconButton:@selector(_pinClicked:)];
        [self addSubview:_pinButton];

        _deleteButton = [self _iconButton:@selector(_deleteClicked:)];
        _deleteButton.image = MPXMarkImage();
        _deleteButton.contentTintColor = [NSColor tertiaryLabelColor];
        _deleteButton.hidden = YES;
        [self addSubview:_deleteButton];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_iconView.topAnchor     constraintEqualToAnchor:self.topAnchor constant:6],
            [_iconView.widthAnchor   constraintEqualToConstant:36],
            [_iconView.heightAnchor  constraintEqualToConstant:36],

            // Delete sits at the far trailing edge; pin to its left.
            [_deleteButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_deleteButton.topAnchor      constraintEqualToAnchor:self.topAnchor constant:8],
            [_deleteButton.widthAnchor    constraintEqualToConstant:18],
            [_deleteButton.heightAnchor   constraintEqualToConstant:18],

            [_pinButton.trailingAnchor constraintEqualToAnchor:_deleteButton.leadingAnchor constant:-8],
            [_pinButton.centerYAnchor  constraintEqualToAnchor:_deleteButton.centerYAnchor],
            [_pinButton.widthAnchor    constraintEqualToConstant:18],
            [_pinButton.heightAnchor   constraintEqualToConstant:18],

            [_titleLabel.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_titleLabel.topAnchor      constraintEqualToAnchor:self.topAnchor constant:7],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_pinButton.leadingAnchor constant:-8],

            [_bodyLabel.leadingAnchor   constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_bodyLabel.trailingAnchor  constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_bodyLabel.topAnchor       constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],

            [_metaLabel.leadingAnchor   constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_metaLabel.trailingAnchor  constraintEqualToAnchor:_bodyLabel.trailingAnchor],
            [_metaLabel.topAnchor       constraintEqualToAnchor:_bodyLabel.bottomAnchor constant:3],
            [_metaLabel.bottomAnchor    constraintEqualToAnchor:self.bottomAnchor constant:-6],

            [self.heightAnchor          constraintGreaterThanOrEqualToConstant:58],
        ]];
        [self _populate];
    }
    return self;
}

- (NSButton *)_iconButton:(SEL)action {
    NSButton *b = [[NSButton alloc] init];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.bordered = NO;
    b.bezelStyle = NSBezelStyleRegularSquare;
    b.imageScaling = NSImageScaleProportionallyDown;
    [b setButtonType:NSButtonTypeMomentaryChange];
    b.title = @"";
    b.target = self;
    b.action = action;
    return b;
}

- (void)_populate {
    [self _setCategoryGlyph];
    _titleLabel.stringValue = _snippet.title ?: @"";
    // Collapse the body to a single flowing preview (newlines → spaces) so two
    // lines show as much of the content as possible.
    NSString *body = [_snippet.body ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *flat = [[body componentsSeparatedByCharactersInSet:
        [NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
    _bodyLabel.stringValue = flat;
    _metaLabel.stringValue = MPSnippetCategoryDisplayName(_snippet.category);

    [self _refreshPin];
}

- (void)_setCategoryGlyph {
    if (@available(macOS 11.0, *)) {
        _iconView.image = [NSImage imageWithSystemSymbolName:
            MPSnippetCategorySymbolName(_snippet.category)
                                    accessibilityDescription:nil];
    }
    _iconView.contentTintColor = [NSColor secondaryLabelColor];
}

- (void)_refreshPin {
    // Match the Favorites star in the app rows/grid: filled = system yellow,
    // empty = tertiary label.
    _pinButton.image = MPStarImage(_snippet.pinned);
    _pinButton.contentTintColor = _snippet.pinned
        ? [NSColor systemYellowColor] : [NSColor tertiaryLabelColor];
}

- (void)flashCopied {
    if (@available(macOS 11.0, *)) {
        _iconView.image = [NSImage imageWithSystemSymbolName:@"checkmark.circle.fill"
                                    accessibilityDescription:nil];
    }
    _iconView.contentTintColor = MPColorAccent();
    __weak typeof(self) weakSelf = self;
    _flashReset = MPFlashResetAfterDelay(_flashReset, ^{
        [weakSelf _setCategoryGlyph];
    });
}

#pragma mark Button actions

- (void)_pinClicked:(id __unused)sender {
    if (self.onTogglePin) self.onTogglePin();
}
- (void)_deleteClicked:(id __unused)sender {
    if (self.onDelete) self.onDelete();
}

#pragma mark Hover / activation

// Tracking + background painting inherited from MPHoverRowView.

- (BOOL)hoverShouldBegin {
    // Also ignore hover while the category list overlay is open on top.
    return [super hoverShouldBegin] && !MPOverlayHoverLockActive();
}

- (void)hoverStateChanged {
    // Delete button is hover-only; the pin star stays put so its state reads
    // at a glance even when the row isn't hovered.
    _deleteButton.hidden = !self.hovered;
}

- (void)mouseDown:(NSEvent *__unused)e {
    if (self.onActivate) self.onActivate();
}
@end
