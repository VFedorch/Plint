// MPSnippetComposerPanel.m — see MPSnippetComposerPanel.h.
#import "MPSnippetComposerPanel.h"
#import "MPTextEditing.h"
#import "MPMenuTextKit.h"
#import "MPInputSource.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;

// Which field currently receives typed keys. Tab cycles in this order.
typedef NS_ENUM(NSInteger, MPComposerFocus) {
    MPComposerFocusNone     = -1,  // nothing focused (initial state / clicked-away)
    MPComposerFocusTitle    = 0,
    MPComposerFocusBody     = 1,
    MPComposerFocusCategory = 2,
};

static const CGFloat kComposerWidth     = 380;
static const CGFloat kComposerPadding   = 16;
static const CGFloat kComposerFieldGap  = 10;
static const CGFloat kComposerTitleH    = 28;
static const CGFloat kComposerBodyH     = 110;
static const CGFloat kComposerCatH      = 28;
static const CGFloat kComposerButtonH   = 24;
static const CGFloat kComposerCorner    = 10;

#pragma mark - Dynamic-accent layer helpers

// (CGColor re-resolution lives in Foundation: MPResolvedCGColor.)

// A plain fill view whose background follows MPColorHover() live. Resolving the
// color in -updateLayer means AppKit recomputes it on every appearance change
// for free; we additionally observe NSSystemColorsDidChangeNotification so a
// change to the system accent color (which does NOT flip the appearance) also
// repaints without an app relaunch.
@interface MPComposerFillView : NSView
@end

@implementation MPComposerFillView

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_systemColorsChanged:)
                   name:NSSystemColorsDidChangeNotification
                 object:nil];
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer {
    self.layer.backgroundColor = MPResolvedCGColor(MPColorHover(), self);
}

- (void)_systemColorsChanged:(NSNotification *__unused)note {
    self.needsDisplay = YES;  // triggers -updateLayer with the new accent
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

#pragma mark - Field box (real editable NSTextView; first-responder driven)

// A text box backed by a REAL editable NSTextView. Inside the launcher's NSMenu
// modal loop, making the panel's own subview first responder works (the search
// panel proves it). AppKit then draws the caret, selection highlight, handles
// ⇧-arrow selection and mouse-drag selection natively. We mirror the editor's
// content/selection into the shared MPTextModel so the rest of the form (save,
// validation) reads a single source of truth.
@interface MPComposerFieldBox : NSView
@property (nonatomic, strong) MPTextModel *model;
@property (nonatomic) BOOL active;          // draws the accent ring
@property (nonatomic) BOOL multiline;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, readonly) NSTextView *editor;
- (void)syncModelFromEditor;   // editor → model
- (void)syncEditorFromModel;   // model → editor
@end

@implementation MPComposerFieldBox {
    NSScrollView *_scroll;
    MPMenuTextView *_text;
    NSTextField  *_placeholderLabel;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 6;
        self.layer.borderWidth = 1.0;
        // Opaque neutral fill (same surface the search field paints when
        // active) so the panel's accent wash doesn't bleed through the
        // translucent border and tint it. Re-resolved in -_refreshBorder.
        self.layer.backgroundColor =
            MPResolvedCGColor([NSColor controlBackgroundColor], self);
        [self _refreshBorder];
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_systemColorsChanged:)
                   name:NSSystemColorsDidChangeNotification
                 object:nil];

        _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        _scroll.translatesAutoresizingMaskIntoConstraints = NO;
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = NO;
        _scroll.hasHorizontalScroller = NO;
        _scroll.borderType = NSNoBorder;

        _text = [[MPMenuTextView alloc] initWithFrame:NSZeroRect];
        _text.insertionPointXOffset = 1.0;
        _text.editable = YES;
        _text.selectable = YES;
        _text.richText = NO;
        _text.drawsBackground = NO;
        _text.allowsUndo = YES;
        _text.textContainerInset = NSMakeSize(2, 4);
        _text.font = [NSFont controlContentFontOfSize:13];
        _text.textColor = [NSColor labelColor];
        _text.insertionPointColor = [NSColor labelColor];
        _text.automaticQuoteSubstitutionEnabled = NO;
        _text.automaticDashSubstitutionEnabled = NO;
        _text.automaticTextReplacementEnabled = NO;
        _scroll.documentView = _text;
        [self addSubview:_scroll];

        // A placeholder label shown only when empty + not editing.
        _placeholderLabel = [NSTextField labelWithString:@""];
        _placeholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholderLabel.font = [NSFont controlContentFontOfSize:13];
        _placeholderLabel.textColor = [NSColor placeholderTextColor];
        _placeholderLabel.backgroundColor = NSColor.clearColor;
        _placeholderLabel.bordered = NO;
        _placeholderLabel.editable = NO;
        _placeholderLabel.selectable = NO;
        [self addSubview:_placeholderLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_scroll.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:6],
            [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [_scroll.topAnchor      constraintEqualToAnchor:self.topAnchor constant:2],
            [_scroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor constant:-2],

            [_placeholderLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:9],
            [_placeholderLabel.topAnchor     constraintEqualToAnchor:self.topAnchor constant:6],
        ]];
    }
    return self;
}

