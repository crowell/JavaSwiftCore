#import "ApplicationVMProbe.h"
#import <Cocoa/Cocoa.h>
#import <JavaScriptCore/JSValueRef.h>
#import <Security/Security.h>
#import <WebKit/WKContext.h>
#import <WebKit/WKError.h>
#import <WebKit/WKNumber.h>
#import <WebKit/WKPage.h>
#import <WebKit/WKProcessPoolPrivate.h>
#import <WebKit/WKString.h>
#import <WebKit/WKStringPrivate.h>
#import <WebKit/WKType.h>
#import <WebKit/WKWebViewPrivate.h>
#import <WebKit/_WKApplicationManifest.h>
#import <WebKit/_WKProcessPoolConfiguration.h>
#import <WebKit/WKContentWorld.h>
#import <WebKit/WKContentRuleListStore.h>
#import <WebKit/WKWebpagePreferencesPrivate.h>
#import <WebKit/WKNavigationDelegate.h>
#import <WebKit/WKUserContentController.h>
#import <WebKit/WKUserScript.h>
#import <WebKit/WKScriptMessage.h>
#import <WebKit/WKFrameInfo.h>
#import <WebKit/WKScriptMessageHandler.h>
#import <WebKit/WKScriptMessageHandlerWithReply.h>
#import <WebKit/WKWebView.h>
#import <WebKit/WKWebViewConfiguration.h>
#import <WebKit/WKWebsiteDataStore.h>
#import <WebKit/WKPreferencesPrivate.h>
#import <WebKit/_WKFeature.h>
#import <WebKit/_WKAutomationSessionConfiguration.h>
#import <WebKit/_WKAutomationSessionDelegate.h>
#import <WebKit/_WKAutomationSessionPrivateForTesting.h>
#import <WebKit/_WKInspector.h>
#import <WebKit/_WKInspectorPrivate.h>
#import <WebKit/_WKInspectorDelegate.h>
#import <WebKit/_WKInspectorExtension.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

// Exercise the public JSContext API of an embedder that requests it after
// WKWebView startup. Only the original-engine control makes this request.
@protocol NativeControlValue
+ (id<NativeControlValue>)valueWithJSValueRef:(JSValueRef)value inContext:(id)context;
- (int32_t)toInt32;
- (double)toDouble;
@end

@protocol NativeControlContext
- (id<NativeControlValue>)evaluateScript:(NSString *)source;
- (JSGlobalContextRef)JSGlobalContextRef;
@end

@interface ApplicationProbe : NSObject <WKNavigationDelegate, _WKInspectorDelegate, _WKAutomationSessionDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply>
@property (nonatomic) BOOL receivedScriptMessage;
@property (nonatomic, copy) NSData *loopbackCertificate;
@property (nonatomic, copy) void (^didMeasureVM)(uint64_t);
@property (nonatomic) BOOL swiftEnabled;
@property (nonatomic) WKContextRef context;
@property (nonatomic, strong) _WKAutomationSession *automation;
@property (nonatomic, strong) WKWebViewConfiguration *automationConfiguration;
@property (nonatomic, strong) WKWebView *automationView;
@property (nonatomic, copy) void (^automationNavigationFinished)(void);
@end

static void didReceiveBundleMessage(WKContextRef context, WKStringRef name, WKTypeRef body, const void *info)
{
    if ((!WKStringIsEqualToUTF8CString(name, "MeasureApplicationVM") && !WKStringIsEqualToUTF8CString(name, "CollectApplicationHeap") && !WKStringIsEqualToUTF8CString(name, "MeasureRetainedHeap")) || !body || WKGetTypeID(body) != WKUInt64GetTypeID())
        return;
    ApplicationProbe *probe = (__bridge ApplicationProbe *)info;
    void (^complete)(uint64_t) = probe.didMeasureVM;
    probe.didMeasureVM = nil;
    if (complete)
        complete(WKUInt64GetValue((WKUInt64Ref)body));
}

