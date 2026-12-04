# JavaSwiftCore

JavaSwiftCore is a Swift interpreter targeting the observable behavior of JavaScript in JIT-disabled WebKit. It runs scripts independently of JavaScriptCore. Compatibility is partial. The project builds a command-line interpreter, an upstream test shell and an experimental page-script backend for macOS WebKit MiniBrowser.

The standalone interpreter matched JIT-disabled JavaScriptCore’s verdict on all 102,362 default Test262 scenarios in WebKit-7625.2.8.11.9. Both engines passed 86,966 and failed 15,396. In the full WebKit stress run, JSC alone passed 2,800 of 25,072 configurations, including 368 in the lockdown subset. [Test262, stress and lockdown results for the current interpreter](TestResults/WebKit-7625.2.8.11.9/standalone-runs/ac64cff35acf/summary.md) · [Extended lockdown and watchdog comparisons on the first-push build](TestResults/WebKit-7625.2.8.11.9/standalone-runs/cfeef638430a/summary.md)

## Run a script

The Swift package requires Swift 6.2 or newer and targets macOS 11 or newer. The differential runner also needs Python 3 and a WebKit JSC shell with the test-realm API and runtime options.

~~~sh
swift run swiftjs -e 'const twice = x => x * 2; [1, 2, 3].map(twice)'
python3 Tools/compare.py -e 'try { throw new TypeError("bad input") } catch (e) { e.name }'
python3 Tools/compare.py
python3 Tools/compare.py -e 'let log=[]; Promise.resolve(4).then(x=>log.push(x)); log.push(1);' --after-jobs 'log'
~~~

The CLI accepts an expression, a UTF-8 file, or standard input and prints a JSON result. The second command compares one script with JSC. The third compares the bundled corpus. The fourth compares a second script after both hosts drain promise jobs in the original realm. Pass file paths to compare your own scripts. The runner uses the JSC environment variable, a jsc executable on PATH, or the macOS framework helper. Select another build with the --jsc option.

## Interactive shell

Run `swift run swiftjs-jsc` to start a REPL. It keeps one JavaScript realm and echoes results in JSC’s console format.

~~~text
>>> const twice = x => x * 2;
undefined
>>> [1, 2, 3].map(twice)
[2,4,6]
>>> quit()
~~~

The `...` prompt continues an incomplete expression or statement. Use `quit()` or Ctrl-D to exit. To execute a script before opening the prompt, run `swift run swiftjs-jsc -i script.js`.

## Verify the corpus

GitHub Actions executes every corpus script in Swift and compares its serialized value or exception with a recording from the pinned JIT-disabled WebKit build. Recording and replay use `America/Los_Angeles` so the local-date tests exercise daylight-saving transitions. A separate step executes every script in the runner’s system JSC and reports differences between the two WebKit releases. A shell failure, timeout or malformed response fails either step. Run the same Swift check locally after `swift build`. Regenerating the recording requires the native executable and framework identified in the release receipt.

~~~sh
python3 Tools/pinned_corpus.py check-swift --interpreter .build/debug/swiftjs
python3 Tools/pinned_corpus.py record --jsc-library-dir /path/to/pinned/WebKitBuild/Release
~~~

The Swift library exposes a JavaScriptRealm. Separate calls to evaluate on the same realm share lexical bindings, globals, functions and object identities. The host can call `drainJobs()` between evaluations to run queued promise reactions. The host can call `runReadyTasks()` to deliver pending atomic notifications and perform a microtask checkpoint after each. The convenience evaluate function creates a fresh realm. The swiftjs-jsc executable starts with a fresh realm and preserves individual file boundaries and strict-mode settings. Its test host can create additional realms with independent globals, lexical bindings and intrinsic objects. Objects passed between these realms retain their identity. It accepts local ECMAScript modules with `-m` or `--module-file`. The library exposes host callbacks for resolving and reading modules. The standalone shell resolves relative paths and local file URLs.

## Run page JavaScript in macOS MiniBrowser

