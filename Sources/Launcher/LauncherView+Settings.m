// LauncherView+Settings.m — the settings panel (dock previews + launcher
// tools toggles) and the chrome state machine that swaps the right pane
// between apps / tool / settings.
#import "LauncherView_Internal.h"
#import "PreviewSettings.h"
#import "LauncherFeatures.h"
@import QuartzCore;

@implementation LauncherView (Settings)

// Append a non-interactive uppercase section divider to the settings stack.
- (void)_appendSettingsSectionHeader:(NSString *)title {
    MPSectionHeader *hdr = [[MPSectionHeader alloc] init];
    hdr.titleText = title;
    [_settingsStack addArrangedSubview:hdr];
    [hdr.widthAnchor constraintEqualToAnchor:_settingsStack.widthAnchor].active = YES;
}

// Build the rows once — feature metadata is static, so a single build keeps
// the toggles in sync with the underlying defaults via setOn:animated:NO
// every time the panel is shown. Two sections: dock-hover previews and
// launcher tools.
- (void)_buildSettingsRowsIfNeeded {
    if (_settingsRows.count > 0) return;
    _settingsRows = [NSMutableArray array];

    // Intro label — explains the permission-at-toggle behaviour.
    NSTextField *header = [NSTextField wrappingLabelWithString:
        @"Turn on the extras you want. Each one requests any permission it "
        @"needs the moment you enable it — and stops using it when you turn "
        @"it off."];
    header.font = [NSFont systemFontOfSize:11];
    header.textColor = [NSColor secondaryLabelColor];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.selectable = NO;
    [_settingsStack addArrangedSubview:header];
    [header.widthAnchor constraintEqualToAnchor:_settingsStack.widthAnchor
                                       constant:-16].active = YES;

    __weak typeof(self) weakSelf = self;

    // ── Section: Dock previews ──────────────────────────────────────────
    [self _appendSettingsSectionHeader:@"Dock Previews"];
    for (NSInteger i = 0; i < MPPreviewTypeCount; i++) {
        MPPreviewType type = (MPPreviewType)i;
        MPSettingsRowView *row = [[MPSettingsRowView alloc] initWithType:type];
        row.isOnProvider = ^BOOL{ return MPPreviewTypeIsEnabled(type); };
        [row setOn:MPPreviewTypeIsEnabled(type) animated:NO];
        __weak MPSettingsRowView *weakRow = row;
        row.onToggle = ^(BOOL on) {
            __strong typeof(weakSelf) self2 = weakSelf;
            MPSettingsRowView *strongRow = weakRow;
            if (!self2 || !strongRow) return;
            [self2 _handlePreviewToggle:strongRow type:type wantOn:on];
        };
        [_settingsStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_settingsStack.widthAnchor].active = YES;
        [_settingsRows addObject:row];
    }

    // ── Section: Launcher tools ─────────────────────────────────────────
    [self _appendSettingsSectionHeader:@"Launcher Tools"];
    for (NSInteger i = 0; i < MPLauncherFeatureCount; i++) {
        MPLauncherFeatureType feature = (MPLauncherFeatureType)i;
        MPSettingsRowView *row = [[MPSettingsRowView alloc] initWithLauncherFeature:feature];
        row.isOnProvider = ^BOOL{ return MPLauncherFeatureIsEnabled(feature); };
        [row setOn:MPLauncherFeatureIsEnabled(feature) animated:NO];
        __weak MPSettingsRowView *weakRow = row;
        row.onToggle = ^(BOOL on) {
            __strong typeof(weakSelf) self2 = weakSelf;
            MPSettingsRowView *strongRow = weakRow;
            if (!self2 || !strongRow) return;
            [self2 _handleFeatureToggle:strongRow feature:feature wantOn:on];
        };
        [_settingsStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_settingsStack.widthAnchor].active = YES;
        [_settingsRows addObject:row];
    }
}

// Sync visible switch state with persisted defaults — picks up changes
// made while the panel was hidden (revert-on-deny path).
- (void)_refreshSettingsRows {
    for (MPSettingsRowView *row in _settingsRows) {
        if (row.isOnProvider) [row setOn:row.isOnProvider() animated:NO];
    }
}

- (void)_toggleSettingsMode {
    _settingsMode = !_settingsMode;
    if (_settingsMode) [self _buildSettingsRowsIfNeeded];
    [self _refreshSettingsRows];
    [self _applySettingsModeChrome];
}

- (void)_exitSettingsMode {
    if (!_settingsMode) return;
    _settingsMode = NO;
    [self _applySettingsModeChrome];
}