@implementation ApplicationProbe
- (void)inspectorFrontendLoaded:(_WKInspector *)inspector
{
    if (getenv("JAVASWIFTCORE_PROBE_INSPECTOR_GC")) {
        NSString *prepare = @"globalThis.inspectorStrong = {marker: 42};"
            "globalThis.inspectorWeak = new WeakRef({discard: 1});"
            "globalThis.inspectorKept = new WeakRef(inspectorStrong); void 0;";
        [inspector.webView evaluateJavaScript:prepare completionHandler:^(id unused, NSError *setupError) {
            if (setupError) {
                [self fail:setupError.description];
                return;
            }
            NSString *collect = @"await WI.whenTargetsAvailable(); await WI.pageTarget.HeapAgent.gc(); return true;";
            [inspector.extensionHostWebView callAsyncJavaScript:collect arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
                if (error || ![value isEqual:@YES]) {
                    [self fail:error.description ?: @"Inspector failed to run Heap.gc"];
                    return;
                }
                NSString *verify = @"if (inspectorWeak.deref() !== undefined || inspectorKept.deref().marker !== 42) throw Error('wrong heap');"
                    "document.getElementById('result').id = 'passed'";
                [inspector.webView evaluateJavaScript:verify completionHandler:^(id unused, NSError *verifyError) {
                    if (verifyError)
                        [self fail:verifyError.description];
                    else
                        puts("Web Inspector Heap.gc collected the inspected page's unreachable object.");
                }];
            }];
        }];
        return;
    }
    if (getenv("JAVASWIFTCORE_PROBE_INSPECTOR_SYNTAX")) {
        NSString *script = @"await WI.whenTargetsAvailable();"
            "const agent = WI.pageTarget.RuntimeAgent;"
            "const parse = source => new Promise((resolve, reject) => agent.parse(source, (error, result, message, range) => {"
            "  if (error) reject(Error(error)); else resolve([result, range?.startOffset, range?.endOffset]);"
            "}));"
            "const valid = await parse(\"throw Error('must not execute')\");"
            "const incomplete = await parse('if (true) {');"
            "const literal = await parse(\"'😀'; 'unfinished\");"
            "return valid[0] === 'none' && incomplete.join(',') === 'recoverable,11,11'"
            " && literal.join(',') === 'unterminated-literal,6,17';";
        [inspector.extensionHostWebView callAsyncJavaScript:script arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
            if (error || ![value isEqual:@YES]) {
                [self fail:error.description ?: @"Runtime.parse returned incorrect syntax or UTF-16 ranges"];
                return;
            }
            puts("Web Inspector Runtime.parse returned the expected classifications and UTF-16 ranges.");
            [inspector.webView evaluateJavaScript:@"document.getElementById('result').id = 'passed'" completionHandler:nil];
        }];
        return;
    }
    [inspector registerExtensionWithID:@"org.webkit.JavaSwiftCore.probe" extensionBundleIdentifier:@"org.webkit.JavaSwiftCore.probe"
        displayName:@"Protocol probe" completionHandler:^(NSError *error, _WKInspectorExtension *extension) {
            if (error || !extension) {
                [self fail:error.description ?: @"Inspector extension registration failed"];
                return;
            }
            [extension evaluateScript:@"document.querySelector('#result').textContent" frameURL:nil contextSecurityOrigin:nil
                useContentScriptContext:NO completionHandler:^(NSError *evaluationError, id result) {
                    if (evaluationError || ![result isEqual:@"Swift DOM child"]) {
                        [self fail:evaluationError.description ?: @"Inspector could not read the inspected page"];
                        return;
                    }
                    [inspector unregisterExtension:extension completionHandler:^(NSError *unregisterError) {
                        if (unregisterError) {
                            [self fail:unregisterError.description];
                            return;
                        }
                        puts("Web Inspector frontend connected and read the live document through the protocol.");
                        fflush(stdout);
                        [inspector.webView evaluateJavaScript:@"document.getElementById('result').id = 'passed'" completionHandler:nil];
                    }];
                }];
        }];
}

- (void)fail:(NSString *)reason
{
    fprintf(stderr, "VM probe failed: %s\n", reason.UTF8String);
    fflush(stderr);
}

