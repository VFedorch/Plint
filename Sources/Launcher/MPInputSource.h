// MPInputSource.h — keyboard layout / input source switching while launcher is modal.
#pragma once

#import <Cocoa/Cocoa.h>

struct __CGEvent;
typedef struct __CGEvent *CGEventRef;

// Returns YES if the event is an input-source hotkey and the source was changed.
BOOL MPHandleInputSourceHotKey(NSEvent *event);
BOOL MPHandleInputSourceHotKeyCGEvent(CGEventRef cgEvent);
