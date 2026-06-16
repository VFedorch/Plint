// SpaceSwitch.m — ISS 3-phase dock swipe + activate-on-space (whspacetest / WhichSpace).

#import "SpaceSwitch.h"
#import <AppKit/AppKit.h>
#import <float.h>

static const CGEventField kFldEventType            = (CGEventField)55;
static const CGEventField kFldGestureHIDType       = (CGEventField)110;
static const CGEventField kFldGestureSwipeMotion   = (CGEventField)123;
static const CGEventField kFldGestureSwipeProgress = (CGEventField)124;
static const CGEventField kFldGestureSwipeVelocityX = (CGEventField)129;
static const CGEventField kFldGestureSwipeVelocityY = (CGEventField)130;
static const CGEventField kFldGesturePhase         = (CGEventField)132;

enum {
    kCGSEventDockControl = 30,
    kIOHIDDockSwipe      = 23,
    kMotionHorizontal    = 1,
    kPhaseBegan          = 1,
    kPhaseChanged        = 2,
    kPhaseEnded          = 4,
};

static const double kSwipeVelocityInstant = 2000.0;
static const useconds_t kInstantStepDelayUs = 35000;
static const useconds_t kInstantSettleUs    = 120000;

#pragma mark - Display space layout

typedef struct {
    uint64_t id64;
    int      slot;       // 1-based on display
    BOOL     isCurrent;
} MPSpaceSlot;

typedef struct {
    NSString *displayID;
    MPSpaceSlot *slots;
    int          count;
    int          currentSlot;
} MPDisplaySpaces;

static void FreeDisplaySpaces(MPDisplaySpaces *d) {
    if (!d) return;
    d->displayID = nil;
    free(d->slots);
    d->slots = NULL;
    d->count = 0;
}

static MPDisplaySpaces *CopyAllDisplays(CGSConnectionID cid, int *outCount) {
    LoadSkyLight();
    if (!gCGSCopyManagedDisplaySpaces) return NULL;

    CFArrayRef raw = gCGSCopyManagedDisplaySpaces(cid);
    if (!raw) return NULL;

    int cap = 4;
    MPDisplaySpaces *arr = calloc((size_t)cap, sizeof(MPDisplaySpaces));
    int n = 0;

    for (NSDictionary *screen in (__bridge NSArray *)raw) {
        NSString *display = screen[@"Display Identifier"];
        if (![display isKindOfClass:NSString.class]) continue;

        NSDictionary *cur = screen[@"Current Space"];
        uint64_t currentID = 0;
        if ([cur isKindOfClass:NSDictionary.class]) {
            NSNumber *idN = cur[@"id64"];
            if (idN) currentID = idN.unsignedLongLongValue;
        }

        NSArray *spaces = screen[@"Spaces"];
        if (![spaces isKindOfClass:NSArray.class] || spaces.count == 0) continue;

        if (n >= cap) {
            cap *= 2;
            MPDisplaySpaces *grown = realloc(arr, (size_t)cap * sizeof(MPDisplaySpaces));
            if (!grown) break;
            arr = grown;
        }

        int slotCount = (int)spaces.count;
        MPSpaceSlot *slots = calloc((size_t)slotCount, sizeof(MPSpaceSlot));
        if (!slots) continue;

        int slot = 0;
        int currentSlot = 0;
        for (NSDictionary *space in spaces) {
            NSNumber *id64n = space[@"id64"];
            if (!id64n) continue;
            slot++;
            slots[slot - 1].id64 = id64n.unsignedLongLongValue;
            slots[slot - 1].slot = slot;
            if (slots[slot - 1].id64 == currentID) {
                slots[slot - 1].isCurrent = YES;
                currentSlot = slot;
            }
        }

        arr[n].displayID = [display copy];
        arr[n].slots = slots;
        arr[n].count = slot;
        arr[n].currentSlot = currentSlot;
        n++;
    }

    CFRelease(raw);
    *outCount = n;
    return arr;
}

static void FreeAllDisplays(MPDisplaySpaces *arr, int count) {
    if (!arr) return;
    for (int i = 0; i < count; i++) FreeDisplaySpaces(&arr[i]);
    free(arr);
}

