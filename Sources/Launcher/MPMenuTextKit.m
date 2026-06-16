#import "MPMenuTextKit.h"
#import "MPTextEditing.h"

@implementation MPMenuTextView {
    NSTimer *_caretBlinkTimer;
    BOOL _caretVisible;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _insertionPointXOffset = 0.0;
        _caretVisible = YES;
    }
    return self;
}

- (void)_restartCaretBlink {
    _caretVisible = YES;
    [self setNeedsDisplay:YES];
}

- (void)_stopCaretBlink {
    [_caretBlinkTimer invalidate];
    _caretBlinkTimer = nil;
    _caretVisible = NO;
    [self setNeedsDisplay:YES];
}

- (void)_startCaretBlink {
    [self _stopCaretBlink];
    _caretVisible = YES;
    __weak typeof(self) weakSelf = self;
    _caretBlinkTimer = [NSTimer timerWithTimeInterval:0.52 repeats:YES block:^(__unused NSTimer *t) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (!self.window || self.window.firstResponder != self) {
            self->_caretVisible = NO;
            [self setNeedsDisplay:YES];
            return;
        }
        self->_caretVisible = !self->_caretVisible;
        [self setNeedsDisplay:YES];
    }];
    NSRunLoop *rl = [NSRunLoop mainRunLoop];
    [rl addTimer:_caretBlinkTimer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_caretBlinkTimer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:_caretBlinkTimer forMode:NSModalPanelRunLoopMode];
}

- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) [self _startCaretBlink];
    return ok;
}

- (BOOL)resignFirstResponder {
    [self _stopCaretBlink];
    return [super resignFirstResponder];
}

- (void)setSelectedRange:(NSRange)charRange {
    [super setSelectedRange:charRange];
    [self _restartCaretBlink];
}

- (void)didChangeText {
    [super didChangeText];
    [self _restartCaretBlink];
}

- (void)drawInsertionPointInRect:(NSRect)rect color:(NSColor *)color turnedOn:(BOOL)flag {
    (void)flag;
    if (!_caretVisible) return;
    rect.origin.x += _insertionPointXOffset;
    [super drawInsertionPointInRect:rect color:color turnedOn:YES];
}

- (void)dealloc {
    [_caretBlinkTimer invalidate];
}

@end

NSEvent *MPRebindKeyEventForWindow(NSEvent *src, NSInteger windowNumber) {
    if (src.type != NSEventTypeKeyDown && src.type != NSEventTypeKeyUp) return src;
    NSString *chars = MPUnicodeForKeyEvent(src);
    NSEvent *out = [NSEvent keyEventWithType:src.type
                                    location:NSZeroPoint
                               modifierFlags:src.modifierFlags
                                   timestamp:src.timestamp
                                windowNumber:(NSInteger)windowNumber
                                     context:nil
                                  characters:(chars ?: @"")
                 charactersIgnoringModifiers:(src.charactersIgnoringModifiers ?: chars ?: @"")
                                   isARepeat:src.isARepeat
                                     keyCode:src.keyCode];
    return out ?: src;
}

BOOL MPHandleStandardEditorCommandShortcut(NSEvent *event, NSTextView *editor) {
    if (!event || !editor) return NO;

    NSEventModifierFlags mods =
        event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (!(mods & NSEventModifierFlagCommand)) return NO;

    // Prefer keyCode (tap-safe), fallback to charactersIgnoringModifiers.
    NSString *k = nil;
    switch (event.keyCode) {
        case 0: k = @"a"; break;   // A
        case 8: k = @"c"; break;   // C
        case 7: k = @"x"; break;   // X
        case 9: k = @"v"; break;   // V
        case 6: k = @"z"; break;   // Z
        default:
            k = event.charactersIgnoringModifiers.lowercaseString;
            break;
    }
    if (k.length == 0) return NO;

    if ([k isEqualToString:@"a"]) { [editor selectAll:nil]; return YES; }
    if ([k isEqualToString:@"c"]) { [editor copy:nil];      return YES; }
    if ([k isEqualToString:@"x"]) { [editor cut:nil];       return YES; }
    if ([k isEqualToString:@"v"]) { [editor paste:nil];     return YES; }
    if ([k isEqualToString:@"z"]) {
        NSUndoManager *um = editor.undoManager;
        if (mods & NSEventModifierFlagShift) {
            if (um.canRedo) [um redo];
        } else {
            if (um.canUndo) [um undo];
        }
        return YES;
    }
    return NO;
}
