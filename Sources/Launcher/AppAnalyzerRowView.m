// AppAnalyzerRowView.m — see AppAnalyzerRowView.h.
#import "AppAnalyzerRowView.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;
#import <objc/runtime.h>

@implementation MPUninstallLocation
@end

@implementation MPUninstallCache

+ (instancetype)shared {
    static MPUninstallCache *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[MPUninstallCache alloc] init]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _sizesByAppPath = [NSMutableDictionary dictionary];
        _locsByAppPath = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)noteCatalogLeafCount:(NSInteger)count {
    if (_catalogLeafCount > 0 && _catalogLeafCount != count) {
        [self invalidateAll];
    }
    _catalogLeafCount = count;
}

- (BOOL)hasCompleteSizesForApps:(NSArray<AppInfo *> *)apps {
    if (_catalogLeafCount <= 0 || _sizesByAppPath.count == 0) return NO;
    for (AppInfo *app in apps) {
        if (!app.url.path) return NO;
        if (!_sizesByAppPath[app.url.path]) return NO;
    }
    return apps.count > 0;
}

- (void)invalidateAll {
    [_sizesByAppPath removeAllObjects];
    [_locsByAppPath removeAllObjects];
    _catalogLeafCount = 0;
}

@end

@implementation MPUninstallRow {
    NSView         *_headerRow;
    NSImageView    *_iconView;
    NSTextField    *_nameLabel;
    NSTextField    *_subLabel;
    NSTextField    *_sizeLabel;
    NSImageView    *_chevron;
    NSView         *_body;            // disclosure container (hidden when collapsed)
    NSStackView    *_bodyStack;
    NSTextField    *_summaryLabel;
    BOOL            _bodyBuilt;
    NSArray<MPUninstallLocation *> *_locations;
    NSLayoutConstraint *_bodyHeightZero;  // collapses body to 0 when not expanded
}

- (instancetype)initWithApp:(AppInfo *)app {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _app = app;
        self.translatesAutoresizingMaskIntoConstraints = NO;

        _headerRow = [[NSView alloc] init];
        _headerRow.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_headerRow];

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.image = app.icon;
        [_headerRow addSubview:_iconView];

        _nameLabel = [NSTextField labelWithString:app.displayName ?: @""];
        _nameLabel.font = [NSFont systemFontOfSize:13];
        _nameLabel.textColor = [NSColor labelColor];
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_headerRow addSubview:_nameLabel];

        _subLabel = [NSTextField labelWithString:app.bundleID ?: @""];
        _subLabel.font = [NSFont systemFontOfSize:11];
        _subLabel.textColor = [NSColor tertiaryLabelColor];
        _subLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_headerRow addSubview:_subLabel];

        _sizeLabel = [NSTextField labelWithString:@"…"];
        _sizeLabel.font = [NSFont systemFontOfSize:12];
        _sizeLabel.textColor = [NSColor secondaryLabelColor];
        _sizeLabel.alignment = NSTextAlignmentRight;
        _sizeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_sizeLabel setContentHuggingPriority:NSLayoutPriorityRequired
                               forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_headerRow addSubview:_sizeLabel];

        _chevron = [[NSImageView alloc] init];
        _chevron.translatesAutoresizingMaskIntoConstraints = NO;
        _chevron.contentTintColor = [NSColor tertiaryLabelColor];
        _chevron.image = [NSImage imageWithSystemSymbolName:@"chevron.right"
                                    accessibilityDescription:nil];
        [_headerRow addSubview:_chevron];

        _body = [[NSView alloc] init];
        _body.translatesAutoresizingMaskIntoConstraints = NO;
        _body.hidden = YES;
        [self addSubview:_body];

        _bodyStack = [[MPFlippedStackView alloc] init];
        _bodyStack.translatesAutoresizingMaskIntoConstraints = NO;
        _bodyStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        _bodyStack.alignment = NSLayoutAttributeLeading;
        _bodyStack.spacing = 2;
        [_body addSubview:_bodyStack];

        [NSLayoutConstraint activateConstraints:@[
            [_headerRow.topAnchor      constraintEqualToAnchor:self.topAnchor],
            [_headerRow.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_headerRow.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_headerRow.heightAnchor   constraintEqualToConstant:44],

            [_iconView.leadingAnchor constraintEqualToAnchor:_headerRow.leadingAnchor constant:10],
            [_iconView.centerYAnchor constraintEqualToAnchor:_headerRow.centerYAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:28],
            [_iconView.heightAnchor  constraintEqualToConstant:28],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_nameLabel.topAnchor     constraintEqualToAnchor:_headerRow.topAnchor constant:6],

            [_subLabel.leadingAnchor  constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_subLabel.topAnchor      constraintEqualToAnchor:_nameLabel.bottomAnchor constant:1],
            [_subLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_sizeLabel.leadingAnchor constant:-8],

            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_sizeLabel.leadingAnchor constant:-8],

            [_sizeLabel.trailingAnchor constraintEqualToAnchor:_chevron.leadingAnchor constant:-8],
            [_sizeLabel.centerYAnchor  constraintEqualToAnchor:_headerRow.centerYAnchor],

            [_chevron.trailingAnchor constraintEqualToAnchor:_headerRow.trailingAnchor constant:-10],
            [_chevron.centerYAnchor  constraintEqualToAnchor:_headerRow.centerYAnchor],
            [_chevron.widthAnchor    constraintEqualToConstant:10],
            [_chevron.heightAnchor   constraintEqualToConstant:12],

            [_body.topAnchor      constraintEqualToAnchor:_headerRow.bottomAnchor],
            [_body.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_body.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_body.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],

            [_bodyStack.topAnchor      constraintEqualToAnchor:_body.topAnchor constant:2],
            [_bodyStack.leadingAnchor  constraintEqualToAnchor:_body.leadingAnchor constant:38],
            [_bodyStack.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor constant:-10],
            [_bodyStack.bottomAnchor   constraintEqualToAnchor:_body.bottomAnchor constant:-8],
        ]];

        // Collapsed by default: body height pinned to 0.
        _bodyHeightZero = [_body.heightAnchor constraintEqualToConstant:0];
        _bodyHeightZero.active = YES;
    }
    return self;
}