- (void)checkContentWorlds:(WKWebView *)view
{
    WKContentWorld *first = [WKContentWorld worldWithName:@"first"];
    WKContentWorld *second = [WKContentWorld worldWithName:@"second"];
    NSString *click = @"if (typeof pageToken !== 'undefined') throw Error('page global leaked');"
        "const p = document.getElementById('result'); p.worldExpando = 'first'; p.click();"
        "const m = await import('/world-module.mjs');"
        "if (m.world !== 10 || (await import('/world-module.mjs')) !== m || moduleRuns !== 1) throw Error('first world module');"
        "let denied = false; try { await import('page-only') } catch (e) { denied = e instanceof TypeError }"
        "if (!denied) throw Error('page import map leaked');"
        "await new Promise(r => setTimeout(r, 5)); return privateValue + clicks";
    [view callAsyncJavaScript:click arguments:@{} inFrame:nil inContentWorld:first completionHandler:^(id value, NSError *error) {
        if (error || ![value isEqual:@11]) {
            [self fail:error.description ?: @"Incorrect first world"];
            return;
        }
        NSString *script = @"if (typeof document.getElementById('result').worldExpando !== 'undefined') throw Error('wrapper leaked');"
            "if (typeof moduleRuns !== 'undefined') throw Error('module global leaked');"
            "privateValue + clicks";
        [view evaluateJavaScript:script inFrame:nil inContentWorld:second completionHandler:^(id value, NSError *error) {
            if (error || ![value isEqual:@21]) {
                [self fail:error.description ?: @"Incorrect second world"];
                return;
            }
            NSString *finish = @"pageToken.n === 42 && typeof data === 'undefined' && typeof privateValue === 'undefined'"
                " && document.querySelector('body > p[id=result]').clientWidth === 41";
            [view evaluateJavaScript:finish completionHandler:^(id value, NSError *error) {
                if (error || ![value isEqual:@YES]) {
                    [self fail:error.description ?: @"Page world did not survive isolated evaluations"];
                    return;
                }
                __weak ApplicationProbe *weakSelf = self;
                self.didMeasureVM = ^(uint64_t measurements) {
                    unsigned launch = measurements >> 32;
                    unsigned flags = (unsigned)measurements;
                    ApplicationProbe *probe = weakSelf;
                    if (!probe)
                        return;
                    if (getenv("JAVASWIFTCORE_PROBE_HEAP") && !(flags & ApplicationCheckedObjectCount)) {
                        [probe fail:@"Unexpected object count after collecting the document heaps"];
                        return;
                    }
                    BOOL mainVM = !!(flags & ApplicationHasMainVM);
                    BOOL initialized = !!(flags & ApplicationInterpreterInitialized);
                    printf("WebContent application probe: main VM %d, JavaScriptCore image %d\n", mainVM, !!(flags & ApplicationHasJavaScriptCoreImage));
                    if (flags & ApplicationMeasuredInterpreter) {
                        printf("WebContent low-level interpreter initialized: %d, JIT disabled: %d, executable allocator: %d, structure heap: %d\n",
                            initialized, !!(flags & ApplicationJITDisabled), !!(flags & ApplicationHasExecutableAllocator), !!(flags & ApplicationHasStructureHeap));
                        printf("WebContent registered access-fault handlers at launch: %d, after browsing: %d\n",
                            !!(launch & ApplicationHasAccessFaultHandler), !!(flags & ApplicationHasAccessFaultHandler));
                        if (getenv("JAVASWIFTCORE_PROBE_NO_JIT_CONTROL") && ((launch & (ApplicationInterpreterInitialized | ApplicationHasAccessFaultHandler))
                            || !(flags & ApplicationJITDisabled) || (flags & ApplicationHasExecutableAllocator))) {
                            [probe fail:@"Unexpected engine startup or executable allocation in the JIT-disabled control"];
                            return;
                        }
                        if (!!(flags & ApplicationHasStructureHeap) != mainVM) {
                            [probe fail:@"Unexpected JavaScriptCore structure heap in WebContent"];
                            return;
                        }
                        if (probe.swiftEnabled && (!(flags & ApplicationJITDisabled) || (flags & ApplicationHasExecutableAllocator)
                            || ((flags | launch) & ApplicationHasAccessFaultHandler))) {
                            [probe fail:@"Unexpected JavaScriptCore startup in Swift WebContent"];
                            return;
                        }
                    }
                    unsigned host = measureApplicationVMState();
                    printf("UI process: main VM %d, JavaScriptCore image %d\n", !!(host & ApplicationHasMainVM), !!(host & ApplicationHasJavaScriptCoreImage));
                    if (host & ApplicationMeasuredInterpreter)
                        printf("UI low-level interpreter initialized: %d, structure heap: %d, engine options finalized: %d\n", !!(host & ApplicationInterpreterInitialized), !!(host & ApplicationHasStructureHeap), !!(host & ApplicationEngineOptionsFinalized));
                    fflush(stdout);
                    if ((host | flags | launch) & ApplicationHasForeignEngine) {
                        [probe fail:@"Unexpected JavaScriptCore framework location for the local WebKit build"];
                        return;
                    }
                    if (getenv("JAVASWIFTCORE_PROBE_NO_JSC_IMAGE") && ((host | flags | launch) & ApplicationHasJavaScriptCoreImage)) {
                        [probe fail:@"JavaScriptCore.framework is mapped in the measured browser processes"];
                        return;
                    }
                    if (probe.swiftEnabled && (host & (ApplicationHasMainVM | ApplicationInterpreterInitialized | ApplicationMainVMSymbolMissing | ApplicationHasStructureHeap))) {
                        [probe fail:@"Unexpected JavaScriptCore interpreter or main VM in the UI process"];
                        return;
                    }
                    if ((flags & ApplicationMainVMSymbolMissing) || mainVM == probe.swiftEnabled
                        || ((flags & ApplicationMeasuredInterpreter) && initialized == probe.swiftEnabled)) {
                        [probe fail:@"Unexpected JavaScriptCore interpreter or main VM state"];
                        return;
                    }
                    if ((host & ApplicationMeasuredInterpreter) && (host & ApplicationEngineOptionsFinalized)) {
                        [probe fail:@"The UI finalized JavaScriptCore options before an embedder requested a context"];
                        return;
                    }
                    if (!probe.swiftEnabled && (host & ApplicationMeasuredInterpreter)) {
                        id<NativeControlContext> context = [NSClassFromString(@"JSContext") new];
                        if ([[context evaluateScript:@"40 + 2"] toInt32] != 42 || !(measureApplicationVMState() & ApplicationInterpreterInitialized)) {
                            [probe fail:@"A native embedder could not create a JSContext after WKWebView startup"];
                            return;
                        }
                        JSContextRef ref = context.JSGlobalContextRef;
                        JSValueRef negativeZero = JSValueMakeNumber(ref, -0.);
                        Class<NativeControlValue> values = NSClassFromString(@"JSValue");
                        double decoded = [[values valueWithJSValueRef:negativeZero inContext:context] toDouble];
                        if (!JSValueIsNumber(ref, negativeZero) || decoded != 0 || !signbit(decoded)
                            || !JSValueIsNull(ref, JSValueMakeNull(ref)) || !JSValueIsUndefined(ref, JSValueMakeUndefined(ref))
                            || !JSValueIsBoolean(ref, JSValueMakeBoolean(ref, true))) {
                            [probe fail:@"Native JSContext and the Swift C API disagree on a primitive value"];
                            return;
                        }
                        puts("A native embedder evaluated JavaScript in a new JSContext after WKWebView startup.");
                    }
                    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image, NSError *snapshotError) {
                        if (snapshotError || image.size.width <= 0 || image.size.height <= 0) {
                            [probe fail:snapshotError.description ?: @"Missing rendered page snapshot"];
                            return;
                        }
                        printf("Rendered page snapshot: %.0f x %.0f, GPU process: %d\n", image.size.width, image.size.height, view._gpuProcessIdentifier);
                        fflush(stdout);
                        if (getenv("JAVASWIFTCORE_PROBE_INSPECTOR")) {
                            view.inspectable = YES;
                            view._inspector.delegate = probe;
                            [view._inspector show];
                            return;
                        }
                        [view evaluateJavaScript:@"document.getElementById('result').id = 'passed'" completionHandler:nil];
                    }];
                };
                if (getenv("JAVASWIFTCORE_PROBE_HEAP"))
                    [self measureReleasedHeapObjects:view];
                else
                    [self sendProbeMessage:"MeasureApplicationVM" toView:view];
            }];
        }];
    }];
}

