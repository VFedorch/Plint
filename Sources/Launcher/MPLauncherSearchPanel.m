// MPLauncherSearchPanel.m
#import "MPLauncherSearchPanel.h"
#import "MPInputSource.h"
#import "MPTextEditing.h"
#import "MPMenuTextKit.h"
#import "LauncherShared.h"
#import "Foundation.h"

// Padding inside the bezel view that reserves room for the system focus ring
// to draw outside the pill without being clipped.
static const CGFloat kSearchRingMargin = 3.0;

// Fixed inner metrics. Because the magnifier and clear glyphs are SEPARATE
// views (not part of an NSSearchFieldCell), the text origin never depends on
// AppKit's internal editing/display state — so the text can't jump or slide
// under the magnifier.
static const CGFloat kSearchGlyphSize    = 15.0;  // magnifier / clear box
static const CGFloat kSearchEdgePad      = 10.0;  // glyph distance from pill edge
static const CGFloat kSearchTextGap      = 7.0;   // gap between magnifier and text

#pragma mark - Bezel

// The bezel/border/fill/focus-ring is drawn on this view, which sits BEHIND the
// editable text view + glyphs:
//   • idle     — transparent, thin mid-grey outline (matches the sidebar card)
//   • active   — solid fill (focused OR a typed query is present)
//   • focused  — 2pt accent ring in the user's system theme color
@interface MPLauncherSearchBezel : NSView
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL focused;
@end

@implementation MPLauncherSearchBezel

- (BOOL)isFlipped { return NO; }

- (void)setActive:(BOOL)active {
    if (_active == active) return;
    _active = active; self.needsDisplay = YES;
}
- (void)setFocused:(BOOL)focused {
    if (_focused == focused) return;
    _focused = focused; self.needsDisplay = YES;
}

- (void)drawRect:(NSRect __unused)dirtyRect {
    // The pill is inset from the view bounds so the system focus ring (which
    // draws a few pt OUTSIDE the filled shape) has room and isn't clipped.
    NSRect r = NSInsetRect(self.bounds, kSearchRingMargin, kSearchRingMargin);
    CGFloat radius = MIN(kSearchFieldCornerRadius, NSHeight(r) * 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r
                                                        xRadius:radius
                                                        yRadius:radius];

    // Surface: solid fill when active (focused or has text), else transparent.
    if (_active) {
        [[NSColor controlBackgroundColor] setFill];
        [path fill];
    }

    // Idle outline (skipped when focused — the ring replaces it).
    if (!_focused) {
        [(_active ? [[NSColor labelColor] colorWithAlphaComponent:0.15]
                  : MPColorCardBorder()) setStroke];
        NSRect br = NSInsetRect(r, 0.5, 0.5);
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:br
                                                              xRadius:radius
                                                              yRadius:radius];
        border.lineWidth = 1.0;
        [border stroke];
    }

    // Focus ring: let AppKit draw the real system ring (exact accent color,
    // glow and animation) by filling our pill shape in NSFocusRingOnly mode.
    if (_focused) {
        [NSGraphicsContext saveGraphicsState];
        NSSetFocusRingStyle(NSFocusRingOnly);
        [path fill];
        [NSGraphicsContext restoreGraphicsState];
    }
}

@end

#pragma mark - Panel

@interface MPLauncherSearchPanel () <NSTextViewDelegate>
@end

@implementation MPLauncherSearchPanel {
    __weak id<MPLauncherSearchPanelDelegate> _delegate;
    MPLauncherSearchBezel *_bezel;
    __weak NSWindow       *_menuParent;

    // The single source of truth for the query text is the editable text view
    // itself (no parallel model). It lives inside the bezel; the magnifier and
    // clear glyphs are independent siblings with fixed frames.
    MPMenuTextView *_textView;
    NSScrollView   *_textClip;
    NSTextField    *_placeholder;
    NSImageView    *_magnifier;
    NSImageView    *_clear;

    BOOL       _engaged;       // YES once the user clicks/types
    NSUInteger _dragAnchor;    // mouse-drag selection anchor (NSUIntegerMax = none)
}

