#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const YTMACEYouTubeIdentifier = @"com.google.ios.youtubemusic";
static NSString * const YTMACEYouTubeName = @"YouTube Music";

static IMP OriginalBundleWithIdentifier;
static IMP OriginalBundleIdentifier;
static IMP OriginalInfoDictionary;
static IMP OriginalInfoValue;
static IMP OriginalSSOSetTemporary;
static IMP OriginalSSOConfigurationInit;
static IMP OriginalGroupContainerURL;
static IMP OriginalApplicationSetDelegate;

static BOOL YTMACEIsSideloaded(void) {
    NSURL *receiptURL = NSBundle.mainBundle.appStoreReceiptURL;
    NSString *path = receiptURL.path;
    return path.length == 0 ||
        ![NSFileManager.defaultManager fileExistsAtPath:path];
}

static NSString *YTMACECurrentAccessGroup(void) {
    static NSString *accessGroup;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccount: @"YTMACEDummyItem",
            (__bridge id)kSecAttrService: @"YTMACEDummyService",
            (__bridge id)kSecReturnAttributes: @YES
        };
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching(
            (__bridge CFDictionaryRef)query,
            &result
        );
        if (status == errSecItemNotFound) {
            status = SecItemAdd((__bridge CFDictionaryRef)query, &result);
        }
        if (status == errSecDuplicateItem) {
            status = SecItemCopyMatching(
                (__bridge CFDictionaryRef)query,
                &result
            );
        }
        if (status == errSecSuccess && result != NULL) {
            NSDictionary *attributes = CFBridgingRelease(result);
            id value = attributes[(__bridge id)kSecAttrAccessGroup];
            if ([value isKindOfClass:NSString.class]) {
                accessGroup = [value copy];
            }
        } else if (result != NULL) {
            CFRelease(result);
        }
    });
    return accessGroup;
}

static NSString *YTMACEAccessGroup(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return YTMACECurrentAccessGroup();
}

static NSBundle *YTMACEBundleWithIdentifier(id receiver,
                                            SEL selector,
                                            NSString *identifier) {
    if ([identifier isEqualToString:YTMACEYouTubeIdentifier]) {
        return NSBundle.mainBundle;
    }
    return OriginalBundleWithIdentifier == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalBundleWithIdentifier)(
            receiver, selector, identifier
        );
}

static NSString *YTMACEBundleIdentifier(NSBundle *receiver, SEL selector) {
    if (receiver == NSBundle.mainBundle) {
        return YTMACEYouTubeIdentifier;
    }
    return OriginalBundleIdentifier == NULL
        ? nil
        : ((id (*)(id, SEL))OriginalBundleIdentifier)(receiver, selector);
}

static NSDictionary *YTMACEInfoDictionary(NSBundle *receiver, SEL selector) {
    NSDictionary *info = OriginalInfoDictionary == NULL
        ? nil
        : ((id (*)(id, SEL))OriginalInfoDictionary)(receiver, selector);
    if (receiver != NSBundle.mainBundle || info == nil) {
        return info;
    }
    NSMutableDictionary *updated = [info mutableCopy];
    updated[@"CFBundleIdentifier"] = YTMACEYouTubeIdentifier;
    updated[@"CFBundleDisplayName"] = YTMACEYouTubeName;
    updated[@"CFBundleName"] = YTMACEYouTubeName;
    return [updated copy];
}

static id YTMACEInfoValue(NSBundle *receiver,
                          SEL selector,
                          NSString *key) {
    if (receiver == NSBundle.mainBundle) {
        if ([key isEqualToString:@"CFBundleIdentifier"]) {
            return YTMACEYouTubeIdentifier;
        }
        if ([key isEqualToString:@"CFBundleDisplayName"] ||
            [key isEqualToString:@"CFBundleName"]) {
            return YTMACEYouTubeName;
        }
    }
    return OriginalInfoValue == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalInfoValue)(receiver, selector, key);
}

static BOOL YTMACETrue(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return YES;
}

static BOOL YTMACEFalse(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return NO;
}

static NSString *YTMACEAppName(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return YTMACEYouTubeName;
}

static NSString *YTMACEAppIdentifier(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return YTMACEYouTubeIdentifier;
}

static void YTMACESetTemporaryDisabled(id receiver,
                                       SEL selector,
                                       BOOL disabled) {
    (void)disabled;
    if (OriginalSSOSetTemporary != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalSSOSetTemporary)(
            receiver, selector, NO
        );
    }
}

static id YTMACEConfigurationInit(id receiver,
                                  SEL selector,
                                  id clientID,
                                  id services) {
    id value = OriginalSSOConfigurationInit == NULL
        ? receiver
        : ((id (*)(id, SEL, id, id))OriginalSSOConfigurationInit)(
            receiver, selector, clientID, services
        );
    if (value != nil) {
        @try {
            [value setValue:YTMACEYouTubeName forKey:@"_shortAppName"];
            [value setValue:YTMACEYouTubeIdentifier
                     forKey:@"_applicationIdentifier"];
        } @catch (__unused NSException *exception) {
        }
    }
    return value;
}

static NSURL *YTMACEGroupContainerURL(NSFileManager *receiver,
                                      SEL selector,
                                      NSString *identifier) {
    NSURL *original = OriginalGroupContainerURL == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalGroupContainerURL)(
            receiver, selector, identifier
        );
    if (original != nil || ![identifier containsString:@"group."]) {
        return original;
    }
    NSURL *support = [[receiver URLsForDirectory:NSApplicationSupportDirectory
                                        inDomains:NSUserDomainMask] lastObject];
    if (support == nil) {
        return nil;
    }
    NSURL *fallback = [support URLByAppendingPathComponent:@"AppGroup"
                                               isDirectory:YES];
    [receiver createDirectoryAtURL:fallback
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];
    return fallback;
}