static MPDisplaySpaces *DisplayOwningSpaceID(MPDisplaySpaces *all, int allCount,
                                            uint64_t spaceID, int *outIndex) {
    for (int i = 0; i < allCount; i++) {
        for (int j = 0; j < all[i].count; j++) {
            if (all[i].slots[j].id64 == spaceID) {
                *outIndex = i;
                return &all[i];
            }
        }
    }
    return NULL;
}

/// Slot index for spaceID on display (1-based), or 0 if not found.
static int SlotForSpaceID(MPDisplaySpaces *disp, uint64_t spaceID) {
    if (!disp) return 0;
    for (int j = 0; j < disp->count; j++) {
        if (disp->slots[j].id64 == spaceID) return disp->slots[j].slot;
    }
    return 0;
}

/// Match CGSGetActiveSpace (same source as BrowserTabs active=) not only
/// "Current Space" in the plist — they can disagree when Chrome spans Spaces.
static int CurrentSlotFromActiveSpace(MPDisplaySpaces *disp, uint64_t activeSpaceID) {
    int slot = SlotForSpaceID(disp, activeSpaceID);
    if (slot > 0) return slot;
    return disp ? disp->currentSlot : 0;
}

#pragma mark - ISS dock swipe

static BOOL PostDockSwipePhase(int phase, BOOL goRight, double velocity) {
    const double progress = goRight ? (double)FLT_TRUE_MIN : -(double)FLT_TRUE_MIN;
    const double vel = goRight ? velocity : -velocity;

    CGEventRef ev = CGEventCreate(NULL);
    if (!ev) return NO;

    CGEventSetIntegerValueField(ev, kFldEventType, kCGSEventDockControl);
    CGEventSetIntegerValueField(ev, kFldGestureHIDType, kIOHIDDockSwipe);
    CGEventSetIntegerValueField(ev, kFldGesturePhase, phase);
    CGEventSetDoubleValueField(ev, kFldGestureSwipeProgress, progress);
    CGEventSetIntegerValueField(ev, kFldGestureSwipeMotion, kMotionHorizontal);
    CGEventSetDoubleValueField(ev, kFldGestureSwipeVelocityX, vel);
    CGEventSetDoubleValueField(ev, kFldGestureSwipeVelocityY, vel);
    CGEventPost(kCGSessionEventTap, ev);
    CFRelease(ev);
    return YES;
}

static BOOL PostSwipeOneStepInstant(BOOL goRight) {
    const double v = kSwipeVelocityInstant;
    return PostDockSwipePhase(kPhaseBegan, goRight, v)
        && PostDockSwipePhase(kPhaseChanged, goRight, v)
        && PostDockSwipePhase(kPhaseEnded, goRight, v);
}

static BOOL MoveOnDisplay(MPDisplaySpaces *disp, int targetSlot, int currentSlot,
                        CGSConnectionID cid, uint64_t targetSpaceID) {
    if (!disp || targetSlot < 1 || targetSlot > disp->count) return NO;
    if (currentSlot < 1) return NO;
    if (currentSlot == targetSlot) return YES;

    int initialSlot = currentSlot;
    int maxIter = abs(targetSlot - initialSlot) + 3;

    for (int iter = 0; currentSlot != targetSlot && iter < maxIter; iter++) {
        BOOL stepRight = targetSlot > currentSlot;
        if (!PostSwipeOneStepInstant(stepRight)) return NO;
        usleep(kInstantStepDelayUs);
        int newSlot = CurrentSlotFromActiveSpace(disp, gCGSGetActiveSpace(cid));
        if (newSlot < 1) return NO;
        currentSlot = newSlot;
        if (gCGSGetActiveSpace(cid) == targetSpaceID) break;
    }

    usleep(kInstantSettleUs);
    return YES;
}

