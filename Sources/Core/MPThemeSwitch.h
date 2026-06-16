// MPThemeSwitch.h — a theme-colored on/off toggle.
//
// Drop-in replacement for NSSwitch that always paints its ON track with the
// app's theme accent (MPColorAccent), regardless of window-key state. NSSwitch
// renders in a desaturated/inactive style when its host window isn't key —
// which is always the case for the launcher, since it lives inside an NSMenu
// modal-tracking loop. Drawing the toggle ourselves keeps it on-theme and
// behaving identically in the launcher, previews, and any non-key context.
#import <Cocoa/Cocoa.h>

@interface MPThemeSwitch : NSControl

// ON/OFF state. Mirrors NSSwitch's NSControlStateValueOn/Off via -state, but
// this convenience accessor is the primary API.
@property (nonatomic, getter=isOn) BOOL on;

- (void)setOn:(BOOL)on animated:(BOOL)animated;

@end
