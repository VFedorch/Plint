// Foundation.h — low-level glue used across the project:
//   • Private API declarations + SkyLight lazy loader
//   • AX value-copy helpers
//   • Coord conversion
//   • TCC permission prompts
#pragma once

#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

#pragma mark - Private API: AX → CGWindowID bridge

// Returns the CGWindowID associated with an AXUIElement window.
// Used to cross-reference AX windows against CGWindowList (e.g. for the junk
// filter, and to raise a specific window by ID).
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *outID);

#pragma mark - Private API: CoreDock

// Returns Dock orientation: 1=top, 2=bottom, 3=left, 4=right.
extern void CoreDockGetOrientationAndPinning(int32_t *outOrientation, int32_t *outPinning);

#pragma mark - Private API: SkyLight (loaded on demand)

typedef uint32_t CGSConnectionID;
typedef CFArrayRef (*CGSHWCaptureWindowListFn)(CGSConnectionID, const uint32_t *, uint32_t, uint32_t);
typedef CGSConnectionID (*CGSMainConnectionIDFn)(void);
typedef CGError (*SLPSSetFrontProcessWithOptionsFn)(ProcessSerialNumber *psn, uint32_t wid, uint32_t mode);
typedef CGError (*SLPSPostEventRecordToFn)(ProcessSerialNumber *psn, uint8_t *bytes);
// Spaces (Mission Control) — used to follow a window across Spaces on raise.
typedef CFArrayRef (*CGSCopySpacesForWindowsFn)(CGSConnectionID, uint32_t mask, CFArrayRef windowIDs);
typedef uint64_t   (*CGSGetActiveSpaceFn)(CGSConnectionID);
typedef CFArrayRef (*CGSCopyManagedDisplaySpacesFn)(CGSConnectionID);

extern CGSHWCaptureWindowListFn         gCGSHWCaptureWindowList;
extern CGSMainConnectionIDFn            gCGSMainConnectionID;
extern SLPSSetFrontProcessWithOptionsFn gSLPSSetFrontProcess;
extern SLPSPostEventRecordToFn          gSLPSPostEventRecordTo;
extern CGSCopySpacesForWindowsFn          gCGSCopySpacesForWindows;
extern CGSGetActiveSpaceFn                gCGSGetActiveSpace;
extern CGSCopyManagedDisplaySpacesFn      gCGSCopyManagedDisplaySpaces;

// CGSWindowCaptureOptions flags
extern const uint32_t kCGSWindowCaptureNominalResolution;
extern const uint32_t kCGSWindowCaptureIgnoreGlobalClipShape;

// SLPSSetFrontProcessWithOptions modes
extern const uint32_t kSLPSUserGeneratedMode;

// Lazy-load SkyLight private framework symbols. Safe to call multiple times.
void LoadSkyLight(void);

#pragma mark - AX value-copy helpers

NSString *AXCopyString(AXUIElementRef element, CFStringRef attr);
NSURL    *AXCopyURL(AXUIElementRef element, CFStringRef attr);
BOOL      AXCopyPoint(AXUIElementRef element, CGPoint *out);
BOOL      AXCopySize(AXUIElementRef element, CGSize *out);
BOOL      AXCopyBool(AXUIElementRef element, CFStringRef attr, BOOL *out);

// Find first child of `parent` whose role matches `wantedRole`. Returns retained
// ref or NULL — caller must CFRelease.
AXUIElementRef CopyFirstChildWithRole(AXUIElementRef parent, CFStringRef wantedRole);

#pragma mark - Coord conversion

// Cocoa screen coords (bottom-left origin of primary, global) ↔
// AX/CG coords (top-left origin of primary, global). The conversion is
// universal — it works for any point on any attached display because both
// systems share the same global axis pinned to the primary screen's height.
CGPoint CocoaToAX(NSPoint cocoaPoint);
CGPoint AXToCocoa(CGPoint axPoint);

// Height of the primary screen (NSScreen.screens.firstObject). This is the
// reference for the Y-axis flip in CocoaToAX/AXToCocoa.
CGFloat PrimaryScreenHeight(void);

// Returns the NSScreen whose frame contains `cocoaPoint`, or primary if no
// match. Used to pick per-screen geometry (dock edge, settle check, aspect).
NSScreen *ScreenContainingCocoaPoint(NSPoint cocoaPoint);
NSScreen *ScreenContainingAXPoint(CGPoint axPoint);

#pragma mark - Permissions