The patched WK2 MiniBrowser uses JavaSwiftCore by default. Each WebCore document owns a Swift realm shared by classic scripts, inline and external modules, event handlers, timers, JavaScript URLs and application-injected scripts. Each named `WKContentWorld` has its own Swift globals, wrappers, listeners, timers, import map and module cache for that document. A navigation creates fresh realms. `WKWebView.evaluateJavaScript` and `callAsyncJavaScript` run in the requested world. Asynchronous calls receive Foundation argument graphs and settle through the page event loop. JavaSwiftCore parses each module, discovers its dependencies, links the graph and executes its bytecode. Dynamic imports, JSON import attributes and top-level await use the same Swift realm. JavaSwiftCore parses and merges import maps, resolves scoped and prefix mappings, and supplies integrity metadata. WebCore provides the URL parser and fetches resources with its usual CSP, CORS, MIME and integrity checks. Relative imports use the final response URL after redirects. Concurrent imports share pending requests and reuse parsed modules. Classic page scripts and import maps reach Swift as source text. WebCore also passes speculation rules directly to its rules parser. Document rules match link URLs using the Swift regular-expression engine. A live HTTPS fixture verifies that a matching link is prefetched and a nonmatching link is skipped. Style-triggered speculation rules and native animation microtasks share the document’s Swift promise-job queue. WebCore can queue this work during layout before installing page-script bindings.

From the JavaSwiftCore checkout, set the WebKit path to the pinned WebKit-7625.2.8.11.9 release and run the following commands.

~~~sh
webkit=/absolute/path/to/WebKit
python3 Tools/prepare_minibrowser.py --webkit "$webkit"
"$webkit/Tools/Scripts/build-webkit" --release --only="Everything up to MiniBrowser" --architecture="$(uname -m)" WK_MINIBROWSER_WK2_ONLY=YES
python3 Tools/test_minibrowser.py --webkit "$webkit"
python3 Tools/test_minibrowser_background.py --webkit "$webkit"
~~~

The `WK_MINIBROWSER_WK2_ONLY=YES` build uses WKWebView for every MiniBrowser window and drops WebKitLegacy from the framework dependency chain. Omit that setting to build the original WK1 and WK2 development profiles. The preparation command also upgrades checkouts with any earlier patch stage. Rerun preparation and the WebKit build after changing the interpreter or its WebKit bindings. The browser test serves its fixtures on loopback and runs MiniBrowser with both engines. It checks a shared binding across script types, redirected dependencies, asynchronous imports, real event dispatch, JavaScript links, and a fresh realm on reload. A separate page exercises blocked inline code, denied string compilation, an incorrect module MIME type and a failed integrity check. The module-graph test checks cycles, repeated syntax errors and allowed and denied cross-origin requests.

For an interactive run, serve the fixture directory with `python3 -m http.server 8000 --bind 127.0.0.1 --directory Integration/WebKit` and run the following in a second terminal with the same `webkit` path.

~~~sh
"$webkit/Tools/Scripts/run-minibrowser" --release -- --url http://127.0.0.1:8000/smoke.html -UseWebKit2ByDefault YES -JavaSwiftCoreClassicScriptsEnabled YES
~~~

The window title should become **JavaSwiftCore — page scripts passed**. The MiniBrowser feature is named **JavaSwiftCore page scripts**. Reload after switching engines. Passing `-JavaSwiftCoreClassicScriptsEnabled NO` selects JavaScriptCore for comparison. Starting MiniBrowser in Swift mode disables the C++ JIT for its WebContent process pool. That process setting lasts until the browser exits.

JavaSwiftCore uses Swift’s C++ interoperability to call WebCore for 181 distinct DOM member names generated from WebKit’s Web IDL. Scripts can create elements, document fragments and character data, traverse mixed node trees, read and write text, insert or remove children, query CSS selectors, read attributes and measure live layout. The Swift bindings expose a live, identity-preserving `childNodes` list and static `querySelectorAll()` results with indexed access, property descriptors and iteration. The generator also binds 246 reflected HTML attributes across 57 interfaces using WebKit’s own IDL getter and setter selection. For example, `img.src` resolves against the document URL, `label.htmlFor` updates the native `for` attribute, and `button.disabled` reflects attribute presence. WebCore runs scripts inserted into the document through its normal script-element lifecycle. The Swift setter for script-element text uses WebCore’s Trusted Types check. Swift owns the JavaScript wrappers and their prototypes. WebCore owns the rendered document and supplies the values. The page also has `window`, `self`, `document.title`, and HTML element clicks. WebCore generates the available event-handler names directly from its Web IDL, including build flags, document settings, and secure-context checks. Markup handlers, event-handler properties, and registered listeners run on WebCore events. The bridge exposes the event type, targets, cancellation and propagation controls. WebCore invokes Swift listeners directly and schedules timeout and interval callbacks through native DOM timers. Swift runs those callbacks and drains its promise jobs and microtasks. The document policy gates string compilation. DOM coverage and ECMAScript compatibility are partial, and the interpreter's resource limits apply. Web Inspector evaluations still use JavaScriptCore. Swift-mode CSS selector queries and style rules use WebCore’s selector interpreter, including `:has()` and cached queries.