- (void)sendProbeMessage:(const char *)message toView:(WKWebView *)view
{
    WKStringRef name = WKStringCreateWithUTF8CString(message);
    WKPagePostMessageToInjectedBundle(view._pageRefForTransitionToWKWebView, name, NULL);
    WKRelease(name);
}

- (void)measureReleasedHeapObjects:(WKWebView *)view
{
    void (^didMeasure)(uint64_t) = self.didMeasureVM;
    [view evaluateJavaScript:@"globalThis.heapProbeObjects = Array.from({length:1024}, (_, i) => ({i})); heapProbeObjects.length"
        completionHandler:^(id value, NSError *error) {
        if (error || ![value isEqual:@1024]) {
            [self fail:error.description ?: @"Could not allocate the test objects"];
            return;
        }
        self.didMeasureVM = ^(uint64_t before) {
            if (before < 1024) {
                [self fail:@"Collector did not count the retained test objects"];
                return;
            }
            [view evaluateJavaScript:@"delete globalThis.heapProbeObjects" completionHandler:^(id removed, NSError *deleteError) {
                if (deleteError || ![removed boolValue]) {
                    [self fail:deleteError.description ?: @"Could not release the test objects"];
                    return;
                }
                self.didMeasureVM = didMeasure;
                [self sendProbeMessage:"CollectApplicationHeap" toView:view];
            }];
        };
        [self sendProbeMessage:"MeasureRetainedHeap" toView:view];
    }];
}

static NSString *encodeProtocolMessage(NSDictionary *value)
{
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] encoding:NSUTF8StringEncoding];
}

- (void)evaluateBiDi:(NSString *)expression context:(NSString *)handle identifier:(NSNumber *)identifier
{
    NSDictionary *command = @{ @"id": identifier, @"method": @"script.evaluate",
        @"params": @{ @"target": @{ @"context": handle }, @"awaitPromise": @YES, @"expression": expression } };
    [self.automation _dispatchMessageFromRemoteForTesting:encodeProtocolMessage(@{ @"id": @20, @"method": @"Automation.processBidiMessage",
        @"params": @{ @"message": encodeProtocolMessage(command) } })];
}

- (void)_automationSession:(_WKAutomationSession *)session requestNewWebViewWithOptions:(_WKAutomationSessionBrowsingContextOptions)options completionHandler:(void (^)(WKWebView *))completion
{
    self.automationView = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 200, 200) configuration:self.automationConfiguration];
    self.automationView.navigationDelegate = self;
    completion(self.automationView);
}

- (void)checkWebDriverScripts:(WKWebView *)view
{
    NSString *handle = [self.automation _registerWebViewForTesting:view];
    __block NSString *nodeArgument;
    __weak ApplicationProbe *weakProbe = self;
    [self.automation _setMessageToFrontendHandlerForTesting:^(NSString *text) {
        ApplicationProbe *probe = weakProbe;
        NSDictionary *response = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (response[@"error"]) {
            [probe fail:response.description];
            return;
        }
        if ([response[@"id"] isEqual:@1]) {
            NSString *serialized = response[@"result"][@"result"];
            NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[serialized dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            NSDictionary *node = result[@"node"];
            if (![result[@"value"] isEqual:@42] || ![result[@"twice"] isEqual:node] || node.count != 1 || ![node.allValues.firstObject hasPrefix:@"node-"]) {
                [probe fail:response.description];
                return;
            }
            nodeArgument = encodeProtocolMessage(node);
            [probe.automation _dispatchMessageFromRemoteForTesting:encodeProtocolMessage(@{ @"id": @2, @"method": @"Automation.computeElementLayout",
                @"params": @{ @"browsingContextHandle": handle, @"frameHandle": @"", @"nodeHandle": node.allValues.firstObject, @"coordinateSystem": @"Page" } })];
        } else if ([response[@"id"] isEqual:@2]) {
            NSDictionary *size = response[@"result"][@"rect"][@"size"];
            if ([size[@"width"] doubleValue] <= 0 || [size[@"height"] doubleValue] <= 0) {
                [probe fail:response.description];
                return;
            }
            [probe.automation _dispatchMessageFromRemoteForTesting:encodeProtocolMessage(@{ @"id": @3, @"method": @"Automation.evaluateJavaScriptFunction",
                @"params": @{ @"browsingContextHandle": handle, @"arguments": @[nodeArgument], @"expectsImplicitCallbackArgument": @YES, @"callbackTimeout": @5000,
                    @"function": @"function(node, done) { setTimeout(() => done(node instanceof Node && node === document.querySelector('#result') && node.textContent), 0) }" } })];
        } else if ([response[@"id"] isEqual:@3]) {
            if (![response[@"result"][@"result"] isEqual:@"\"Swift DOM child\""]) {
                [probe fail:response.description];
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                ApplicationProbe *liveProbe = weakProbe;
                [liveProbe.automation _setMessageToFrontendHandlerForTesting:nil];
                [liveProbe checkContentWorlds:view];
            });
        }
    }];
    [self.automation _dispatchMessageFromRemoteForTesting:encodeProtocolMessage(@{ @"id": @1, @"method": @"Automation.evaluateJavaScriptFunction",
        @"params": @{ @"browsingContextHandle": handle, @"arguments": @[@"40"],
            @"function": @"function(input) { const p = document.querySelector('#result'); return {value: input + Node.ELEMENT_NODE + 1, node:p, twice:document.querySelectorAll('#result')[0]} }" } })];
}

