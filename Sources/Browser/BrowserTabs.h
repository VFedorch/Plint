// BrowserTabs.h — query and control browser tabs via ScriptingBridge.
//
// Chromium-based browsers only (Chrome, Edge, Brave, Arc, Vivaldi, …).
// Requires Automation (Apple Events) per controlled bundle — system prompt
// on first use. Uses System Events for the Window menu (same TCC bucket).
#pragma once

#import <Cocoa/Cocoa.h>
#import "Windows.h"

@interface BrowserTab : NSObject
@property (nonatomic) NSInteger tabIndex;  // 1-based, AS convention
@property (nonatomic, copy) NSString *title;
@property (nonatomic) BOOL isActive;
@end

@interface BrowserWindow : NSObject
@property (nonatomic, copy) NSArray<BrowserTab *> *tabs;
@property (nonatomic) NSInteger sbWindowID;
@end

@interface BrowserTabsProvider : NSObject

+ (BOOL)isChromiumBrowser:(NSString *)bundleID;

+ (NSDictionary<NSNumber *, BrowserWindow *> *)
    windowMapForBundle:(NSString *)bundle
               windows:(NSArray<WindowInfo *> *)windows;

+ (BOOL)switchToTab:(NSInteger)tabIndex
           inWindow:(CGWindowID)windowID
             bundle:(NSString *)bundle
                pid:(pid_t)pid;

+ (BOOL)closeTab:(NSInteger)tabIndex
        inWindow:(CGWindowID)windowID
          bundle:(NSString *)bundle;

+ (BrowserWindow *)windowForSBID:(NSInteger)sbWindowID
                          bundle:(NSString *)bundle;

+ (void)newTabInWindow:(CGWindowID)windowID
                bundle:(NSString *)bundle
                   pid:(pid_t)pid;

// Bring a Chromium window forward, including across Spaces.
// Clicks the matching item in the browser's Window menu (Chrome's
// cross-Space path). Pass sbWindowID=0 to resolve from windowID.
// Cross-Space: Window menu first (Chrome switches Space); ISS only if menu fails.
+ (BOOL)focusWindow:(CGWindowID)windowID
           sbWindowID:(NSInteger)sbWindowID
             bundle:(NSString *)bundle
                pid:(pid_t)pid;

// Prime SB + System Events on a background queue (idempotent per bundle).
+ (void)warmAppleScriptBridgeForBundle:(NSString *)bundle;

// After programmatic Space switch, skip warm on NSWorkspaceActiveSpaceDidChange
// so async "count windows" does not steal Chrome focus from the menu click.
+ (void)suppressSpaceChangeWarmFor:(NSTimeInterval)seconds;
+ (BOOL)isSpaceChangeWarmSuppressed;

@end
