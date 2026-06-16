// ClipboardRowView.m — see ClipboardRowView.h.
#import "ClipboardRowView.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;

@implementation MPClipboardRow {
    NSImageView    *_iconView;
    // Color-swatch chip shown in place of the glyph for color items. A plain
    // rounded layer-backed view; the fill follows the captured color. Hidden
    // for every non-color kind (and during the copy ✓ flash).
    NSView         *_swatchView;
    NSTextField    *_titleLabel;
    NSTextField    *_metaLabel;
    dispatch_block_t _flashReset;
}

- (instancetype)initWithItem:(MPClipboardItem *)item {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _item = item;
        self.translatesAutoresizingMaskIntoConstraints = NO;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.imageAlignment = NSImageAlignCenter;
        [self addSubview:_iconView];

        // Color swatch — a 22pt rounded chip centered in the 36pt icon slot.
        // Sized smaller than the glyph box so it reads as a swatch, not a
        // full-bleed tile. Hidden unless the row is a color item.
        _swatchView = [[NSView alloc] init];
        _swatchView.translatesAutoresizingMaskIntoConstraints = NO;
        _swatchView.wantsLayer = YES;
        _swatchView.layer.cornerRadius = 5;
        _swatchView.layer.borderWidth = 0.5;
        // Adaptive halo (was fixed white — invisible on light backgrounds).
        // Re-resolved in -refreshBackground on appearance changes.
        _swatchView.layer.borderColor =
            MPResolvedCGColor([[NSColor labelColor] colorWithAlphaComponent:0.2], self);
        _swatchView.hidden = YES;
        [self addSubview:_swatchView];

        _titleLabel = [NSTextField labelWithString:@""];
        _titleLabel.font = [NSFont systemFontOfSize:13];
        _titleLabel.textColor = [NSColor labelColor];
        // Preserve the snippet's shape: wrap and show up to 7 lines, truncating
        // the tail of the 7th if the copy is longer. (Was: flattened to a
        // single line with newlines collapsed to spaces.)
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.usesSingleLineMode = NO;
        _titleLabel.maximumNumberOfLines = 7;
        _titleLabel.cell.wraps = YES;
        _titleLabel.cell.scrollable = NO;
        [_titleLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                              forOrientation:NSLayoutConstraintOrientationHorizontal];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        _metaLabel = [NSTextField labelWithString:@""];
        // 11pt secondary — native subtitle treatment for two-line list rows.
        _metaLabel.font = [NSFont systemFontOfSize:11];
        _metaLabel.textColor = [NSColor secondaryLabelColor];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_metaLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            // Top-align the glyph so it sits by the first line as the snippet
            // grows downward, rather than floating to the row's center.
            [_iconView.topAnchor     constraintEqualToAnchor:self.topAnchor constant:6],
            [_iconView.widthAnchor   constraintEqualToConstant:36],
            [_iconView.heightAnchor  constraintEqualToConstant:36],

            // Swatch centered within the icon slot, 22×22.
            [_swatchView.centerXAnchor constraintEqualToAnchor:_iconView.centerXAnchor],
            [_swatchView.centerYAnchor constraintEqualToAnchor:_iconView.centerYAnchor],
            [_swatchView.widthAnchor   constraintEqualToConstant:22],
            [_swatchView.heightAnchor  constraintEqualToConstant:22],

            [_titleLabel.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_titleLabel.topAnchor      constraintEqualToAnchor:self.topAnchor constant:6],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],

            [_metaLabel.leadingAnchor   constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_metaLabel.trailingAnchor  constraintEqualToAnchor:_titleLabel.trailingAnchor],
            [_metaLabel.topAnchor       constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
            [_metaLabel.bottomAnchor    constraintEqualToAnchor:self.bottomAnchor constant:-6],

            [self.heightAnchor          constraintGreaterThanOrEqualToConstant:48],
        ]];
        [self _populate];
    }
    return self;
}

