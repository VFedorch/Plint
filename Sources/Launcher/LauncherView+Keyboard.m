// LauncherView+Keyboard.m — keyboard while the launcher NSMenu is up.
//
// On recent macOS, modal NSMenu tracking often does not deliver keyDown to the
// custom item view (NSPopupMenuWindow). Carbon + sendEvent hooks and the
// session CGEventTap in HoverController forward keys here instead.
#import "LauncherView_Internal.h"
#import "MPLauncherMenuKeyboard.h"
#import "MPInputSource.h"
#import "Foundation.h"

@implementation LauncherView (MenuKeys)

- (BOOL)acceptsFirstResponder { return YES; }

- (BOOL)handleMenuKeyEvent:(NSEvent *)event {
    if (MPHandleInputSourceHotKey(event)) return YES;
    if ([self _handleSearchKeyDown:event]) return YES;

    unichar c = (event.characters.length > 0) ? [event.characters characterAtIndex:0] : 0;
    switch (c) {
        case 0x1B:
            if (_settingsMode) {
                [self _exitSettingsMode];
            } else if (_currentFolder) {
                _currentFolder = nil;
                [self _refilter];
            } else if (self.onDismiss) {
                self.onDismiss();
            }
            return YES;
        case 0x0D:
        case 0x03:
            [self activateSelection];
            return YES;
        default:
            return NO;
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) return;


    __weak LauncherView *weakSelf = self;
    MPLauncherKeyHandler handler = ^BOOL(NSEvent *ev) {
        LauncherView *strong = weakSelf;
        return strong ? [strong handleMenuKeyEvent:ev] : NO;
    };
    MPLauncherMenuKeyboardInstall(handler);
    MPLauncherInputSwizzleSendEvent(YES, handler);
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow) {
        MPLauncherMenuKeyboardRemove();
        MPLauncherInputSwizzleSendEvent(NO, nil);
    }
    [super viewWillMoveToWindow:newWindow];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([self handleMenuKeyEvent:event]) return YES;
    return [super performKeyEquivalent:event];
}

- (BOOL)_handleSearchKeyDown:(NSEvent *)event {
    if (MPHandleInputSourceHotKey(event)) return YES;

    NSEventModifierFlags mods =
        event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
        return NO;
    }

    if (event.keyCode == 125) {
        (void)[self moveSelectionDown];
        return YES;
    }
    if (event.keyCode == 126) {
        (void)[self moveSelectionUp];
        return YES;
    }

    NSString *q = _searchQuery ?: @"";
    if (event.keyCode == 51) {  // Backspace
        if (q.length == 0) return YES;
        [self applySearchQuery:[q substringToIndex:q.length - 1]];
        return YES;
    }

    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length == 0) chars = event.characters;
    if (chars.length == 1 && !(mods & NSEventModifierFlagOption)) {
        unichar ch = [chars characterAtIndex:0];
        if (ch >= 0x20 && ch != 0x7F) {
            [self applySearchQuery:[q stringByAppendingString:chars]];
            return YES;
        }
    }
    return NO;
}

- (void)keyDown:(NSEvent *)event {
    if ([self handleMenuKeyEvent:event]) return;
}

- (void)_activateFocusedSelection {
    if (_selectedIndex < 0 || _selectedIndex >= (NSInteger)_rows.count) return;
    NSView *v = _rows[_selectedIndex];
    void (^act)(void) = nil;
    if ([v isKindOfClass:[MPAppRow class]])         act = ((MPAppRow *)v).onActivate;
    else if ([v isKindOfClass:[MPGridCell class]])  act = ((MPGridCell *)v).onActivate;
    if (act) act();
}

@end