- (void)checkWebDriverBiDi:(WKWebView *)view
{
    NSString *handle = [self.automation _registerWebViewForTesting:view];
    BOOL exerciseNavigation = getenv("JAVASWIFTCORE_PROBE_BIDI_REALMS") != NULL;
    __block NSString *newHandle;
    __block NSString *initialRealm;
    __weak ApplicationProbe *weakProbe = self;
    [self.automation _setMessageToFrontendHandlerForTesting:^(NSString *text) {
        ApplicationProbe *probe = weakProbe;
        NSDictionary *outer = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (outer[@"error"]) {
            [probe fail:outer.description];
            return;
        }
        if ([outer[@"id"] isEqual:@10]) {
            newHandle = outer[@"result"][@"handle"];
            if (!newHandle.length) {
                [probe fail:@"WebDriver returned no handle for the new window"];
                return;
            }
            [probe evaluateBiDi:@"document.URL" context:newHandle identifier:@2];
            return;
        }
        if (![outer[@"method"] isEqual:@"Automation.bidiMessageSent"])
            return;
        NSString *message = outer[@"params"][@"message"];
        NSDictionary *inner = [NSJSONSerialization JSONObjectWithData:[message dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSString *realm = inner[@"result"][@"realm"];
        NSString *value = inner[@"result"][@"result"][@"value"];
        if ([inner[@"id"] isEqual:@1]) {
            if (![value isEqual:@"object/Swift DOM child"]) {
                [probe fail:inner.description];
                return;
            }
            if (exerciseNavigation) {
                [probe.automation _dispatchMessageFromRemoteForTesting:encodeProtocolMessage(@{ @"id": @10, @"method": @"Automation.createBrowsingContext", @"params": @{} })];
                return;
            }
        } else if ([inner[@"id"] isEqual:@2]) {
            if (![value isEqual:@"about:blank"] || !realm.length || [realm isEqual:[@"realm-" stringByAppendingString:newHandle]]) {
                [probe fail:inner.description];
                return;
            }
            initialRealm = realm;
            probe.automationNavigationFinished = ^{
                [weakProbe evaluateBiDi:@"document.querySelector('p').textContent" context:newHandle identifier:@3];
            };
            [probe.automationView loadHTMLString:@"<p>second document</p>" baseURL:view.URL];
            return;
        } else if ([inner[@"id"] isEqual:@3]) {
            if (![value isEqual:@"second document"] || !realm.length || [realm isEqual:initialRealm] || [realm isEqual:[@"realm-" stringByAppendingString:newHandle]]) {
                [probe fail:inner.description];
                return;
            }
            puts("WebDriver created distinct realms for the initial empty document and its replacement.");
        } else
            return;
        dispatch_async(dispatch_get_main_queue(), ^{
            ApplicationProbe *liveProbe = weakProbe;
            [liveProbe.automation _setMessageToFrontendHandlerForTesting:nil];
            [liveProbe checkContentWorlds:view];
        });
    }];
    [self evaluateBiDi:@"Promise.resolve(typeof pageToken + '/' + document.querySelector('#result').textContent)" context:handle identifier:@1];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
{
    self.receivedScriptMessage = [message.name isEqual:@"notify"] && [message.body isEqual:@42] && message.frameInfo.mainFrame;
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message replyHandler:(void (^)(id, NSString *))reply
{
    if ([message.body isEqual:@"reject"]) {
        reply(nil, @"host rejected");
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        reply(message.body, nil);
    });
}

- (void)checkScriptMessageHandlers:(WKWebView *)view
{
    NSString *source = @"const handlers = window.webkit.messageHandlers;"
        "if (handlers.privateEcho || handlers.echo !== handlers.echo) throw Error('handler world or identity');"
        "globalThis.retainedHandler = handlers.echo;"
        "const payload = { value: '水', date: new Date(12345), list: [false, 42] };"
        "const reply = await handlers.echo.postMessage(payload);"
        "if (reply.value !== payload.value || reply.date.getTime() !== 12345 || reply.list[1] !== 42) throw Error('reply graph');"
        "try { await handlers.echo.postMessage('reject'); throw Error('expected rejection') } catch(e) { if (e.message !== 'host rejected') throw e }"
        "return (await handlers.notify.postMessage(42)) === undefined";
    [view callAsyncJavaScript:source arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
        if (error || ![value isEqual:@YES] || !self.receivedScriptMessage) {
            [self fail:error.description ?: @"Incorrect script message or reply"];
            return;
        }
        WKUserContentController *controller = view.configuration.userContentController;
        [controller removeScriptMessageHandlerForName:@"echo" contentWorld:WKContentWorld.pageWorld];
        [controller addScriptMessageHandlerWithReply:self contentWorld:WKContentWorld.pageWorld name:@"echo"];
        NSString *replacement = @"if (retainedHandler === webkit.messageHandlers.echo) throw Error('stale registration');"
            "try { await retainedHandler.postMessage(1); return false } catch (e) { return e.name === 'InvalidAccessError' }";
        [view callAsyncJavaScript:replacement arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id valid, NSError *replacementError) {
            if (![valid isEqual:@YES] || replacementError) {
                [self fail:replacementError.description ?: @"Removed message handler remained callable"];
                return;
            }
            NSString *isolated = @"if (webkit.messageHandlers.echo || typeof retainedHandler !== 'undefined') throw Error('world leak');"
                "return await webkit.messageHandlers.privateEcho.postMessage(73)";
            [view callAsyncJavaScript:isolated arguments:@{} inFrame:nil inContentWorld:[WKContentWorld worldWithName:@"first"] completionHandler:^(id result, NSError *worldError) {
                if (worldError || ![result isEqual:@73]) {
                    [self fail:worldError.description ?: @"Incorrect isolated-world message"];
                    return;
                }
                puts("WKScriptMessageHandler delivered page and named-world messages, replies and invalidation.");
                [self checkContentWorlds:view];
            }];
        }];
    }];
}

- (void)checkAsyncEvaluation:(WKWebView *)view
{
    unichar loneSurrogate = 0xD800;
    NSString *units = [NSString stringWithCharacters:&loneSurrogate length:1];
    NSArray *child = @[@3, NSNull.null];
    NSDictionary *args = @{ @"data": @{@"first": child, @"again": child, @"units": units, @"enabled": @YES},
        @"date": [NSDate dateWithTimeIntervalSince1970:12.345] };
    NSString *body = @"await new Promise(resolve => setTimeout(resolve, 5));"
        "const p = document.querySelector('#result'); p.textContent = 'Swift DOM';"
        "if (p.firstChild.parentNode !== p || p.firstChild.data !== 'Swift DOM') throw Error('text node');"
        "const span = document.createElement('span'); span.textContent = ' child';"
        "if (p.appendChild(span) !== span || p.textContent !== 'Swift DOM child') throw Error('element insertion');"
        "if ((await import('page-only')).world !== 0 || moduleRuns !== 1) throw Error('page module');"
        "if (data.first !== data.again || data.first[1] !== null || data.enabled !== true ||"
        "data.units.charCodeAt(0) !== 55296 || date.getTime() !== 12345) throw Error('arguments');"
        "return {then(resolve) {resolve(pageToken.n + data.first[0]); resolve(0)}}";
    [view callAsyncJavaScript:body arguments:args inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
        if (error || ![value isEqual:@45]) {
            [self fail:error.description ?: @"Incorrect asynchronous result"];
            return;
        }
        [view callAsyncJavaScript:@"await Promise.resolve(); throw new Error('async rejection')" arguments:@{} inFrame:nil
            inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
                if (value || error.code != WKErrorJavaScriptExceptionOccurred || ![error.userInfo[@"WKJavaScriptExceptionMessage"] containsString:@"async rejection"]) {
                    [self fail:error.description ?: @"Missing asynchronous rejection"];
                    return;
                }
                if (getenv("JAVASWIFTCORE_PROBE_MESSAGES"))
                    [self checkScriptMessageHandlers:view];
                else if (getenv("JAVASWIFTCORE_PROBE_WEBDRIVER"))
                    [self checkWebDriverScripts:view];
                else if (getenv("JAVASWIFTCORE_PROBE_BIDI"))
                    [self checkWebDriverBiDi:view];
                else
                    [self checkContentWorlds:view];
            }];
    }];
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action preferences:(WKWebpagePreferences *)preferences decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))reply
{
    if (getenv("JAVASWIFTCORE_PROBE_REDIRECT"))
        preferences._activeContentRuleListActionPatterns = @{ @"JavaSwiftCoreRedirect" : [NSSet setWithObject:@"http://127.0.0.1/*"] };
    reply(WKNavigationActionPolicyAllow, preferences);
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation
{
    if (view == self.automationView) {
        if (self.automationNavigationFinished) {
            void (^finished)(void) = self.automationNavigationFinished;
            self.automationNavigationFinished = nil;
            finished();
        }
        return;
    }
    if (self.loopbackCertificate)
        return;
    if (getenv("JAVASWIFTCORE_PROBE_MEMORY_SAMPLER")) {
        [self checkMemorySampler:view];
        return;
    }
    if (getenv("JAVASWIFTCORE_PROBE_MANIFEST")) {
        [view _getApplicationManifestWithCompletionHandler:^(_WKApplicationManifest *manifest) {
            if (![manifest.lang isEqualToString:@"de-DE-u-kn"] || ![manifest.name isEqualToString:@"Locale probe"]) {
                [self fail:manifest.lang ?: @"Missing manifest language"];
                return;
            }
            [self checkApplicationPage:view];
        }];
        return;
    }
    [self checkApplicationPage:view];
}

- (void)checkMemorySampler:(WKWebView *)view
{
    WKContextRef context = self.context;
    WKContextSetJavaScriptGarbageCollectorTimerEnabled(context, false);
    WKContextSetJavaScriptGarbageCollectorTimerEnabled(context, true);
    time_t start = time(NULL);
    WKDoubleRef interval = WKDoubleCreate(3);
    WKContextStartMemorySampler(context, interval);
    WKRelease(interval);
    time_t end = time(NULL);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        WKContextStopMemorySampler(context);
        NSString *pidHeader = [NSString stringWithFormat:@" Pid: %d\n", view._webProcessIdentifier];
        NSString *key = @"\tJavaSwiftCore Heap Objects";
        for (time_t second = start; second <= end; ++second) {
            NSString *filename = [NSString stringWithFormat:@"WebProcess%lld", (long long)second];
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:filename];
            NSString *report = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            if (![report containsString:pidHeader])
                continue;
            for (NSString *line in [report componentsSeparatedByString:@"\n"]) {
                if (![line hasPrefix:key])
                    continue;
                NSInteger count = [[line substringFromIndex:key.length] integerValue];
                if ((count > 0) != self.swiftEnabled) {
                    [self fail:@"Memory sampler reported an incorrect Swift object count"];
                    return;
                }
                printf("WebContent memory sampler counted %ld JavaSwiftCore objects.\n", (long)count);
                [self checkApplicationPage:view];
                return;
            }
        }
        [self fail:@"Missing WebContent memory sample"];
    });
}