- (NSTextView *)editor { return _text; }

- (void)setModel:(MPTextModel *)model {
    _model = model;
    [self syncEditorFromModel];
}

- (void)setMultiline:(BOOL)multiline {
    _multiline = multiline;
    _text.textContainer.widthTracksTextView = YES;
    if (multiline) {
        _scroll.hasVerticalScroller = YES;
        _text.verticallyResizable = YES;
        _text.horizontallyResizable = NO;
    }
}

- (void)setPlaceholder:(NSString *)placeholder {
    _placeholder = [placeholder copy];
    _placeholderLabel.stringValue = placeholder ?: @"";
    [self _updatePlaceholderVisibility];
}

- (void)setActive:(BOOL)active {
    if (_active == active) return;
    _active = active;
    [self _refreshBorder];
    [self _updatePlaceholderVisibility];
}

- (void)_refreshBorder {
    // Match the search field exactly: opaque neutral surface, a neutral 1pt
    // idle outline, and the real system focus ring (drawn in -drawRect:) when
    // active — no flat accent border.
    self.layer.backgroundColor =
        MPResolvedCGColor([NSColor controlBackgroundColor], self);
    NSColor *c = _active ? [[NSColor labelColor] colorWithAlphaComponent:0.15]
                         : MPColorCardBorder();
    self.layer.borderColor = MPResolvedCGColor(c, self);
    self.layer.borderWidth = 1.0;
    self.needsDisplay = YES;
}

// Draw the genuine system focus ring around the field's rounded shape while
// active — identical treatment to the search field, so the accent glow comes
// from AppKit (exact color + animation) rather than a hand-painted border.
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!_active) return;
    NSBezierPath *shape =
        [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6];
    [NSGraphicsContext saveGraphicsState];
    NSSetFocusRingStyle(NSFocusRingOnly);
    [shape fill];
    [NSGraphicsContext restoreGraphicsState];
}

// Re-resolve the accent-derived border whenever the appearance flips
// (light/dark) or the system accent color changes mid-session.
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _refreshBorder];
}

- (void)_systemColorsChanged:(NSNotification *__unused)note {
    [self _refreshBorder];
}

- (void)_updatePlaceholderVisibility {
    BOOL empty = (_text.string.length == 0);
    _placeholderLabel.hidden = !empty;
}

// model → editor: push the string + selection so the editor displays them.
- (void)syncEditorFromModel {
    NSString *s = _model.string ?: @"";
    if (![_text.string isEqualToString:s]) {
        _text.string = s;
    }
    NSRange sel = _model.selection;
    if (NSMaxRange(sel) > s.length) sel = NSMakeRange(MIN(sel.location, s.length), 0);
    _text.selectedRange = sel;
    [self _updatePlaceholderVisibility];
}

