// LauncherFeatures.h — user-controlled on/off switches for the optional
// launcher tools (Clipboard history, Terminal history, App Analyzer).
//
// These mirror the preview-type toggles in PreviewSettings, but for the
// launcher's sidebar tools instead of dock-hover previews. Clipboard and
// Terminal read user-readable data (general pasteboard, shell history
// files) and need no TCC permission. App Analyzer scans other apps' sandbox
// containers to size them, which triggers the "access data from other apps"
// (kTCCServiceSystemPolicyAppData) consent — so it requests that permission
// once, at the moment its toggle is switched on. They are opt-in so the
// default launcher stays minimal (Favorites + All Applications + Settings)
// and so background work (the clipboard poll timer) only runs when wanted.
//
// Settings are persisted in NSUserDefaults under the
// `MPLauncher.Feature.<Name>` keys. Default: every tool is OFF on first
// launch — the user opts in from the Settings panel.
#pragma once

#import <Cocoa/Cocoa.h>

// Called on the main thread when an async permission request finishes.
// `granted` is the best-effort result; `reason` is a user-facing message
// when denied (nil on success).
typedef void (^MPLauncherFeaturePermissionCompletion)(BOOL granted, NSString *reason);

typedef NS_ENUM(NSInteger, MPLauncherFeatureType) {
    MPLauncherFeatureClipboard  = 0,
    MPLauncherFeatureTerminal   = 1,
    MPLauncherFeatureAppAnalyzer = 2,
    MPLauncherFeatureSnippets   = 3,
};

extern const NSInteger MPLauncherFeatureCount;

// Persisted accessors. Read returns the stored value (default NO when the
// key is absent).
BOOL MPLauncherFeatureIsEnabled(MPLauncherFeatureType type);
void MPLauncherFeatureSetEnabled(MPLauncherFeatureType type, BOOL enabled);

// Display metadata used by the Settings panel rows.
NSString *MPLauncherFeatureDisplayName(MPLauncherFeatureType type);
NSString *MPLauncherFeatureDescription(MPLauncherFeatureType type);
NSString *MPLauncherFeatureSymbolName(MPLauncherFeatureType type);

// YES when turning this tool on triggers a TCC consent. Currently only
// App Analyzer (kTCCServiceSystemPolicyAppData — "access data from other
// apps"). Clipboard and Terminal return NO.
BOOL MPLauncherFeatureNeedsPermission(MPLauncherFeatureType type);

// Request the permission this tool needs, prompting now. Runs the probe off
// the main thread and calls `completion` back on the main thread. For tools
// that need no permission, completes immediately with granted = YES. App
// Analyzer touches one sandbox container to surface the single system
// consent dialog; once allowed, the grant persists and later launches don't
// re-prompt.
void MPLauncherFeatureRequestPermission(MPLauncherFeatureType type,
                                        MPLauncherFeaturePermissionCompletion completion);

// Start/stop the background work a feature needs while enabled. Clipboard
// starts/stops the pasteboard poll timer; Terminal and Uninstall read on
// demand when their pane opens, so these are no-ops for them. Both calls
// are idempotent and safe to call regardless of current state.
void MPLauncherFeatureStart(MPLauncherFeatureType type);
void MPLauncherFeatureStop(MPLauncherFeatureType type);
