# Standalone interpreter and MiniBrowser verification

The reference is WebKit-7625.2.8.11.9 at commit `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. The standalone JSC launchers used `--useJIT=false`. Each section identifies the executable or browser build that produced its results.


## Full engine comparisons and browser checks

The full 10-second lockdown run on release `201f9a15e404` recorded 4,403 paired passes and 430 JSC-only passes. The preceding release `0e053b2d210c` finished all 102,362 default Test262 scenarios with one JSC-only pass. That URI decoder case subsequently passed both unchanged modes on the same binary under both deadlines. [Lockdown results](../standalone-runs/201f9a15e404/summary.md) · [Test262 results and URI rechecks](../standalone-runs/0e053b2d210c/summary.md)

The full stress run on release `a8e9e4e9836a` exercised 25,072 configurations. Swift and JSC both passed 20,940. JSC alone passed 3,895, Swift alone passed 13, and both failed 224. The exit and output matched in 20,758 paired passes. The partial and superseded campaigns are excluded from these counts. [Stress configurations](../standalone-runs/a8e9e4e9836a/stress/stress-comparison.json) · [Per-configuration results](../standalone-runs/a8e9e4e9836a/stress/stress-comparison.tsv.gz)

The full 120-second lockdown comparison on release `db1a48d7f582` recorded 379 JSC-only passes. The full default Test262 comparison on that same release found two JSC-only passes, both in the calendar display-name test. [Lockdown and Test262 counts](../standalone-runs/db1a48d7f582/summary.md)

The following release implemented WebAssembly GC structs and arrays and calendar display names. Across all 1,079 WebAssembly configurations, both engines passed 757 and JSC alone passed 314. All 71 Swift tests and the source safety audit passed. [Full WebAssembly and focused comparison results](../standalone-runs/0e053b2d210c/summary.md) · [Safety audit](../standalone-runs/0e053b2d210c/focused/safety.log)

MiniBrowser passed the first-load, reload, content security policy, module graph and both WebAssembly policy checks with JavaSwiftCore and with JavaScriptCore. The browser was built separately from the later standalone executables. [Build preparation](../standalone-runs/796e1b394247/browser/browser-prepare.log) · [All 12 browser outcomes](../standalone-runs/796e1b394247/browser/browser-verification.log)

## Module and locale checks

The four-million-iteration module that repeatedly pushes values and calls an imported assertion passed in 53.887 seconds on Swift. Eight of nine selected upstream lockdown configurations passed. [Executable, comparisons and remaining differences](../standalone-runs/1bacb452f596/summary.md)

## BigInt arithmetic and syntax diagnostics

The combined interpreter passed 65 Swift tests, 917 differential division checks and five upstream lockdown cases covering generators, bindings and trailing commas. One numeric-string conversion differed on this build. [Checks, remaining difference and executable](../standalone-runs/a8e9e4e9836a/summary.md)

## Array joins, byte encoding and worker transfers

The Swift executable `a5deefeb3a3495c130427268b73cca7da046d1d7dc14e30871257efb1634e5be` passed all 61 Swift tests and matched both no-JIT JSC shells on 32 array and typed-array join observations, 176 byte encoding observations, 88 WebAssembly constant expressions, five worker transfer observations and six memory buffer identity observations. Six workers grew the same memory concurrently. The check compares each worker’s previous size and the final memory length. [Worker inputs](joins-and-workers/agents.js) · [Worker results](joins-and-workers/agents-comparison.json) · [Memory identity](joins-and-workers/identity-comparison.json) · [Constant expressions](joins-and-workers/constants-comparison.json) · [Joins](joins-and-workers/joins-comparison.json) · [Encodings](joins-and-workers/codec-comparison.json) · [Swift tests](joins-and-workers/unit.log) · [Source hashes](joins-and-workers/sources.sha256)

Two earlier intermediate builds also ran the upstream Test262 directories affected by these changes. Both engines passed all 244 join and encoding scenarios and all 670 Temporal arithmetic scenarios. The reports identify the executable used for each run. [Join and encoding scenarios](joins-and-workers/join-encoding-1bd078dd1a/test262-summary.json) · [Temporal arithmetic scenarios](joins-and-workers/calendar-arithmetic-b56b20e4e2/test262-summary.json)

## Full language suite

The shared-memory build completed all 102,362 Test262 scenarios against pinned no-JIT JSC in each of three profiles. JSC alone passed zero in all three. Swift alone passed 70 with default settings and 1,000 with the proposals enabled. [Per-profile totals, failures and observations](../standalone-runs/796e1b394247/summary.md)

## Shared memory, large strings and lockdown

The standalone Swift build at `796e1b394247c3c935b991bc03d5514bc3efc190f32c5943a1b5fac675f19b4c` ran all 1,079 WebAssembly configurations and all 4,847 standalone lockdown configurations from the pinned checkout. Each row counts one upstream test configuration.

| Profile | Both passed | Only JSC passed | Only Swift passed | Both failed | Both passed with identical exit and output |
| --- | ---: | ---: | ---: | ---: | ---: |
| WebAssembly, 30 seconds | 721 | 354 | 0 | 4 | 720 |
| Lockdown, 10 seconds | 4,232 | 603 | 0 | 12 | 4,231 |

The Swift lockdown run hit its elapsed-time limit in 320 cases. A timeout is a failure in the table. The longer standalone lockdown results in the full-suite report are from an earlier executable. [Lockdown rows](shared-memory/pinned-native-lockdown/stress-comparison.tsv.gz) · [Lockdown exits and diagnostics](shared-memory/pinned-native-lockdown/stress-cases.tsv.gz) · [WebAssembly rows](shared-memory/wasm-no-jit/stress-comparison.tsv.gz)

The same build matched both native shells on 134 atomic instruction observations, seven shared-buffer observations and 32 large-string observations. The source manifest identifies the frozen build. Four workspace files also received concurrent edits during integration. [Atomics](shared-memory/atomic-observations.json) · [Cross-agent memory](shared-memory/shared-comparison.json) · [UTF-16 strings](shared-memory/large-strings-comparison.json) · [Tested sources](shared-memory/sources.sha256) · [Integration record](shared-memory/source-cut.json)

## Full no-JIT WebAssembly run

WebKit generated 1,079 configurations ending in `.wasm-no-jit`. Both engines passed 693, JSC alone passed 382, and both failed 4. Of the paired passes, 691 had identical exit codes and output. The standalone Swift executable had SHA-256 `d873b67198391c47516d342150cb0e9d8841e9cb8e0b78f51f289668d8c37224`. The runner used four workers and a 30-second deadline on each engine. [Totals](wasm-no-jit/stress-comparison.json) · [Every plan](wasm-no-jit/stress-comparison.tsv.gz) · [Swift settings](wasm-no-jit/candidate/profile-settings.json) · [JSC settings](wasm-no-jit/reference/profile-settings.json)

This executable also matched both the pinned JSC and the installed JSC on 768 SIMD results, 16 exception and identity observations, and 32 RegExp boundary checks. Three complete Temporal lockdown configurations matched the native verdict, exit and output. [SIMD inputs](interpreter/vector-programs.js) · [SIMD observations](interpreter/vector-observations.json) · [Exceptions](interpreter/exceptions-comparison.json) · [Identity](interpreter/identities-comparison.json) · [RegExp](interpreter/regexp-bounds-comparison.json) · [Temporal](interpreter/temporal-lockdown.json) · [Swift safety check](interpreter/safety.log)

## Resizable typed arrays

The complete Test262 `TypedArray/prototype` directory produced 2,792 scenarios. Both engines passed 2,774 and both failed 18. All four strict and default scenarios for growing the source during `TypedArray.prototype.with` passed on the corrected workspace executable. Its SHA-256 is `fe693e06c3d0c2a1904a02c8467225d1c01c8c5fc80d8ba84e3317432eb4bcec`. [Suite totals](typed-array/test262-summary.json) · [Every scenario](typed-array/test262-cases.jsonl.gz) · [Source and executable hashes](typed-array/manifest.json)

## WebKit browser

MiniBrowser loaded each page in a Swift document realm and in its native JSC control. With `'wasm-unsafe-eval'`, a module returned 42 through synchronous and asynchronous instantiation. With the restrictive policy both compilation paths produced a WebAssembly CompileError. Both engines also passed initial load, reload, content security policy and module graph checks. This browser build used the earlier scalar WebAssembly implementation. [MiniBrowser observations](browser/observations.log) · [WebCore integration](browser/wasm-policy.patch)
