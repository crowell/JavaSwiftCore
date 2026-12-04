# Standalone Swift compared with JIT-disabled JavaScriptCore

Swift passed 87,053 of 102,362 Test262 scenarios. The two engines both passed 86,948. JSC passed 42 scenarios that Swift failed. The measured process was the standalone shell.

## Full Test262

WebKit’s driver ran 53,293 files on each engine with zero skipped files. The paired records preserve the test path, mode, test phase and diagnostics from each shell. [Test262 results](test262-cases.jsonl.gz) · [Test262 totals](test262-summary.json)

| Verdict | Previous comparison | Current comparison |
| --- | ---: | ---: |
| Both passed | 86,710 | 86,948 |
| JSC alone passed | 280 | 42 |
| Swift alone passed | 76 | 105 |
| Both failed | 15,296 | 15,267 |

A preliminary run of this same binary while another stress suite was active recorded 52 JSC-only passes. The current table uses the full rerun after the stress suite ended. Both runs used 16 workers and the same watchdog. [Concurrent-run totals](test262-concurrent-summary.json)

| Test phase | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: |
| Positive script | 78,320 | 42 | 104 | 15,261 |
| Expected runtime error | 61 | 0 | 1 | 4 |
| Expected parse error | 8,533 | 0 | 0 | 2 |
| Expected resolution error | 34 | 0 | 0 | 0 |

Temporal accounts for 13,268 scenarios that failed on both engines. Expected-error passes capture the upstream driver’s exception verdict. A passing positive script ran its assertions to completion.

272 Swift scenarios started passing and 5 previously passing scenarios failed. The fresh JSC reference changed 0 Test262 verdicts. Among scenarios that failed on both engines, 2,036 have different first diagnostic lines. [Previous comparison](../realms-and-agents/summary.md)

Previously passing Swift cases now failing include `test/annexB/language/function-code/block-decl-func-skip-arguments.js` (default), `test/built-ins/RegExp/character-class-escape-non-whitespace.js` (default), `test/built-ins/RegExp/character-class-escape-non-whitespace.js` (strict mode), `test/built-ins/encodeURI/S15.1.3.3_A2.3_T1.js` (strict mode), `test/built-ins/encodeURIComponent/S15.1.3.4_A2.3_T1.js` (strict mode). The paired records include the complete diagnostics.

| Upstream directory | Scenarios | Previous shared passes | Current shared passes | JSC passes |
| --- | ---: | ---: | ---: | ---: |
| built-ins/RegExp | 3,756 | 3,752 | 3,750 | 3,752 |
| built-ins/ArrayBuffer | 442 | 388 | 388 | 388 |
| built-ins/SharedArrayBuffer | 208 | 208 | 208 | 208 |
| built-ins/DataView | 1,122 | 1,100 | 1,100 | 1,100 |
| built-ins/TypedArray | 2,876 | 2,852 | 2,852 | 2,858 |
| built-ins/TypedArrayConstructors | 1,446 | 1,440 | 1,440 | 1,440 |
| built-ins/Atomics | 780 | 762 | 762 | 762 |
| built-ins/Error | 186 | 116 | 116 | 116 |
| intl402/DurationFormat | 220 | 212 | 212 | 212 |
| intl402/NumberFormat | 498 | 480 | 490 | 490 |

### Outstanding Test262 scenarios

| Directory | JSC-only passes |
| --- | ---: |
| staging/sm | 28 |
| built-ins/TypedArray | 6 |
| built-ins/RegExp | 2 |
| built-ins/decodeURI | 2 |
| built-ins/decodeURIComponent | 2 |
| built-ins/encodeURI | 1 |
| built-ins/encodeURIComponent | 1 |

All 42 JSC-only scenarios hit the Swift shell’s ten-second watchdog. They span 22 distinct files. Their assertions had not completed at termination.

## WebKit stress and lockdown configurations

The upstream run-javascriptcore-tests driver used `--jsc-stress --mozilla-tests --no-jit-stress-tests --no-retry` with a ten-second per-process timeout and the same plan seed on both engines. Lockdown configurations form a subset of the full profile. These runs include shell-specific facilities, WebAssembly and long-running programs. [Paired stress plans](stress-comparison.tsv.gz) · [Pair totals](stress-comparison.json)

| Profile | Configurations | Swift passed | JSC passed | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Full | 25,045 | 18,548 | 25,021 | 18,544 | 6,477 | 4 | 20 |
| Lockdown | 4,842 | 3,670 | 4,838 | 3,670 | 1,168 | 0 | 4 |

Compared with the published baseline, 2,777 Swift configurations started passing and 24 previously passing configurations failed. The fresh native run changed 1 configuration verdict. Timing-sensitive tests can vary between runs. Upstream accepted 144 nonzero Swift exits and 145 nonzero JSC exits as passes. [Swift exits](stress-summary.json) · [JSC exits](jsc/stress-summary.json)

