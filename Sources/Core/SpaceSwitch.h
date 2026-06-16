// SpaceSwitch.h — MC-safe Space switching (ISS instant dock swipe).
#pragma once

#import "Foundation.h"

// ISS dock-swipe to target Space on the owning display.
// Does not use CGSManagedDisplaySetCurrentSpace. Requires Accessibility.
BOOL SwitchToSpaceID(uint64_t targetSpaceID);

// Activate an app with a window on target Space (WhichSpace-style).
// If preferredPID has a layer-0 window on that Space, activates it; otherwise
// the first matching app. Returns YES when active Space matches target.
BOOL ActivateAppOnSpaceID(uint64_t targetSpaceID, pid_t preferredPID);
