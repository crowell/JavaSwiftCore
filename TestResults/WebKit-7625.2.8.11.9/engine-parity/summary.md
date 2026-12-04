# Standalone Swift compared with JIT-disabled JavaScriptCore

One release executable ran all 102,362 Test262 scenarios and 25,045 WebKit stress configurations. JSC alone passed 0 Test262 scenarios and 614 lockdown configurations. [Previous run](../observable-runtime/summary.md) · [Remaining cases and diagnostics](remaining.tsv)

## Test262

Swift passed 87,090 scenarios. Native JSC passed 86,990. The upstream driver ran all 53,293 files in the imported test suite on each shell and skipped zero files. [Per-scenario results](test262-cases.jsonl.gz) · [Totals and result hashes](test262-summary.json)

| Verdict | Previous run | Current run |
| --- | ---: | ---: |
| Both passed | 86,948 | 86,990 |
| Only JSC passed | 42 | 0 |
| Only Swift passed | 105 | 100 |
| Both failed | 15,267 | 15,272 |

42 Swift cases gained a pass and 5 lost a pass. The fresh native reference changed 0 verdicts.

| Phase | Both passed | Only JSC passed | Only Swift passed | Both failed |
| --- | ---: | ---: | ---: | ---: |
| positive | 78,362 | 0 | 99 | 15,266 |
| runtime | 61 | 0 | 1 | 4 |
| parse | 8,533 | 0 | 0 | 2 |
| resolution | 34 | 0 | 0 | 0 |

Among shared failures, 1,999 have different first diagnostic lines. Test262's pass verdict for a negative test checks its expected error phase and type. Positive cases execute the test assertions.

Native JSC reported an unavailable Temporal global in 12,366 shared failures under the default flags. The separate feature-enabled runs below measure the implementation with Temporal available on both shells.

In a separate timing check, both shells executed the original decodeURI and decodeURIComponent files in default and strict mode with a 30-second CPU watchdog. Both passed 4 of 4 modes. The full-suite table retains the ten-second verdicts. [Timing comparison](uri-deadline/test262-summary.json) · [Per-mode results](uri-deadline/test262-cases.jsonl.gz)

### Full Test262 with a 30-second CPU watchdog

Both shells also ran all 102,362 scenarios with a 30-second CPU watchdog and JIT disabled. Each driver skipped zero files. This separate run measures the effect of the deadline on the complete suite. [Comparison and flags](test262-30s/test262-summary.json) · [Per-scenario results](test262-30s/test262-cases.jsonl.gz)

| Verdict | 10 seconds | 30 seconds |
| --- | ---: | ---: |
| Both passed | 86,990 | 86,990 |
| Only JSC passed | 0 | 0 |
| Only Swift passed | 100 | 100 |
| Both failed | 15,272 | 15,272 |

## Lockdown

The WebKit no-JIT stress profile contained 4,842 lockdown configurations. Both engines received the same per-plan flags. Each process had a ten-second elapsed-time limit. [Paired verdicts and exit codes](stress-comparison.tsv.gz)

| Verdict | Previous run | Current run |
| --- | ---: | ---: |
| Both passed | 3,670 | 4,223 |
| Only JSC passed | 1,168 | 614 |
| Only Swift passed | 0 | 0 |
| Both failed | 4 | 5 |

555 Swift cases gained a pass and 2 lost a pass. The fresh native reference changed 1 verdicts.

| Recorded Swift outcome for JSC-only lockdown passes | Configurations |
| --- | ---: |
| Guest exception or failed assertion | 364 |
| Process timeout or shell watchdog | 126 |
| Other interpreter resource limit | 100 |
| Unsupported shell option | 24 |

The first exception in 122 JSC-only lockdown configurations names a missing private JSC shell function. 70 call it directly on `$vm` and 52 use a local alias assigned from `$vm` in the upstream script. Alias counts also require the function to be registered in WebKit’s JSDollarVM.cpp. All are included in the raw totals.

| Most frequent missing private shell functions | Configurations |
| --- | ---: |
| `$vm.createBuiltin` | 36 |
| `$vm.createCustomTestGetterSetter` | 16 |
| `$vm.createGlobalProxy` | 6 |
| `$vm.createRuntimeArray` | 5 |
| `$vm.createStaticCustomAccessor` | 5 |

