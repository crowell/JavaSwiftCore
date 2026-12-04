# Standalone Swift conformance with JIT-disabled JavaScriptCore

The same Swift release executable ran all three comparisons against the system JavaScriptCore shell on December 3, 2026. The WebKit test checkout was pinned at `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. [Swift source hashes](sources.sha256) · [Swift executable hash](binary.sha256) · [Native executable, flags and JIT probe](native-verification.json)

| Profile | Scenarios | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Test262 | 102,362 | 86,990 | 0 | 68 | 15,304 |
| All stress configurations | 25,045 | 21,023 | 3,985 | 5 | 32 |
| Lockdown within full stress | 4,842 | 4,268 | 568 | 0 | 6 |
| Standalone lockdown run | 4,842 | 4,310 | 524 | 1 | 7 |

Each Test262 scenario pairs a file and its execution mode. Both shells used the ten-second CPU watchdog. The complete Test262 run includes 53,293 files. [Per-scenario diagnostics](test262/test262-cases.jsonl.gz) · [Verdicts by test phase](test262/test262-summary.json)

65 shared Test262 failures have different first diagnostic lines. A shared failing verdict does not establish identical JavaScript behavior.

A WebKit stress configuration pairs a script with a set of flags and an expected outcome. One script can appear in several configurations. The lockdown row selects the 4,842 configurations whose upstream names end in `.lockdown` from the full run. The final row reruns all 4,842 independently. Standalone lockdown overlaps the full suite. Each stress launch had a ten-second elapsed-time limit. Timeouts can differ across runs. These shell suites cover the interpreter and the shell interfaces they exercise. Browser and DOM coverage requires separate WebKit integration tests.

Each candidate profile used native results collected during this investigation with the same revision, flags and time limits. The stress comparison checked the normalized command and expectations for every plan. The raw files preserve exit codes when an upstream expected-failure plan accepts a nonzero exit. [Full stress plans](stress/stress-comparison.tsv.gz) · [Lockdown plans](lockdown/stress-comparison.tsv.gz) · [Open cases and diagnostics](remaining.tsv.gz)

The four largest configuration families are `default` (8,322), `bytecode-cache` (4,859), `mini-mode` (4,854), `lockdown` (4,842). WebKit’s lockdown configuration also disables the generational and concurrent collectors and interpreter inline caches. Swift and JSC produced different exit codes in 0 configurations that the upstream harness marked as a pass for both. [Results by configuration family](stress/configurations.tsv)

## Changes since the preceding published run

| Swift profile | Gained a pass | Lost a pass |
| --- | ---: | ---: |
| Test262 | 0 | 32 |
| All stress configurations | 580 | 458 |
| Lockdown within full stress | 123 | 78 |
| Standalone lockdown run | 157 | 3 |

These changes compare individual Swift verdicts, including deadline failures. [Previous results](../engine-parity/summary.md)

## Remaining standalone lockdown failures that JSC passed

| Recorded Swift outcome | Plans |
| --- | ---: |
| Deadline | 162 |
| Guest exception or assertion | 143 |
| Missing JSC shell helper | 99 |
| Interpreter resource limit | 98 |
| Unsupported shell option | 21 |
| Other recorded failure | 1 |

## Focused checks

105 of 106 original lockdown scripts exited successfully on both shells in focused checks. 105 matched in both exit status and captured output. The full runs retain their independently observed outcomes. The release uses Swift strict memory safety with warnings promoted to errors. [Focused comparisons](focused.json) · [Swift package tests](unit.log) · [Runner tests](all-runner.log) · [307 value and exception comparisons](differential.log) · [Safety audit](safety.log)

The detached typed-array script also completed on both shells with a separate 90-second CPU watchdog. Swift took 17.5 elapsed seconds in that run. [Separate timing check](detached-90s.json)

With Temporal enabled, the complete Intl.DateTimeFormat directory ran 488 scenarios. Both shells passed 480, JSC alone passed 0, Swift alone passed 4, and both failed 4. This separate run overlaps default Test262. [Temporal date formatting](temporal-date-format/test262-summary.json) · [Per-scenario results](temporal-date-format/test262-cases.jsonl.gz)

## Full Test262 with optional language features enabled

Both shells also ran all 102,362 scenarios with Temporal, ShadowRealm and explicit resource management enabled. Each used a ten-second CPU watchdog. Both passed 99,892, JSC alone passed 0, Swift alone passed 998, and both failed 1,472. These are the same tests as the default suite under different flags. [Summary](test262-with-features/test262-summary.json) · [Per-case verdicts](test262-with-features/test262-cases.jsonl.gz) · [Native feature probe](test262-with-features/native.json)

## Process output on passing stress plans

The runner compares the full captured output bytes on each plan separately from WebKit’s verdict. Programs can print timing or other variable values. A byte difference identifies output for inspection. Results with duplicate plan names or without an identifiable capture are marked unavailable.

| Profile | Same output | Different output | Output unavailable |
| --- | ---: | ---: | ---: |
| All stress configurations | 20,826 | 196 | 1 |
| Standalone lockdown | 4,309 | 1 | 0 |

The index records both output hashes and first diagnostic lines for every pair that passed with different output. [Output differences on paired passes](output-differences.tsv.gz)

| Upstream profile | Native passes | Both pass with identical exit and captured output |
| --- | ---: | ---: |
| All stress configurations | 25,008 | 20,826 |
| Lockdown within full stress | 4,836 | 4,267 |
| Standalone lockdown | 4,834 | 4,309 |

24 of 24 additional module plans matched in both exit code and full output. [Focused module checks](focused-modules.json)

## Deferred module evaluation

With `--useImportDefer=1` added to the three optional features above, both shells passed 100,100 of the 102,362 Test262 scenarios. JSC alone passed 0, Swift alone passed 998, and both failed 1,264. [Four-feature results](test262-with-deferred-imports/test262-summary.json) · [Case table](test262-with-deferred-imports/test262-cases.jsonl.gz) · [Native probe](test262-with-deferred-imports/native.json)

The separate `import-defer` selection contains 229 files and 346 scenarios. Both passed 345, JSC alone passed 0, Swift alone passed 0, and both failed 1. [Focused feature results](deferred-import-tests/test262-summary.json) · [Case table](deferred-import-tests/test262-cases.jsonl.gz)

## Stress test selection

The installed JSC shell has no detectable marker for one conditional group in the WebKit driver. Its schedule contains 25,045 configurations. A frozen local developer build from the pinned checkout has the enabled marker. Running the original feature probe on the unwrapped executable schedules 25,072 configurations. This adds 27 configurations from 12 test files, including 5 lockdown configurations. All original plan names are present. Across the shared schedule, 25,017 normalized plan scripts were identical. Randomized per-plan options can change when additional plans enter the schedule. [Selection audit](stress/selection-audit.json)

The upstream no-JIT stress driver also gates most WebAssembly plans on JIT availability. Its lockdown flag group disables JIT, generational and concurrent garbage collection, and interpreter inline caches. The Cocoa WebKit Lockdown Mode startup code additionally disables WebAssembly. The installed standalone JSC shell exposes WebAssembly with just the JIT turned off. This Swift executable predates WebAssembly support. Browser embedding and DOM results are recorded separately.

## Local JSC build with verified conditional tests

| Configurations | Both passed | JSC alone passed | Swift alone passed | Both failed |
| ---: | ---: | ---: | ---: | ---: |
| 25,072 | 21,365 | 3,644 | 9 | 54 |

21,167 of 25,009 native passes had the same passing verdict, exit and captured bytes on Swift. [All plans](pinned-native-stress/stress-comparison.tsv.gz) · [Native and Swift verdicts](pinned-native-stress/stress-comparison.json) · [Swift settings](pinned-native-stress/candidate/profile-settings.json) · [Native settings](pinned-native-stress/reference/profile-settings.json)

The full schedule includes 4,847 lockdown configurations. Both engines passed 4,309, JSC alone passed 530, Swift alone passed 1, and both failed 7. The local reference is a developer WebKit build with integration changes. Its native JSC bytecode dump, JIT setting, executable hash and framework hashes were recorded separately from the installed JSC reference. [Native build identity](pinned-native-stress/native.json)

## Standalone lockdown with a 120-second limit

| Configurations | Both passed | JSC alone passed | Swift alone passed | Both failed |
| ---: | ---: | ---: | ---: | ---: |
| 4,842 | 4,414 | 428 | 0 | 0 |

4,413 of 4,842 native passes had the same passing verdict, exit and captured bytes on Swift. [All plans](lockdown-120s/stress-comparison.tsv.gz) · [Native and Swift verdicts](lockdown-120s/stress-comparison.json) · [Swift settings](lockdown-120s/candidate/profile-settings.json) · [Native settings](lockdown-120s/reference/profile-settings.json)

The longer run used the same 4,842 lockdown plan names and 16 workers. Each launcher supplied a 120-second elapsed-time limit and a 120,000-millisecond CPU watchdog before any upstream per-plan overrides. Against the ten-second run, Swift gained 103 passing verdicts and lost 0. Native JSC gained 8 and lost 0. This measures two executions under different budgets and system loads.

## Independent lockdown with verified conditional tests

| Configurations | Both passed | JSC alone passed | Swift alone passed | Both failed |
| ---: | ---: | ---: | ---: | ---: |
| 4,847 | 4,305 | 520 | 2 | 20 |

4,304 of 4,825 native passes had the same passing verdict, exit and captured bytes on Swift. [All plans](pinned-native-lockdown/stress-comparison.tsv.gz) · [Native and Swift verdicts](pinned-native-lockdown/stress-comparison.json) · [Swift settings](pinned-native-lockdown/candidate/profile-settings.json) · [Native settings](pinned-native-lockdown/reference/profile-settings.json)

## Module execution and property semantics

The delete-super regression selection passed on both shells in all 12 Test262 scenarios. The shell now runs ready timers while a top-level module awaits a promise. Changes also cover cyclic re-exports, immutable imported bindings, module parser diagnostics, bare-specifier errors and assignments shadowing boxed string indices. Of 43 previously failing module or enumeration plans, 40 matched in both exit and captured output on the current build. [Delete regression checks](delete-super/test262-summary.json) · [Module and enumeration checks](previous-module-gaps.json)

The worker and timer host receives the launcher's elapsed-time allowance. Both shells completed a 10.2-second agent sleep under the two-minute profile. The CPU watchdog remained a separate limit. [Worker timing check](lockdown-120s/long-agent-wait.json)

The typed-array constructor now captures its array-like length before observing the iterator. This covers module namespaces, proxies and conversions that mutate later array elements. The full TypedArrayConstructors selection ran 1,446 scenarios. Both passed 1,440 and JSC alone passed 0. [Typed-array constructor comparison](typed-constructors/test262-summary.json)

## Repeated native stress results

An independent second run executed all 25,045 system-JSC stress plans with the same normalized commands and deadlines. The table examines plans where the original native and Swift runs both passed but printed different bytes. Repeated native output can vary with dates, load and other conditions. These observations preserve the original counts.

| Second native run | Plans |
| --- | ---: |
| Repeated the original native output and exit | 168 |
| Matched the Swift output and exit | 0 |
| Produced a third output or exit | 28 |
| Failed or lacked a unique capture | 0 |

[Native repeat results](native-repeat/stress-summary.json) · [Per-plan output and exit comparison](native-repeat/paired-output-differences.tsv.gz)

The checked-out JSTests and PerformanceTests trees, Test262 runner and JSC layout-test manifest were clean at the pinned revision. The two local stress-driver adjustments match the saved patch. [Checkout verification](checkout-verification.json) · [Driver patch](../swift-profile.patch)

All three complete Test262 comparisons include fresh system-JSC results. Their launch records store executable hashes, flags, result hashes, the WebKit revision and the observed native JIT probe. The raw scenario sets were checked before pairing. [Default launch records](test262/test262-summary.json) · [Three-feature launch records](test262-with-features/test262-summary.json) · [Four-feature launch records](test262-with-deferred-imports/test262-summary.json)

Across the two complete runs of the same installed JSC, 76 of 25,045 identical plans changed verdict. Of 24,932 configurations that passed both times, 69 had a different exit or output and 2 lacked a unique capture. [Native reproducibility check](native-repeat/native-reproducibility.json)

Four module configurations that previously failed also ran with matching 120-second elapsed-time and CPU allowances. Native JSC passed 4. Swift and JSC both passed 4. Swift hit an interpreter resource limit in 0 and timed out in 0. [Per-module output and exits](module-120s.json)

## Module memory use and JavaScript behavior

Module execution now traces the caller's live values during garbage collection. Promise checkpoints release completed jobs and trace suspended async frames and declared reaction captures. An opaque host capture keeps the collector conservative. The two module programs that previously exhausted object and promise-job limits now finish. The ordinary JavaScript regressions covered collections, strict assignments, generators, JSON and built-in function identity. 16 of 16 targeted lockdown configurations matched the native exit and complete output. [Targeted comparisons](ordinary-lockdown.json) · [Module timings](module-120s.json)

A Swift-only pass also records a difference from native JSC. The three profiles include a combined table of every verdict disagreement in either direction. [Test262 disagreements](test262-verdict-disagreements.tsv.gz)

## Test262 against the local WebKit build

The locally built JSC loaded the recorded JavaScriptCore framework with the JIT disabled. Each row compares the same tested Swift executable against another complete 102,362-scenario native run. [Loaded native framework and JIT probe](pinned-test262/native-loader.json)

| Feature profile | Both passed | JSC alone passed | Swift alone passed | Both failed | All scenarios |
| --- | ---: | ---: | ---: | ---: | --- |
| Default | 86,964 | 0 | 94 | 15,304 | [Results](pinned-test262/test262-cases.jsonl.gz) · [Settings](pinned-test262/test262-summary.json) |
| Three optional features | 99,866 | 0 | 1,024 | 1,472 | [Results](pinned-proposals/test262-cases.jsonl.gz) · [Settings](pinned-proposals/test262-summary.json) |
| Four optional features | 100,074 | 0 | 1,024 | 1,264 | [Results](pinned-proposals-with-defer/test262-cases.jsonl.gz) · [Settings](pinned-proposals-with-defer/test262-summary.json) |

All 17,099 selected class, generator, deletion and super scenarios agreed with system JSC on the verdict. All 3,218 selected buffer, DataView and typed constructor scenarios also agreed. Additional comparisons against both native builds checked the order of computed super keys and their receiver, the captured prototype, the state of old views after buffer transfer and the preserved contents after shrinking and regrowing. [Class checks](classes/test262-summary.json) · [Buffer checks](binary-suite/test262-summary.json) · [Actual source and observable output](additional-comparisons.json)

[All Test262 verdict disagreements against the local WebKit shell](pinned-test262-disagreements.tsv.gz)

The native launcher probes reported a disabled JIT. Inspection of every generated stress script found zero plans that re-enabled it. [Stress-plan flag check](jit-flag-audit.json)

## Differences between the two native JSC builds

Both native engines used the same Test262 checkout, feature flags and CPU watchdog for each row. These counts show scenarios on which the installed and pinned WebKit builds returned different test verdicts. The Swift column uses the same executable and observations that appear in the full-suite tables.

| Profile | Installed JSC alone passed | Pinned JSC alone passed | Swift agreed with pinned JSC among these differences |
| --- | ---: | ---: | ---: |
| Default | 26 | 0 | 0 |
| Three optional features | 26 | 0 | 0 |
| Four optional features | 26 | 0 | 0 |

Each row in the detailed comparison identifies the source file and execution mode. [Native-version differences](native-version-differences.tsv.gz)
