// MPTextEditing.m — see MPTextEditing.h.
#import "MPTextEditing.h"

enum {
    kVKReturn     = 36,
    kVKTab        = 48,
    kVKDelete     = 51,   // backspace
    kVKEscape     = 53,
    kVKForwardDel = 117,
    kVKHome       = 115,
    kVKEnd        = 119,
    kVKLeft       = 123,
    kVKRight      = 124,
    kVKDown       = 125,
    kVKUp         = 126,
};

NSString *MPUnicodeForKeyEvent(NSEvent *event) {
    CGEventRef cg = event.CGEvent;
    if (cg) {
        UniChar buf[8];
        UniCharCount len = 0;
        CGEventKeyboardGetUnicodeString(cg, (UniCharCount)(sizeof(buf) / sizeof(buf[0])),
                                        &len, buf);
        if (len > 0) return [[NSString alloc] initWithCharacters:buf length:len];
    }
    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length == 0) chars = event.characters;
    return chars ?: @"";
}

@implementation MPTextModel

- (instancetype)init { return [self initWithString:@""]; }

- (instancetype)initWithString:(NSString *)string {
    if ((self = [super init])) {
        _string = [string copy] ?: @"";
        _selection = NSMakeRange(_string.length, 0);
    }
    return self;
}

- (void)setString:(NSString *)string {
    _string = [string copy] ?: @"";
    [self _clampSelection];
}

- (void)setSelection:(NSRange)selection {
    _selection = selection;
    [self _clampSelection];
}

- (void)setStringKeepingCaretAtEnd:(NSString *)string {
    _string = [string copy] ?: @"";
    _selection = NSMakeRange(_string.length, 0);
}

- (void)_clampSelection {
    NSUInteger n = _string.length;
    NSUInteger loc = MIN(_selection.location, n);
    NSUInteger len = MIN(_selection.length, n - loc);
    _selection = NSMakeRange(loc, len);
}

@end

#pragma mark - Movement helpers (index math on the model's string)

// Word boundary scanning over a simple alnum/non-alnum split (matches the feel
// of ⌥← / ⌥→ closely enough for short single-line + small multi-line fields).
static NSUInteger MPWordLeft(NSString *s, NSUInteger i) {
    NSCharacterSet *word = [NSCharacterSet alphanumericCharacterSet];
    while (i > 0 && ![word characterIsMember:[s characterAtIndex:i - 1]]) i--;
    while (i > 0 &&  [word characterIsMember:[s characterAtIndex:i - 1]]) i--;
    return i;
}
static NSUInteger MPWordRight(NSString *s, NSUInteger i) {
    NSCharacterSet *word = [NSCharacterSet alphanumericCharacterSet];
    NSUInteger n = s.length;
    while (i < n && ![word characterIsMember:[s characterAtIndex:i]]) i++;
    while (i < n &&  [word characterIsMember:[s characterAtIndex:i]]) i++;
    return i;
}
static NSUInteger MPLineStart(NSString *s, NSUInteger i) {
    NSRange r = [s rangeOfString:@"\n" options:NSBackwardsSearch
                           range:NSMakeRange(0, i)];
    return r.location == NSNotFound ? 0 : NSMaxRange(r);
}
static NSUInteger MPLineEnd(NSString *s, NSUInteger i) {
    NSRange r = [s rangeOfString:@"\n" options:0 range:NSMakeRange(i, s.length - i)];
    return r.location == NSNotFound ? s.length : r.location;
}

// The "anchor" of a movement: when extending (⇧) we keep the far end fixed and
// move the active end; without ⇧ we collapse from the appropriate edge.
static void MPMove(MPTextModel *m, NSUInteger to, BOOL extend) {
    NSRange sel = m.selection;
    if (extend) {
        // Treat selection.location as the anchor when caret is at the end, and
        // vice-versa. We approximate with: anchor = the end farther from `to`.
        NSUInteger anchor = (labs((long)to - (long)sel.location) >=
                             labs((long)to - (long)NSMaxRange(sel)))
                            ? sel.location : NSMaxRange(sel);
        NSUInteger lo = MIN(anchor, to), hi = MAX(anchor, to);
        m.selection = NSMakeRange(lo, hi - lo);
    } else {
        m.selection = NSMakeRange(to, 0);
    }
}

static BOOL MPApplyMovement(NSEvent *event, MPTextModel *m) {
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    BOOL shift = (mods & NSEventModifierFlagShift)   != 0;
    BOOL opt   = (mods & NSEventModifierFlagOption)  != 0;
    BOOL cmd   = (mods & NSEventModifierFlagCommand) != 0;
    NSString *s = m.string;
    NSRange sel = m.selection;

    switch (event.keyCode) {
        case kVKLeft: {
            NSUInteger to;
            if (cmd)      to = MPLineStart(s, sel.location);
            else if (opt) to = MPWordLeft(s, sel.location);
            else if (!shift && sel.length) to = sel.location;        // collapse left
            else          to = sel.location > 0 ? sel.location - 1 : 0;
            MPMove(m, to, shift);
            return YES;
        }
        case kVKRight: {
            NSUInteger to;
            if (cmd)      to = MPLineEnd(s, NSMaxRange(sel));
            else if (opt) to = MPWordRight(s, NSMaxRange(sel));
            else if (!shift && sel.length) to = NSMaxRange(sel);     // collapse right
            else          to = MIN(NSMaxRange(sel) + 1, s.length);
            MPMove(m, to, shift);
            return YES;
        }
        case kVKUp: {
            if (!m.multiline && !(mods & (NSEventModifierFlagShift | NSEventModifierFlagCommand)))
                return NO;  // single-line: host uses ↑ for list nav
            NSUInteger to = cmd ? 0 : MPLineStart(s, sel.location);
            if (!cmd && to == sel.location && to > 0) to = MPLineStart(s, to - 1);
            MPMove(m, cmd ? 0 : to, shift);
            return YES;
        }
        case kVKDown: {
            if (!m.multiline && !(mods & (NSEventModifierFlagShift | NSEventModifierFlagCommand)))
                return NO;
            NSUInteger to = cmd ? s.length : MPLineEnd(s, NSMaxRange(sel));
            if (!cmd && to == NSMaxRange(sel) && to < s.length) to = MPLineEnd(s, to + 1);
            MPMove(m, cmd ? s.length : to, shift);
            return YES;
        }
        case kVKHome: MPMove(m, 0, shift);          return YES;
        case kVKEnd:  MPMove(m, s.length, shift);   return YES;
        default:      return NO;
    }
}