- (instancetype)initWithDelegate:(id<MPLauncherSearchPanelDelegate>)delegate {
    NSWindowStyleMask style = NSWindowStyleMaskBorderless
                            | NSWindowStyleMaskNonactivatingPanel;
    if ((self = [super initWithContentRect:NSMakeRect(0, 0, 400, kSearchStripHeight)
                                 styleMask:style
                                   backing:NSBackingStoreBuffered
                                     defer:NO])) {
        _delegate = delegate;
        _dragAnchor = NSUIntegerMax;

        self.floatingPanel = YES;
        self.becomesKeyOnlyIfNeeded = NO;
        self.hidesOnDeactivate = NO;
        self.worksWhenModal = YES;
        self.acceptsMouseMovedEvents = YES;
        self.opaque = NO;
        self.backgroundColor = NSColor.clearColor;
        self.hasShadow = NO;
        self.releasedWhenClosed = NO;
        self.level = NSPopUpMenuWindowLevel + 1;
        self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                | NSWindowCollectionBehaviorFullScreenAuxiliary
                                | NSWindowCollectionBehaviorTransient;

        [self _buildUI];
    }
    return self;
}

- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }

- (void)_buildUI {
    NSView *root = self.contentView;
    root.wantsLayer = YES;

    _bezel = [[MPLauncherSearchBezel alloc] initWithFrame:NSZeroRect];
    _bezel.translatesAutoresizingMaskIntoConstraints = NO;
    // NOT layer-backed: a layer would clip the system focus ring that the bezel
    // draws a few pt outside the pill (see QA1785).
    [root addSubview:_bezel];

    // Magnifier glyph (decorative; fixed position, never moves).
    _magnifier = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _magnifier.translatesAutoresizingMaskIntoConstraints = NO;
    _magnifier.image = [self _symbol:@"magnifyingglass" pointSize:13 fallback:@"⌕"];
    _magnifier.contentTintColor = [NSColor secondaryLabelColor];
    _magnifier.imageScaling = NSImageScaleProportionallyUpOrDown;
    [_bezel addSubview:_magnifier];

    // Clear (×) glyph — shown only when there's text; hit-tested manually since
    // the menu modal loop won't deliver clicks through the responder chain.
    _clear = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _clear.translatesAutoresizingMaskIntoConstraints = NO;
    _clear.image = [self _symbol:@"xmark.circle.fill" pointSize:13 fallback:@"✕"];
    _clear.contentTintColor = [NSColor secondaryLabelColor];
    _clear.imageScaling = NSImageScaleProportionallyUpOrDown;
    _clear.hidden = YES;
    [_bezel addSubview:_clear];

    // Editable text view inside a clip view (single-line: it scrolls
    // horizontally rather than wrapping). textContainerInset/lineFragmentPadding
    // are zeroed so the visible text origin equals the clip's left edge.
    _textClip = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _textClip.translatesAutoresizingMaskIntoConstraints = NO;
    _textClip.drawsBackground = NO;
    _textClip.hasVerticalScroller = NO;
    _textClip.hasHorizontalScroller = NO;
    _textClip.borderType = NSNoBorder;

    _textView = [[MPMenuTextView alloc] initWithFrame:NSMakeRect(0, 0, 200, 22)];
    _textView.delegate = self;
    _textView.editable = YES;
    _textView.selectable = YES;
    _textView.richText = NO;
    _textView.drawsBackground = NO;
    // Native NSSearchField body size (13pt control-content font).
    _textView.font = [NSFont controlContentFontOfSize:13];
    _textView.textColor = [NSColor labelColor];
    _textView.insertionPointColor = [NSColor labelColor];
    _textView.automaticQuoteSubstitutionEnabled = NO;
    _textView.automaticDashSubstitutionEnabled = NO;
    _textView.automaticTextReplacementEnabled = NO;
    _textView.automaticSpellingCorrectionEnabled = NO;
    _textView.textContainerInset = NSMakeSize(0, 2);
    _textView.textContainer.lineFragmentPadding = 0.0;
    // Single-line: size height to the one line (so glyphs are visible) and let
    // the text grow horizontally, clipped by the scroll view.
    _textView.minSize = NSMakeSize(0, 22);
    _textView.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _textView.horizontallyResizable = YES;
    _textView.verticallyResizable = YES;
    _textView.textContainer.widthTracksTextView = NO;
    _textView.textContainer.heightTracksTextView = NO;
    _textView.textContainer.containerSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _textClip.documentView = _textView;
    [_bezel addSubview:_textClip];

    // Placeholder ("Search") shown only while empty.
    _placeholder = [NSTextField labelWithString:@"Search"];
    _placeholder.translatesAutoresizingMaskIntoConstraints = NO;
    _placeholder.font = [NSFont controlContentFontOfSize:13];
    _placeholder.textColor = [NSColor placeholderTextColor];
    _placeholder.backgroundColor = NSColor.clearColor;
    _placeholder.bordered = NO;
    _placeholder.editable = NO;
    _placeholder.selectable = NO;
    [_bezel addSubview:_placeholder];

    CGFloat edge = kSearchRingMargin + kSearchEdgePad;
    [NSLayoutConstraint activateConstraints:@[
        [_bezel.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor  constant:6],
        [_bezel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-6],
        [_bezel.topAnchor      constraintEqualToAnchor:root.topAnchor    constant:12 - kSearchRingMargin],
        [_bezel.bottomAnchor   constraintEqualToAnchor:root.bottomAnchor constant:-8],

        [_magnifier.leadingAnchor constraintEqualToAnchor:_bezel.leadingAnchor constant:edge],
        [_magnifier.centerYAnchor constraintEqualToAnchor:_bezel.centerYAnchor],
        [_magnifier.widthAnchor   constraintEqualToConstant:kSearchGlyphSize],
        [_magnifier.heightAnchor  constraintEqualToConstant:kSearchGlyphSize],

        [_clear.trailingAnchor constraintEqualToAnchor:_bezel.trailingAnchor constant:-edge],
        [_clear.centerYAnchor  constraintEqualToAnchor:_bezel.centerYAnchor],
        [_clear.widthAnchor    constraintEqualToConstant:kSearchGlyphSize],
        [_clear.heightAnchor   constraintEqualToConstant:kSearchGlyphSize],

        // Text always sits between the magnifier and the clear-glyph slot. The
        // trailing anchor references the clear glyph even when it's hidden, so
        // the text width is identical whether or not a query is present.
        [_textClip.leadingAnchor  constraintEqualToAnchor:_magnifier.trailingAnchor constant:kSearchTextGap],
        [_textClip.trailingAnchor constraintEqualToAnchor:_clear.leadingAnchor constant:-kSearchTextGap],
        [_textClip.centerYAnchor  constraintEqualToAnchor:_bezel.centerYAnchor],
        [_textClip.heightAnchor   constraintEqualToConstant:22],

        [_placeholder.leadingAnchor constraintEqualToAnchor:_textClip.leadingAnchor],
        [_placeholder.centerYAnchor constraintEqualToAnchor:_bezel.centerYAnchor],
    ]];

    [self _updateChrome];
}