- (void)setLocations:(NSArray<MPUninstallLocation *> *)locs totalBytes:(unsigned long long)total {
    _locations = locs;
    _sizeLabel.stringValue = MPHumanSize(total);
}

- (void)setExpanded:(BOOL)expanded {
    _expanded = expanded;
    _chevron.image = [NSImage imageWithSystemSymbolName:
                        (expanded ? @"chevron.down" : @"chevron.right")
                                 accessibilityDescription:nil];
    if (expanded && !_bodyBuilt) [self _buildBody];
    _body.hidden = !expanded;
    _bodyHeightZero.active = !expanded;
    [self refreshBackground];
}

- (void)_buildBody {
    _bodyBuilt = YES;
    for (MPUninstallLocation *loc in _locations) {
        NSView *row = [self _locationRow:loc];
        [_bodyStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_bodyStack.widthAnchor].active = YES;
    }

    // Action bar: summary + Cancel + Uninstall…
    NSView *bar = [[NSView alloc] init];
    bar.translatesAutoresizingMaskIntoConstraints = NO;

    _summaryLabel = [NSTextField labelWithString:@""];
    _summaryLabel.font = [NSFont systemFontOfSize:11];
    _summaryLabel.textColor = [NSColor secondaryLabelColor];
    _summaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:_summaryLabel];

    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self
                                          action:@selector(_cancelTapped:)];
    cancel.bezelStyle = NSBezelStyleRounded;
    cancel.controlSize = NSControlSizeSmall;
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:cancel];

    NSButton *uninstall = [NSButton buttonWithTitle:@"Uninstall…" target:self
                                             action:@selector(_uninstallTapped:)];
    uninstall.bezelStyle = NSBezelStyleRounded;
    uninstall.controlSize = NSControlSizeSmall;
    uninstall.translatesAutoresizingMaskIntoConstraints = NO;
    uninstall.keyEquivalent = @"";
    [bar addSubview:uninstall];

    [NSLayoutConstraint activateConstraints:@[
        [_summaryLabel.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [_summaryLabel.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [uninstall.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
        [uninstall.centerYAnchor  constraintEqualToAnchor:bar.centerYAnchor],
        [cancel.trailingAnchor    constraintEqualToAnchor:uninstall.leadingAnchor constant:-8],
        [cancel.centerYAnchor     constraintEqualToAnchor:bar.centerYAnchor],
        [bar.heightAnchor         constraintEqualToConstant:34],
    ]];
    [_bodyStack addArrangedSubview:bar];
    [bar.widthAnchor constraintEqualToAnchor:_bodyStack.widthAnchor].active = YES;

    [self _refreshSummary];
}

- (NSView *)_locationRow:(MPUninstallLocation *)loc {
    NSView *row = [[NSView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *check = [NSButton checkboxWithTitle:@"" target:self
                                           action:@selector(_checkToggled:)];
    check.translatesAutoresizingMaskIntoConstraints = NO;
    check.state = loc.selected ? NSControlStateValueOn : NSControlStateValueOff;
    check.enabled = !loc.locked;
    check.hidden = loc.locked;
    objc_setAssociatedObject(check, "loc", loc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addSubview:check];

    NSTextField *path = [NSTextField labelWithString:loc.displayPath ?: @""];
    path.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    path.textColor = loc.locked ? [NSColor tertiaryLabelColor] : [NSColor secondaryLabelColor];
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:path];

    NSTextField *size = [NSTextField labelWithString:MPHumanSize(loc.sizeBytes)];
    size.font = [NSFont systemFontOfSize:11];
    size.textColor = [NSColor tertiaryLabelColor];
    size.alignment = NSTextAlignmentRight;
    size.translatesAutoresizingMaskIntoConstraints = NO;
    [size setContentHuggingPriority:NSLayoutPriorityRequired
                     forOrientation:NSLayoutConstraintOrientationHorizontal];
    [row addSubview:size];

    [NSLayoutConstraint activateConstraints:@[
        [check.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [check.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [check.widthAnchor   constraintEqualToConstant:18],

        [path.leadingAnchor  constraintEqualToAnchor:check.trailingAnchor constant:4],
        [path.centerYAnchor  constraintEqualToAnchor:row.centerYAnchor],
        [path.trailingAnchor constraintLessThanOrEqualToAnchor:size.leadingAnchor constant:-8],

        [size.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [size.centerYAnchor  constraintEqualToAnchor:row.centerYAnchor],

        [row.heightAnchor    constraintEqualToConstant:24],
    ]];

    if (loc.locked) {
        NSTextField *req = [NSTextField labelWithString:@"required"];
        req.font = [NSFont systemFontOfSize:9];
        req.textColor = [NSColor systemYellowColor];
        req.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:req];
        [NSLayoutConstraint activateConstraints:@[
            [req.trailingAnchor constraintEqualToAnchor:size.leadingAnchor constant:-8],
            [req.centerYAnchor  constraintEqualToAnchor:row.centerYAnchor],
        ]];
    }
    return row;
}

- (void)_checkToggled:(NSButton *)sender {
    MPUninstallLocation *loc = objc_getAssociatedObject(sender, "loc");
    loc.selected = (sender.state == NSControlStateValueOn);
    [self _refreshSummary];
}

- (void)_refreshSummary {
    NSInteger n = 0;
    unsigned long long total = 0;
    for (MPUninstallLocation *loc in _locations) {
        if (loc.selected) { n++; total += loc.sizeBytes; }
    }
    _summaryLabel.stringValue = [NSString stringWithFormat:
        @"%ld item%@ · %@ will be moved to Trash",
        (long)n, n == 1 ? @"" : @"s", MPHumanSize(total)];
}

- (void)_cancelTapped:(id __unused)sender {
    if (self.onToggleExpand) self.onToggleExpand();  // owner collapses us
}
- (void)_uninstallTapped:(id __unused)sender {
    NSMutableArray<MPUninstallLocation *> *sel = [NSMutableArray array];
    for (MPUninstallLocation *loc in _locations) if (loc.selected) [sel addObject:loc];
    if (self.onUninstall) self.onUninstall(sel);
}

// Tracking inherited from MPHoverRowView; the expanded row keeps the
// selection wash regardless of hover.
- (NSColor *)currentBackgroundColor {
    if (_expanded)    return MPColorSelection();
    if (self.hovered) return MPColorHover();
    return nil;
}
- (void)mouseDown:(NSEvent *)e {
    // Only the header row toggles expansion; clicks inside the body
    // (checkboxes/buttons) are handled by their own controls.
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (NSPointInRect(p, _headerRow.frame)) {
        if (self.onToggleExpand) self.onToggleExpand();
    }
}
@end
