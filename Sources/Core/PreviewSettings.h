// PreviewSettings.h — user-controlled on/off switches for the specialty
// preview types (browser tabs, media controls, system monitor, Outlook
// calendar, Docker containers). Window thumbnails are not toggleable —
// they are the always-on default.
//
// Settings are persisted in NSUserDefaults under the `MPPreview.<Type>`
// keys. Defaults: every specialty preview is OFF on first launch — the
// user must explicitly opt in. Permissions for the types that need them
// (browser tabs and media controls go through Apple Events / Automation
// TCC) are requested at toggle-on time, not lazily on hover.
#pragma once

#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, MPPreviewType) {
    MPPreviewTypeBrowserTabs   = 0,
    MPPreviewTypeMediaControls = 1,
    MPPreviewTypeSystemMonitor = 2,
    MPPreviewTypeOutlook       = 3,
    MPPreviewTypeDocker        = 4,
};

extern const NSInteger MPPreviewTypeCount;

// Persisted accessors. Read returns the stored value (default NO when
// the key is absent — see file header).
BOOL MPPreviewTypeIsEnabled(MPPreviewType type);
void MPPreviewTypeSetEnabled(MPPreviewType type, BOOL enabled);

// Display metadata used by the launcher's settings panel.
NSString *MPPreviewTypeDisplayName(MPPreviewType type);
NSString *MPPreviewTypeDescription(MPPreviewType type);
NSString *MPPreviewTypeSymbolName(MPPreviewType type);

// YES when enabling this preview type triggers a TCC prompt (Apple
// Events / Automation, or file access). Currently: BrowserTabs,
// MediaControls, Outlook.
BOOL MPPreviewTypeNeedsPermission(MPPreviewType type);

// Release whatever resources/permissions this preview type holds when the
// user turns it OFF. macOS does not allow revoking TCC grants
// programmatically, so this only drops what Plint itself controls — e.g.
// the Outlook security-scoped bookmark (stops accessing + removes the
// stored bookmark). No-op for types that hold nothing. Safe to call for
// any type.
void MPPreviewRevokeOnDisable(MPPreviewType type);

// Call once at app startup. Resolves any previously-stored security-
// scoped bookmarks so file-access permissions remain active for the
// current process without re-prompting the user.
void MPPreviewSettingsRestoreBookmarks(void);

// Asynchronously request whatever permissions the preview type needs
// (e.g. Automation prompts for each running Chromium browser, or each
// running media player). Calls `completion` on the main queue.
//
// `granted` is YES when the user accepted every relevant prompt (or
// no relevant target was running, so no prompt fired). NO when the
// user rejected at least one. `errorMessage` is non-nil when granted
// is NO and contains a human-readable reason for the launcher to show.
typedef void (^MPPreviewPermissionCompletion)(BOOL granted, NSString *errorMessage);
void MPPreviewRequestPermission(MPPreviewType type,
                                MPPreviewPermissionCompletion completion);