Dedicated, shared, and service workers each have a Swift realm for the lifetime of their WebCore global scope. Classic workers support `importScripts()`, and module workers use WebKit’s module fetcher. Windows and workers can construct URLPattern objects, test URLs, and read named captures from WebCore’s URL parser and the Swift regular-expression engine. The Swift window fixture runs all 367 URLPattern cases from the pinned Web Platform Tests. WebCore checks available native stack space while Swift parses nested scripts. Workers can exchange messages and transferable ports and buffers, start timers, and fetch resources. Service workers can extend events with `waitUntil()`, intercept requests with `respondWith()`, and register static routes with `InstallEvent.addRoutes()`. WebKit’s network process selects the route for each request. WebKit handles thread scheduling, termination, origin checks, and service worker registration.

Audio and CSS paint worklets run module code, constructors and callbacks in their own Swift realms. The CSS Painting API must be enabled in MiniBrowser for paint worklets. The background tests exercise real worker connections, a service worker fetch, offline audio sample output and an onscreen paint callback. Paint supports a subset of the 2D drawing API. Audio buffers are copied across the binding on each render quantum, and real-time performance has not been validated. The bridge currently supports ordinary ArrayBuffer transfers and buffered Fetch bodies. Sharing SharedArrayBuffer across these realms and streaming Fetch bodies remain open.

### JavaScriptCore dependency

In Swift mode, worker creation, worklet registration, Fetch, and message ports call WebCore directly. WebKit handles resource loading, security checks, message delivery, painting, and audio rendering. JavaSwiftCore runs the JavaScript callbacks and encodes messages in WebKit’s structured-clone wire format. Transferred ports travel through WebKit’s port channel. Swift also interprets Web IDL options for Fetch, workers, service workers, Web Audio, and worklets. The adapter checks the numeric mapping against WebCore’s native enums at compile time. Swift snapshots binary Fetch bodies and Blob parts. WebCore carries their bytes in native Blobs and shared buffers.

Classic WebDriver runs its synchronous and asynchronous JavaScript functions in the Swift document realm. WebKit’s automation helper serializes node handles there, and native layout queries resolve those handles against the owning document. The BiDi fixture reads page lexical bindings and a rendered DOM node after awaiting a promise. A second fixture checks that a new window has its own realm identifier on `about:blank` and receives a different identifier after navigation.

WebKit’s injected-bundle object count and explicit garbage collection include the page and isolated Swift worlds. The heap fixture retains 1,024 JavaScript objects, collects, drops the reference, and collects again. It checks that the count falls and that the page still renders. Worker memory-pressure callbacks collect their Swift heaps on the worker thread. The Cocoa memory sampler reports the number of objects in Swift document heaps. Both the sampler and explicit collection passed the live WebContent VM check.

The arm64 macOS release build exercised module imports and DOM events, JavaScript URL navigation and frame replacement, Trusted Types blocking, HTML form validation, binary Fetch and Blob bodies, transferable buffers and ports, dedicated and shared workers, service-worker fetch interception, and audio and paint worklets without creating a JavaScriptCore VM in WebContent. The DOM fixture checks connected and detached wrapper identity, DOM mutation and synchronous execution of a dynamically inserted script. The selector fixture covers exception identity and style invalidation. During the expanded DOM fixture, WebContent called the Swift-to-WebCore adapter 196 times. An earlier trace of the DOM fixture recorded zero hits at 801 callable entry points imported from JavaScriptCore by WebCore and WebKit. The JavaScriptCore control made zero Swift adapter calls and created one main VM. The audio fixture checks the rendered samples. The paint fixture waits for WebKit to invoke the Swift painter on a visible tile.