- (void)_populate {
    NSString *when = [self _relativeDateString:_item.timestamp];
    switch (_item.kind) {
        case MPClipboardKindText: {
            _swatchView.hidden = YES;
            _iconView.hidden = NO;
            if (@available(macOS 11.0, *)) {
                _iconView.image = [NSImage imageWithSystemSymbolName:@"doc.text"
                                            accessibilityDescription:nil];
            }
            _iconView.contentTintColor = [NSColor secondaryLabelColor];
            // Keep the snippet's line structure (the label wraps + caps at 7
            // lines); only trim surrounding blank lines/space so the preview
            // starts on real content.
            NSString *trimmed = [_item.text stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            _titleLabel.stringValue = trimmed;
            _metaLabel.stringValue = [NSString stringWithFormat:@"%lu chars · %@",
                (unsigned long)_item.text.length, when];
            break;
        }
        case MPClipboardKindColor: {
            // Swatch instead of a glyph; the title is the literal value.
            _iconView.hidden = YES;
            _swatchView.hidden = NO;
            _swatchView.layer.backgroundColor =
                (_item.color ?: [NSColor grayColor]).CGColor;
            _titleLabel.stringValue = _item.text ?: @"";
            _metaLabel.stringValue = [NSString stringWithFormat:@"Color · %@", when];
            break;
        }
        case MPClipboardKindScreenshot: {
            _swatchView.hidden = YES;
            _iconView.hidden = NO;
            _iconView.image = _item.thumbnail ?: _item.image;
            _iconView.contentTintColor = nil;
            _titleLabel.stringValue = _item.fileName ?: @"Screenshot";
            _metaLabel.stringValue = [NSString stringWithFormat:@"Screenshot · %.0f×%.0f · %@",
                _item.pixelSize.width, _item.pixelSize.height, when];
            break;
        }
        case MPClipboardKindImage:
        default: {
            _swatchView.hidden = YES;
            _iconView.hidden = NO;
            _iconView.image = _item.thumbnail ?: _item.image;
            _iconView.contentTintColor = nil;
            _titleLabel.stringValue = @"Image";
            _metaLabel.stringValue = [NSString stringWithFormat:@"%.0f×%.0f · %@",
                _item.pixelSize.width, _item.pixelSize.height, when];
            break;
        }
    }
}

- (NSString *)_relativeDateString:(NSDate *)date {
    static NSRelativeDateTimeFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (@available(macOS 10.15, *)) {
            fmt = [[NSRelativeDateTimeFormatter alloc] init];
            fmt.unitsStyle = NSRelativeDateTimeFormatterUnitsStyleAbbreviated;
        }
    });
    if (@available(macOS 10.15, *)) {
        return [fmt localizedStringForDate:date relativeToDate:[NSDate date]];
    }
    return @"";
}

- (void)flashCopied {
    // Swap whatever leads the row (glyph / thumbnail / swatch) for the green ✓.
    _swatchView.hidden = YES;
    _iconView.hidden = NO;
    if (@available(macOS 11.0, *)) {
        _iconView.image = [NSImage imageWithSystemSymbolName:@"checkmark.circle.fill"
                                    accessibilityDescription:nil];
    }
    _iconView.contentTintColor = MPColorAccent();

    __weak typeof(self) weakSelf = self;
    _flashReset = MPFlashResetAfterDelay(_flashReset, ^{
        [weakSelf _populate];  // restore the source glyph/thumbnail + tint
    });
}

// Tracking + hover/selection painting inherited from MPHoverRowView.

- (void)refreshBackground {
    [super refreshBackground];
    // Keep the swatch halo in step with the current appearance.
    _swatchView.layer.borderColor =
        MPResolvedCGColor([[NSColor labelColor] colorWithAlphaComponent:0.2], self);
}

- (void)mouseDown:(NSEvent *__unused)e {
    if (MPDragSuppressActive()) return;
    if (self.onActivate) self.onActivate();
}
@end
