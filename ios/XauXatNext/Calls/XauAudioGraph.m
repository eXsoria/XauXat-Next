#import "../../XauBridge.h"

// AVFAudio may raise an Objective-C exception during a hardware route
// transition. Do not copy exception information to logs or across the ABI.
BOOL XauTryAudioGraph(void (^operation)(void)) {
    @try {
        operation();
        return YES;
    } @catch (NSException *exception) {
        (void)exception;
        return NO;
    }
}
