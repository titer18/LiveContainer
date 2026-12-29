//
//  LCRemoteAddOnMain.m
//  LCRemoteAddOn
//
//  Constructor executed when TweakLoader dlopens this dylib from Documents/Tweaks/UIAddOns.
//  The actual start (settings page registration, HTTP server if enabled) lives in Swift:
//  LCRemoteAddOnEntry.start() in LCRemoteSupport.swift.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCRemoteAddOn-Swift.h"

__attribute__((constructor))
static void LCRemoteAddOnConstructor(void) {
    @autoreleasepool {
        // Host process only: main bundle is LiveContainer.app. Guest/LiveProcess appex processes
        // and other extensions must never start the host HTTP server.
        NSBundle *main = NSBundle.mainBundle;
        if (![main.bundlePath.pathExtension isEqualToString:@"app"]) {
            return;
        }
        // The host loads LiveContainerSwiftUI.framework before TweakLoader; LCUITweakHelper is its class.
        if (NSClassFromString(@"LCUITweakHelper") == nil) {
            return;
        }
        // LCBootstrap dlopens us before UIApplication is fully up -> hop to the main queue.
        dispatch_async(dispatch_get_main_queue(), ^{
            [LCRemoteAddOnEntry start];
        });
    }
}
