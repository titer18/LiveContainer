//
//  LCRemoteAddOn-Bridging.h
//  LCRemoteAddOn
//
//  Minimal declarations of the LiveContainer host symbols the Add-On calls at runtime.
//  They are exported by LiveContainerSwiftUI.framework / LiveContainerShared.framework, which are
//  already loaded in the host process before TweakLoader dlopens this dylib. We declare them here
//  instead of linking LiveContainerSwiftUI's Swift module (internal Swift types are not exported).
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// ---- LCAppInfo (LiveContainerSwiftUI/Models/LCAppInfo.h, subset) -------------------------------

typedef NS_ENUM(NSInteger, MultitaskSpecified) {
    MultitaskSpecifiedDefault = 0,
    MultitaskSpecifiedNo = 1,
    MultitaskSpecifiedYes = 2,
};

@interface LCAppInfo : NSObject
@property NSString* relativeBundlePath;
@property bool isShared;
@property bool isJITNeeded;
@property bool classicMode;
@property (nonatomic, readonly) NSUInteger defaultClassicMode;
@property bool isLocked;
@property bool isHidden;
@property bool dontLoadTweakLoader;
@property bool dontInjectTweakLoader;
@property MultitaskSpecified multitaskSpecified;
@property NSString* dataUUID;
@property NSString* tweakFolder;
@property NSArray<NSDictionary*>* containerInfo;
@property bool spoofSDKVersion;
@property NSDate* lastLaunched;
@property NSDate* installationDate;
- (NSMutableDictionary*)info;
- (NSString*)displayName;
- (NSString*)bundlePath;
- (NSString*)bundleIdentifier;
- (NSString*)version;
- (instancetype)initWithBundlePath:(NSString*)bundlePath;
- (void)save;
- (void)patchExecAndSignIfNeedWithCompletionHandler:(void(^)(bool success, NSString* errorInfo))completionHandler progressHandler:(void(^)(NSProgress* progress))progressHandler forceSign:(BOOL)forceSign;
@end

// ---- LCUtils (LiveContainerSwiftUI/Utilities/LCUtils.m, ObjC part) --------------------------------

@interface LCUtils : NSObject
+ (void)launchMultitaskGuestApp:(NSString *)displayName completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));
+ (NSData *)certificateData;
@end

// ---- SecuritySigner (LiveContainerSwiftUI/codesign/CodeSigner.h) ---------------------------------

@interface SecuritySigner : NSObject
+ (NSProgress *)signWithFileURLs:(NSArray<NSURL *> *)fileURLs key:(nullable NSData *)key pass:(nullable NSString *)pass completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
@end

// ---- LCRemoteSignSupport.m (kernel signature validity check, same as LCMachOUtils checkCodeSignature)

extern bool LCRemoteCheckCodeSignature(const char *path);

// ---- LCMachOUtils (LiveContainerShared.framework): fat-binary arm64e slice fixup used by signTweaks

extern void LCPatchAppBundleFixupARM64eSlice(NSURL *bundleURL);

// ---- LCSharedUtils (LiveContainerShared.framework) ------------------------------------------------

@interface LCSharedUtils : NSObject
+ (NSString *)appGroupID;
+ (NSURL *)appGroupPath;
+ (NSString *)certificatePassword;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
@end

// ---- LCUITweakHelper (LiveContainerSwiftUI/Utilities/LCUITweakHelper.h, subset) -------------------

typedef UIViewController * _Nonnull (^LCUISettingsPageBuilder)(void);

@interface LCUITweakHelper : NSObject
+ (void)registerSettingsPage:(LCUISettingsPageBuilder)builder;
@end

// ---- archive helper (LiveContainerSwiftUI/Utilities/unarchive.h) ----------------------------------

extern int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress);

// ---- multitask window controllers (LiveContainerSwiftUI/MultitaskSupport/*.h, subset) ------------

@interface UIMutableApplicationSceneSettings : NSObject
@property (nonatomic, assign, readwrite) UIEdgeInsets peripheryInsets;
@property (nonatomic, assign, readwrite) UIEdgeInsets safeAreaInsetsPortrait;
@end

API_AVAILABLE(ios(16.0))
@interface AppSceneViewController : UIViewController
@property(nonatomic) NSString* bundleId;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) BOOL isAppRunning;
@property(nonatomic) CGFloat scaleRatio;
@property(nonatomic) UIView* contentView;
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
- (void)terminate;
- (BOOL)usesHostingControllerAPI;
@end

API_AVAILABLE(ios(16.0))
@interface DecoratedAppSceneViewController : UIViewController
@property(nonatomic) AppSceneViewController* appSceneVC;
@property(nonatomic) UIStackView *view;
@property(nonatomic) UINavigationBar *navigationBar;
@property(nonatomic) UINavigationItem *navigationItem;
@property(nonatomic) UIView *resizeHandle;
@property(nonatomic) UIView* contentView;
@property(nonatomic) BOOL isMaximized;
@property(nonatomic) CGFloat scaleRatio;
- (void)minimizeWindowPiP;
- (void)unminimizeWindowPiP;
- (void)updateVerticalConstraints;
@end

