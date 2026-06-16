// LauncherView+DragDrop.m — NSDraggingDestination: dropping an app onto the
// Favorites sidebar to pin it, plus live reorder within the Favorites grid.
#import "LauncherView_Internal.h"
#import "Favorites.h"
#import "Foundation.h"
@import QuartzCore;

@implementation LauncherView (DragDrop)

- (NSString *)_bundleIDFromInfo:(id<NSDraggingInfo>)info {
    NSPasteboard *pb = [info draggingPasteboard];
    NSString *bid = [pb stringForType:kMPAppDragPasteboardType];
    return bid.length ? bid : nil;
}

// Resolve which cell index the cursor is closest to. Returns a cell
// index in _rows (not a gap). -1 if no cells visible.
- (NSInteger)_cellIndexForPoint:(NSPoint)pointInSelf {
    NSInteger bestIdx = -1;
    CGFloat bestDist = CGFLOAT_MAX;
    for (NSUInteger i = 0; i < _rows.count; i++) {
        NSView *v = _rows[i];
        if (![v isKindOfClass:[MPAppRow class]] && ![v isKindOfClass:[MPGridCell class]]) continue;
        NSRect r = [v convertRect:v.bounds toView:self];
        CGFloat dx = pointInSelf.x - NSMidX(r);
        CGFloat dy = pointInSelf.y - NSMidY(r);
        CGFloat d = dx * dx + dy * dy;
        if (d < bestDist) { bestDist = d; bestIdx = (NSInteger)i; }
    }
    return bestIdx;
}

// Is the cursor over the Favorites sidebar item?
- (BOOL)_isOverFavoritesSidebar:(NSPoint)pointInSelf {
    for (NSView *v in _sidebarRows) {
        if (![v isKindOfClass:[MPSidebarItem class]]) continue;
        if (((MPSidebarItem *)v).selection.kind != MPSidebarKindFavorites) continue;
        return NSPointInRect(pointInSelf, [v convertRect:v.bounds toView:self]);
    }
    return NO;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSString *bid = [self _bundleIDFromInfo:sender];
    if (!bid.length) return NSDragOperationNone;

    _dragBundleID = bid;

    // Start live reorder when entering from within Favorites view.
    if (_sidebarSelection.kind == MPSidebarKindFavorites
        && [[MPFavoritesStore sharedStore] isFavorite:bid]) {
        _liveReorderIDs = [[MPFavoritesStore sharedStore].bundleIDs mutableCopy];
        _liveReorderGap = [_liveReorderIDs indexOfObject:bid];
        // Hide the dragged cell — system drag image represents it.
        for (NSView *v in _rows) {
            if ([v isKindOfClass:[MPGridCell class]]
                && [((MPGridCell *)v).bundleID isEqualToString:bid]) {
                v.alphaValue = 0;
                break;
            }
        }
    }
    return [self _evaluateDrag:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return [self _evaluateDrag:sender];
}

- (void)draggingExited:(id<NSDraggingInfo> __unused)sender {
    [self _endLiveReorder:NO];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self _bundleIDFromInfo:sender] != nil;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSString *bid = [self _bundleIDFromInfo:sender];
    if (!bid.length) { [self _endLiveReorder:NO]; return NO; }
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];

    if ([self _isOverFavoritesSidebar:p]) {
        // Drop on Favorites sidebar = add.
        [self _endLiveReorder:NO];
        [[MPFavoritesStore sharedStore] addFavorite:bid];
    } else if (_liveReorderIDs) {
        // Commit live reorder: write the scratch array to the store in one shot.
        [self _endLiveReorder:YES];
    } else {
        // Non-favorites drag (e.g. from All Apps onto main column) — no-op.
        [self _endLiveReorder:NO];
        return NO;
    }
    [self _springAnimateCellForBundleID:bid];
    return YES;
}

- (NSDragOperation)_evaluateDrag:(id<NSDraggingInfo>)sender {
    NSString *bid = [self _bundleIDFromInfo:sender];
    if (!bid.length) return NSDragOperationNone;
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];

    // Sidebar highlight for "add to favorites".
    if ([self _isOverFavoritesSidebar:p]) {
        [self _showSidebarHighlight];
        return NSDragOperationMove;
    }
    [self _hideSidebarHighlight];

    // Live reorder within Favorites.
    if (!_liveReorderIDs) return NSDragOperationNone;

    NSRect mainRect = [_scrollView convertRect:_scrollView.bounds toView:self];
    if (!NSPointInRect(p, mainRect)) return NSDragOperationMove;

    NSInteger targetCell = [self _cellIndexForPoint:p];
    if (targetCell >= 0 && targetCell != _liveReorderGap) {
        [self _liveSwapTo:targetCell];
    }
    return NSDragOperationMove;
}

