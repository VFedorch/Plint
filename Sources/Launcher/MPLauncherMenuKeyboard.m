// MPLauncherMenuKeyboard.m
#import "MPLauncherMenuKeyboard.h"
#import "Foundation.h"
#import <Carbon/Carbon.h>
#import <objc/runtime.h>

static EventHandlerRef gHandlers[3];
static NSUInteger gHandlerCount;
static MPLauncherKeyHandler gCarbonHandler;

static OSStatus LauncherCarbonKeyHandler(EventHandlerCallRef __unused callRef,
                                         EventRef event,
                                         void *__unused userData) {
    if (!gCarbonHandler) return eventNotHandledErr;

    NSEvent *ev = [NSEvent eventWithEventRef:event];
    if (!ev) return eventNotHandledErr;
    if (ev.type != NSEventTypeKeyDown && ev.type != NSEventTypeFlagsChanged) {
        return eventNotHandledErr;
    }
    if (ev.type == NSEventTypeFlagsChanged) return eventNotHandledErr;


    __block BOOL consumed = NO;
    void (^work)(void) = ^{
        consumed = gCarbonHandler ? gCarbonHandler(ev) : NO;
    };
    if ([NSThread isMainThread]) {
        work();
    } else {
        dispatch_sync(dispatch_get_main_queue(), work);
    }
    return consumed ? noErr : eventNotHandledErr;
}

static void InstallOnTarget(EventTargetRef target) {
    if (!target || gHandlerCount >= sizeof(gHandlers) / sizeof(gHandlers[0])) return;

    EventTypeSpec types[] = {
        { kEventClassKeyboard, kEventRawKeyDown },
        { kEventClassKeyboard, kEventRawKeyRepeat },
    };
    EventHandlerRef h = NULL;
    OSStatus err = InstallEventHandler(target,
                                       LauncherCarbonKeyHandler,
                                       sizeof(types) / sizeof(types[0]),
                                       types,
                                       NULL,
                                       &h);
    if (err != noErr) {
        return;
    }
    gHandlers[gHandlerCount++] = h;
}

void MPLauncherMenuKeyboardInstall(MPLauncherKeyHandler handler) {
    MPLauncherMenuKeyboardRemove();
    gCarbonHandler = handler;

    InstallOnTarget(GetEventDispatcherTarget());
    InstallOnTarget(GetApplicationEventTarget());
}

void MPLauncherMenuKeyboardRemove(void) {
    if (gHandlerCount == 0 && !gCarbonHandler) return;

    for (NSUInteger i = 0; i < gHandlerCount; i++) {
        if (gHandlers[i]) RemoveEventHandler(gHandlers[i]);
        gHandlers[i] = NULL;
    }
    gHandlerCount = 0;
    gCarbonHandler = nil;
}

#pragma mark - NSApplication sendEvent swizzle

static BOOL gSendEventSwizzled = NO;
static BOOL gSendEventGate = NO;
static MPLauncherKeyHandler gSendEventHandler;

static void (*MPOrigSendEvent)(id, SEL, NSEvent *);

static void MPSendEventSwizzled(id self, SEL _cmd, NSEvent *event) {
    if (gSendEventGate && gSendEventHandler && event.type == NSEventTypeKeyDown) {
        if (gSendEventHandler(event)) return;
    }
    MPOrigSendEvent(self, _cmd, event);
}

void MPLauncherInputSwizzleSendEvent(BOOL enable, MPLauncherKeyHandler handler) {
    gSendEventGate = enable;
    gSendEventHandler = enable ? handler : nil;

    if (!gSendEventSwizzled) {
        Method m = class_getInstanceMethod([NSApplication class], @selector(sendEvent:));
        MPOrigSendEvent = (void (*)(id, SEL, NSEvent *))method_getImplementation(m);
        method_setImplementation(m, (IMP)MPSendEventSwizzled);
        gSendEventSwizzled = YES;
    }
}