**The Release MiniBrowser still requires JavaScriptCore.framework.** In the measured arm64 macOS Release build, WebCore directly imported 747 symbols from JavaScriptCore and WebKit imported 91. Linking without the framework leaves references from generated DOM wrappers, Web Inspector evaluation and the C API used by WebExtensions. The macOS Xcode setting `WK_LINK_JAVASCRIPTCORE=NO` selects Swift for documents, workers and worklets at compile time, uses WebCore’s CSS selector interpreter, and removes the explicit framework link and Swift’s implicit framework requests. The `MiniBrowserWithWebKitServices` Xcode scheme builds the WK2 browser, WebCore, WebKit, Web Inspector and the browser services. With the framework link disabled, its build graph has no JavaScriptCore.framework target. WebCore must still resolve all engine symbols before MiniBrowser can launch from these products.

~~~sh
"$webkit/Tools/Scripts/build-webkit" --release --only=MiniBrowserWithWebKitServices --architecture="$(uname -m)" WK_MINIBROWSER_WK2_ONLY=YES WK_LINK_JAVASCRIPTCORE=NO
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-linkage
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page application --behavior-only --require-no-jsc-image
~~~

Use a separate prepared checkout for this build to keep its products separate from the dual-engine control. The linkage check follows the app and its local XPC services. The application check executes scripts, inspects the UI and WebContent processes, and verifies the rendered page.

WebCore and WebKit share the interpreter in `libJavaSwiftCore`. In a process without JavaScriptCore, native clients can execute Swift JavaScript, call the WebKit import-map and regular-expression APIs, search Inspector content, convert ECMAScript numeric strings, create host-class definitions and exchange UTF-16 strings and property-name lists. The shared library also supplies WebKit’s source identifiers, sanitized source URLs and code-block hashes. Swift serializes AVFoundation metadata cues directly into WebCore’s structured-clone format. WebKit’s manifest parser uses Swift to validate language tags and ICU to canonicalize them. It matched the pinned build on 38,285 language-tag inputs. Both engines share a single immutable table of well-known property keys. A native import-map client matched all 217 resolutions in the pinned Web Platform Tests. A separate comparison matched the original engine on 18,021 string-to-number conversions, including non-decimal integer rounding and overflow. On macOS, JavaSwiftCore also parses content-rule URL filters for WebCore’s network filter compiler and captures regular-expression matches for redirect substitutions. The content-rule fixture registers a real rule, loads the rewritten URL and checks the rendered page.

WebGPU uses a separate shared library for WTF and bmalloc. Its standalone test creates and releases a GPU instance without loading JavaScriptCore. Web Inspector’s JSON protocol objects, dispatchers, Cocoa remote inspection transport, agent registry, frontend initialization and command routing, target routing, console message buffering and script stack transport live in `libWebInspectorProtocol`. Swift supplies script URLs, lines, columns and function names to WebCore’s console. Its standalone test registers targets, exercises inspection policy, pauses and resumes a worker target and routes commands and events without loading JavaScriptCore. The original-engine Inspector control also opens Web Inspector, registers an extension and reads the live inspected document through the protocol.

On arm64 macOS, the Swift C API implements construction and type checks for undefined, null, booleans and numbers. Its number encodings matched JavaScriptCore across 131,085 cases. A native JSContext control consumed the Swift representations, including negative zero. WebContent applies the disabled-JIT launch configuration through `libWebKitProcessConfiguration`. Its standalone test checks the launch decision, option finalization and a late debugger request in a process without JavaScriptCore.

The native WKWebView test observed JavaScriptCore mapped in both the UI and WebContent processes. On arm64 macOS, both processes finished the Swift test without a main VM, interpreter opcode tables or a reservation for JavaScriptCore’s object-structure heap. The UI and network processes now skip engine startup in this profile. The UI test observed unfinalized JavaScriptCore options after browsing, and a native embedder control subsequently created a JSContext and evaluated a script. WebContent still initializes native engine options at launch. The Swift page completed without a JavaScriptCore executable allocator or an installed access-fault handler. The original-engine control with its JIT disabled still executed WebAssembly. In the original-engine control, WebContent initialized its interpreter, main VM, structure heap and executable allocator. GPU and Model services keep WebKit’s permanent prohibition on C++ VM creation and entry, including protection of the opcode pages, and skip the structure heap reservation. On arm64e, WebKit retains the original interpreter startup sequence for the hardened Mach exception handler. WebKit’s generated DOM wrappers, Web Inspector and parts of process configuration still reference JavaScriptCore.