// SF Symbol with a text fallback for older systems / missing symbols.
- (NSImage *)_symbol:(NSString *)name pointSize:(CGFloat)pt fallback:(NSString *)fallback {
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        if (img) {
            NSImageSymbolConfiguration *cfg =
                [NSImageSymbolConfiguration configurationWithPointSize:pt
                                                                weight:NSFontWeightRegular];
            NSImage *configured = [img imageWithSymbolConfiguration:cfg];
            if (configured) { configured.template = YES; return configured; }
            img.template = YES;
            return img;
        }
    }
    // Fallback: render the glyph string into an image.
    NSDictionary *attrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:pt + 1] };
    NSSize sz = [fallback sizeWithAttributes:attrs];
    NSImage *img = [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [fallback drawInRect:rect withAttributes:attrs];
        return YES;
    }];
    img.template = YES;
    return img;
}

#pragma mark - Query state

- (NSString *)query { return _textView.string ?: @""; }

// Programmatically replace the text (does NOT fire -textDidChange:, so we
// notify / refresh chrome ourselves).
- (void)_setText:(NSString *)text notify:(BOOL)notify {
    NSString *next = text ?: @"";
    if ([_textView.string isEqualToString:next]) return;
    _textView.string = next;
    _textView.selectedRange = NSMakeRange(next.length, 0);
    if (notify) [_delegate searchPanel:self queryDidChange:next];
    [self _updateChrome];
}