- (void)checkApplicationPage:(WKWebView *)view
{
    NSString *script = @"pageToken.n += 2; const shared = [pageToken.n];"
        "const graph = {a:shared, b:shared, flag:true, date:new Date(12345), missing:undefined,"
        " units:String.fromCharCode(0xd800), '':'', holes:[, null], get skipped() {throw Error('getter')}};"
        "graph.self = graph; Promise.resolve().then(() => { shared.push(7) }); graph";
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        if (error || ![result isKindOfClass:NSMutableDictionary.class]) {
            [self fail:error.localizedDescription ?: @"Missing dictionary"];
            return;
        }
        NSMutableDictionary *graph = result;
        BOOL cycle = graph[@"self"] == graph;
        [graph removeObjectForKey:@"self"];
        NSString *units = graph[@"units"];
        if (!cycle || graph[@"a"] != graph[@"b"] || ![graph[@"a"] isEqual:(@[@42, @7])]
            || ![graph[@"date"] isEqual:[NSDate dateWithTimeIntervalSince1970:12.345]]
            || graph[@"flag"] != (__bridge id)kCFBooleanTrue || units.length != 1 || [units characterAtIndex:0] != 0xd800
            || ![graph[@""] isEqual:@""] || graph[@"missing"] || graph[@"skipped"] || ![graph[@"holes"] isEqual:(@[NSNull.null, NSNull.null])]) {
            [self fail:[NSString stringWithFormat:@"Unexpected result graph %@", graph]];
            return;
        }
        [view evaluateJavaScript:@"throw new Error('application exception')" completionHandler:^(id value, NSError *thrown) {
            if (value || thrown.code != WKErrorJavaScriptExceptionOccurred
                || ![thrown.userInfo[@"WKJavaScriptExceptionMessage"] containsString:@"application exception"]) {
                [self fail:thrown.description ?: @"Missing JavaScript exception"];
                return;
            }
            [self checkAsyncEvaluation:view];
        }];
    }];
}