| Most frequent interpreter resource limits | Configurations |
| --- | ---: |
| padded string length | 31 |
| repeated string size | 10 |
| concatenated string size | 8 |
| typed array length | 8 |
| object limit | 7 |
| binary buffer allocation | 7 |

| Observable JavaScript differences | First Swift diagnostic |
| --- | ---: |
| Async call-site information in Error.stack | Exception: Error: Expected stack trace to contain 'async one' at '69:18', but got 'undefined' |
| String.prototype.match and regular-expression dispatch | Exception: Error: expected null but got ["1"] |
| TypedArray.prototype.sort comparator exceptions | Exception: Error: testPrototypeFunction('sort', '(compareException)', [12, 15, 10, 13, 44], true) should throw an exception. Was false. |

Some remaining lockdown plans enable additional JSC features. These counts can overlap and describe the invocation. The diagnostic for each case is in the remaining-case index.

| Option enabled in a JSC-only lockdown pass | Configurations |
| --- | ---: |
| `--useDollarVM=true` | 614 |
| `--useTemporal=true` | 4 |

### Independent lockdown run

Both engines also ran the upstream driver filtered to lockdown, with the same ten-second per-process deadline. The case-name counts match the lockdown set in the full stress profile. Filtering renumbers WebKit's plans. [Independent results](lockdown-only/stress-comparison.json) · [Per-plan verdicts](lockdown-only/stress-comparison.tsv.gz)

| Verdict | Within full stress | Lockdown only |
| --- | ---: | ---: |
| Both passed | 4,223 | 4,157 |
| Only JSC passed | 614 | 678 |
| Only Swift passed | 0 | 0 |
| Both failed | 5 | 7 |

All 4,842 lockdown configurations used the same working directory, shell options and script arguments in both profiles. The table identifies changed pass/fail verdicts and how often one run exited with the external timeout status (124).

| Engine | Changed verdicts between runs | Changed verdicts involving exit 124 |
| --- | ---: | ---: |
| Swift | 66 | 66 |
| JSC | 4 | 4 |

## Full stress profile

| Verdict | Previous run | Current run |
| --- | ---: | ---: |
| Both passed | 18,544 | 20,901 |
| Only JSC passed | 6,477 | 4,094 |
| Only Swift passed | 4 | 5 |
| Both failed | 20 | 45 |

2,417 Swift cases gained a pass and 59 lost a pass. The fresh native reference changed 26 verdicts.

WebKit assigns the verdict for each plan. Some expected-failure plans accept multiple nonzero exits. The per-plan records preserve both the verdict and exit code. [Swift results](stress-cases.tsv.gz) · [Native results](jsc/stress-cases.tsv.gz) · [Comparison totals](stress-comparison.json)

## Build and verification

