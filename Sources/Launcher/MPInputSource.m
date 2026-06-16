// MPInputSource.m
#import "MPInputSource.h"
#import "Foundation.h"
#import <Carbon/Carbon.h>

static const CGEventFlags kMPModMask = kCGEventFlagMaskControl | kCGEventFlagMaskCommand
                                   | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;

static CGEventFlags MPCombinedFlags(CGEventRef cg, NSEvent *event) {
    CGEventFlags flags = cg ? (CGEventGetFlags(cg) & kMPModMask) : 0;
    CGEventFlags hid = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & kMPModMask;
    flags |= hid;
    if (event) {
        NSUInteger m = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
        if (m & NSEventModifierFlagControl)  flags |= kCGEventFlagMaskControl;
        if (m & NSEventModifierFlagCommand)  flags |= kCGEventFlagMaskCommand;
        if (m & NSEventModifierFlagOption)   flags |= kCGEventFlagMaskAlternate;
        if (m & NSEventModifierFlagShift)    flags |= kCGEventFlagMaskShift;
    }
    return flags;
}

static NSArray *MPEnabledKeyboardSources(void) {
    NSArray *all = (__bridge_transfer NSArray *)TISCreateInputSourceList(NULL, false);
    NSMutableArray *enabled = [NSMutableArray array];
    for (id obj in all) {
        TISInputSourceRef src = (__bridge TISInputSourceRef)obj;
        NSString *type = (__bridge NSString *)TISGetInputSourceProperty(
            src, kTISPropertyInputSourceType);
        if (![type isEqualToString:(__bridge NSString *)kTISTypeKeyboardLayout]) continue;

        CFBooleanRef sel = TISGetInputSourceProperty(src, kTISPropertyInputSourceIsSelectCapable);
        CFBooleanRef on = TISGetInputSourceProperty(src, kTISPropertyInputSourceIsEnabled);
        if (sel == kCFBooleanTrue && on != kCFBooleanFalse) {
            [enabled addObject:obj];
        }
    }
    return enabled;
}

static BOOL MPCycleInputSource(NSInteger direction) {
    NSArray *sources = MPEnabledKeyboardSources();
    if (sources.count < 2) return NO;

    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    NSInteger idx = current ? (NSInteger)[sources indexOfObject:(__bridge id)current] : NSNotFound;
    if (current) CFRelease(current);
    if (idx == NSNotFound) idx = 0;

    NSInteger count = (NSInteger)sources.count;
    NSInteger next = (idx + direction) % count;
    if (next < 0) next += count;

    TISInputSourceRef target = (__bridge TISInputSourceRef)sources[next];
    OSStatus err = TISSelectInputSource(target);
    return err == noErr;
}

static BOOL MPHandleSpaceHotKey(CGEventFlags flags) {
    BOOL ctrl  = (flags & kCGEventFlagMaskControl) != 0;
    BOOL cmd   = (flags & kCGEventFlagMaskCommand) != 0;
    BOOL opt   = (flags & kCGEventFlagMaskAlternate) != 0;

    // Default macOS: ^Space = previous, ^⌥Space = next input source.
    if (ctrl && !cmd) {
        return MPCycleInputSource(opt ? 1 : -1);
    }
    // Some users bind ⌘Space or ⌘⌥Space when Spotlight uses another shortcut.
    if (cmd && opt) {
        return MPCycleInputSource(1);
    }
    if (cmd && !opt && !ctrl) {
        return MPCycleInputSource(1);
    }
    return NO;
}

BOOL MPHandleInputSourceHotKeyCGEvent(CGEventRef cg) {
    if (!cg) return NO;

    CGKeyCode kc = (CGKeyCode)CGEventGetIntegerValueField(cg, kCGKeyboardEventKeycode);
    CGEventFlags flags = MPCombinedFlags(cg, nil);

    if (kc == kVK_Space) {
        return MPHandleSpaceHotKey(flags);
    }
    if (kc == kVK_Function) {
        return MPCycleInputSource(1);
    }
    return NO;
}

BOOL MPHandleInputSourceHotKey(NSEvent *event) {
    if (!event || event.type != NSEventTypeKeyDown) return NO;

    CGEventRef cg = event.CGEvent;
    CGEventFlags flags = MPCombinedFlags(cg, event);
    CGKeyCode kc = (CGKeyCode)event.keyCode;

    if (kc == kVK_Space) {
        return MPHandleSpaceHotKey(flags);
    }
    if (kc == kVK_Function) {
        return MPCycleInputSource(1);
    }
    return NO;
}