BOOL SwitchToSpaceID(uint64_t targetSpaceID) {
    if (targetSpaceID == 0) return NO;
    LoadSkyLight();
    if (!gCGSMainConnectionID || !gCGSGetActiveSpace || !gCGSCopyManagedDisplaySpaces)
        return NO;

    if (!AXIsProcessTrusted()) {
        return NO;
    }

    CGSConnectionID cid = gCGSMainConnectionID();
    uint64_t before = gCGSGetActiveSpace(cid);
    if (before == targetSpaceID) return YES;

    int displayCount = 0;
    MPDisplaySpaces *all = CopyAllDisplays(cid, &displayCount);
    if (!all || displayCount == 0) {
        FreeAllDisplays(all, displayCount);
        return NO;
    }

    int ownerIdx = 0;
    (void)ownerIdx;
    MPDisplaySpaces *owner = DisplayOwningSpaceID(all, displayCount, targetSpaceID, &ownerIdx);
    if (!owner) {
        FreeAllDisplays(all, displayCount);
        return NO;
    }

    int targetSlot = SlotForSpaceID(owner, targetSpaceID);
    int currentSlot = CurrentSlotFromActiveSpace(owner, before);
    int plistSlot = owner->currentSlot;

    if (targetSlot < 1) {
        FreeAllDisplays(all, displayCount);
        return NO;
    }

    (void)plistSlot;

    BOOL moved = MoveOnDisplay(owner, targetSlot, currentSlot, cid, targetSpaceID);
    usleep(50000);
    uint64_t after = gCGSGetActiveSpace(cid);
    BOOL ok = moved && (after == targetSpaceID);


    FreeAllDisplays(all, displayCount);
    return ok;
}

#pragma mark - Activate app on space

BOOL ActivateAppOnSpaceID(uint64_t targetSpaceID, pid_t preferredPID) {
    if (targetSpaceID == 0) return NO;
    LoadSkyLight();
    if (!gCGSMainConnectionID || !gCGSGetActiveSpace || !gCGSCopySpacesForWindows)
        return NO;

    CGSConnectionID cid = gCGSMainConnectionID();
    uint64_t before = gCGSGetActiveSpace(cid);
    if (before == targetSpaceID) return YES;

    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return NO;

    pid_t chosenPID = 0;

    // Pass 1: preferred app's window on target space.
    if (preferredPID > 0) {
        for (NSDictionary *win in (__bridge NSArray *)list) {
            NSNumber *layer = win[(id)kCGWindowLayer];
            NSNumber *widN = win[(id)kCGWindowNumber];
            NSNumber *pidN = win[(id)kCGWindowOwnerPID];
            if (!layer || layer.intValue != 0 || !widN || !pidN) continue;
            if (pidN.intValue != preferredPID) continue;

            CGWindowID wid = (CGWindowID)widN.unsignedIntValue;
            CFArrayRef spRef = gCGSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)@[@(wid)]);
            if (!spRef) continue;
            NSArray *spaces = (__bridge_transfer NSArray *)spRef;
            for (NSNumber *n in spaces) {
                if (n.unsignedLongLongValue == targetSpaceID) {
                    chosenPID = preferredPID;
                    break;
                }
            }
            if (chosenPID) break;
        }
    }

    // Pass 2: any layer-0 window on target space (WhichSpace).
    if (!chosenPID) {
        for (NSDictionary *win in (__bridge NSArray *)list) {
            NSNumber *layer = win[(id)kCGWindowLayer];
            NSNumber *widN = win[(id)kCGWindowNumber];
            NSNumber *pidN = win[(id)kCGWindowOwnerPID];
            if (!layer || layer.intValue != 0 || !widN || !pidN) continue;

            CGWindowID wid = (CGWindowID)widN.unsignedIntValue;
            CFArrayRef spRef = gCGSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)@[@(wid)]);
            if (!spRef) continue;
            NSArray *spaces = (__bridge_transfer NSArray *)spRef;
            BOOL onTarget = NO;
            for (NSNumber *n in spaces) {
                if (n.unsignedLongLongValue == targetSpaceID) {
                    onTarget = YES;
                    break;
                }
            }
            if (!onTarget) continue;
            chosenPID = pidN.intValue;
            break;
        }
    }

    CFRelease(list);

    if (!chosenPID) {
        return NO;
    }

    NSRunningApplication *app =
        [NSRunningApplication runningApplicationWithProcessIdentifier:chosenPID];
    if (!app) return NO;


    [NSApp deactivate];
    BOOL act = [app activateWithOptions:NSApplicationActivateAllWindows];
    usleep(300000);
    uint64_t after = gCGSGetActiveSpace(cid);
    BOOL ok = act && (after == targetSpaceID);

    return ok;
}
