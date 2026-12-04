// Loaded by WKProcessPool in the fixture's WebContent process.
#include "ApplicationVMProbe.h"
#include <WebKit/WKBundle.h>
#include <WebKit/WKBundlePrivate.h>
#include <WebKit/WKNumber.h>
#include <WebKit/WKString.h>
#include <WebKit/WKType.h>

static unsigned stateAtLaunch;
static size_t retainedObjectCount;

static void didReceiveMessage(WKBundleRef bundle, WKBundlePageRef, WKStringRef name, WKTypeRef, const void*)
{
    if (WKStringIsEqualToUTF8CString(name, "MeasureRetainedHeap")) {
        WKBundleGarbageCollectJavaScriptObjects(bundle);
        retainedObjectCount = WKBundleGetJavaScriptObjectsCount(bundle);
        auto result = WKUInt64Create(retainedObjectCount);
        WKBundlePostMessage(bundle, name, result);
        WKRelease(result);
        return;
    }
    bool collectHeap = WKStringIsEqualToUTF8CString(name, "CollectApplicationHeap");
    if (!collectHeap && !WKStringIsEqualToUTF8CString(name, "MeasureApplicationVM"))
        return;
    unsigned heapState = 0;
    if (collectHeap) {
        WKBundleGarbageCollectJavaScriptObjects(bundle);
        auto after = WKBundleGetJavaScriptObjectsCount(bundle);
        if (after && retainedObjectCount >= after + 512)
            heapState = ApplicationCheckedObjectCount;
    }
    auto result = WKUInt64Create((static_cast<uint64_t>(stateAtLaunch) << 32) | measureApplicationVMState() | heapState);
    WKBundlePostMessage(bundle, name, result);
    WKRelease(result);
}

extern "C" void WKBundleInitialize(WKBundleRef bundle, WKTypeRef)
{
    stateAtLaunch = measureApplicationVMState();
    WKBundleClientV1 client { };
    client.base.version = 1;
    client.didReceiveMessageToPage = didReceiveMessage;
    WKBundleSetClient(bundle, &client.base);
}
