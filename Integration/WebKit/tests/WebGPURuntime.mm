#import <Foundation/Foundation.h>
#import "WebGPU.h"
#include <mach-o/dyld.h>
#include <cstdio>
#include <cstring>

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2)
            return 1;
        NSString *products = [NSString stringWithUTF8String:argv[1]];
        NSString *expectedGPU = [[products stringByAppendingPathComponent:@"WebGPU.framework/WebGPU"] stringByResolvingSymlinksInPath];
        NSString *expectedSupport = [[products stringByAppendingPathComponent:@"libWebKitSupport.dylib"] stringByResolvingSymlinksInPath];
        WGPUInstanceDescriptor descriptor { };
        WGPUInstance instance = wgpuCreateInstance(&descriptor);
        if (!instance)
            return 1;
        wgpuInstanceRelease(instance);

        bool loadedGPU = false;
        bool loadedSupport = false;
        for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
            const char* path = _dyld_get_image_name(i);
            if (std::strstr(path, "/JavaScriptCore.framework/")) {
                std::fprintf(stderr, "WebGPU loaded %s\n", path);
                return 1;
            }
            if (std::strstr(path, "/WebGPU.framework/") || std::strstr(path, "/libWebKitSupport.dylib")) {
                NSString *resolved = [[NSString stringWithUTF8String:path] stringByResolvingSymlinksInPath];
                loadedGPU |= [expectedGPU isEqualToString:resolved];
                loadedSupport |= [expectedSupport isEqualToString:resolved];
            }
        }
        if (!loadedGPU || !loadedSupport) {
            std::fputs("The expected local WebGPU or support library was missing.\n", stderr);
            return 1;
        }
        std::puts("Created and released a WebGPU instance without loading JavaScriptCore.");
    }
}