The page checks use LLDB to count VM constructions on every thread in each new local WebContent process. They inspect WebCore’s main-VM pointer and watch image-load notifications from launch through completion to detect JavaScriptCore.framework. Use `--require-no-jsc-image` to make the mapped framework a test failure. Use `--behavior-only` to run the same page assertions on a host without debugger access. Script fixtures request a CSS image after checking their results. The application fixture also uses a native WebContent bundle to inspect the live main-VM pointer and loaded images after the scripts finish. On arm64 macOS it also reads the low-level interpreter’s initialization state in both processes and checks the structure heap reservation in each process and the WebContent executable allocator. It then takes a snapshot of the rendered page. These measurements run with `--behavior-only` as well. For the application fixture, combining it with `--require-no-jsc-image` checks the loaded images in both live processes without a debugger. The fixture covers document-start and document-end injection, named-world isolation, asynchronous settlement and rejection, cyclic return values, dates, UTF-16 strings, CSS matching and layout. The HTML and XHTML fixtures count C++ script-source objects while loading a blocking stylesheet, external JavaScript and a module. The HTML fixture also waits for the browser to prefetch a second document over loopback HTTPS. Both source fixtures rendered with zero C++ script-source constructions in Swift mode. The animation fixture waits for a CSS animation to finish and checks which engine queued its native microtask. The worker-error fixture checks uncaught exceptions, parse errors and the identity of a value thrown through nested `importScripts()` calls. The DOM fixture checks live layout, element identity and Web IDL receiver checks, and counts calls from Swift into WebCore. Its JavaScriptCore control expects zero Swift adapter calls and a main VM. The enum-options fixture exercises accepted and rejected Fetch and worker options in both engines. The import-map, HTML form and binary-body probes also count calls to WebKit’s native import-map, regular-expression and ArrayBuffer APIs. The regular-expression API uses the shared Swift engine. These can run independently of a VM. The linkage check follows MiniBrowser and its local WebKit XPC services, including WebContent, networking and GPU processes. It exits unsuccessfully while any of their local binaries links JavaScriptCore.framework.

~~~sh
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-swift-runtime
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-process-configuration
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page content-rule --behavior-only
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-webgpu
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-inspector-protocol
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-no-webkitlegacy
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-linkage
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page application --behavior-only --require-no-jsc-image
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page static --require-no-jsc-image

for page in static application application-control script-messages script-messages-control inspector-syntax inspector-syntax-control webdriver webdriver-control webdriver-bidi webdriver-bidi-control webdriver-realms webdriver-realms-control heap heap-control manifest manifest-control memory-sampler memory-sampler-control inspector-control sources sources-control url-pattern url-pattern-control url-pattern-worker url-pattern-worker-control service-routes service-routes-control xml-sources xml-sources-control worker-errors worker-errors-control animation animation-control selectors selectors-control dom dom-control enum-options enum-options-control navigation navigation-result navigation-result-control trusted-navigation trusted-navigation-control form form-control modules import-map import-map-control fetch binary-body binary-body-control ports worker worker-fetch shared-worker service-worker paint-worklet audio-worklet control; do
    python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page "$page" || break
done
~~~

## Upstream compatibility

The full Test262 comparison requires Ruby and a WebKit checkout containing JSTests/test262 and Tools/Scripts. This command runs WebKit’s own driver against both engines and writes paired per-scenario verdicts, diagnostics and summary counts. Choose a fresh output directory for a new run.

~~~sh
swift build -c release
ruby Tools/compare_test262.rb \
    --webkit /path/to/WebKit \
    --swift-shell .build/release/swiftjs-jsc \
    --jsc /path/to/jsc \
    --watchdog-ms 0 --match-verdicts \
    --output .build/test262-comparison
~~~

For a local macOS WebKit build, pass its shell to `--jsc` and its framework directory to `--jsc-library-dir`. The launcher records the JavaScriptCore framework and executable hashes and checks the native JIT setting. When reusing results, the same options verify the reference identity.

