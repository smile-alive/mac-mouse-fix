//
// --------------------------------------------------------------------------
// KeyCaptureMode.m
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Created by Noah Nuebling in 2022
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

#import "KeyCaptureMode.h"
#import <Cocoa/Cocoa.h>
#import "ModificationUtility.h"
#import "MFMessagePort.h"
#import "Logging.h"
#import "SharedUtility.h"
#import "Threads.h"
#import "MFEventTap.h"

#define kListenerID @"KeyCaptureMode"

@implementation KeyCaptureMode

/// Explanation for this class:
///  When the user records keyboard shortcuts in the mainApp we wanted to use eventTaps for that. I think otherwise certain keys weren't captured. Not sure though. The helper already has permissions to use eventTaps so the mainApp delegates the capturing to the helper.

/// A lone modifier key (e.g. just Command) is captured when it's released without any other key having been pressed in between.
///     Otherwise pressing Command as part of Command-C would be captured as soon as Command goes down.
static CGKeyCode _soloModifierKeyCode = USHRT_MAX;
static CGEventFlags _soloModifierFlags = 0;

+ (void)enable {
    assertRunLoop(IOThread.runLoop);

    DDLogInfo("Enabling keyCaptureMode");

    _soloModifierKeyCode = USHRT_MAX;

    static dispatch_once_t onceToken; dispatch_once(&onceToken, ^{
        [MFEventTap registerListener: kListenerID forEvents: (kMFEventType_KeyPress | kMFEventType_KeyboardModifier) callback: keyCaptureModeCallback];
    });
    [MFEventTap enable: true forListener: kListenerID];
}

+ (void)disable {
    assertRunLoop(IOThread.runLoop);
    [MFEventTap enable: false forListener: kListenerID];
}

void keyCaptureModeCallback(MFEventType eventType, CGEventRef *eventPtr) {
    assertRunLoop(IOThread.runLoop);

    CGEventRef event = *eventPtr;
    CGEventType type = CGEventGetType(event);

    CGEventFlags flags  = CGEventGetFlags(event);
    
    NSDictionary *payload;

    if (type == kCGEventFlagsChanged) {

        CGKeyCode keyCode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        CGEventFlags modFlag = MFModifierFlagForKeyCode(keyCode);
        CGEventFlags heldMods = flags & (kCGEventFlagMaskCommand | kCGEventFlagMaskShift | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl);

        if (modFlag != 0 && (flags & modFlag)) {
            /// Modifier went down – remember it if it's the only one held
            if (heldMods == modFlag) {
                _soloModifierKeyCode = keyCode;
                _soloModifierFlags = flags;
            } else {
                _soloModifierKeyCode = USHRT_MAX;
            }
        } else if (modFlag != 0 && keyCode == _soloModifierKeyCode && heldMods == 0) {
            /// Remembered modifier was released on its own -> capture it
            payload = @{
                @"keyCode": @(keyCode),
                @"flags": @(_soloModifierFlags), /// Includes the modifier's own flag, like a real flagsChanged keyDown event
            };
            [MFMessagePort sendMessage:@"keyCaptureModeFeedback" withPayload:payload waitForReply:NO];
            [KeyCaptureMode disable];
            _soloModifierKeyCode = USHRT_MAX;
        } else {
            _soloModifierKeyCode = USHRT_MAX;
        }

        return; /// Don't set `*eventPtr = NULL` – other `kMFEventType_KeyboardModifier` listeners (Modifiers.m) receive the same pointer. (Also lets the mainApp preview the held modifiers)

    } else if (type == kCGEventKeyDown) {

        _soloModifierKeyCode = USHRT_MAX;

        CGKeyCode keyCode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);

        if (keyCaptureModePayloadIsValidWithKeyCode(keyCode, flags)) {
            
            payload = @{
                @"keyCode": @(keyCode),
                @"flags": @(flags),
            };
            
            [MFMessagePort sendMessage: @"keyCaptureModeFeedback" withPayload: payload waitForReply: NO];
            [KeyCaptureMode disable];
        }
        
    } else if (type == NX_SYSDEFINED) {
        
        NSEvent *e = [NSEvent eventWithCGEvent:event];
        
        MFSystemDefinedEventType type = (MFSystemDefinedEventType)(e.data1 >> 16);
        
        if (keyCaptureModePayloadIsValidWithEvent(e, flags, type)) {
            
            DDLogDebug("Capturing system event with data1: %ld, data2: %ld", e.data1, e.data2);
            
            payload = @{
                @"systemEventType": @(type),
                @"flags": @(flags),
            };
            
            [MFMessagePort sendMessage: @"keyCaptureModeFeedbackWithSystemEvent" withPayload: payload waitForReply: NO];
            [KeyCaptureMode disable];
        }
        
    }
    
    *eventPtr = NULL;
}
static bool keyCaptureModePayloadIsValidWithKeyCode(CGKeyCode keyCode, CGEventFlags flags) {
    return true; /// keyCode 0 is 'A'
}

static bool keyCaptureModePayloadIsValidWithEvent(NSEvent *e, CGEventFlags flags, MFSystemDefinedEventType type) {

    BOOL isSub8 = (e.subtype == 8); /// 8 -> Maybe `NX_SUBTYPE_AUX_CONTROL_BUTTONS` says Opus 5.5
    BOOL isKeyDown = (e.data1 & kMFSystemDefinedEventPressedMask) == 0;
    BOOL secondDataIsNil = e.data2 == -1; /// The power key up event has both data fields be 0
    BOOL typeIsBlackListed = type == NX_KEYTYPE_CAPS_LOCK;
    
    BOOL isValid = isSub8 && isKeyDown && secondDataIsNil && !typeIsBlackListed;
    
    if (!isValid) {
        DDLogDebug("KeyCaptureMode received systemDefinedEvent but it is not valid – isSubtype8: %d, isKeyDown: %d, secondDataIsNil: %d, typeIsBlackListed: %d – event: %@, flags: %llu, type: %d", isSub8, isKeyDown, secondDataIsNil, typeIsBlackListed, e, flags, type);
    }
    
    return isValid;
}

@end