// editor → model: read back the authoritative AppKit state.
- (void)syncModelFromEditor {
    _model.string = _text.string ?: @"";
    _model.selection = _text.selectedRange;
    [self _updatePlaceholderVisibility];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

#pragma mark - Small text button (click-routed, no responder needed)

@interface MPComposerButton : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic) BOOL primary;       // filled accent vs plain
@property (nonatomic, copy) void (^onClick)(void);
// Brief press flash + onClick — used by the panel's click router (real
// mouseDown never reaches the view inside the NSMenu modal loop).
- (void)performPress;
@end

@implementation MPComposerButton {
    NSTextField *_label;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 5;
        _label = [NSTextField labelWithString:@""];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        // Native push-button label: 13pt regular control-content font.
        _label.font = [NSFont controlContentFontOfSize:13];
        _label.alignment = NSTextAlignmentCenter;
        [self addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_systemColorsChanged:)
                   name:NSSystemColorsDidChangeNotification
                 object:nil];
    }
    return self;
}
- (void)setTitle:(NSString *)title { _title = [title copy]; _label.stringValue = title ?: @""; }
- (void)setPrimary:(BOOL)primary {
    _primary = primary;
    [self _applyColors];
}

// Re-resolve the accent-derived fill against the current appearance / accent.
- (void)_applyColors {
    NSColor *bg = _primary ? MPColorAccentFill() : MPColorHover();
    self.layer.backgroundColor = MPResolvedCGColor(bg, self);
    _label.textColor = _primary ? MPColorOnAccent() : [NSColor labelColor];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _applyColors];
}

- (void)_systemColorsChanged:(NSNotification *__unused)note {
    [self _applyColors];
}

- (void)performPress {
    // Mimic the native push-button highlight: dim briefly, then fire.
    self.alphaValue = 0.6;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        weakSelf.alphaValue = 1.0;
        __strong typeof(weakSelf) self2 = weakSelf;
        if (self2 && self2.onClick) self2.onClick();
    });
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end

#pragma mark - Panel

@interface MPSnippetComposerPanel ()
@end

@implementation MPSnippetComposerPanel {
    __weak id<MPSnippetComposerPanelDelegate> _delegate;

    MPTextModel        *_titleModel;
    MPTextModel        *_bodyModel;
    MPTextModel        *_categoryModel;
    MPComposerFocus     _focus;

    MPComposerFillView *_fill;
    NSTextField        *_heading;
    NSTextField        *_titleLabel;
    MPComposerFieldBox *_titleBox;
    NSTextField        *_bodyLabel;
    MPComposerFieldBox *_bodyBox;
    NSTextField        *_catLabel;
    MPComposerFieldBox *_catBox;        // free-text category field
    MPComposerButton   *_cancelButton;
    MPComposerButton   *_saveButton;
    NSUInteger          _dragAnchor;   // for mouse-drag selection
}

// The form's natural height: padding + heading + each (label + field + gap) +
// the button row. Exposed via -preferredHeight so the host sizes the inline
// band to match.
static CGFloat MPComposerNaturalHeight(void) {
    return kComposerPadding * 2 + 22 /*heading*/ + kComposerFieldGap
         + 16 /*title label*/ + kComposerTitleH + kComposerFieldGap
         + 16 /*body label*/  + kComposerBodyH  + kComposerFieldGap
         + 16 /*cat label*/   + kComposerCatH   + kComposerFieldGap
         + kComposerButtonH;
}

- (CGFloat)preferredHeight { return MPComposerNaturalHeight(); }