- (void)_updateChrome {
    BOOL focused = (self.firstResponder == _textView);
    BOOL hasText = (_textView.string.length > 0);
    _bezel.active  = focused || hasText;
    _bezel.focused = focused;
    _placeholder.hidden = hasText;
    _clear.hidden = !hasText;
}

// Make the text view first responder (begin editing) without selecting all.
- (void)_engage {
    [self orderFrontRegardless];
    [self makeKeyWindow];
    if (!NSApp.isActive) [NSApp activateIgnoringOtherApps:YES];
    if (self.firstResponder != _textView) {
        [self makeFirstResponder:_textView];
        _textView.selectedRange = NSMakeRange(_textView.string.length, 0);
    }
    _engaged = YES;
    [self _updateChrome];
}

#pragma mark - Key routing

- (BOOL)handleGlobalKeyDown:(NSEvent *)event {
    if (!self.isVisible) return NO;
    if (MPHandleInputSourceHotKey(event)) return YES;

    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    unichar c = (event.characters.length > 0) ? [event.characters characterAtIndex:0] : 0;
    BOOL hasCmd = (mods & NSEventModifierFlagCommand) != 0;
    BOOL hasCtrl = (mods & NSEventModifierFlagControl) != 0;
    BOOL hasOpt = (mods & NSEventModifierFlagOption) != 0;
    BOOL fieldActive = _engaged || (self.firstResponder == _textView);

    NSString *uni = MPUnicodeForKeyEvent(event);
    BOOL isPlainLetter =
        !hasCmd && !hasCtrl && !hasOpt &&
        uni.length == 1 &&
        [NSCharacterSet.letterCharacterSet characterIsMember:[uni characterAtIndex:0]];

    // ── Search-specific keys (handled before any text editing) ──
    // Esc dismisses; Return activates the selection; Up/Down navigate results.
    if (c == 0x1B && !hasCmd) {
        [_delegate searchPanelDismiss:self];
        return YES;
    }
    if ((c == 0x0D || c == 0x03) && !hasCmd) {
        if ([_textView hasMarkedText]) return NO;
        [_delegate searchPanelActivate:self];
        return YES;
    }
    if (event.keyCode == 125 && !(mods & (NSEventModifierFlagShift | NSEventModifierFlagCommand))) {
        (void)[_delegate searchPanelMoveDown:self];
        return YES;
    }
    if (event.keyCode == 126 && !(mods & (NSEventModifierFlagShift | NSEventModifierFlagCommand))) {
        (void)[_delegate searchPanelMoveUp:self];
        return YES;
    }

    // ── Standard edit shortcuts (⌘A/C/V/X/Z) ──
    if (hasCmd) {
        if (!fieldActive) return NO;  // don't engage from arbitrary hotkeys
        [self _engage];
        BOOL handled = MPHandleStandardEditorCommandShortcut(event, _textView);
        if (!handled) return NO;      // unknown ⌘ combo — pass to the system
        [self _updateChrome];
        return YES;
    }

    // Before engagement, only a plain letter wakes the field; everything else
    // (digits, punctuation, function/media keys) is left for the launcher.
    if (!fieldActive && !isPlainLetter) return NO;

    // Everything else is text editing — deliver natively to the editor.
    [self _engage];
    NSEvent *rebound = MPRebindKeyEventForWindow(event, self.windowNumber);
    [_textView keyDown:rebound];
    return YES;
}