WebKit revision `5e62f67e97ebccc9da92e1ab166cfe640767dea4`, Test262 import `4249661388e5d3f92a85186213da140a6481490f`. Both full native suites ran for this comparison. The Swift iterations reused that reference. The native stress launcher used `--useJIT=false`. All 25,045 normalized stress plans had matching options and expectations, and a runtime probe confirmed the master JIT switch was off. Test262 used the 10,000 ms CPU watchdog. Each full Swift stress run used its own output directory and a single frozen executable. [Native launch verification](native-invocations.json) · [Run instructions](../../../README.md#upstream-compatibility)

The macOS JavaScriptCore framework reported build `22625.2.8.11.9`. The native command-line shell had SHA-256 `cbf505bc4138b5350dcaba65f47b551054d256931f5fbb38f7a729f1b8faee73`.

The paired feature check ran 39 upstream resource-management stress scripts with the feature enabled on both shells. 39 passed on both. This check used a 12-second external process timeout and is separate from the 10-second full profile.

A separate Test262 feature run enabled explicit resource management on both engines. WebKit ran 941 modes across 477 files. Swift passed 941 and JSC passed 941. These modes are already represented under the reference defaults in the full-suite table and are not added to its totals. [Feature comparison](explicit-resource-management/test262-summary.json) · [Feature results by scenario](explicit-resource-management/test262-cases.jsonl.gz)

The opt-in wall-clock time check covered 1,006 Test262 modes for Temporal.PlainTime and Temporal.Now.plainTimeISO. Swift passed 1,006 and JSC passed 1,006. [Feature comparison](temporal-plain-time/test262-summary.json) · [Per-mode verdicts](temporal-plain-time/test262-cases.jsonl.gz)

Wall-clock, zoned and partial dates retain separate day and nanosecond fields. ISO date arithmetic and time zone conversion include clock gaps and folds. Block exits and labeled jumps unwind the lexical environments that the interpreter actually created, including when a block has no declarations.

The paired check for empty destructuring in for-of loops exercised 40 modes across 20 files. Swift passed 40 and JSC passed 40. [Feature and regression check](iteration-scopes/test262-summary.json) · [Individual results](iteration-scopes/test262-cases.jsonl.gz)

The paired check for the full Temporal built-ins directory exercised 9,206 modes across 4,603 files. Swift passed 9,206 and JSC passed 9,206. [Feature and regression check](temporal/test262-summary.json) · [Individual results](temporal/test262-cases.jsonl.gz)

The Swift changes cover typed-array conversion, sorting and reversal, RegExp receiver and error handling, global declarations and cross-realm callables, proxy invariants, and collection of unreachable objects. Explicit resource management covers using, await using, both stack classes, iterator disposal and suppressed errors. Temporal duration arithmetic accounts for clock changes and range endpoints. Individual WebKit failures, including calendar-specific operations, are listed in the lockdown index.

Swift and JSC passed 28 of 28 upstream iterator prototype scripts and 13 of 14 async generator scripts. The iterator checks used each file’s declared feature switches. The Swift implementation handles lazy chunks and sliding windows, iterator search and join, receiver validation, and proxy-trap order for the iterator prototype setters. Async generator result objects retain the generator realm, and completed requests settle in the observed microtask order. [Iterator scripts](iterator-comparison.json) · [Async generator scripts](async-generators.json)

The separate Test262 check of the iterator and async generator built-in directories ran 1,124 modes. Both engines passed 958. JSC alone passed 0. [Paired results](iterator-builtins/test262-summary.json)

An additional check reran 11 upstream Intl stress scripts that previously reported incorrect exception messages. Both shells passed 10. These scripts cover option validation, locale subtags, number rounding, display names and date ranges. [Per-script results](intl-errors.json)

The calendar implementation converts era years and leap month codes, computes month and year differences, and selects reference dates for partial dates. Its opt-in results are reported separately from the default driver.

Intl.DateTimeFormat formats Temporal values according to their internal slots and checks calendar compatibility and the types of range endpoints.

Date parsing accepts expanded years, WebKit's single-digit local date fields, English month names and slash-separated dates. Fractions of a millisecond are retained until the date value is clipped to an integer.

The interpreter resolves eligible numeric function initializers in the caller's environment and caches only primitive results of verified input-only operations. Global property reads check for changes to accessors and lexical bindings.

The separate internationalization directory for Temporal contributes 4,058 opt-in modes. Here 2,616 passed on both engines, 0 on JSC alone, 930 on Swift alone and 512 on neither. [International-calendar results](intl-temporal/test262-summary.json) · [Per-mode verdicts](intl-temporal/test262-cases.jsonl.gz)

With Temporal enabled, the complete Intl.DateTimeFormat directory contained 488 modes. 472 passed on both shells, with 8 JSC-only passes. [DateTimeFormat results](intl-date-format/test262-summary.json)

With ShadowRealm enabled on both engines, the upstream driver ran 124 modes across 64 files. Swift passed 124 and native JSC passed 124. Cross-realm evaluation, callable wrappers and module export imports run in Swift. [Feature comparison](shadow-realm/test262-summary.json) · [Per-mode verdicts](shadow-realm/test262-cases.jsonl.gz)

All 44 release-mode Swift tests, 27 runner tests and 307 differential cases passed. Strict memory safety and warnings-as-errors were enabled for every package target, and the source audit passed. The stress runs used sixteen worker processes per engine. The executables tested here are standalone. WebCore document and worker integration has separate verification.

Release shell SHA-256 `7cb1415f1bf8936cc44ab1c1a51609bdd508d715c1e633f7f96ce033c956ac02`. [Package manifest and source hashes](sources.sha256)

Workspace changes since the release freeze include `Sources/Interpreter/Interpreter.swift`, `Sources/Interpreter/WebDOMBinding.swift`, `Sources/Interpreter/WebKitDocumentRealm.swift`, `Sources/Interpreter/WebKitResultGraph.swift`. The source manifest identifies the measured executable.

A separate release build of the workspace after the browser changes passed 46 Swift tests and the strict safety source audit. The full conformance totals above refer to the executable identified by the release hash.