- (instancetype)initWithDelegate:(id<MPSnippetComposerPanelDelegate>)delegate {
    NSWindowStyleMask style = NSWindowStyleMaskBorderless
                            | NSWindowStyleMaskNonactivatingPanel;
    CGFloat h = MPComposerNaturalHeight();
    if ((self = [super initWithContentRect:NSMakeRect(0, 0, kComposerWidth, h)
                                 styleMask:style
                                   backing:NSBackingStoreBuffered
                                     defer:NO])) {
        _delegate = delegate;
        _titleModel    = [[MPTextModel alloc] initWithString:@""];
        _bodyModel     = [[MPTextModel alloc] initWithString:@""];
        _bodyModel.multiline = YES;
        _categoryModel = [[MPTextModel alloc] initWithString:@""];
        _focus = MPComposerFocusNone;
        _dragAnchor = NSUIntegerMax;

        self.floatingPanel = YES;
        self.becomesKeyOnlyIfNeeded = NO;
        self.hidesOnDeactivate = NO;
        self.worksWhenModal = YES;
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

    // Variant D, translucent: no opaque material and no visible outline — just a
    // light, semi-transparent tint so the content behind the form shows through
    // but the card still reads as a slightly lighter "lifted" surface.
    _fill = [[MPComposerFillView alloc] initWithFrame:root.bounds];
    _fill.translatesAutoresizingMaskIntoConstraints = NO;
    _fill.layer.cornerRadius = kComposerCorner;
    // Same fill as list rows on hover, so the form reads as part of the list.
    // The view re-resolves MPColorHover() live on appearance/accent changes.
    [root addSubview:_fill];

    _heading = [NSTextField labelWithString:@"New Snippet"];
    _heading.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    _heading.textColor = [NSColor labelColor];
    _heading.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_heading];

    _titleLabel = [self _fieldLabel:@"Title"];
    [root addSubview:_titleLabel];
    _titleBox = [[MPComposerFieldBox alloc] initWithFrame:NSZeroRect];
    _titleBox.translatesAutoresizingMaskIntoConstraints = NO;
    _titleBox.placeholder = @"Snippet name";
    _titleBox.model = _titleModel;
    [root addSubview:_titleBox];

    _bodyLabel = [self _fieldLabel:@"Body"];
    [root addSubview:_bodyLabel];
    _bodyBox = [[MPComposerFieldBox alloc] initWithFrame:NSZeroRect];
    _bodyBox.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyBox.multiline = YES;
    _bodyBox.placeholder = @"Snippet text…";
    _bodyBox.model = _bodyModel;
    [root addSubview:_bodyBox];

    _catLabel = [self _fieldLabel:@"Category"];
    [root addSubview:_catLabel];
    _catBox = [[MPComposerFieldBox alloc] initWithFrame:NSZeroRect];
    _catBox.translatesAutoresizingMaskIntoConstraints = NO;
    _catBox.placeholder = @"e.g. Terminal";
    _catBox.model = _categoryModel;
    [root addSubview:_catBox];

    __weak typeof(self) weakSelf = self;
    _cancelButton = [[MPComposerButton alloc] initWithFrame:NSZeroRect];
    _cancelButton.translatesAutoresizingMaskIntoConstraints = NO;
    _cancelButton.title = @"Cancel";
    _cancelButton.onClick = ^{ [weakSelf _cancel]; };
    [root addSubview:_cancelButton];

    _saveButton = [[MPComposerButton alloc] initWithFrame:NSZeroRect];
    _saveButton.translatesAutoresizingMaskIntoConstraints = NO;
    _saveButton.title = @"Save";
    _saveButton.primary = YES;
    _saveButton.onClick = ^{ [weakSelf _save]; };
    [root addSubview:_saveButton];

    CGFloat p = kComposerPadding;
    [NSLayoutConstraint activateConstraints:@[
        [_fill.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor],
        [_fill.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_fill.topAnchor      constraintEqualToAnchor:root.topAnchor],
        [_fill.bottomAnchor   constraintEqualToAnchor:root.bottomAnchor],

        [_heading.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_heading.topAnchor     constraintEqualToAnchor:root.topAnchor constant:p],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_titleLabel.topAnchor     constraintEqualToAnchor:_heading.bottomAnchor constant:kComposerFieldGap],

        [_titleBox.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_titleBox.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-p],
        [_titleBox.topAnchor      constraintEqualToAnchor:_titleLabel.bottomAnchor constant:3],
        [_titleBox.heightAnchor   constraintEqualToConstant:kComposerTitleH],

        [_bodyLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_bodyLabel.topAnchor     constraintEqualToAnchor:_titleBox.bottomAnchor constant:kComposerFieldGap],

        [_bodyBox.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_bodyBox.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-p],
        [_bodyBox.topAnchor      constraintEqualToAnchor:_bodyLabel.bottomAnchor constant:3],
        [_bodyBox.heightAnchor   constraintEqualToConstant:kComposerBodyH],

        [_catLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_catLabel.topAnchor     constraintEqualToAnchor:_bodyBox.bottomAnchor constant:kComposerFieldGap],

        [_catBox.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:p],
        [_catBox.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-p],
        [_catBox.topAnchor      constraintEqualToAnchor:_catLabel.bottomAnchor constant:3],
        [_catBox.heightAnchor   constraintEqualToConstant:kComposerCatH],

        [_saveButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-p],
        [_saveButton.bottomAnchor   constraintEqualToAnchor:root.bottomAnchor constant:-p],
        [_saveButton.widthAnchor    constraintEqualToConstant:72],
        [_saveButton.heightAnchor   constraintEqualToConstant:kComposerButtonH],

        [_cancelButton.trailingAnchor constraintEqualToAnchor:_saveButton.leadingAnchor constant:-8],
        [_cancelButton.centerYAnchor  constraintEqualToAnchor:_saveButton.centerYAnchor],
        [_cancelButton.widthAnchor    constraintEqualToConstant:72],
        [_cancelButton.heightAnchor   constraintEqualToConstant:kComposerButtonH],
    ]];

    [self _refreshFocusRings];
}