- (void)_applySettingsModeChrome {
    BOOL settingsOn  = _settingsMode;
    MPSidebarKind kind = _sidebarSelection.kind;
    BOOL clipboardOn   = !settingsOn && (kind == MPSidebarKindClipboard);
    BOOL appAnalyzerOn = !settingsOn && (kind == MPSidebarKindAppAnalyzer);
    BOOL terminalOn    = !settingsOn && (kind == MPSidebarKindTerminal);
    BOOL snippetsOn    = !settingsOn && (kind == MPSidebarKindSnippets);
    BOOL toolPane      = clipboardOn || appAnalyzerOn || terminalOn || snippetsOn;
    // The apps grid/list is the default pane; any of the dedicated panes
    // (settings / clipboard / app analyzer / terminal / snippets) takes over
    // the right side.
    BOOL appsOn = !settingsOn && !toolPane;

    _scrollView.hidden       = !appsOn;
    _settingsScroll.hidden    = !settingsOn;
    _clipboardScroll.hidden   = !clipboardOn;
    _appAnalyzerScroll.hidden = !appAnalyzerOn;
    _terminalScroll.hidden    = !terminalOn;
    _snippetToolbar.hidden    = !snippetsOn;
    // Leaving the snippets pane closes the category list.
    if (!snippetsOn) {
        [_snippetCategoryPopup close];
    }
    _snippetScroll.hidden     = !snippetsOn;
    _settingsButton.isSelected = settingsOn;

    // Single source of truth for sort/view/category visibility — handles
    // settings, tool panes, Favorites and All Apps uniformly.
    [self _updateChromeVisibility];
}

// User flipped a dock-preview switch. For OFF: persist immediately and
// release whatever the feature held. For ON: persist optimistically, kick
// off the permission request, and revert if denied. `row.busy` blocks
// rapid double-toggles while the prompt is up.
- (void)_handlePreviewToggle:(MPSettingsRowView *)row
                        type:(MPPreviewType)type
                      wantOn:(BOOL)wantOn {
    if (!wantOn) {
        MPPreviewTypeSetEnabled(type, NO);
        MPPreviewRevokeOnDisable(type);
        return;
    }
    if (!MPPreviewTypeNeedsPermission(type)) {
        MPPreviewTypeSetEnabled(type, YES);
        return;
    }

    [row setBusy:YES];
    __weak typeof(self) weakSelf = self;
    __weak MPSettingsRowView *weakRow = row;
    NSString *displayName = MPPreviewTypeDisplayName(type);
    MPPreviewRequestPermission(type, ^(BOOL granted, NSString *reason) {
        __strong typeof(weakSelf) self2 = weakSelf;
        MPSettingsRowView *strongRow = weakRow;
        if (!self2 || !strongRow) return;
        [strongRow setBusy:NO];
        if (granted) {
            MPPreviewTypeSetEnabled(type, YES);
            return;
        }
        // Denied → revert switch and explain why. Persist OFF so a later
        // run doesn't silently flip back on.
        MPPreviewTypeSetEnabled(type, NO);
        [strongRow setOn:NO animated:YES];
        [self2 _showPermissionDeniedAlertWithTitle:
            [NSString stringWithFormat:@"%@ needs additional permission", displayName]
                                            reason:reason];
    });
}

// User flipped a launcher-tool switch.
//
// OFF: persist + stop background work immediately.
// ON without permission (Clipboard / Terminal): persist + start.
// ON with permission (App Analyzer): request the consent now, enabling only
//   if granted; on denial revert the switch and explain — mirrors the
//   dock-preview toggle flow so the prompt always appears at toggle time.
- (void)_handleFeatureToggle:(MPSettingsRowView *)row
                     feature:(MPLauncherFeatureType)feature
                      wantOn:(BOOL)wantOn {
    if (!wantOn) {
        MPLauncherFeatureSetEnabled(feature, NO);
        MPLauncherFeatureStop(feature);
        [self _rebuildSidebar];
        [self _applySettingsModeChrome];
        return;
    }

    if (!MPLauncherFeatureNeedsPermission(feature)) {
        MPLauncherFeatureSetEnabled(feature, YES);
        MPLauncherFeatureStart(feature);
        [self _rebuildSidebar];
        [self _applySettingsModeChrome];
        return;
    }

    [row setBusy:YES];
    __weak typeof(self) weakSelf = self;
    __weak MPSettingsRowView *weakRow = row;
    NSString *displayName = MPLauncherFeatureDisplayName(feature);
    MPLauncherFeatureRequestPermission(feature, ^(BOOL granted, NSString *reason) {
        __strong typeof(weakSelf) self2 = weakSelf;
        MPSettingsRowView *strongRow = weakRow;
        if (!self2) return;
        [strongRow setBusy:NO];
        if (granted) {
            MPLauncherFeatureSetEnabled(feature, YES);
            MPLauncherFeatureStart(feature);
        } else {
            MPLauncherFeatureSetEnabled(feature, NO);
            [strongRow setOn:NO animated:YES];
            [self2 _showPermissionDeniedAlertWithTitle:
                [NSString stringWithFormat:@"%@ needs additional permission", displayName]
                                                reason:reason];
        }
        [self2 _rebuildSidebar];
        [self2 _applySettingsModeChrome];
    });
}

- (void)_showPermissionDeniedAlertWithTitle:(NSString *)title
                                     reason:(NSString *)reason {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title ?: @"Additional permission required";
    alert.informativeText = reason ?: @"The required permission was denied.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
