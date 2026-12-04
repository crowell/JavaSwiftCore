#include <JavaScriptCore/InitializeThreading.h>
#include <JavaScriptCore/Options.h>
#include <wtf/Threading.h>
#include <cstdio>
#include <cstring>
#include <mach-o/dyld.h>

static bool hasEngineImage()
{
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        if (std::strstr(_dyld_get_image_name(i), "/JavaScriptCore.framework/"))
            return true;
    }
    return false;
}

int main(int argc, char** argv)
{
#if PLATFORM(MAC) && CPU(ARM64) && !CPU(ARM64E)
    WTF::initialize();
    if (argc == 2 && !std::strcmp(argv[1], "--swift-only")) {
        // WebContent can receive options over XPC before WebKit initializes.
        JSC::Options::initialize([] {
            RELEASE_ASSERT(JSC::Options::setOption("numberOfP0CoresOverrides=4"));
            JSC::Options::enableWasmDebugger() = true;
        });
        JSC::initializeSwiftBrowserProcess();
        JSC::initializeSwiftBrowserProcess();
        if (hasEngineImage() || !g_jscConfig.options.isFinalized || JSC::Options::useJIT()
            || !g_jscConfig.vmCreationDisallowed || !g_jscConfig.vmEntryDisallowed
            || JSC::Options::numberOfP0CoresOverrides() != 4 || !JSC::Options::enableWasmDebugger()
            || g_jscConfig.initializeHasBeenCalled || g_jscConfig.executableAllocator || g_jscConfig.sizeOfStructureHeap)
            return 5;
        std::puts("Swift-only WebKit startup preserved process options and prohibited C++ VM creation without loading JavaScriptCore.");
        return 0;
    }
    if (hasEngineImage() || JSC::initializeBrowserProcessWithDisabledJIT())
        return 1;
    JSC::Options::initialize([] {
        JSC::disableJITForBrowserProcess();
        RELEASE_ASSERT(JSC::Options::setOption("numberOfP0CoresOverrides=4"));
    });
    if (!JSC::initializeBrowserProcessWithDisabledJIT() || !JSC::initializeBrowserProcessWithDisabledJIT())
        return 2;
    if (hasEngineImage() || !g_jscConfig.options.isFinalized || !g_jscConfig.jitDisabled
        || JSC::Options::useJIT() || JSC::Options::numberOfP0CoresOverrides() != 4 || g_jscConfig.initializeHasBeenCalled
        || g_jscConfig.executableAllocator || g_jscConfig.sizeOfStructureHeap)
        return 3;
    // WebProcessCreationParameters can enable the debugger after XPC bootstrap.
    JSC::Options::enableWasmDebugger() = true;
    if (!JSC::initializeBrowserProcessWithDisabledJIT())
        return 4;
    std::puts("WebContent launch options finalized with the JIT disabled and no JavaScriptCore image.");
#else
    std::fputs("The process-configuration probe requires the arm64 macOS build.\n", stderr);
    return 77;
#endif
}
