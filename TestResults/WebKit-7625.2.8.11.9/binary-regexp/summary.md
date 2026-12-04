# RegExp and binary-data compatibility

The standalone Swift interpreter passed **69,273 of 102,362 Test262 scenarios**. JIT-disabled native JSC passed **86,990**. **17,748 scenarios passed only on JSC.** Browser integration and browser-level compatibility remain open.

## Test262 against JIT-disabled JSC

| Upstream verdict | Scenarios |
| --- | ---: |
| Both passed | 69,242 |
| Only JSC passed | 17,748 |
| Only Swift passed | 31 |
| Both failed | 15,341 |

Both engines ran all 102,362 modes from 53,293 files, with zero files skipped. 61,791 positive scenarios passed both engines. The remaining shared passes check expected exceptions. Matching failure verdicts can hide different errors. [Per-scenario diagnostics](test262-cases.jsonl.gz) · [Counts and result hashes](test262-summary.json)

Compared with the preceding interpreter, 12,908 scenarios started passing and 0 stopped passing, a net gain of 12,908. The new passes include 12,484 positive scenarios. [Previous run](../language-runtime/summary.md)

### Positive scenarios in the requested areas

| Test directory under built-ins | Total positive scenarios | Previously passed both | Now pass both | Native passes |
| --- | ---: | ---: | ---: | ---: |
| ArrayBuffer | 442 | 0 | 380 | 388 |
| Atomics | 780 | 0 | 512 | 762 |
| DataView | 1,122 | 0 | 1,096 | 1,100 |
| RegExp | 3,372 | 0 | 2,432 | 3,368 |
| SharedArrayBuffer | 208 | 0 | 200 | 208 |
| TypedArray | 2,876 | 0 | 2,834 | 2,858 |
| TypedArrayConstructors | 1,446 | 0 | 1,366 | 1,440 |
| Uint8Array | 140 | 0 | 132 | 132 |

Of the native-only positive failures in the RegExp property-escape tests, 882 reported the Swift execution budget. The generated scripts construct input strings traversing the Unicode range before checking matches. Other remaining differences include parser behavior, host objects and byte-buffer limits.

### Largest remaining groups of native-only positive passes

| Upstream directory | Scenarios |
| --- | ---: |
| `staging/sm` | 1,279 |
| `built-ins/Date` | 1,172 |
| `built-ins/RegExp` | 936 |
| `language/expressions/dynamic-import` | 886 |
| `built-ins/Iterator` | 838 |
| `built-ins/Set` | 764 |
| `built-ins/Object` | 734 |
| `built-ins/Array` | 713 |
| `built-ins/Proxy` | 597 |
| `built-ins/String` | 591 |

## Paired WebKit no-JIT stress profile

| Profile | Plans per engine | Swift passed | Native JSC passed | Both passed |
| --- | ---: | ---: | ---: | ---: |
| All scheduled configurations | 25,045 | 2,774 | 25,021 | 2,774 |
| Lockdown subset | 4,842 | 668 | 4,838 | 668 |

The paired report verifies all plan IDs, test names and generated launch scripts. The launch-script hashes normalize the engine path and the run identifier. Both schedules used Ruby driver seed 262 for randomized plan settings. Upstream expectations accepted 53 nonzero Swift exits and 145 nonzero native exits as passes. Exit 124 records an external timeout. This run invoked both shells with `--useJIT=false`, eight workers per engine, a ten-second subprocess deadline and a two-second termination grace period. The no-JIT profile schedules the applicable WebKit, Mozilla, and WebAssembly shell tests. It excludes configurations that require the JIT. [Paired verdicts and exit codes](stress-comparison.tsv.gz) · [Stress comparison totals](stress-comparison.json) · [Swift outcomes](stress-summary.json) · [Native outcomes](jsc/stress-summary.json)

A second native run used the upstream driver’s own timeouts. It passed 25,040 of 25,045 configurations, including 4,842 lockdown cases. [Native driver-only results](jsc-driver/stress-summary.json) · [Per-plan exits](jsc-driver/stress-cases.tsv.gz)

## Build and verification

- WebKit `WebKit-7625.2.8.11.9`, commit `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. Bundled Test262 import `4249661388e5d3f92a85186213da140a6481490f`.
- macOS 27.2.1 arm64. Apple Swift 6.4.2. Native JSC framework 22625.2.8.11.9. The Test262 comparison verified the native JIT setting before execution and used a ten-second JSC watchdog.
- 206/206 matched in the project differential corpus. Ten Swift tests passed in both debug and release. Eleven Python runner tests passed. The strict-memory-safety audit passed.
- Unicode 17.0.0 script, category, binary property, case-folding, and emoji sequence tables reproduced byte for byte from the published inputs. The interpreter evaluates regular expressions and typed arrays in Swift.
- Release Swift shell SHA-256 `481087349f2bcb66ab26bc63ec2952866a38ba2e0b043701ae46131cd9a71aea`.
- Manifest and Swift source SHA-256 `534ebcf411c56e2b0bf1eb074bef8801a1e98b5a6618cffbc6619e596983ead6`, over sorted relative paths, a zero byte, file contents and a zero byte per file.

The test files and expectations were unmodified. The stress runner used the recorded driver patch for the standalone shell and log formatting. [Run instructions](../../../README.md) · [Upstream driver patch](../swift-profile.patch)
