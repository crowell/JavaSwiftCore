# Swift interpreter and JIT-disabled JavaScriptCore

This release passed 71 Swift tests. The focused comparisons below use the pinned JavaScriptCore executable and framework. The WebAssembly profile includes all 1,079 configurations. Both engines passed 757. JSC alone passed 314, and both failed 8. [WebAssembly counts](wasm-no-jit/stress-comparison.json) · [Every configuration](wasm-no-jit/stress-comparison.tsv.gz) · [Swift tests](focused/unit.log)

In the full default Test262 run, both engines passed 86,963 of 102,362 scenarios. JSC alone passed 1, Swift alone passed 68 and both failed 15,330. The strict-mode URI decoder test reached the Swift watchdog. Running its unchanged strict and default scenarios separately on this same executable passed on both engines at both deadlines. [Full Test262 counts](test262/test262-summary.json) · [All scenarios](test262/test262-cases.jsonl.gz) · [10-second recheck](uri-10000/test262-summary.json) · [120-second recheck](uri-120000/test262-summary.json)

| Focused comparison | Matching observations |
| --- | ---: |
| JavaScript values and WebAssembly integer references | 462 of 462 |
| WebAssembly structs, arrays, branches and constant expressions | 263 of 263 |
| Typed function references and casts | 293 of 293 |
| WebAssembly JavaScript API | 48 of 48 |
| Module syntax diagnostics and repeated imports | 168 of 168 |
| Calendar display names | 211 of 211 |
| Region and time-zone lookup | 655 of 683 |
| Date intervals, hour cycles, segmentation and currencies | 1,343 of 1,343 |

Three 256-module graphs matched the exit status, evaluation order and output of JSC. [Module and WebAssembly observations](focused/probes.log) · [Intl observations](focused/intl.log) · [Region differences](focused/regions.json) · [Swift binary](binary.sha256) · [Source hashes](sources.sha256)

The completed 120-second lockdown comparison covered all 4,847 configurations. Both engines passed 4,478. JSC alone passed 369. Of those, the Swift launcher timed out in 92, exited with code 2 in 54 and exited with code 3 in 223. One paired pass had different captured output. [Lockdown counts](lockdown-120s/stress-comparison.json) · [Every verdict and exit code](lockdown-120s/stress-comparison.tsv.gz) · [Swift diagnostics](lockdown-120s/stress-cases.tsv.gz)

The full no-JIT stress run covered 25,072 configurations with a ten-second wall-clock limit. Both engines passed 20,945, JSC alone passed 4,013, Swift alone passed 8 and both failed 106. Among the paired passes, 20,765 had the same output, 179 had different output and 1 had no uniquely attributable output. [Full stress counts](stress/stress-comparison.json) · [Every configuration](stress/stress-comparison.tsv.gz)