static void MPReplaceSelection(MPTextModel *m, NSString *insert) {
    NSMutableString *s = [m.string mutableCopy];
    [s replaceCharactersInRange:m.selection withString:insert];
    NSUInteger caret = m.selection.location + insert.length;
    m.string = s;
    m.selection = NSMakeRange(caret, 0);
}

static BOOL MPApplyCommand(NSEvent *event, MPTextModel *m, MPTextEditResult *result) {
    // Identify the shortcut by keyCode first (layout- and tap-independent), then
    // fall back to the modifier-stripped character. Events arriving from a
    // CGEventTap frequently have an empty charactersIgnoringModifiers for
    // ⌘-combos, so relying on the character alone silently breaks ⌘A/C/V/X.
    NSString *k = nil;
    switch (event.keyCode) {
        case 0: k = @"a"; break;  // A
        case 8: k = @"c"; break;  // C
        case 7: k = @"x"; break;  // X
        case 9: k = @"v"; break;  // V
        default: k = event.charactersIgnoringModifiers.lowercaseString; break;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];

    if ([k isEqualToString:@"a"]) {
        m.selection = NSMakeRange(0, m.string.length);
        *result = MPTextEditMoved;
        return YES;
    }
    if ([k isEqualToString:@"c"]) {
        if (m.selection.length) {
            [pb clearContents];
            [pb setString:[m.string substringWithRange:m.selection]
                  forType:NSPasteboardTypeString];
        }
        *result = MPTextEditMoved;  // no text change
        return YES;
    }
    if ([k isEqualToString:@"x"]) {
        if (m.selection.length) {
            [pb clearContents];
            [pb setString:[m.string substringWithRange:m.selection]
                  forType:NSPasteboardTypeString];
            MPReplaceSelection(m, @"");
            *result = MPTextEditChanged;
        } else {
            *result = MPTextEditMoved;
        }
        return YES;
    }
    if ([k isEqualToString:@"v"]) {
        NSString *paste = [pb stringForType:NSPasteboardTypeString];
        if (!m.multiline) {
            // Single-line: flatten newlines.
            paste = [[paste componentsSeparatedByCharactersInSet:
                      NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
        }
        if (paste.length) {
            MPReplaceSelection(m, paste);
            *result = MPTextEditChanged;
        } else {
            *result = MPTextEditMoved;
        }
        return YES;
    }
    // Swallow other ⌘ combos (z/etc) so they don't leak to the launcher.
    *result = MPTextEditMoved;
    return YES;
}

MPTextEditResult MPApplyKeyToTextModel(NSEvent *event, MPTextModel *m) {
    if (!m) return MPTextEditNotHandled;
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;

    // Keys the host owns.
    switch (event.keyCode) {
        case kVKEscape:
        case kVKReturn:
        case kVKTab:
            return MPTextEditNotHandled;
        default: break;
    }

    if (mods & NSEventModifierFlagControl) return MPTextEditNotHandled;

    if (mods & NSEventModifierFlagCommand) {
        MPTextEditResult r = MPTextEditMoved;
        return MPApplyCommand(event, m, &r) ? r : MPTextEditNotHandled;
    }

    // Caret movement / selection.
    if (MPApplyMovement(event, m)) return MPTextEditMoved;

    // Deletion.
    if (event.keyCode == kVKDelete) {
        if (m.selection.length) { MPReplaceSelection(m, @""); return MPTextEditChanged; }
        if (m.selection.location == 0) return MPTextEditMoved;  // nothing to delete
        m.selection = NSMakeRange(m.selection.location - 1, 1);
        MPReplaceSelection(m, @"");
        return MPTextEditChanged;
    }
    if (event.keyCode == kVKForwardDel) {
        if (m.selection.length) { MPReplaceSelection(m, @""); return MPTextEditChanged; }
        if (NSMaxRange(m.selection) >= m.string.length) return MPTextEditMoved;
        m.selection = NSMakeRange(m.selection.location, 1);
        MPReplaceSelection(m, @"");
        return MPTextEditChanged;
    }

    // Typing (incl. layout / language switching via the CGEvent Unicode).
    NSString *chars = MPUnicodeForKeyEvent(event);
    if (chars.length >= 1 && !(mods & NSEventModifierFlagOption)) {
        unichar ch = [chars characterAtIndex:0];
        if (ch >= 0x20 && ch != 0x7F) {
            MPReplaceSelection(m, chars);
            return MPTextEditChanged;
        }
    }
    if (chars.length > 1) {  // multi-char (e.g. composed) input
        MPReplaceSelection(m, chars);
        return MPTextEditChanged;
    }
    return MPTextEditNotHandled;
}