- (NSTextField *)_fieldLabel:(NSString *)text {
    NSTextField *l = [NSTextField labelWithString:text];
    // 11pt secondary — System Settings-style field captions.
    l.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    l.textColor = [NSColor secondaryLabelColor];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

#pragma mark - State

- (MPComposerFieldBox *)_activeBox {
    switch (_focus) {
        case MPComposerFocusTitle:    return _titleBox;
        case MPComposerFocusBody:     return _bodyBox;
        case MPComposerFocusCategory: return _catBox;
        case MPComposerFocusNone:
        default:                      return nil;
    }
}

- (void)_refreshFocusRings {
    _titleBox.active = (_focus == MPComposerFocusTitle);
    _bodyBox.active  = (_focus == MPComposerFocusBody);
    _catBox.active   = (_focus == MPComposerFocusCategory);

    MPComposerFieldBox *box = [self _activeBox];
    if (box) {
        // Push the model into the editor, then make it first responder so AppKit
        // draws the caret/selection and handles native key + mouse editing.
        [self orderFrontRegardless];
        [self makeKeyWindow];
        if (!NSApp.isActive) [NSApp activateIgnoringOtherApps:YES];
        [box syncEditorFromModel];
        // Always (re)assign first responder to THIS box's editor. The previous
        // responder is another box's field editor (an NSText), so we can't skip
        // on "is an NSText" — that would leave the caret in the old field.
        if (self.firstResponder != box.editor) {
            [self makeFirstResponder:box.editor];
        }
        // Restore the model's caret/selection (becoming FR can select-all).
        [box syncEditorFromModel];
    } else {
        // Nothing focused — drop first responder so no caret shows anywhere.
        [self makeFirstResponder:nil];
    }
}

- (void)_setFocus:(MPComposerFocus)focus {
    if (_focus == focus) return;
    // Before switching away, capture the outgoing field's edited content.
    [[self _activeBox] syncModelFromEditor];
    _focus = focus;
    [self _refreshFocusRings];
}

#pragma mark - Save / cancel

- (void)_save {
    // Pull the currently-edited field's text into its model first.
    [[self _activeBox] syncModelFromEditor];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *title    = [_titleModel.string stringByTrimmingCharactersInSet:ws];
    NSString *body     = [_bodyModel.string stringByTrimmingCharactersInSet:ws];
    // Save stores exactly what was typed for the category (free text, required).
    NSString *category = [_categoryModel.string stringByTrimmingCharactersInSet:ws];

    if (title.length == 0 || body.length == 0 || category.length == 0) {
        // Required-field guard: nudge focus to the first empty field.
        MPComposerFocus first = title.length == 0 ? MPComposerFocusTitle
                              : body.length  == 0 ? MPComposerFocusBody
                              :                      MPComposerFocusCategory;
        [self _setFocus:first];
        NSBeep();
        return;
    }
    [_delegate snippetComposer:self didSaveWithTitle:title body:body category:category];
}

- (void)_cancel {
    [_delegate snippetComposerDidCancel:self];
}

#pragma mark - Present / dismiss

- (void)presentAtScreenFrame:(NSRect)frame {
    [_titleModel    setStringKeepingCaretAtEnd:@""];
    [_bodyModel     setStringKeepingCaretAtEnd:@""];
    [_categoryModel setStringKeepingCaretAtEnd:@""];
    // No field is focused on open — the user picks where to start typing.
    _focus = MPComposerFocusNone;
    [_titleBox setModel:_titleModel];
    [_bodyBox  setModel:_bodyModel];
    [_catBox   setModel:_categoryModel];
    [self _refreshFocusRings];

    [self setFrame:frame display:YES];
    [self orderFrontRegardless];
    [self makeKeyWindow];
    [self makeFirstResponder:nil];
}

- (void)attachToMenuWindow:(NSWindow *)menuWindow {
    if (!menuWindow) return;
    if (self.parentWindow == menuWindow) return;
    if (self.parentWindow) [self.parentWindow removeChildWindow:self];
    [menuWindow addChildWindow:self ordered:NSWindowAbove];

    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSWindowWillCloseNotification
                                                  object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_menuParentClosing:)
                                                 name:NSWindowWillCloseNotification
                                               object:menuWindow];
}

