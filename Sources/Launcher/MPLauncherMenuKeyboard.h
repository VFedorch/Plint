// MPLauncherMenuKeyboard.h — keyboard hooks while launcher NSMenu is modal.
#pragma once

#import <Cocoa/Cocoa.h>

typedef BOOL (^MPLauncherKeyHandler)(NSEvent *event);

void MPLauncherMenuKeyboardInstall(MPLauncherKeyHandler handler);
void MPLauncherMenuKeyboardRemove(void);

void MPLauncherInputSwizzleSendEvent(BOOL enable, MPLauncherKeyHandler handler);
