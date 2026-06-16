// MPTextEditing.h — shared keyboard model + router for text controls hosted
// inside the launcher's NSMenu modal-tracking loop.
//
// While the NSMenu tracking loop runs, hosted views can't reliably be the
// first responder, so AppKit's field editor / NSTextView -insertText: and
// movement selectors don't behave (the search field would replace text instead
// of appending; the inline snippet form wouldn't accept input at all).
//
// Instead of fighting the responder system we keep an explicit text model — a
// string plus a selection range — and apply every keystroke to it with plain
// string math. The host then mirrors the model onto its NSTextField /
// NSTextView for display. This works identically everywhere because it never
// depends on focus or a live editor.
//
// What the router handles:
//   • typing + IME-less layout / language switching (Unicode from the CGEvent)
//   • backspace / forward-delete (deletes the selection if any)
//   • caret movement: ← → with ⇧ extend, ⌥ word, ⌘ line/document edges
//   • ⌘A select-all, ⌘C copy, ⌘V paste, ⌘X cut  (⌘Z/⇧⌘Z are no-ops here —
//     the model has no undo stack; hosts that want undo can layer it on)
//
// Keys the host owns (Esc / Return / Tab / ↑ / ↓ for single-line controls) are
// NOT touched — the router reports them as not handled.
#pragma once

#import <Cocoa/Cocoa.h>

// A mutable text buffer with a selection. `selection.length == 0` is a caret.
@interface MPTextModel : NSObject
@property (nonatomic, copy)   NSString *string;
@property (nonatomic)         NSRange   selection;   // clamped to string length
@property (nonatomic)         BOOL      multiline;   // YES = body field (↑/↓, ⏎)
- (instancetype)initWithString:(NSString *)string;
- (void)setStringKeepingCaretAtEnd:(NSString *)string;
@end

typedef NS_ENUM(NSInteger, MPTextEditResult) {
    MPTextEditNotHandled = 0,   // host should handle this key
    MPTextEditChanged    = 1,   // the model's string changed
    MPTextEditMoved      = 2,   // only the selection/caret moved
};

// Apply `event` (a key-down, often synthesized from a CGEvent) to `model`.
MPTextEditResult MPApplyKeyToTextModel(NSEvent *event, MPTextModel *model);

// The typed Unicode for a key event, read from the backing CGEvent when the
// NSEvent's -characters is empty (common for CGEventTap-sourced events).
NSString *MPUnicodeForKeyEvent(NSEvent *event);
