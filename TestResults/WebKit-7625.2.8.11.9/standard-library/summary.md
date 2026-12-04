# Standalone Swift interpreter compatibility

The Swift interpreter passed **82,776 of 102,362 Test262 scenarios**. JIT-disabled JSC passed **86,990**. The remaining gap includes **4,260 scenarios** that pass on JSC and fail on Swift. These runs measure standalone shells. WebKit browser integration remains open.

## Full Test262 comparison

| Upstream verdict | Previous Swift engine | Current Swift engine |
| --- | ---: | ---: |
| Both passed | 69,242 | 82,730 |
| Only JSC passed | 17,748 | 4,260 |
| Only Swift passed | 31 | 46 |
| Both failed | 15,341 | 15,326 |

Both engines exercised all 102,362 scenarios from 53,293 files. The unmodified upstream harness skipped zero files. 74,292 shared passes were positive scenarios. The remaining shared passes checked an expected exception. A shared failure can have different diagnostics on the two engines. [Paired verdicts and diagnostics](test262-cases.jsonl.gz) · [Totals by test phase and result hashes](test262-summary.json)

Compared with the previous release, 13,503 scenarios started passing, including 12,516 positive scenarios. Every previous Test262 pass still passes. [Previous paired results](../binary-regexp/summary.md)

### Positive scenarios in changed areas

The shared-pass columns count scenarios that both the Swift interpreter and the pinned JSC accepted.

| Upstream directory | Scenarios | Previously shared | Now shared | JSC passed |
| --- | ---: | ---: | ---: | ---: |
| annexB/language | 870 | 469 | 861 | 869 |
| language/expressions/tagged-template | 48 | 0 | 44 | 48 |
| language/eval-code/direct | 334 | 130 | 142 | 326 |
| built-ins/Date | 1,188 | 0 | 1,166 | 1,172 |
| built-ins/Map | 405 | 0 | 403 | 405 |
| built-ins/Set | 764 | 0 | 762 | 764 |
| built-ins/WeakMap | 281 | 0 | 279 | 281 |
| built-ins/WeakSet | 170 | 0 | 168 | 170 |
| built-ins/WeakRef | 58 | 0 | 54 | 58 |
| built-ins/Iterator | 1,028 | 24 | 860 | 862 |
| built-ins/Proxy | 607 | 0 | 532 | 597 |
| built-ins/JSON | 330 | 0 | 326 | 330 |
| built-ins/Array | 6,115 | 5,402 | 5,984 | 6,115 |
| built-ins/Number | 680 | 430 | 678 | 680 |
| built-ins/String | 2,443 | 1,852 | 2,387 | 2,443 |
| built-ins/RegExp | 3,372 | 2,432 | 2,444 | 3,368 |
| built-ins/TypedArray | 2,876 | 2,834 | 2,846 | 2,858 |
| built-ins/TypedArrayConstructors | 1,446 | 1,366 | 1,372 | 1,440 |
| language/module-code | 397 | 2 | 388 | 392 |
| language/expressions/dynamic-import | 1,181 | 0 | 884 | 886 |
| intl402/Locale | 304 | 0 | 296 | 304 |
| intl402/NumberFormat | 498 | 0 | 316 | 490 |
| intl402/DateTimeFormat | 488 | 0 | 318 | 350 |
| intl402/Segmenter | 158 | 0 | 154 | 158 |
| intl402/ListFormat | 162 | 0 | 160 | 162 |
| intl402/Collator | 130 | 0 | 122 | 130 |
| intl402/PluralRules | 106 | 0 | 96 | 106 |
| intl402/RelativeTimeFormat | 160 | 0 | 156 | 160 |

### Largest remaining groups of native-only positive passes