- (void)_menuParentClosing:(NSNotification *__unused)note { [self dismiss]; }

- (void)dismiss {
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSWindowWillCloseNotification
                                                  object:nil];
    if (self.parentWindow) [self.parentWindow removeChildWindow:self];
    [self orderOut:nil];
}

#pragma mark - Key routing

- (BOOL)handleGlobalKeyDown:(NSEvent *)event {
    if (!self.isVisible) return NO;
    if (MPHandleInputSourceHotKey(event)) return YES;

    NSEventModifierFlags mods =
        event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    unichar c = (event.characters.length > 0) ? [event.characters characterAtIndex:0] : 0;
    BOOL hasCmd = (mods & NSEventModifierFlagCommand) != 0;
    BOOL hasShift = (mods & NSEventModifierFlagShift) != 0;

    // Esc cancels.
    if (c == 0x1B && !hasCmd) { [self _cancel]; return YES; }

    // ⌘⏎ saves from anywhere.
    if ((c == 0x0D || c == 0x03) && hasCmd) { [self _save]; return YES; }

    // Tab / ⇧Tab cycles Title → Body → Category → (wrap). From the unfocused
    // state, Tab enters the first field and ⇧Tab enters the last.
    if (event.keyCode == 48) {  // Tab
        NSInteger n = 3;
        if (_focus == MPComposerFocusNone) {
            [self _setFocus:hasShift ? MPComposerFocusCategory : MPComposerFocusTitle];
        } else {
            NSInteger next = hasShift ? (_focus + n - 1) % n : (_focus + 1) % n;
            [self _setFocus:(MPComposerFocus)next];
        }
        return YES;
    }

    MPComposerFieldBox *box = [self _activeBox];

    // Plain Return:
    //   • Title    → advance to Body
    //   • Body     → newline (let the native editor insert it)
    //   • Category → save (last single-line field)
    if ((c == 0x0D || c == 0x03) && !hasCmd) {
        if (_focus == MPComposerFocusNone) return YES;  // nothing focused
        if (_focus == MPComposerFocusTitle)    { [self _setFocus:MPComposerFocusBody]; return YES; }
        if (_focus == MPComposerFocusCategory) { [self _save]; return YES; }
        // Body: fall through to native editor (inserts a newline).
    }

    // ── ⌘ combos ──────────────────────────────────────────────────────
    // Handle only standard edit shortcuts in the focused editor; let all other
    // command combos (e.g. screenshots) pass through to the system.
    if (hasCmd) {
        if (!box) return NO;
        NSTextView *ed = box.editor;
        if (self.firstResponder != ed) [self makeFirstResponder:ed];
        BOOL handled = MPHandleStandardEditorCommandShortcut(event, ed);
        if (!handled) return NO;
        [box syncModelFromEditor];
        return YES;
    }

    // Everything else (typing, arrows, ⇧-arrows, ⌥/⌘ movement, delete) is text
    // editing — dispatch straight to the focused native editor.
    if (!box) return YES;  // nothing focused — swallow until a field is picked
    return [self _dispatchToEditor:event box:box];
}

