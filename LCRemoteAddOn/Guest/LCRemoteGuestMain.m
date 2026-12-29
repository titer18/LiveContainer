//
//  LCRemoteGuestMain.m
//  LCRemoteGuest
//
//  Constructor for the guest-side dylib (put in Documents/Tweaks/global, or an app's tweak folder).
//  In the LiveProcess appex process (guest app running inside LiveContainer) it mirrors what the
//  remote-control branch compiled into LiveProcess/main.m:
//    1. redirect stdout/stderr to <appGroup>/LiveContainer/RemoteControl/guest-logs/<app>_<pid>.log
//    2. start the loopback sidecar HTTP server on 127.0.0.1:8850 (LCGuestSidecar.m, unchanged)
//
//  In the LiveContainer host process (TweakLoader also loads the global folder into the host) it
//  does nothing: the host identifies itself by having LiveContainerSwiftUI's LCUITweakHelper class.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <sys/time.h>
#import <unistd.h>

extern void LCGuestSidecarStart(void);

@interface NSUserDefaults (LCRemoteLC)
+ (NSDictionary *)guestAppInfo;
+ (BOOL)isLiveProcess;
+ (NSString *)lcAppGroupPath;
@end

static BOOL LCRemoteIsGuestProcess(void) {
    // Host LiveContainer app: LiveContainerSwiftUI.framework is loaded (LCUITweakHelper exists).
    if (NSClassFromString(@"LCUITweakHelper") != nil) {
        return NO;
    }
    // LiveProcess appex: LCBootstrap sets isLiveProcess = YES and fills guestAppInfo.
    if ([NSUserDefaults respondsToSelector:@selector(isLiveProcess)] && [NSUserDefaults isLiveProcess]) {
        return YES;
    }
    return [NSUserDefaults respondsToSelector:@selector(guestAppInfo)] && [NSUserDefaults guestAppInfo] != nil;
}

static NSURL *LCRemoteGroupURL(void) {
    // Guest (LiveProcess) process: containerURLForSecurityApplicationGroupIdentifier is hooked by
    // LiveContainer to a per-app redirect dir (.../Data/AppGroup/<group id>), so use the real
    // app-group path LiveContainer passed to the guest (same as NSUserDefaults.lcAppGroupPath).
    if ([NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]) {
        NSString *real = [NSUserDefaults lcAppGroupPath];
        if (real.length) return [NSURL fileURLWithPath:real isDirectory:YES];
    }
    return nil;
}

static void LCRemoteRedirectGuestLogs(void) {
    @try {
        NSURL *group = LCRemoteGroupURL();
        if (!group) return;
        NSString *dir = [[group.path stringByAppendingPathComponent:@"LiveContainer"]
                         stringByAppendingPathComponent:@"RemoteControl/guest-logs"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:nil error:nil];

        NSDictionary *info = [NSUserDefaults guestAppInfo];
        NSString *raw = [info[@"relativeBundlePath"] isKindOfClass:NSString.class] ? info[@"relativeBundlePath"] : nil;
        if (raw.length == 0) raw = [info[@"LCDataUUID"] isKindOfClass:NSString.class] ? info[@"LCDataUUID"] : nil;
        if (raw.length == 0) raw = @"unknown";
        NSCharacterSet *bad = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
        NSString *safe = [[raw componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
        if (safe.length == 0) safe = @"unknown";

        NSString *file = [dir stringByAppendingPathComponent:
                          [NSString stringWithFormat:@"%@_%d.log", safe, getpid()]];
        FILE *f = fopen(file.fileSystemRepresentation, "a");
        if (!f) return;
        setvbuf(f, NULL, _IONBF, 0);
        dup2(fileno(f), STDOUT_FILENO);
        dup2(fileno(f), STDERR_FILENO);

        time_t now = time(NULL);
        fprintf(f, "=== LiveProcess (tweak) start app=%s pid=%d %s", safe.UTF8String, getpid(), ctime(&now));
        fflush(f);
    } @catch (NSException *e) {
        // If the log directory is not writable, give up quietly instead of blocking startup
    }
}

__attribute__((constructor))
static void LCRemoteGuestConstructor(void) {
    @autoreleasepool {
        if (!LCRemoteIsGuestProcess()) {
            return;
        }
        LCRemoteRedirectGuestLogs();
        LCGuestSidecarStart();
    }
}