| Upstream directory | Scenarios |
| --- | ---: |
| built-ins/RegExp | 924 |
| staging/sm | 371 |
| built-ins/Object | 238 |
| built-ins/Atomics | 230 |
| intl402/DurationFormat | 212 |
| language/eval-code/direct | 184 |
| intl402/NumberFormat | 174 |
| built-ins/Array | 131 |
| intl402/DisplayNames | 106 |
| built-ins/FinalizationRegistry | 94 |
| language/expressions/compound-assignment | 88 |
| built-ins/Function | 80 |

In the generated Unicode property-escape tests, 882 native-only scenarios exhausted the Swift instruction budget while constructing or testing large strings. Other gaps include secondary realms, multi-agent Atomics, Intl services, Annex B semantics and host integration. The per-scenario file preserves the precise diagnostic.

## Full WebKit no-JIT stress comparison

| Profile | Scheduled | Previous Swift passes | Current Swift passes | Native JSC passes | Shared passes |
| --- | ---: | ---: | ---: | ---: | ---: |
| All configurations | 25,045 | 2,774 | 5,203 | 25,023 | 5,203 |
| Lockdown subset | 4,842 | 668 | 1,288 | 4,839 | 1,288 |

Both shells ran the same seeded WebKit profile, including applicable Mozilla and WebAssembly shell tests, with eight workers, a ten-second subprocess deadline, and a two-second termination grace period. JIT-dependent configurations are outside this profile. The runner verified identical plan IDs, test names and normalized launch-script hashes. [Paired verdicts and exit codes](stress-comparison.tsv.gz) · [Comparison totals](stress-comparison.json)

The upstream driver accepted 147 nonzero Swift exits and 145 nonzero JSC exits as passes under its expectations. Timeouts and shell failures retain their actual exit status. The Swift run overlapped other verification work on the same machine, so wall-clock timeout counts can vary with load. [Swift outcomes](stress-summary.json) · [Native outcomes](jsc/stress-summary.json)

The Swift test shell exposes the no-JIT optimization hints, compilation count and tier query observed in JSC. It also evaluates strings in the shell realm and drains promise jobs in FIFO order, including nested checkpoints. These globals are installed only when a host requests the test shell.

### Recorded diagnostics on native-only stress passes

These counts use the first captured line or exit status. A ReferenceError alone cannot identify which binding was missing. Other failures have different or absent diagnostics.

| Swift outcome | Configurations |
| --- | ---: |
| Uncaught ReferenceError | 12,240 |
| Interpreter resource limit | 3,228 |
| Unsupported shell option | 1,568 |
| External timeout | 38 |

## Reproducibility and safety

- WebKit `WebKit-7625.2.8.11.9` at `5e62f67e97ebccc9da92e1ab166cfe640767dea4`, with Test262 import `4249661388e5d3f92a85186213da140a6481490f`. macOS arm64, Apple Swift 6.4.2, native JSC framework 22625.2.8.11.9. Both native reference runs used `--useJIT=false`. Test262 used a ten-second JSC watchdog. The native results were reused across Swift builds in this series.
- Bundled differential corpus reported `254/254 matched`. Ten Swift tests passed in each of debug and release, and thirteen Python runner tests passed. The strict-memory-safety audit passed. The interpreter trusts Swift and the platform services that implement its safe Foundation interfaces.
- The checked-in locale tables reproduced byte for byte from CLDR 48 core.zip (SHA-256 `06c7c698d6fd8d67cefac15a0206b0109b00e0ef1636f86f84449fa959561f74`) and IANA tzdb 2025b zone.tab (`586b4207e6c76722de82adcda6bf49d761f668517f45a673f64da83b333eecc4`).
- Release shell SHA-256 `1082d890228c97b51ad2feac5b55421cda5df957eca34b587f9670f41f0f7a62`.
- Manifest and Swift source SHA-256 `51d41aaa6948011c2e3f228f7e81e7937e631d173148eb40644d5e44df2cd1c6`. The hash covers each sorted relative path, a zero byte, the file contents and a zero byte.

The suite files and expectations were unmodified. The stress driver uses the recorded standalone-shell patch. [Run instructions](../../../README.md) · [Driver patch](../swift-profile.patch)
