#include "ApplicationVMProbe.h"
#if defined(__arm64__) && !defined(__arm64e__) && __has_include(<JavaScriptCore/JSCConfig.h>)
#include <JavaScriptCore/JSCConfig.h>
#define MEASURE_INTERPRETER_STARTUP 1
#endif
#include <WebKit/WKType.h>
#include <mach-o/dyld.h>
#include <string_view>
#include <cstring>
#include <dlfcn.h>

unsigned measureApplicationVMState()
{
    // The two local frameworks must agree about allocator and configuration storage.
    Dl_info webKit { };
    dladdr(reinterpret_cast<const void*>(WKGetTypeID), &webKit);
    std::string_view webKitPath = webKit.dli_fname ? webKit.dli_fname : "";
    auto prefix = webKitPath.find("/WebKit.framework/");
    bool hasImage = false;
    bool foreignEngine = false;
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        auto* path = _dyld_get_image_name(i);
        if (!path)
            continue;
        std::string_view image(path);
        auto enginePrefix = image.find("/JavaScriptCore.framework/");
        if (enginePrefix != std::string_view::npos) {
            hasImage = true;
            foreignEngine |= prefix == std::string_view::npos || image.substr(0, enginePrefix) != webKitPath.substr(0, prefix);
        }
    }
    // Inspect the symbol in the already loaded renderer. A future engine-free
    // build may omit it. No framework is opened by this measurement.
    auto address = dlsym(RTLD_DEFAULT, "_ZN7WebCore16g_commonVMOrNullE");
    void* mainVM = nullptr;
    if (address)
        std::memcpy(&mainVM, address, sizeof(mainVM));
    unsigned flags = mainVM ? ApplicationHasMainVM : 0;
    if (foreignEngine)
        flags |= ApplicationHasForeignEngine;
    if (hasImage) {
        flags |= ApplicationHasJavaScriptCoreImage;
        if (!address)
            flags |= ApplicationMainVMSymbolMissing;
#if MEASURE_INTERPRETER_STARTUP
        flags |= ApplicationMeasuredInterpreter;
        if (g_wtfConfig.signalHandlers.numberOfHandlers[static_cast<size_t>(WTF::Signal::AccessFault)])
            flags |= ApplicationHasAccessFaultHandler;
        if (g_jscConfig.options.isFinalized)
            flags |= ApplicationEngineOptionsFinalized;
        if (g_jscConfig.jitDisabled)
            flags |= ApplicationJITDisabled;
        if (g_jscConfig.executableAllocator)
            flags |= ApplicationHasExecutableAllocator;
        if (g_jscConfig.sizeOfStructureHeap)
            flags |= ApplicationHasStructureHeap;
        if (g_jscConfig.initializeHasBeenCalled)
            flags |= ApplicationInterpreterInitialized;
#endif
    }
    return flags;
}