The Swift process diagnostics among accepted configurations are broken out below. These counts identify cases where the upstream pass rule accepted a host failure.

| Recorded diagnostic | Accepted configurations |
| --- | ---: |
| swift shell failure accepted | 2 |
| upstream reports unsupported instrumentation | 3 |

On lockdown plans Swift gained 435 passes and lost 4. The previous Swift lockdown pass count was 3,239.

Swift lockdown regressions by process exit code were 124 (3 plans), 3 (1 plan). The paired plan records identify each affected configuration.

### Largest stress gaps by upstream plan family

| Plan family | Configurations | Both passed | JSC alone passed |
| --- | ---: | ---: | ---: |
| stress | 19,832 | 14,795 | 5,018 |
| microbenchmarks.yaml | 1,546 | 703 | 840 |
| jsc-layout-tests.yaml | 689 | 438 | 251 |
| ChakraCore.yaml | 877 | 736 | 141 |
| modules.yaml | 101 | 51 | 50 |
| shadow-chicken.yaml | 33 | 0 | 33 |
| v8-v6 | 28 | 0 | 28 |
| no-architecture-specific-optimizations.yaml | 26 | 0 | 26 |

### Diagnostics from lockdown failures that JSC passed

| First diagnostic category | JSC-only lockdown configurations |
| --- | ---: |
| Other diagnostic | 491 |
| Missing JSC shell $vm | 206 |
| Watchdog or process timeout | 158 |
| Other interpreter resource limit | 108 |
| Other missing identifier | 86 |
| Missing Temporal | 74 |
| Unsupported shell option | 45 |

The remaining-case index lists every Test262 scenario and lockdown configuration that passed on JSC and failed on Swift, with its recorded diagnostic or exit code. [Remaining cases](remaining.tsv)

## Implementation and verification

Dense arrays use contiguous Swift storage for their existing indices, with support for deletion, property descriptors, and changes to length. JSON.parse records source spans for revivers on request. The Swift runtime implements tail calls and superclass construction with VM frames. It traces heap objects, captured environments and suspended generators. Weak maps trace values after their keys become reachable. Weak references and finalization registry cleanup respect job boundaries. The collector conservatively retains objects during opaque Swift callbacks and pending promise reactions.

The interpreter also folds consecutive identifier resolution and reads while retaining lexical shadowing, imports, and with-environment behavior. Nested eval and parameter initializers participate in conservative heap collection. Typed arrays reverse raw element bytes, preserve NaN payloads during callback sorts, and canonicalize NaNs during default numeric sorts. Small integer typed arrays can use counting sort.

Other changes cover async iterator closing, module cycles with top-level await, computed properties, typed-array coercion, Unicode locale data, and Intl number ranges and date formats. Large inputs, long-running scripts and unsupported host facilities still produce differences. WebAssembly remains incomplete. This run did not execute scripts inside WebCore. [Runtime limits](../../../README.md#memory-safety-and-execution-limits)

WebKit release `WebKit-7625.2.8.11.9` at `5e62f67e97ebccc9da92e1ab166cfe640767dea4`, Test262 import `4249661388e5d3f92a85186213da140a6481490f`, macOS arm64, Apple Swift 6.4.2 and JSC framework 22625.2.8.11.9. Both native references were freshly executed with `--useJIT=false` and reused across the candidate builds. Of the 25,045 native stress plans, 4,854 explicitly set the master JIT option to false and the others inherited the launcher setting. [Native shell verification](native-invocations.json) The upstream JSTests tree was clean. Both local WebKit driver changes matched the previously published patch byte for byte. [Run instructions](../../../README.md#upstream-compatibility) · [Driver patch](../swift-profile.patch)

All 307 bundled differential cases matched. All 20 Swift tests passed in debug and release, all 13 Python runner tests passed, and the strict-memory-safety audit passed. The generated locale tables matched a clean regeneration from CLDR 48 and tzdb 2025b.

The standalone executable and the package source digest were frozen before the runs. A separate WebKit document bridge was added to the shared working tree later. Its sources and browser behavior are outside these suite measurements. The final Test262 pass ran after the stress suite, while an independent WebKit build was using the host.

The subsequent workspace build with the document bridge passed 22 release-mode tests, the strict-memory-safety audit and all 307 bundled differential cases. The upstream counts above belong to the frozen standalone build.

Frozen release shell SHA-256 `183df3d626f010b269e75cb216b2313b1ae110428e1de9e2c22359db79ac756b`. Package manifest and Swift sources SHA-256 `73693a432e5422ab84d5d2d1250b6859f85317d349465060aca21115fc558319`. The source digest covers each sorted relative path, a zero byte, its contents and another zero byte.
