#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Minimal, self-contained ad & promo blocker (no YTPlus/YTLite dependency).
// Uses method_setImplementation so it works reliably when dlopen()ed by the
// single-loader repack method, and never touches MLPlayerPool or playback queues.

static IMP gOrigIsMonetized = NULL;
static IMP gOrigSpamSignals = NULL;
static IMP gOrigSpamSignalsIDFA = NULL;
static IMP gOrigDecorateAds = NULL;
static IMP gOrigDecorateAccountAds = NULL;
static IMP gOrigCommerceHandlers = NULL;
static IMP gOrigInterstitialHandlers = NULL;
static IMP gOrigPromosheetHandlers = NULL;
static IMP gOrigCanShowThrottled = NULL;
static IMP gOrigCanShowThrottledFreq = NULL;
static IMP gOrigCanShowThrottledFreqs = NULL;

static BOOL ABNOBool(id self, SEL _cmd) { return NO; }
static id ABNilObj(id self, SEL _cmd) { return nil; }
static void ABNoopVoid(id self, SEL _cmd) {}
static void ABNoopArg(id self, SEL _cmd, id arg) {}

static void ABDispatchClassMethod(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls) return;
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (orig != newImp) method_setImplementation(m, newImp);
    if (origOut) *origOut = orig;
}

static void ABSwizzleInst(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (orig != newImp) method_setImplementation(m, newImp);
    if (origOut) *origOut = orig;
}

__attribute__((constructor)) static void yt_adblock_lite_init(void) {
    @autoreleasepool {
        ABSwizzleInst(NSClassFromString(@"YTIPlayerResponse"), @selector(isMonetized), (IMP)ABNOBool, &gOrigIsMonetized);
        ABDispatchClassMethod(NSClassFromString(@"YTDataUtils"), @selector(spamSignalsDictionary), (IMP)ABNilObj, &gOrigSpamSignals);
        ABDispatchClassMethod(NSClassFromString(@"YTDataUtils"), NSSelectorFromString(@"spamSignalsDictionaryWithoutIDFA"), (IMP)ABNilObj, &gOrigSpamSignalsIDFA);
        ABSwizzleInst(NSClassFromString(@"YTAdsInnerTubeContextDecorator"), NSSelectorFromString(@"decorateContext:"), (IMP)ABNoopArg, &gOrigDecorateAds);
        ABSwizzleInst(NSClassFromString(@"YTAccountScopedAdsInnerTubeContextDecorator"), NSSelectorFromString(@"decorateContext:"), (IMP)ABNoopArg, &gOrigDecorateAccountAds);

        // NOYTPremium promo suppression (same approach as open-source YTLite).
        ABSwizzleInst(NSClassFromString(@"YTCommerceEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoopVoid, &gOrigCommerceHandlers);
        ABSwizzleInst(NSClassFromString(@"YTInterstitialPromoEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoopVoid, &gOrigInterstitialHandlers);
        ABSwizzleInst(NSClassFromString(@"YTPromosheetEventGroupHandler"), NSSelectorFromString(@"addEventHandlers"), (IMP)ABNoopVoid, &gOrigPromosheetHandlers);
        ABSwizzleInst(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromo"), (IMP)ABNOBool, &gOrigCanShowThrottled);
        ABSwizzleInst(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromoWithFrequencyCap:"), (IMP)ABNOBool, &gOrigCanShowThrottledFreq);
        ABSwizzleInst(NSClassFromString(@"YTPromoThrottleController"), NSSelectorFromString(@"canShowThrottledPromoWithFrequencyCaps:"), (IMP)ABNOBool, &gOrigCanShowThrottledFreqs);

        NSLog(@"[YTAdBlockLite] lightweight ad blocker initialized (monetized=%d)", gOrigIsMonetized != NULL);
    }
}