// Check-only (no system prompt). Use after first-launch setup.
BOOL MPAccessibilityIsGranted(void);
BOOL MPScreenRecordingIsGranted(void);

// Trigger the system permission UI if not yet granted.
BOOL MPRequestAccessibilityPermission(void);
BOOL MPRequestScreenRecordingPermission(void);

// Minimal onboarding gate. Returns YES when BOTH base permissions
// (Accessibility + Screen Recording) are already granted — the caller can
// proceed to start normally.
//
// Otherwise it shows a modal onboarding window with a per-permission
// "Grant" button and live status, plus a "Continue" button that only
// enables once both are granted. Pressing Continue relaunches Plint (so the
// freshly-granted Accessibility state is picked up) and this function does
// not return. Pressing Quit returns NO and the caller should exit.
BOOL MPEnsureAccessibilityWithOnboarding(void);

// Relaunch the app: spawn a detached copy of our bundle after a short delay
// and terminate the current process. Used by onboarding's Continue button.
void MPRelaunchApp(void);

#pragma mark - Dynamic light/dark color

// Returns YES when the given NSAppearance is one of the four dark variants
// (Dark Aqua, Vibrant Dark, plus the two High-Contrast counterparts). The
// dynamic-color helpers below use this — exposed so callers needing to
// blend channels per-theme (e.g. interpolated heatmap colors) can share
// the same check instead of re-listing the appearance names.
BOOL MPIsDarkAppearance(NSAppearance *a);

// Builds an NSColor that returns `lightHex` (0xRRGGBB) under light appearances
// and `darkHex` under dark appearances. Used by accent palettes that need to
// stay legible against translucent menu backings in both themes — system
// color variants are too washed-out for that.
NSColor *MPDynColor(unsigned int lightHex, unsigned int darkHex);

// Shared theme accent — follows the user's system accent color
// (System Settings ▸ Appearance ▸ Accent color). Every interactive control
// (toggles, filters, selection, focus, copy checkmarks, active tabs, …) is
// derived from this so the whole app stays in one color language. Falls back
// to a fixed blue only when no system accent is available.
NSColor *MPColorAccent(void);

// Re-resolve a dynamic NSColor into a CGColor against a view's CURRENT
// effective appearance. CGColor is a static snapshot: assigning
// `dynamicColor.CGColor` to a layer freezes whatever theme/accent was active
// at that moment. Use this everywhere a dynamic color feeds a CALayer, and
// re-apply on viewDidChangeEffectiveAppearance / NSSystemColorsDidChange.
CGColorRef MPResolvedCGColor(NSColor *color, NSView *view);

// SF Symbol image at a given point size/weight; returns nil on systems
// without SF Symbols (pre-11.0).
NSImage *MPSymbolImage(NSString *symbolName, CGFloat pointSize,
                       NSFontWeight weight);

#pragma mark - Unified control colors (derived from the system Highlight color)

// Hover wash for rows / buttons (subtle tint behind a hovered element).
// Based on selectedContentBackgroundColor so it follows the user's Highlight
// color (System Settings ▸ Appearance) — like native menu/list highlights.
NSColor *MPColorHover(void);

// Subtle wash derived from the system *Highlight color* (System Settings ▸
// Appearance ▸ Highlight color) — the same hue macOS uses for selected text
// and selected list rows. Used where we want to echo the OS selection tint.
NSColor *MPColorSystemHighlightWash(void);

// Selection / "active" fill for selected rows, active tabs, current meeting, …
NSColor *MPColorSelection(void);

// Border/ring for selection drop targets and focus emphasis.
NSColor *MPColorSelectionBorder(void);

// Strong accent fill for the rare control that wants a solid (not washed)
// theme background, e.g. a highlighted filter row.
NSColor *MPColorAccentFill(void);

// Text/symbol color to draw on top of MPColorAccentFill().
NSColor *MPColorOnAccent(void);

// Neutral outline used by the sidebar "card" and the idle search field.
// Derived from labelColor so it adapts to light/dark/high-contrast (where
// separatorColor nearly vanishes against translucent menu backings).
NSColor *MPColorCardBorder(void);

// Fill for the sidebar "card" surface. Resolves per-appearance: a light-mode
// darkening wash vs. a dark-mode lightening wash, so the navigation column
// reads as a distinct material in both themes (like System Settings).
NSColor *MPColorSidebarCardFill(void);

// Non-scroll chrome above list content in Calendar/Docker-style previews
// (header ~14pt + outer paddings 6+4+6).
extern const CGFloat kMPPreviewListHeaderChromeH;
