#pragma once

#import "../lab/mobile/XauChat.h"

#ifdef __OBJC__
#import <Foundation/Foundation.h>

FOUNDATION_EXPORT BOOL XauTryAudioGraph(void (^ _Nonnull operation)(void));
#endif