The command above verifies that JSC disabled its JIT and selects the upstream Test262 default of no CPU deadline. Omitting `--watchdog-ms` selects the project’s ten-second CPU limit for both shells. On macOS the Swift watchdog measures the executing thread’s CPU time. The driver uses the unmodified Test262 harness, ignores upstream expectations and runs every mode in the import. The report checks the set of paths and modes and counts positive scripts separately from expected-error tests.

With `--match-verdicts`, exit status 0 means both engines received the same verdict on every scenario. Without it, exit status 0 requires both engines to pass every scenario. Exit status 1 identifies an unmet criterion, and status 2 indicates a runner error. The JSON report includes both criteria and the per-scenario file includes each engine’s first diagnostic. A passing negative test establishes that the harness accepted the exception class. Two failing verdicts can have different causes.

The pinned WebKit release is WebKit-7625.2.8.11.9. Results from the interpreter-profile stress suite include JavaScript, WebAssembly and JSC shell tests. The Swift shell requires the Test262 async harness to signal successful completion exactly once and fails pending or rejected tests that never signal success. Some upstream expected-failure cases accept any failing subprocess, including an unsupported shell mode. The report records both shell exit codes and compares the full captured output on paired passes. A test can print a failed assertion and still exit successfully. Output differences and plans without uniquely attributable output are counted separately. [Earlier standalone compatibility results](TestResults/WebKit-7625.2.8.11.9/standalone-coverage/summary.md) · [Previous paired results and stress profile](TestResults/WebKit-7625.2.8.11.9/engine-parity/summary.md)

The standalone shell supports `--useExplicitResourceManagement=1` for `using`, `await using`, disposable stacks, iterator disposal and suppressed errors. The `--useTemporal=1` option enables nanosecond-precision instants, ISO date arithmetic, time-zone transitions and calendar-relative duration comparison, totals and rounding. Non-ISO calendar operations still have gaps. The `--useShadowRealm=1` option enables isolated globals, callable wrappers and module export imports. Child realms inherit the selected language features. The experimental iterator methods use JSC’s `--useIteratorChunking=1`, `--useIteratorIncludes=1` and `--useIteratorJoin=1` switches. Child realms and test agents inherit these switches.

To compare an opt-in feature, add `--feature Temporal --test-only test/built-ins/Temporal` to the command above and choose a fresh output directory. The runner also accepts `--feature import-defer`, `--feature ShadowRealm`, `--feature explicit-resource-management` and repeated `--test-only` paths. Its JSON summary records the feature switches and watchdog applied to each launched shell. Use a separate output directory and `--watchdog-ms N` to reproduce a timeout with a different deadline.

Each new Test262 run records its executable hash, arguments, WebKit revision and result hash beside the upstream YAML. The comparison checks those records before reusing a run. Older YAML without a launch record is identified as such in the summary.

The test shell implements the observable no-JIT behavior of JSC’s optimization hints, tier queries, `testLoopCount`, `load`, `loadString` and nested microtask checkpoints. The paired stress runner uses the same no-JIT settings, upstream plans and ten-second wall-clock timeout on both engines. It seeds the Ruby driver so that WebKit selects the same randomized plan options for both shells. It preserves exit statuses, including timeouts accepted by upstream expectations. It needs the Ruby dependencies used by WebKit, a `timeout` or `gtimeout` executable, and the recorded driver adjustments for the standalone Swift shell. [Driver patch](TestResults/WebKit-7625.2.8.11.9/swift-profile.patch)

From JavaSwiftCore, apply the patch once to a fresh checkout of the pinned revision.

~~~sh
git -C /path/to/WebKit apply "$PWD/TestResults/WebKit-7625.2.8.11.9/swift-profile.patch"
~~~

Run the comparison against that patched checkout.

~~~sh
python3 Tools/compare_stress.py --webkit /path/to/WebKit \
    --swift-shell .build/release/swiftjs-jsc --jsc /path/to/jsc \
    --output .build/stress-comparison --jobs 8 --timeout 10
~~~

The ten-second wall-clock cap above is the project’s comparison setting. WebKit’s own driver starts with 120 seconds and scales its effective timeout with worker count. For a separate longer comparison, use `--timeout 120 --watchdog-ms 120000` and a fresh output directory. The Swift shell receives the elapsed-time allowance for agent waits and timers through `SWIFTJS_AGENT_WAIT_MS`. The launcher records both limits and each upstream plan can still supply its own CPU watchdog.

