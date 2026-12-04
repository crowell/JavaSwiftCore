# Standalone Swift compared with JIT-disabled JavaScriptCore

Swift passed 86,786 of 102,362 Test262 scenarios. The two engines both passed 86,710. JSC passed 280 scenarios that Swift failed. Browser integration remains untested.

## Full Test262

WebKit’s driver ran 53,293 files on each engine with zero skipped files. The paired records preserve the test path, mode, test phase and diagnostics from each shell. [Test262 results](test262-cases.jsonl.gz) · [Test262 totals](test262-summary.json)

| Verdict | Previous comparison | Current comparison |
| --- | ---: | ---: |
| Both passed | 85,105 | 86,710 |
| JSC alone passed | 1,885 | 280 |
| Swift alone passed | 54 | 76 |
| Both failed | 15,318 | 15,296 |

| Test phase | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: |
| Positive script | 78,082 | 280 | 75 | 15,290 |
| Expected runtime error | 61 | 0 | 1 | 4 |
| Expected parse error | 8,533 | 0 | 0 | 2 |
| Expected resolution error | 34 | 0 | 0 | 0 |

Temporal accounts for 13,268 scenarios that failed on both engines. Expected-error passes capture the upstream driver’s exception verdict. A passing positive script ran its assertions to completion.

1,627 Swift scenarios started passing and 0 previously passing scenarios failed. The fresh JSC reference changed 0 Test262 verdicts. Matching failed verdicts can have different diagnostics. [Previous comparison](../runtime-coverage/summary.md)

| Upstream directory | Scenarios | Previous shared passes | Current shared passes | JSC passes |
| --- | ---: | ---: | ---: | ---: |
| built-ins/RegExp | 3,756 | 3,726 | 3,752 | 3,752 |
| built-ins/ArrayBuffer | 442 | 380 | 388 | 388 |
| built-ins/TypedArray | 2,876 | 2,848 | 2,852 | 2,858 |
| built-ins/TypedArrayConstructors | 1,446 | 1,388 | 1,440 | 1,440 |
| built-ins/Atomics | 780 | 532 | 762 | 762 |
| built-ins/Error | 186 | 82 | 116 | 116 |
| intl402/DurationFormat | 220 | 0 | 212 | 212 |
| intl402/NumberFormat | 498 | 316 | 480 | 490 |

### Outstanding Test262 scenarios

| Directory | JSC-only passes |
| --- | ---: |
| staging/sm | 84 |
| language/statements | 43 |
| language/expressions | 39 |
| intl402/DateTimeFormat | 22 |
| intl402/Intl | 10 |
| intl402/NumberFormat | 10 |
| annexB/language | 8 |
| intl402/PluralRules | 8 |
| intl402/String | 8 |
| built-ins/AsyncFromSyncIteratorPrototype | 6 |

Of the 280 JSC-only passes, Swift explicitly reported a resource limit in 53. The remaining 227 have other diagnostics. The case records include the upstream assertion text when the thrown value exposes a message.

## WebKit stress and lockdown configurations

The upstream run-javascriptcore-tests driver used `--jsc-stress --mozilla-tests --no-jit-stress-tests --no-retry` with a ten-second per-process timeout and the same plan seed on both engines. Lockdown configurations form a subset of the full profile. These runs include shell-specific facilities, WebAssembly and long-running programs. [Paired stress plans](stress-comparison.tsv.gz) · [Pair totals](stress-comparison.json)

| Profile | Configurations | Swift passed | JSC passed | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Full | 25,045 | 15,795 | 25,022 | 15,792 | 9,230 | 3 | 20 |
| Lockdown | 4,842 | 3,239 | 4,839 | 3,239 | 1,600 | 0 | 3 |

Compared with the published baseline, 4,855 Swift configurations started passing and 0 previously passing configurations failed. The fresh native run changed 1 configuration verdict. Timing-sensitive tests can vary between runs. Upstream accepted 143 nonzero Swift exits and 145 nonzero JSC exits as passes. [Swift exits](stress-summary.json) · [JSC exits](jsc/stress-summary.json)

The Swift process diagnostics among accepted configurations are broken out below. These counts identify cases where the upstream pass rule accepted a host failure.

| Recorded diagnostic | Accepted configurations |
| --- | ---: |
| swift shell failure accepted | 5 |

### Largest stress gaps by upstream plan family

| Plan family | Configurations | Both passed | JSC alone passed |
| --- | ---: | ---: | ---: |
| stress | 19,832 | 13,054 | 6,760 |
| microbenchmarks.yaml | 1,546 | 489 | 1,054 |
| ChakraCore.yaml | 877 | 0 | 877 |
| jsc-layout-tests.yaml | 689 | 414 | 275 |
| modules.yaml | 101 | 49 | 52 |
| mozilla-tests.yaml | 1,124 | 1,087 | 36 |
| shadow-chicken.yaml | 33 | 0 | 33 |
| no-architecture-specific-optimizations.yaml | 26 | 0 | 26 |

## Implementation and verification

The standalone engine now supports worker agents with synchronized shared buffers, independent realms on one agent, realm-specific constructors and exceptions, array species, and lexical-scope reclamation. It preserves isolated UTF-16 surrogates in eval and dynamically constructed functions and preserves the byte representation when slicing typed arrays of the same element kind. Intl changes cover duration parts, locale clocks and unit lists, exact decimal rounding, compact notation, scientific and engineering notation, and accounting signs.

WebKit browser host objects, integration with WebCore, WebAssembly and full object garbage collection remain open. The watchdog and the interpreter’s resource limits also affect results. [Runtime and host limits](../../../README.md#memory-safety-and-execution-limits)

WebKit release `WebKit-7625.2.8.11.9` at `5e62f67e97ebccc9da92e1ab166cfe640767dea4`, Test262 import `4249661388e5d3f92a85186213da140a6481490f`, macOS arm64, Apple Swift 6.4.2 and JSC framework 22625.2.8.11.9. Both native references were freshly executed with `--useJIT=false` and reused across the candidate builds. A check of all 25,045 native stress command plans found zero explicit JIT-enable overrides. The upstream JSTests tree was clean. Both local WebKit driver changes matched the previously published patch byte for byte. [Run instructions](../../../README.md#upstream-compatibility) · [Driver patch](../swift-profile.patch)

All 307 bundled differential cases matched. All 13 Swift tests passed in debug and release, all 13 Python runner tests passed, and the strict-memory-safety audit passed. The generated locale tables matched a clean regeneration from CLDR 48 and tzdb 2025b.

Frozen release shell SHA-256 `405644e36c027019c1513b6c5ce58ed54de67fd1e087522816e5e99b9752235a`. Package manifest and Swift sources SHA-256 `0c27d14dc824a3565d997bddedf2e36a3672496b187ce0a9af3446db2ceac47f`. The source digest covers each sorted relative path, a zero byte, its contents and another zero byte.