// Slide the dragged item from its current position to targetIdx.
// All cells in between shift by one to fill the gap.
- (void)_liveSwapTo:(NSInteger)targetIdx {
    if (!_liveReorderIDs || !_dragBundleID.length) return;
    NSUInteger from = [_liveReorderIDs indexOfObject:_dragBundleID];
    if (from == NSNotFound) return;
    if (targetIdx < 0 || targetIdx >= (NSInteger)_liveReorderIDs.count) return;
    if ((NSInteger)from == targetIdx) return;

    // 1. Snapshot every cell's center in _stack coords BEFORE any move.
    NSMutableDictionary<NSString *, NSValue *> *oldCenters = [NSMutableDictionary dictionary];
    for (NSView *v in _rows) {
        if (![v isKindOfClass:[MPGridCell class]]) continue;
        NSString *bid = ((MPGridCell *)v).bundleID;
        if (!bid.length) continue;
        NSRect r = [v convertRect:v.bounds toView:_stack];
        oldCenters[bid] = [NSValue valueWithPoint:NSMakePoint(NSMidX(r), NSMidY(r))];
    }

    // 2. Update the ID list with remove+insert (not exchange).
    [_liveReorderIDs removeObjectAtIndex:from];
    [_liveReorderIDs insertObject:_dragBundleID atIndex:targetIdx];
    _liveReorderGap = targetIdx;

    // 3. Rearrange _rows to match: remove dragged view, insert at target.
    NSView *dragView = _rows[from];
    [_rows removeObjectAtIndex:from];
    [_rows insertObject:dragView atIndex:targetIdx];

    // 4. Redistribute existing cells across grid rows + layout.
    //    Disable implicit CA animations so cells jump to final frames silently.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self _redistributeCellsInPlace];
    [_stack layoutSubtreeIfNeeded];
    [CATransaction commit];

    // 5. FLIP animate: only cells that actually moved get an animation.
    for (NSView *v in _rows) {
        if (![v isKindOfClass:[MPGridCell class]]) continue;
        NSString *bid = ((MPGridCell *)v).bundleID;
        if (!bid.length) continue;
        if ([bid isEqualToString:_dragBundleID]) { v.alphaValue = 0; continue; }

        NSValue *oldVal = oldCenters[bid];
        if (!oldVal) continue;

        NSRect newR = [v convertRect:v.bounds toView:_stack];
        NSPoint oldP = oldVal.pointValue;
        NSPoint newP = NSMakePoint(NSMidX(newR), NSMidY(newR));
        CGFloat dx = oldP.x - newP.x;
        CGFloat dy = oldP.y - newP.y;
        if (fabs(dx) < 0.5 && fabs(dy) < 0.5) continue;

        v.wantsLayer = YES;
        CGPoint pos = v.layer.position;
        CGPoint fromPos = CGPointMake(pos.x + dx, pos.y - dy);
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position"];
        a.fromValue = [NSValue valueWithPoint:*(NSPoint *)&fromPos];
        a.toValue   = [NSValue valueWithPoint:*(NSPoint *)&pos];
        a.duration  = 0.18;
        a.timingFunction = [CAMediaTimingFunction functionWithName:
            kCAMediaTimingFunctionEaseInEaseOut];
        [v.layer addAnimation:a forKey:@"reorderSlide"];
    }
}

// Commit or discard the live reorder scratch array.
- (void)_endLiveReorder:(BOOL)commit {
    [self _hideSidebarHighlight];
    // Restore visibility on all cells.
    for (NSView *v in _rows) v.alphaValue = 1;

    if (commit && _liveReorderIDs) {
        // Views are already in the correct order from the live drag.
        // Persist to store but suppress the notification-driven rebuild
        // to avoid a flash — the grid is already up to date.
        NSArray *snapshot = [_liveReorderIDs copy];
        _liveReorderIDs = nil;
        _dragBundleID = nil;
        _liveReorderGap = -1;
        _suppressFavNotification = YES;
        [[MPFavoritesStore sharedStore] replaceAllWithBundleIDs:snapshot];
        _suppressFavNotification = NO;
        return;
    }

    // Cancel / no live reorder — do a full rebuild to restore clean state.
    _liveReorderIDs = nil;
    _dragBundleID = nil;
    _liveReorderGap = -1;
    [self _refilter];
}

- (void)_springAnimateCellForBundleID:(NSString *)bid {
    for (NSView *v in _rows) {
        NSString *cellBID = nil;
        if ([v isKindOfClass:[MPGridCell class]]) cellBID = ((MPGridCell *)v).bundleID;
        else if ([v isKindOfClass:[MPAppRow class]]) cellBID = ((MPAppRow *)v).bundleID;
        if (![cellBID isEqualToString:bid]) continue;
        v.wantsLayer = YES;
        CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
        spring.fromValue = @(0.92);
        spring.toValue = @(1.0);
        spring.mass = 1.0;
        spring.damping = 18;
        spring.stiffness = 300;
        spring.duration = spring.settlingDuration;
        [v.layer addAnimation:spring forKey:@"dropSettle"];
        break;
    }
}

- (void)_showSidebarHighlight {
    MPSidebarItem *favItem = nil;
    for (NSView *v in _sidebarRows) {
        if (![v isKindOfClass:[MPSidebarItem class]]) continue;
        if (((MPSidebarItem *)v).selection.kind == MPSidebarKindFavorites) {
            favItem = (MPSidebarItem *)v;
            break;
        }
    }
    if (!favItem) return;
    NSRect r = [favItem convertRect:favItem.bounds toView:self];
    if (!_sidebarDropHighlight) {
        _sidebarDropHighlight = [[NSView alloc] initWithFrame:r];
        _sidebarDropHighlight.wantsLayer = YES;
        _sidebarDropHighlight.layer.backgroundColor =
            [MPColorAccent() colorWithAlphaComponent:0.35].CGColor;
        _sidebarDropHighlight.layer.cornerRadius = 4;
        _sidebarDropHighlight.layer.borderColor = MPColorSelectionBorder().CGColor;
        _sidebarDropHighlight.layer.borderWidth = 1.5;
        [self addSubview:_sidebarDropHighlight];
    }
    _sidebarDropHighlight.frame = r;
}

- (void)_hideSidebarHighlight {
    [_sidebarDropHighlight removeFromSuperview];
    _sidebarDropHighlight = nil;
}

@end