static BOOL YTMACEApplicationOpenURL(id receiver,
                                     SEL selector,
                                     UIApplication *application,
                                     NSURL *URL,
                                     NSDictionary *options) {
    (void)selector;
    SEL legacy = NSSelectorFromString(
        @"application:openURL:sourceApplication:annotation:"
    );
    if ([receiver respondsToSelector:legacy]) {
        id source = options[UIApplicationOpenURLOptionsSourceApplicationKey];
        id annotation = options[UIApplicationOpenURLOptionsAnnotationKey];
        return ((BOOL (*)(id, SEL, id, id, id, id))objc_msgSend)(
            receiver,
            legacy,
            application,
            URL,
            source,
            annotation
        );
    }
    SEL older = NSSelectorFromString(@"application:handleOpenURL:");
    if ([receiver respondsToSelector:older]) {
        return ((BOOL (*)(id, SEL, id, id))objc_msgSend)(
            receiver,
            older,
            application,
            URL
        );
    }
    return NO;
}

static void YTMACEApplicationSetDelegate(UIApplication *receiver,
                                         SEL selector,
                                         id delegate) {
    if (delegate != nil &&
        [NSBundle.mainBundle objectForInfoDictionaryKey:
            @"LSSupportsOpeningDocumentsInPlace"] != nil) {
        SEL openSelector = NSSelectorFromString(@"application:openURL:options:");
        Class delegateClass = object_getClass(delegate);
        if (class_getInstanceMethod(delegateClass, openSelector) == NULL) {
            class_addMethod(delegateClass,
                            openSelector,
                            (IMP)YTMACEApplicationOpenURL,
                            "B@:@@@");
        }
    }
    if (OriginalApplicationSetDelegate != NULL) {
        ((void (*)(id, SEL, id))OriginalApplicationSetDelegate)(
            receiver,
            selector,
            delegate
        );
    }
}

void YTMACEInstallSideloadCompatibilityHooks(void) {
    if (!YTMACEIsSideloaded()) {
        return;
    }
    YTMACECurrentAccessGroup();

    YTMACEInstallInstanceHook(@"UIApplication", @"setDelegate:",
                              (IMP)YTMACEApplicationSetDelegate,
                              &OriginalApplicationSetDelegate);

    NSString *realIdentifier = NSBundle.mainBundle.bundleIdentifier;
    if (![realIdentifier isEqualToString:YTMACEYouTubeIdentifier]) {
        YTMACEInstallClassHook(@"NSBundle", @"bundleWithIdentifier:",
                               (IMP)YTMACEBundleWithIdentifier,
                               &OriginalBundleWithIdentifier);
        YTMACEInstallInstanceHook(@"NSBundle", @"bundleIdentifier",
                                  (IMP)YTMACEBundleIdentifier,
                                  &OriginalBundleIdentifier);
        YTMACEInstallInstanceHook(@"NSBundle", @"infoDictionary",
                                  (IMP)YTMACEInfoDictionary,
                                  &OriginalInfoDictionary);
        YTMACEInstallInstanceHook(@"NSBundle", @"objectForInfoDictionaryKey:",
                                  (IMP)YTMACEInfoValue,
                                  &OriginalInfoValue);
    }

    YTMACEInstallClassHook(@"YTVersionUtils", @"appName",
                           (IMP)YTMACEAppName, NULL);
    YTMACEInstallClassHook(@"YTVersionUtils", @"appID",
                           (IMP)YTMACEAppIdentifier, NULL);
    YTMACEInstallInstanceHook(@"SSOConfiguration", @"shouldEnableSafariSignIn",
                              (IMP)YTMACETrue, NULL);
    YTMACEInstallInstanceHook(@"SSOConfiguration", @"temporarilyDisableSafariSignIn",
                              (IMP)YTMACEFalse, NULL);
    YTMACEInstallInstanceHook(@"SSOConfiguration", @"setTemporarilyDisableSafariSignIn:",
                              (IMP)YTMACESetTemporaryDisabled,
                              &OriginalSSOSetTemporary);
    YTMACEInstallInstanceHook(@"SSOConfiguration",
                              @"initWithClientID:supportedAccountServices:",
                              (IMP)YTMACEConfigurationInit,
                              &OriginalSSOConfigurationInit);

    YTMACEInstallClassHook(@"SSOKeychainHelper", @"accessGroup",
                           (IMP)YTMACEAccessGroup, NULL);
    YTMACEInstallClassHook(@"SSOKeychainHelper", @"sharedAccessGroup",
                           (IMP)YTMACEAccessGroup, NULL);
    YTMACEInstallClassHook(@"SSOKeychainCore", @"accessGroup",
                           (IMP)YTMACEAccessGroup, NULL);
    YTMACEInstallClassHook(@"SSOKeychainCore", @"sharedAccessGroup",
                           (IMP)YTMACEAccessGroup, NULL);
    YTMACEInstallInstanceHook(@"UICKeyChainStore", @"accessGroup",
                              (IMP)YTMACEAccessGroup, NULL);

    YTMACEInstallInstanceHook(@"NSFileManager",
                              @"containerURLForSecurityApplicationGroupIdentifier:",
                              (IMP)YTMACEGroupContainerURL,
                              &OriginalGroupContainerURL);
    YTMACEInstallClassHook(@"GULAppEnvironmentUtil", @"isFromAppStore",
                           (IMP)YTMACETrue, NULL);
    YTMACEInstallClassHook(@"APMAEU", @"isFAS",
                           (IMP)YTMACETrue, NULL);
    YTMACEInstallClassHook(@"SSOClientLogin", @"defaultSourceString",
                           (IMP)YTMACEAppIdentifier, NULL);
}
