// SettingsRowView.h — one toggle row in the settings panel.
#import <Cocoa/Cocoa.h>
#import "PreviewSettings.h"
#import "LauncherFeatures.h"

// One row in the settings panel. SF Symbol icon at the leading edge, a
// title + multiline description in the middle, and an NSSwitch on the
// trailing edge. The description label wraps freely; the row's height
// is implicit (driven by the description's intrinsic content size).
//
// A row represents either a dock-preview type or a launcher tool feature.
// The owning panel keeps the type/feature in its toggle closure; the row
// itself only carries display metadata plus an `isOnProvider` used to sync
// the switch with persisted defaults.
//
// `setBusy:` disables the switch and dims the row while a permission
// request is in flight, so the user can't toggle the same setting twice
// while we're still waiting for a TCC prompt.
@interface MPSettingsRowView : NSView

- (instancetype)initWithType:(MPPreviewType)type;
- (instancetype)initWithLauncherFeature:(MPLauncherFeatureType)feature;

- (void)setOn:(BOOL)on animated:(BOOL)animated;
- (void)setBusy:(BOOL)busy;

// Returns the persisted on/off state for the row's underlying setting.
// Used by the panel to re-sync switches when shown.
@property (nonatomic, copy) BOOL (^isOnProvider)(void);
@property (nonatomic, copy) void (^onToggle)(BOOL on);
@end
