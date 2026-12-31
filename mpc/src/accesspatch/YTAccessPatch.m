#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <stdint.h>
#import <string.h>

// Crash-safe activation of YTPlus access state.
// Writes ONLY ordinary bytes inside the writable __DATA segment.
// NEVER touches __TEXT (no code patching, no vm_protect / mprotect changes).

static uintptr_t gSlide = 0;
static BOOL gFound = NO;

static void write_access_flags(void) {
    if (!gFound) return;
    // Global "access active" boolean read by the feature/plan gates.
    volatile uint8_t *flagActive = (volatile uint8_t *)(gSlide + 0x23a94b0);
    // Companion session-initialized boolean (also in __DATA).
    volatile uint8_t *flagInit = (volatile uint8_t *)(gSlide + 0x23a94b1);
    *flagActive = 1;
    *flagInit = 1;
}

static void locate_and_apply(void) {
    if (!gFound) {
        uint32_t count = _dyld_image_count();
        for (uint32_t i = 0; i < count; i++) {
            const char *name = _dyld_get_image_name(i);
            if (!name) continue;
            // Match YTLite.dylib itself, not YTLiteMobileRPC.dylib.
            if (strstr(name, "/YTLite.dylib") != NULL) {
                gSlide = (uintptr_t)_dyld_get_image_vmaddr_slide(i);
                gFound = YES;
                NSLog(@"[YTAccessPatch] found YTLite.dylib slide=%p (writable __DATA flag only)", (void *)gSlide);
                break;
            }
        }
    }
    write_access_flags();
}

__attribute__((constructor)) static void yt_access_patch_init(void) {
    @autoreleasepool {
        locate_and_apply();
        // Keep applying on the main runloop only (no concurrent thread writes),
        // covering license refresh callbacks that reset the flag.
        dispatch_async(dispatch_get_main_queue(), ^{
            locate_and_apply();
            [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
                write_access_flags();
            }];
            for (int i = 1; i <= 8; i++) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    write_access_flags();
                });
            }
        });
    }
}
