#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Standalone ad & promo blocker inside YTLiteMobileRPC.dylib.
// Works independently of YTPlus's closed-source license gate by replacing the
// method implementations directly (loaded AFTER YTLite.dylib by MPTweakLoader).

static IMP gOrigIsMonetized = NULL;
static IMP gOrigElementData = NULL;

static BOOL ABFalse(id self, SEL _cmd) { return NO; }
static id ABNil(id self, SEL _cmd) { return nil; }
static void ABNoop0(id self, SEL _cmd) {}
static void ABNoop1(id self, SEL _cmd, id a1) {}

static NSData *gEmptyData = nil;

static NSData *ABElementData(id self, SEL _cmd) {
    NSData *orig = gOrigElementData ? ((NSData *(*)(id, SEL))gOrigElementData)(self, _cmd) : nil;
    @try {
        // Only inspect cheap property flags (no -description string formatting).
        SEL compatSel = NSSelectorFromString(@"hasCompatibilityOptions");
        if ([self respondsToSelector:compatSel]) {
            BOOL hasCompat = ((BOOL (*)(id, SEL))objc_msgSend)(self, compatSel);
            if (hasCompat) {
                SEL optsSel = NSSelectorFromString(@"compatibilityOptions");
                id opts = ((id (*)(id, SEL))objc_msgSend)(self, optsSel);
                if (opts) {
                    SEL adLogSel = NSSelectorFromString(@"hasAdLoggingData");
                    if ([opts respondsToSelector:adLogSel]) {
                        BOOL hasAdLog = ((BOOL (*)(id, SEL))objc_msgSend)(opts, adLogSel);
                        if (hasAdLog) return gEmptyData;
                    }
                }
            }
        }
    } @catch (__unused NSException *e) {}
    return orig;
}

static void ABInstallMethod(Class cls, SEL sel, IMP newImp, IMP *origStore, BOOL isClassMethod) {
    if (!cls) return;
    Method m = isClassMethod ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP current = method_getImplementation(m);
    if (current == newImp) return; // already ours -> never overwrite orig with self
    if (origStore) *origStore = current;
    method_setImplementation(m, newImp);
}

static void ABApplyAll(void) {
    @autoreleasepool {
        ABInstallMethod(NSClassFromString(@"YTIPlayerResponse"), NSSelectorFromString(@"isMonetized"), (IMP)ABFalse, &gOrigIsMonetized, NO);

        ABInstallMethod(NSClassFromString(@"YTDataUtils"), NSSelectorFromString(@"spamSignalsDictionary"), (IMP)ABNil, NULL, YES);
        ABInstallMethod(NSClassFromString(@"YTDataUtils"), NSSelectorFromString(@"spamSignalsDictionaryWithoutIDFA"), (IMP)ABNil, NULL, YES);
        ABInstallMethod(NSClassFromString(@"YTAdsInnerTubeContextDecorator"), NSSelectorFromString(@"decorateContext:"), (IMP)ABNoop1, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTAccountScopedAdsInnerTubeContextDecorator"), NSSelectorFromString(@"decorateContext:"), (IMP)ABNoop1, NULL, NO);

        // NOYTPremium promo suppression (cheap event-handler level, no playback impact).
        ABInstallMethod(NSClassFromString(@"YTCommerceEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoop0, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTInterstitialPromoEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoop0, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTPromosheetEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoop0, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromo"), (IMP)ABFalse, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromoWithFrequencyCap:"), (IMP)ABFalse, NULL, NO);
        ABInstallMethod(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromoWithFrequencyCaps:"), (IMP)ABFalse, NULL, NO);

        ABInstallMethod(NSClassFromString(@"YTIElementRenderer"), NSSelectorFromString(@"elementData"), (IMP)ABElementData, &gOrigElementData, NO);
    }
}

void MPCInstallAdBlockHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gEmptyData = [NSData data];
    });
    ABApplyAll();
    // Re-verify a few times after launch in case YTPlus finishes deferred hook setup.
    for (int i = 1; i <= 3; i++) {
        double delay = (double)(i * 2);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ABApplyAll();
            NSLog(@"[MPCAdBlock] hook state verified (isMonetized hook active=%d)", gOrigIsMonetized != NULL);
        });
    }
}
