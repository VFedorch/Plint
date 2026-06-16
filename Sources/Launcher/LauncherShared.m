// LauncherShared.m — definitions for the shared launcher vocabulary.
#import "LauncherShared.h"
#import "AppCatalog.h"
#import "Foundation.h"

#pragma mark - Geometry / layout constants

const CGFloat kLauncherWidth      = 740;
const CGFloat kLauncherHeight     = 480;
const CGFloat kLauncherMinHeight  = 420;
const CGFloat kLauncherMaxHeight  = 900;
const CGFloat kRowHeight          = 26;
const CGFloat kSidebarWidth       = 210;
const CGFloat kSearchStripHeight  = 52;
// Search field height = strip(52) − topInset(12) − bottomInset(6) = 34, and a
// rounded bezel is a pill (radius = height/2 ≈ 17).
const CGFloat kSearchFieldCornerRadius = 17;
// Native source-list metrics (Finder / System Settings sidebars): ~28pt rows
// with a ~20pt icon slot and a 15pt SF Symbol glyph.
const CGFloat kSidebarRowHeight   = 28;
const CGFloat kSidebarIconSize    = 20;
const CGFloat kSidebarIconPointSize = 15;
const CGFloat kSidebarLabelFont   = 13;
const CGFloat kSidebarCountFont   = 11;
const CGFloat kSidebarHeaderH     = 24;
const CGFloat kSidebarHeaderFont  = 11;
const CGFloat kScrollerInset      = 8;

const CGFloat kGridCellWidth      = 92;
// Tall enough for a 64pt icon + two 11pt caption lines (14pt line height).
const CGFloat kGridCellHeight     = 100;
const CGFloat kGridIconSide       = 64;
const CGFloat kGridHGap           = 6;
const CGFloat kGridVGap           = 6;

#pragma mark - Defaults keys

NSString *const kSortModeDefaultsKey = @"MPLauncherSortMode";
NSString *const kViewModeDefaultsKey = @"MPLauncherViewMode";
NSString *const kMPAppDragPasteboardType = @"com.vfedorch.plint.app";

#pragma mark - MPSidebarSelection

@implementation MPSidebarSelection
+ (instancetype)favorites { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindFavorites; return s; }
+ (instancetype)all       { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindAll;       return s; }
+ (instancetype)clipboard { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindClipboard; return s; }
+ (instancetype)appAnalyzer { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindAppAnalyzer; return s; }
+ (instancetype)terminal  { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindTerminal;  return s; }
+ (instancetype)snippets  { MPSidebarSelection *s = [self new]; s.kind = MPSidebarKindSnippets;  return s; }
- (BOOL)isEqualToSelection:(MPSidebarSelection *)o {
    return o != nil && self.kind == o.kind;
}
@end

#pragma mark - MPFlippedStackView

@implementation MPFlippedStackView
- (BOOL)isFlipped { return YES; }
@end

#pragma mark - Helper functions

NSString *MPHumanSize(unsigned long long bytes) {
    if (bytes == 0) return @"0 KB";
    double kb = bytes / 1024.0;
    if (kb < 1024.0)            return [NSString stringWithFormat:@"%.0f KB", kb];
    double mb = kb / 1024.0;
    if (mb < 1024.0)            return [NSString stringWithFormat:@"%.0f MB", mb];
    double gb = mb / 1024.0;
    return [NSString stringWithFormat:@"%.2f GB", gb];
}

// See header. Cleared on the next runloop tick after the drag ends so a real
// click immediately after a drag still works.
static CFAbsoluteTime gMPDragSuppressUntil = 0.0;
BOOL MPDragSuppressActive(void) {
    return CFAbsoluteTimeGetCurrent() < gMPDragSuppressUntil;
}
void MPDragSuppressArm(void) {
    // 250ms after drag end is generous but well under "intentional double-click".
    gMPDragSuppressUntil = CFAbsoluteTimeGetCurrent() + 0.25;
}

// See header. Armed on every scroll bounds-change so rows passing under a
// stationary cursor while the list scrolls don't latch a hover highlight.
static CFAbsoluteTime gMPHoverSuppressUntil = 0.0;
BOOL MPHoverSuppressActive(void) {
    return CFAbsoluteTimeGetCurrent() < gMPHoverSuppressUntil;
}
void MPHoverSuppressArm(void) {
    // Short window: long enough to cover the burst of mouseEntered events a
    // single scroll tick fires, short enough that hover resumes ~immediately
    // once the user stops scrolling and actually moves the cursor.
    gMPHoverSuppressUntil = CFAbsoluteTimeGetCurrent() + 0.12;
}

static BOOL gMPOverlayHoverLock = NO;
BOOL MPOverlayHoverLockActive(void) { return gMPOverlayHoverLock; }
void MPOverlayHoverLockSet(BOOL locked) { gMPOverlayHoverLock = locked; }

void MPVisitLeafApps(NSArray<AppInfo *> *items, void (^visit)(AppInfo *)) {
    for (AppInfo *item in items) {
        if (item.isFolder) MPVisitLeafApps(item.children, visit);
        else               visit(item);
    }
}