#pragma mark - Mouse routing

- (void)handleClickAtScreenPoint:(NSPoint)screenPoint {
    [self _engage];

    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self convertRectFromScreen:scr].origin;

    // Clear (×) hit-test — its frame is in bezel coords.
    if (!_clear.hidden && _textView.string.length > 0) {
        NSPoint inBezel = [_bezel convertPoint:inWindow fromView:nil];
        if (NSPointInRect(inBezel, NSInsetRect(_clear.frame, -4, -4))) {
            [self _setText:@"" notify:YES];
            _dragAnchor = 0;
            return;
        }
    }

    // Position the caret at the clicked glyph.
    NSPoint inEditor = [_textView convertPoint:inWindow fromView:nil];
    NSUInteger caret = [_textView characterIndexForInsertionAtPoint:inEditor];
    if (caret > _textView.string.length) caret = _textView.string.length;
    _textView.selectedRange = NSMakeRange(caret, 0);
    _dragAnchor = caret;
    [self _updateChrome];
}

- (void)handleDragAtScreenPoint:(NSPoint)screenPoint {
    if (_dragAnchor == NSUIntegerMax) return;
    if (self.firstResponder != _textView) return;

    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self convertRectFromScreen:scr].origin;
    NSPoint inEditor = [_textView convertPoint:inWindow fromView:nil];
    NSUInteger here = [_textView characterIndexForInsertionAtPoint:inEditor];
    if (here > _textView.string.length) here = _textView.string.length;

    NSUInteger lo = MIN(_dragAnchor, here), hi = MAX(_dragAnchor, here);
    _textView.selectedRange = NSMakeRange(lo, hi - lo);
}

- (void)resignFieldFocus {
    if (!_engaged && self.firstResponder != _textView) return;
    _engaged = NO;
    [self makeFirstResponder:nil];
    [self _updateChrome];
}

#pragma mark - Present / dismiss

- (void)attachToMenuWindow:(NSWindow *)menuWindow {
    if (!menuWindow) return;
    if (self.parentWindow == menuWindow) return;
    if (self.parentWindow) {
        [self.parentWindow removeChildWindow:self];
    }
    _menuParent = menuWindow;
    [menuWindow addChildWindow:self ordered:NSWindowAbove];

    // Hide the panel the instant the menu window orders out (otherwise the
    // child window lingers a beat behind the closing menu).
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSWindowWillCloseNotification
                                                  object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_menuParentClosing:)
                                                 name:NSWindowWillCloseNotification
                                               object:menuWindow];
}

- (void)_menuParentClosing:(NSNotification * __unused)note {
    [self dismiss];
}

- (void)presentAtFrame:(NSRect)frame {
    _engaged = NO;
    _dragAnchor = NSUIntegerMax;
    [self setFrame:frame display:YES];
    [self _setText:@"" notify:NO];
    [self orderFrontRegardless];
    // Do NOT focus on open — typing or a click engages editing on demand.
    [self makeKeyWindow];
    [self makeFirstResponder:nil];
    [self _updateChrome];
}

- (void)dismiss {
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSWindowWillCloseNotification
                                                  object:nil];
    [self _setText:@"" notify:NO];
    if (self.parentWindow) {
        [self.parentWindow removeChildWindow:self];
    }
    _menuParent = nil;
    [self orderOut:nil];
}

#pragma mark - NSTextViewDelegate

- (void)textDidChange:(NSNotification *__unused)note {
    // Single-line: flatten any newline that slipped in via paste.
    NSString *s = _textView.string ?: @"";
    if ([s rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) {
        NSString *flat = [[s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
                          componentsJoinedByString:@" "];
        _textView.string = flat;
        _textView.selectedRange = NSMakeRange(flat.length, 0);
        s = flat;
    }
    [_delegate searchPanel:self queryDidChange:s];
    [self _updateChrome];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
