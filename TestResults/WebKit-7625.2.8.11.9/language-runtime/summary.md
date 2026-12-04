# Swift language runtime compatibility

The release Swift interpreter passed **56,365 of 102,362 Test262 scenarios**. JIT-disabled native JSC passed 86,990. There are **30,648 scenarios that pass on native JSC and fail on Swift**. WebKit browser embedding is still open.

## Full Test262 comparison

| Outcome | Scenarios |
| --- | ---: |
| Both passed | 56,342 |
| Only native JSC passed | 30,648 |
| Only Swift passed | 23 |
| Both failed | 15,349 |

The two full runs covered 53,293 files in the same modes. Both drivers reported zero files skipped. Of the shared passes, 49,315 are positive scenarios. Negative scenarios check an expected exception class. Two failing verdicts can have different causes.

Compared with the preceding Swift run, 33,435 scenarios started passing and 2 stopped passing. The net change is **33,433 additional passes**. The refreshed native reference changed verdict in 0 scenarios. [Previous results](../observable/summary.md)

| Former Swift passes that now fail | Scenarios |
| --- | ---: |
| positive, native JSC fails | 2 |

### Positive scenarios in the implemented areas

| Test directories | Previously passed by both | Now passed by both | Native passes |
| --- | ---: | ---: | ---: |
| Async generator declarations and expressions | 0 | 1,540 | 1,574 |
| Class declarations and expressions | 0 | 13,861 | 14,153 |
| For-await-of | 0 | 2,249 | 2,251 |
| Generator declarations and expressions | 0 | 901 | 917 |
| Promise | 0 | 1,254 | 1,278 |
| Reflect | 0 | 282 | 306 |
| Symbol | 0 | 140 | 184 |

### Remaining positive scenarios that pass on native JSC

| Upstream directory | Scenarios |
| --- | ---: |
| `built-ins/RegExp` | 3,368 |
| `built-ins/TypedArray` | 2,858 |
| `built-ins/Array` | 2,187 |
| `staging/sm` | 1,694 |
| `built-ins/TypedArrayConstructors` | 1,440 |
| `built-ins/String` | 1,221 |
| `built-ins/Date` | 1,172 |
| `built-ins/DataView` | 1,100 |
| `built-ins/Object` | 994 |
| `language/expressions/dynamic-import` | 886 |

Directory names give the subject of the test. A missing harness dependency can also cause a failure. [All verdict pairs and diagnostics](test262-cases.jsonl.gz) · [Test262 totals and result hashes](test262-summary.json)

## WebKit no-JIT stress profile

The upstream driver completed 25,045 configurations, of which **877 passed** and 24,168 failed. The `.lockdown` configuration passed **432 of 4,842**. Of the stress passes, 817 exited successfully and 60 had nonzero exits accepted by upstream expectations. These are shell-level runs. Browser behavior and native C++ test binaries require separate verification. [Stress breakdown](stress-summary.json) · [Every stress plan and exit status](stress-cases.tsv.gz)

## Build and verification

- WebKit tag `WebKit-7625.2.8.11.9`, commit `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. Bundled Test262 import `4249661388e5d3f92a85186213da140a6481490f`.
- macOS 27.2.1 arm64, Apple Swift 6.4.2, native JSC framework 22625.2.8.11.9. The reference runner checked the effective JIT setting, passed `--useJIT=false` and set a ten-second watchdog.
- Release Swift test shell SHA-256 `d7f5e31a01ccbee955eeab22609aa29a59f2f83224867f2f75487eeec47a680d`. Manifest and Swift source SHA-256 `dbab29cc3dc132be9c570f679179f201cb0e05021e31da4c74306ac949e7a04f`, over sorted relative paths, a zero byte, file contents and a zero byte per file.
- 172/172 matched in the project differential corpus. It includes observations after draining promise jobs. The Swift debug and release unit tests, Python runner tests and strict-memory-safety audit passed.

The full Swift and native Test262 runs used 12 workers each, with upstream configuration and expectations ignored. The WebKit stress run used the previously recorded driver adjustments, eight workers and the interpreter profile. Test scripts and expectations were unmodified. [Run instructions](../../../README.md) · [Stress driver adjustments](../swift-profile.patch)