Add `--wasm-no-jit` to select WebKit’s separately scheduled WebAssembly interpreter tests. The upstream driver generates the `.wasm-no-jit` configurations when its full platform inventory is enabled. Both launchers still pass `--useJIT=false`.

The Swift interpreter executes WebAssembly modules in safe Swift. MiniBrowser uses WebCore’s process settings and the current document or worker content security policy to control compilation. The verification report includes the complete 1,079-configuration WebAssembly run, the TypedArray prototype suite, and both MiniBrowser controls. [Interpreter and browser verification](TestResults/WebKit-7625.2.8.11.9/runtime-verification/summary.md)

Add `--lockdown-only` to run every WebKit lockdown configuration on both shells. WebKit assigns different plan IDs to this filtered run, so use a fresh output directory and a native reference generated with the same option.

The comparison exits successfully only when both shells pass every scheduled configuration with the same exit status and identical captured output. The JSON report also gives the upstream verdict counts. Scripts that print dates, timings or machine-dependent values can pass their own assertions and still produce different bytes.

The stress runner inspects the native JSC executable for the same build marker that WebKit uses to select conditional tests. Both engines receive that selection. A stripped system shell can lack both marker symbols. In that case the driver logs the omission and the profile receipt records `undetermined`. To exercise the verified selection of a local macOS WebKit build, supply its `jsc` executable and `--jsc-library-dir /path/to/WebKitBuild/Release`. The receipt identifies the native feature probe, timeout settings and worker count.

## Implemented language features

- Functions, closures, arrow functions, defaults, destructuring and rest parameters, calls, constructors, mapped and unmapped arguments objects, direct and indirect eval, and dynamic function construction.
- Classes with base and derived constructors, public and private fields, methods and accessors, static initialization blocks, `super`, private brand checks, and `new.target`.
- Synchronous and asynchronous generators, yield delegation, custom iterators, iterator closing, `for await…of`, promises, async functions and FIFO promise jobs.
- Lexical bindings, function and var hoisting, sloppy-mode block functions, deletable eval bindings, shared script realms, blocks, branches, switch, loops, labelled break and continue, return, `with` environments, and exception handling including finally.
- UTF-16 strings and property names, Unicode identifiers, numeric separators and base prefixes, Number and BigInt arithmetic, tagged templates with cached frozen template objects, template substitution, short-circuit operators, logical assignment and optional chaining.
- Object literals, prototype lookup, getters and setters, property descriptors, symbol keys, object rest and spread, destructuring declarations and assignments, sparse arrays and callback-based array methods.
- RegExp literals and constructors, captures, backreferences, lookahead, lookbehind, scoped flags, match indices, Unicode properties, Unicode string sets, and the String matching, searching, replacement and split protocols. The Swift matcher works on UTF-16 and implements backtracking without native regex APIs.
- All twelve typed-array element kinds, ArrayBuffer, resizable buffers, shared buffers, DataView, endian-specific reads and writes, and Uint8Array hex and Base64 methods. Aliased views use a single Swift byte store. The worker-agent host on macOS 15 and newer uses synchronized Swift byte storage for cross-agent Atomics, blocking waits, notifications and asynchronous waiter jobs. Agents execute independently and can broadcast shared buffers. Earlier systems use the single-agent host.
- Module graphs with static imports, live bindings, re-exports, namespace objects, cycles, dynamic imports and top-level await. The shell also loads JSON modules with import attributes.
- Insertion-ordered Map and Set, weak collections, set algebra, grouping, and synchronous iterator helpers. Proxy and Reflect support property, enumeration, prototype and function traps.
- Date arithmetic, host time zones, JSON parsing and serialization with source-aware revivers, exact binary64 decimal formatting, UTF-16 text operations, and additional Array, Math and URI functions.
- Intl.Locale and locale canonicalization, Collator, DisplayNames, ListFormat, NumberFormat, PluralRules, RelativeTimeFormat, DateTimeFormat and Segmenter have partial implementations. Locale data comes from Unicode CLDR 48 and IANA tzdb 2025b. [Locale table generator](Tools/generate_locale_data.py) Duration formatting supports ISO strings, property bags, digital clocks and localized parts. Number formatting includes decimal-string rounding, compact notation and scientific and engineering exponents.