- (void)webView:(WKWebView *)view didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler
{
    NSURLProtectionSpace *space = challenge.protectionSpace;
    if (!self.loopbackCertificate || ![space.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust]) {
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(space.serverTrust));
    NSData *leaf = chain.count ? CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)chain.firstObject)) : nil;
    if ([space.host isEqual:@"127.0.0.1"] && [self.loopbackCertificate isEqualToData:leaf])
        completionHandler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:space.serverTrust]);
    else {
        [self fail:@"Unexpected TLS peer for the loopback fixture"];
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    }
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self fail:error.localizedDescription];
}
@end

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 3 && argc != 4)
            return 1;
        [NSApplication sharedApplication];
        WKStringRef source = WKStringCreateWithUTF8CString("WebKit → Swift");
        JSStringRef copy = WKStringCopyJSString(source);
        WKStringRef roundTrip = WKStringCreateWithJSString(copy);
        bool stringsMatch = WKStringIsEqual(source, roundTrip);
        WKRelease(roundTrip);
        JSStringRelease(copy);
        WKRelease(source);
        if (!stringsMatch)
            return 1;
        WKWebViewConfiguration *configuration = [[WKWebViewConfiguration alloc] init];
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        if (getenv("JAVASWIFTCORE_PROBE_INSPECTOR"))
            configuration.preferences._developerExtrasEnabled = YES;
        BOOL found = NO;
        for (_WKFeature *feature in [WKPreferences _features]) {
            if ([feature.key isEqualToString:@"JavaSwiftCoreClassicScriptsEnabled"]) {
                [configuration.preferences _setEnabled:!strcmp(argv[2], "YES") forFeature:feature];
                found = YES;
            } else if (argc == 4 && [feature.key isEqualToString:@"SpeculationRulesPrefetchEnabled"]) {
                [configuration.preferences _setEnabled:YES forFeature:feature];
            }
        }
        if (!found) {
            fprintf(stderr, "VM probe failed: missing JavaSwiftCore preference\n");
            return 1;
        }
        __attribute__((objc_precise_lifetime)) ApplicationProbe *probe = [[ApplicationProbe alloc] init];
        probe.swiftEnabled = !strcmp(argv[2], "YES");
        if (getenv("JAVASWIFTCORE_PROBE_MESSAGES")) {
            [configuration.userContentController addScriptMessageHandler:probe name:@"notify"];
            [configuration.userContentController addScriptMessageHandlerWithReply:probe contentWorld:WKContentWorld.pageWorld name:@"echo"];
            [configuration.userContentController addScriptMessageHandlerWithReply:probe contentWorld:[WKContentWorld worldWithName:@"first"] name:@"privateEcho"];
        }
        if (argc == 3) {
            // This fixture uses the process-pool SPI to load its native WebContent probe.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            _WKProcessPoolConfiguration *poolConfiguration = [[_WKProcessPoolConfiguration alloc] init];
            if (probe.swiftEnabled || getenv("JAVASWIFTCORE_PROBE_NO_JIT_CONTROL"))
                poolConfiguration.JITEnabled = NO;
            poolConfiguration.injectedBundleURL = [NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:@"ApplicationVMProbe.bundle"];
            configuration.processPool = [[WKProcessPool alloc] _initWithConfiguration:poolConfiguration];
            if (getenv("JAVASWIFTCORE_PROBE_BIDI") || getenv("JAVASWIFTCORE_PROBE_WEBDRIVER")) {
                probe.automation = [[_WKAutomationSession alloc] initWithConfiguration:[_WKAutomationSessionConfiguration new]];
                probe.automation.delegate = probe;
                probe.automationConfiguration = configuration;
                [configuration.processPool _setAutomationSession:probe.automation];
            }
            WKContextInjectedBundleClientV0 client = { .base = { 0, (__bridge const void *)probe },
                .didReceiveMessageFromInjectedBundle = didReceiveBundleMessage };
            probe.context = (__bridge WKContextRef)configuration.processPool;
            WKContextSetInjectedBundleClient(probe.context, &client.base);
#pragma clang diagnostic pop
            [configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"const injectedAtStart = 35;"
                injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
            [configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"pageToken.n += 2;"
                injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
            for (NSString *name in @[@"first", @"second"]) {
                WKContentWorld *world = [WKContentWorld worldWithName:name];
                NSString *start = [name isEqual:@"first"] ? @"const privateValue = 10; let clicks = 0" : @"const privateValue = 20; let clicks = 0";
                [configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:start
                    injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:world]];
                [configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"document.getElementById('result').addEventListener('click', () => { clicks++ })"
                    injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES inContentWorld:world]];
            }
        }
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSRect bounds = NSMakeRect(0, 0, 600, 400);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:bounds styleMask:NSWindowStyleMaskTitled
            backing:NSBackingStoreBuffered defer:NO];
        WKWebView *view = [[WKWebView alloc] initWithFrame:bounds configuration:configuration];
        if (argc == 4) {
            probe.loopbackCertificate = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[3]]];
            if (!probe.loopbackCertificate)
                return 1;
        }
        view.navigationDelegate = probe;
        window.contentView = view;
        [window orderFront:nil];
        if (getenv("JAVASWIFTCORE_PROBE_REDIRECT")) {
            NSString *replacement = [url.absoluteString stringByAppendingString:@"\\1.svg"];
            NSArray *rules = @[@{ @"trigger": @{ @"url-filter": @"/original-(pixel)[.]svg$" },
                @"action": @{ @"type": @"redirect", @"redirect": @{ @"regex-substitution": replacement } } }];
            NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rules options:0 error:nil] encoding:NSUTF8StringEncoding];
            [[WKContentRuleListStore defaultStore] compileContentRuleListForIdentifier:@"JavaSwiftCoreRedirect" encodedContentRuleList:json
                completionHandler:^(WKContentRuleList *list, NSError *error) {
                    if (!list) {
                        [probe fail:error.description];
                        return;
                    }
                    [configuration.userContentController addContentRuleList:list];
                    [view loadRequest:[NSURLRequest requestWithURL:url]];
                }];
        } else
            [view loadRequest:[NSURLRequest requestWithURL:url]];
        [NSApp run];
    }
}
