// Entry point — bootstrap NSApplication, HoverController and the launcher
// reopen hook.

#import "Core/Foundation.h"
#import "Core/Dock.h"
#import "Core/Preview.h"
#import "Core/PreviewSettings.h"
#import "Media/MediaHelperClient.h"
#import "Launcher/AppCatalog.h"
#import "Launcher/LauncherFeatures.h"
#import "Snippets/SnippetStore.h"
#import <unistd.h>

// Build a minimal NSMenu hierarchy so AppKit knows how to dispatch standard
// keyboard shortcuts inside text controls. Without a main menu, ⌘C/⌘V/⌘X/⌘Z
// and friends have no item to forward through the responder chain, so they
// silently do nothing in any NSTextField / NSTextView the app shows.
//
// Plint is a dock-icon utility with no real menu UI, but a hidden Edit menu
// is enough — AppKit reads the keyEquivalents off these items and routes
// them to the first responder (the field editor / NSTextView).
static void InstallMinimalMainMenu(NSApplication *app) {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    // App menu — needs at least the standard "Quit" so ⌘Q works.
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"Quit Plint"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    appItem.submenu = appMenu;
    [mainMenu addItem:appItem];

    // Edit menu — the actual reason we install a menu at all. Stock
    // selectors AppKit's text system already knows how to handle.
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Undo"
                        action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:@"Redo"
                                           action:@selector(redo:) keyEquivalent:@"z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut"
                        action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy"
                        action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste"
                        action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All"
                        action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    editItem.title = @"Edit";
    editItem.submenu = editMenu;
    [mainMenu addItem:editItem];

    app.mainMenu = mainMenu;
}

// AppDelegate:
//   • Terminates the perl helper cleanly on app quit.
//   • Catches Dock-icon clicks (applicationShouldHandleReopen:) and opens
//     the launcher panel anchored to our own icon.
@interface MPAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, weak) HoverController *hover;
@end
@implementation MPAppDelegate

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [[MediaHelperClient sharedClient] shutdown];
}

// Fires when the user clicks our Dock icon while the app is already
// running (no visible windows). Show the launcher and return NO so
// AppKit doesn't try to materialise some default window for us.
- (BOOL)applicationShouldHandleReopen:(NSApplication *__unused)sender
                    hasVisibleWindows:(BOOL)flag {
    [self.hover showLauncher];
    return NO;
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *nsApp = [NSApplication sharedApplication];
        // Regular policy — gives us a Dock icon. Clicking it routes through
        // applicationShouldHandleReopen: → opens the launcher panel. Set
        // before the onboarding alert so it shows as a focused app window.
        [nsApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        // Standard ⌘C/⌘V/⌘X/⌘A/⌘Z don't route through the responder chain
        // unless there's a main menu with the matching action selectors —
        // see InstallMinimalMainMenu.
        InstallMinimalMainMenu(nsApp);

        // Ensure snippets.json exists from app startup onward. If the file is
        // already there we do nothing; if missing we create it as an empty
        // array.
        MPSnippetsEnsureFileExists();

        // Base permission gate: window previews + window management need
        // Accessibility. Minimal onboarding asks for it now; everything else
        // (Automation, file access, launcher tools) is requested per-feature
        // when the user turns it on in Settings.
        if (!MPEnsureAccessibilityWithOnboarding()) {
            return 0;
        }

        pid_t dockPID = FindDockPID();
        if (dockPID == -1) {
            return 1;
        }

        // Restore file-access bookmarks before any hover logic tries to read
        // protected paths (Outlook Group Container). Must happen once per launch.
        MPPreviewSettingsRestoreBookmarks();

        // Start the Spotlight scan early so the first launcher open is instant.
        [[AppCatalog sharedCatalog] startScan];

        // In-memory clipboard history is opt-in — the monitor starts only when
        // the Clipboard launcher tool is enabled (see MPLauncherFeatureStart).
        if (MPLauncherFeatureIsEnabled(MPLauncherFeatureClipboard)) {
            MPLauncherFeatureStart(MPLauncherFeatureClipboard);
        }

        DockMonitor *monitor = [[DockMonitor alloc] initWithDockPID:dockPID];

        HoverController *hover = [[HoverController alloc] initWithDockMonitor:monitor];
        [hover start];

        MPAppDelegate *delegate = [[MPAppDelegate alloc] init];
        delegate.hover = hover;
        nsApp.delegate = delegate;

        [nsApp run];
    }
    return 0;
}