The Swift collector traces reachable objects and lexical environments, including suspended generators. Weak maps and weak sets release dead object keys. WeakRef keeps a dereferenced object alive until the end of the job, and FinalizationRegistry schedules cleanup through the shell task queue. Local symbols are retained conservatively. Remaining differences include language and Intl edge cases, long-running scripts, WebAssembly and WebKit host objects. The CLI reports recognized unsupported operations and resource limits separately. Unimplemented syntax can also produce a JavaScript exception.

## Differential results

The project-owned runner starts fresh processes for each script and verifies the reference shell’s effective useJIT option. Strings compare as UTF-16 units, numbers as binary64 bits with signed zero and a canonical NaN, and BigInts as signed decimal integers. Plain objects and arrays compare as graphs of ordered own data properties, preserving holes, aliases and cycles. Symbol comparisons preserve local identity, descriptions, registered keys and well-known names. The graph format includes Date time values, ordered Map and Set entries, RegExp source, flags and lastIndex, backing bytes, buffer identity, and view offsets and lengths. Returning and throwing a value are distinct outcomes.

The comparison checks exception class and serialized own data, including the message, whenever the Swift result contains the thrown value. A result containing only an exception class is compared by class. The wire format omits diagnostic stacks and source locations. Some returned values, including user functions and objects with accessor properties, exceed that format. A serialization failure, process failure, mismatch, unsupported feature or timeout fails the case.

## Memory safety and execution limits

Every Swift target enables strict memory safety and treats warnings as errors. The audit checks the resolved SwiftPM configuration and scans project Swift sources for safety escape hatches, unreviewed imports and native source files. The interpreter uses the Swift standard library. Its audited Foundation imports provide scalar math, clocks, time zones, Unicode text services and localized formatting in `NumberMath.swift`, `DateHost.swift`, `LunarCalendar.swift`, `HostText.swift` and `HostNumber.swift`. The macOS document bridge uses Foundation for Objective-C interoperability with WebCore. The standalone hosts use Foundation for file and JSON I/O and dedicated threads with 32 MiB stacks for the shells and their worker agents. The agent host uses Dispatch semaphores for waits and Synchronization.Mutex for shared buffer access. The toolchain, Swift runtime, standard library and underlying platform services are trusted dependencies.

~~~sh
python3 Tools/check_safety.py
swift test
swift test -c release
python3 -m unittest discover -s Tests/Runner
python3 Tools/compare.py
~~~

The parser emits bytecode, and the VM keeps its own guest call frames. Realms on one agent share an indexed object heap. Lexical scopes are reclaimed when their final handle is released. Closures, suspended generators and module imports retain the scopes they need. Sweeping releases unreachable objects and empty heap pages while preserving live object identities. Collection is conservative while Swift closures, pending jobs or nested host calls hold guest values.

The library accepts sources up to 512 KiB, bounds its recursive parser at 16 nesting steps, and enforces a two-million-instruction budget per script. The standalone hosts permit 128 nesting steps. The upstream test shell accepts files up to 8 MiB, allows up to 32 × 1,048,576 UTF-16 units for string concatenation, padding, repetition and nested eval input, and checks a ten-second watchdog. Agent groups allow up to 32 running workers. Ordinary ArrayBuffers support logical lengths up to 4 GiB. They use zero-filled storage backed on demand in 4 KiB pages. Each agent has a 32 MiB budget for allocated backing storage and reclaims unreachable buffers during collection. Shared buffers allocate their backing storage eagerly and can hold up to 1 MiB in the library or 32 MiB in the shell. Operations that materialize an ordinary buffer as a contiguous byte array also have a 32 MiB limit. The RegExp VM bounds its work and backtracking. Scripts exceeding host limits can still diverge from JSC. Production browser integration remains open.

The checked-in regular-expression Unicode tables are generated from the Unicode 17.0.0 UCD archive and the matching emoji sequence files. The generator takes local copies of those files and the Unicode license. The release interpreter reads its tables directly from Swift constants. [Table generator](Tools/generate_regex_unicode.py) · [Unicode character database](https://www.unicode.org/Public/17.0.0/ucd/UCD.zip) · [Emoji sequences](https://www.unicode.org/Public/17.0.0/emoji/emoji-sequences.txt) · [Emoji ZWJ sequences](https://www.unicode.org/Public/17.0.0/emoji/emoji-zwj-sequences.txt)
