// Windows.h — discover, capture, activate app windows.
//   • WindowInfo model
//   • WindowsForPID — list real windows (CG + AX filter)
//   • CaptureWindowThumbnail — SkyLight HW capture
//   • RaiseWindow — bring a specific window to front
#pragma once

#import "Foundation.h"

@interface WindowInfo : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic) BOOL minimized;
@property (nonatomic) BOOL onScreen;
@property (nonatomic) CGWindowID windowID;
@property (nonatomic) CGRect frame;
@end

// Enumerate real windows owned by PID across all Spaces.
// Hybrid filter: window is kept if AX confirms it OR it has a non-empty
// non-phantom title. Junk (popovers, default-sized placeholders) is dropped.
NSArray<WindowInfo *> *WindowsForPID(pid_t pid);

// Snapshot of a specific window. Primary path is SkyLight's
// CGSHWCaptureWindowList (HW-accelerated, works with Accessibility alone,
// including windows on other Spaces). If SkyLight yields nothing it falls
// back to the public CGWindowListCreateImage, which requires Screen
// Recording (TCC) — that's why onboarding requests it up front.
// `targetAspect` (width/height) is the display aspect ratio of the screen
// where the preview will be shown — the captured image is cropped to match.
NSImage *CaptureWindowThumbnail(CGWindowID wid, CGFloat targetAspect);

// Bring `windowID` of `pid` to the front (SkyLight + AX). Native apps and
// fallback when Chromium Window-menu focus fails. Chromium cross-Space
// focus is handled by BrowserTabsProvider.focusWindow.
void RaiseWindow(pid_t pid, CGWindowID windowID);

// Window action buttons (traffic-light analogues).
// All three rely on AX — for apps with lazy AX (Chrome/Electron) they may fail.
void CloseWindow(pid_t pid, CGWindowID windowID);
void MinimizeWindow(pid_t pid, CGWindowID windowID);
// Maximize = resize to current screen's visibleFrame (NOT fullscreen mode —
// menu bar and Dock stay visible).
void MaximizeWindow(pid_t pid, CGWindowID windowID);

// Polite quit of the whole app (sends Quit Apple Event — same as Cmd+Q).
void QuitApp(pid_t pid);

// Returns the Space ID this window lives on (0 if unknown). Logging helper
// — does NOT switch Spaces. Call from preview/click code paths to record
// which Space each clicked window belongs to.
uint64_t SpaceForWindow(CGWindowID windowID);

// Returns the currently active Space ID (0 if unknown).
uint64_t CurrentActiveSpace(void);

// Cache AX refs for windows on the active Space (close/minimize buttons).
// Off-Space Chromium windows are not enumerated here — use BrowserTabs focus.
void WarmAXWindowCacheForPID(pid_t pid);

// Drop all cached AX refs for `pid` (e.g. on app termination). Optional —
// stale refs self-evict via freshness check inside CopyAXWindowByID.
void InvalidateAXWindowCacheForPID(pid_t pid);
