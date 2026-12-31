#import <Foundation/Foundation.h>
#import <dlfcn.h>

// Single injected dylib that loads the bundled tweak dylibs from Frameworks/
// with dlopen(), so we do not add 25+ LC_LOAD_* commands to YouTube's header.
__attribute__((constructor)) static void mpc_load_plugins(void) {
    @autoreleasepool {
        NSString *fwDir = [[NSBundle mainBundle] privateFrameworksPath];
        NSArray<NSString *> *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:fwDir error:nil];
        if (!all) return;

        // Load order matters:
        // - CydiaSubstrate is a linked dependency of YTLite/tweaks and is loaded by dyld automatically.
        // - YTLite must run before YTLiteMobileRPC (MobileRPC's %ctor looks up YTLite classes).
        // - Shared helper tweaks load early so dependent tweaks find their classes.
        NSArray<NSString *> *priority = @[
            @"YTLite.dylib",
            @"YTAccessPatch.dylib",
            @"YTLiteMobileRPC.dylib",
            @"YouGroupSettings.dylib",
            @"YTVideoOverlay.dylib",
        ];

        NSMutableArray<NSString *> *ordered = [NSMutableArray array];
        for (NSString *name in priority) {
            if ([all containsObject:name]) [ordered addObject:name];
        }
        for (NSString *name in [all sortedArrayUsingSelector:@selector(compare:)]) {
            if (![name isKindOfClass:NSString.class] || ![name hasSuffix:@".dylib"]) continue;
            if ([ordered containsObject:name]) continue;
            if ([name isEqualToString:@"MPTweakLoader.dylib"] ||
                [name isEqualToString:@"libswiftCompatibilitySpan.dylib"]) continue;
            [ordered addObject:name];
        }

        for (NSString *name in ordered) {
            NSString *path = [fwDir stringByAppendingPathComponent:name];
            void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
            if (!handle) {
                const char *err = dlerror();
                NSLog(@"[MPTweakLoader] dlopen FAILED %@: %s", name, err ?: "unknown");
            } else {
                NSLog(@"[MPTweakLoader] loaded %@", name);
            }
        }
    }
}