NSArray<NSString *> *MPCatalogCategories(void) {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    MPVisitLeafApps([AppCatalog sharedCatalog].apps ?: @[], ^(AppInfo *item) {
        [set addObject:(item.category.length ? item.category : @"Other")];
    });
    return [set.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

static NSImage *_cachedStarFilled;
static NSImage *_cachedStarEmpty;
static NSImage *_cachedXMark;

NSImage *MPStarImage(BOOL filled) {
    if (filled) {
        if (!_cachedStarFilled) {
            if (@available(macOS 11.0, *))
                _cachedStarFilled = [NSImage imageWithSystemSymbolName:@"star.fill" accessibilityDescription:@"Unpin"];
        }
        return _cachedStarFilled;
    }
    if (!_cachedStarEmpty) {
        if (@available(macOS 11.0, *))
            _cachedStarEmpty = [NSImage imageWithSystemSymbolName:@"star" accessibilityDescription:@"Pin"];
    }
    return _cachedStarEmpty;
}

NSImage *MPXMarkImage(void) {
    if (!_cachedXMark) {
        if (@available(macOS 11.0, *))
            _cachedXMark = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Remove"];
    }
    return _cachedXMark;
}

#pragma mark - Stack / pane UI helpers

void MPStackViewRemoveAllArrangedSubviews(NSStackView *stack) {
    for (NSView *v in [stack.arrangedSubviews copy]) {
        [stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
}

void MPAddLauncherPaneEmptyHint(NSStackView *stack, NSString *symbolName,
                                NSString *message, BOOL capTextWidth) {
    NSTextField *hint = [NSTextField wrappingLabelWithString:message];
    hint.font = [NSFont systemFontOfSize:12];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.alignment = NSTextAlignmentCenter;
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    hint.selectable = NO;

    NSView *wrap = [[NSView alloc] init];
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:hint];

    // Large faint glyph above the copy — the standard macOS empty-state look.
    NSImageView *icon = nil;
    NSImage *symbol = symbolName
        ? MPSymbolImage(symbolName, 42, NSFontWeightLight) : nil;
    if (symbol) {
        icon = [[NSImageView alloc] init];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        icon.image = symbol;
        icon.contentTintColor = [NSColor quaternaryLabelColor];
        [wrap addSubview:icon];
    }

    NSMutableArray<NSLayoutConstraint *> *cs = [NSMutableArray array];
    [cs addObject:[hint.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor]];
    if (icon) {
        [cs addObject:[icon.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor]];
        [cs addObject:[icon.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:48]];
        [cs addObject:[hint.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:14]];
    } else {
        [cs addObject:[hint.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:60]];
    }
    if (capTextWidth) {
        [cs addObject:[hint.widthAnchor constraintLessThanOrEqualToAnchor:wrap.widthAnchor
                                                                 constant:-40]];
    }
    [cs addObject:[wrap.heightAnchor constraintGreaterThanOrEqualToConstant:160]];
    [NSLayoutConstraint activateConstraints:cs];

    [stack addArrangedSubview:wrap];
    [wrap.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
}

#pragma mark - Search filtering

BOOL MPAppInfoMatchesSearchQuery(AppInfo *app, NSString *query) {
    if (!query.length) return YES;
    NSString *lower = app.displayNameLower.length
        ? app.displayNameLower : app.displayName.lowercaseString;
    return [lower containsString:query.lowercaseString];
}

NSArray<AppInfo *> *MPFilterAppInfosBySearchQuery(NSArray<AppInfo *> *apps, NSString *query) {
    if (!query.length) return apps;
    NSMutableArray<AppInfo *> *out = [NSMutableArray array];
    for (AppInfo *item in apps) {
        if (MPAppInfoMatchesSearchQuery(item, query)) [out addObject:item];
    }
    return out;
}

NSArray *MPFilterArrayBySearchQuery(NSArray *items, NSString *query,
                                    NSString * _Nonnull (^text)(id item)) {
    if (!query.length) return items;
    NSString *q = query.lowercaseString;
    NSMutableArray *out = [NSMutableArray array];
    for (id item in items) {
        NSString *hay = text(item);
        if (hay.length && [hay.lowercaseString containsString:q]) [out addObject:item];
    }
    return out;
}

#pragma mark - Copy-confirmation flash

dispatch_block_t MPFlashResetAfterDelay(dispatch_block_t previous,
                                        void (^restore)(void)) {
    if (previous) dispatch_block_cancel(previous);
    dispatch_block_t token = dispatch_block_create(0, restore);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), token);
    return token;
}

#pragma mark - Hover / scroll

void MPForceClearHoverInView(NSView *view) {
    if (![view respondsToSelector:@selector(forceClearHover)]) return;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [view performSelector:@selector(forceClearHover)];
#pragma clang diagnostic pop
}

void MPForceClearHoverInViews(NSArray<NSView *> *views) {
    for (NSView *v in views) MPForceClearHoverInView(v);
}

void MPOnScrollClearHoverInStack(NSStackView *stack, Class rowClass) {
    MPHoverSuppressArm();
    for (NSView *v in stack.arrangedSubviews) {
        if ([v isKindOfClass:rowClass]) MPForceClearHoverInView(v);
    }
}

void MPRegisterClipBoundsHoverObserver(id observer, SEL selector, NSClipView *clipView) {
    [clipView setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:observer
                                             selector:selector
                                                 name:NSViewBoundsDidChangeNotification
                                               object:clipView];
}