// Deliver a CGEventTap-sourced key event to the box's editor so AppKit's native
// text machinery (caret, selection, ⇧-arrows, copy/paste/undo) runs, then mirror
// the result back into the model. Events from the tap have windowNumber 0 and
// can't be -sendEvent:'d to a responder, so we rebuild them addressed to us.
- (BOOL)_dispatchToEditor:(NSEvent *)event box:(MPComposerFieldBox *)box {
    if (self.firstResponder != box.editor) {
        // Make sure the editor is first responder before delivering keys.
        [self makeFirstResponder:box.editor];
    }
    NSEvent *rebound = MPRebindKeyEventForWindow(event, self.windowNumber);
    [box.editor keyDown:rebound];
    [box syncModelFromEditor];
    return YES;
}

#pragma mark - Mouse routing

- (BOOL)handleClickAtScreenPoint:(NSPoint)screenPoint {
    if (!self.isVisible) return NO;
    if (!NSPointInRect(screenPoint, self.frame)) return NO;

    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self convertRectFromScreen:scr].origin;

    // Buttons first.
    if ([self _click:inWindow hit:_saveButton])   { [_saveButton performPress];   return YES; }
    if ([self _click:inWindow hit:_cancelButton]) { [_cancelButton performPress]; return YES; }

    // Field focus + caret placement at the clicked character.
    if ([self _click:inWindow hit:_titleBox]) { [self _focusBox:_titleBox kind:MPComposerFocusTitle    atWindowPoint:inWindow]; return YES; }
    if ([self _click:inWindow hit:_bodyBox])  { [self _focusBox:_bodyBox  kind:MPComposerFocusBody     atWindowPoint:inWindow]; return YES; }
    if ([self _click:inWindow hit:_catBox])   { [self _focusBox:_catBox   kind:MPComposerFocusCategory atWindowPoint:inWindow]; return YES; }

    // Click landed on the form chrome (inside the panel but on no field):
    // deactivate whatever field was focused. Still consume so it doesn't fall
    // through to the launcher / app grid underneath.
    [self _setFocus:MPComposerFocusNone];
    return YES;
}

// Focus a field and place the caret at the clicked glyph.
- (void)_focusBox:(MPComposerFieldBox *)box kind:(MPComposerFocus)kind atWindowPoint:(NSPoint)inWindow {
    [self _setFocus:kind];
    NSTextView *tv = box.editor;
    NSPoint inEditor = [tv convertPoint:inWindow fromView:nil];
    NSUInteger caret = [tv characterIndexForInsertionAtPoint:inEditor];
    if (caret > tv.string.length) caret = tv.string.length;
    tv.selectedRange = NSMakeRange(caret, 0);
    _dragAnchor = caret;
    [box syncModelFromEditor];
}

- (BOOL)_click:(NSPoint)inWindow hit:(NSView *)view {
    NSPoint inView = [view convertPoint:inWindow fromView:nil];
    return NSPointInRect(inView, view.bounds);
}

- (void)handleDragAtScreenPoint:(NSPoint)screenPoint {
    MPComposerFieldBox *box = [self _activeBox];
    if (!box || _dragAnchor == NSUIntegerMax) return;
    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self convertRectFromScreen:scr].origin;
    NSTextView *tv = box.editor;
    NSPoint inEditor = [tv convertPoint:inWindow fromView:nil];
    NSUInteger here = [tv characterIndexForInsertionAtPoint:inEditor];
    if (here > tv.string.length) here = tv.string.length;
    NSUInteger lo = MIN(_dragAnchor, here), hi = MAX(_dragAnchor, here);
    tv.selectedRange = NSMakeRange(lo, hi - lo);
    [box syncModelFromEditor];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
