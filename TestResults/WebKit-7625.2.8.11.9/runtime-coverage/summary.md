# Standalone Swift and JIT-disabled JSC

The Swift engine passes **85,159 of 102,362 Test262 scenarios**, including **85,105** of the **86,990** that pass on JSC. The remaining JSC-only pass count fell from **4,260** to **1,885**. WebKit browser integration remains untested.

## Full Test262 comparison

| Upstream outcome | Previous | Current |
| --- | ---: | ---: |
| Both passed | 82,730 | 85,105 |
| JSC alone passed | 4,260 | 1,885 |
| Swift alone passed | 46 | 54 |
| Both failed | 15,326 | 15,318 |

Both shells ran all 102,362 scenarios from 53,293 files. The upstream driver skipped zero files. Of the 85,105 shared passes, 76,477 tested successful execution. The rest checked an expected exception. The diagnostic for a shared failure can differ between engines. [Per-scenario verdicts and diagnostics](test262-cases.jsonl.gz) · [Totals and reference hashes](test262-summary.json)

Compared with the previous published run, 2,383 Swift scenarios started passing and 0 previously passing scenarios failed. Of the 882 generated Unicode RegExp property-escape scenarios previously stopped by the execution budget, 882 now pass. [Previous comparison](../standard-library/summary.md)

The Swift changes cover counted array writes, UTF-16 RegExp matching, typed-array receiver and resize semantics, mapped arguments, function accessors, property assignment, direct eval in class field initializers and destructuring assignment. They also add fixed-width BigInt conversion, Intl.DisplayNames, FinalizationRegistry registration and caller-relative file loading in the test shell. The realm retains objects for its lifetime and does not run finalization callbacks.

### Coverage in selected areas

| Upstream directory | Scenarios | Previously shared passes | Current shared passes | JSC passes |
| --- | ---: | ---: | ---: | ---: |
| built-ins/RegExp | 3,756 | 2,828 | 3,726 | 3,752 |
| built-ins/TypedArray | 2,876 | 2,846 | 2,848 | 2,858 |
| built-ins/TypedArrayConstructors | 1,446 | 1,372 | 1,388 | 1,440 |
| built-ins/FinalizationRegistry | 94 | 0 | 92 | 94 |
| built-ins/Function | 893 | 801 | 855 | 881 |
| built-ins/BigInt | 154 | 94 | 152 | 154 |
| built-ins/Object | 6,802 | 6,564 | 6,782 | 6,802 |
| language/arguments-object | 460 | 408 | 460 | 460 |
| language/expressions/compound-assignment | 786 | 698 | 786 | 786 |
| intl402/DisplayNames | 114 | 8 | 110 | 114 |

### Largest remaining Test262 gaps

| Upstream directory | JSC-only passes |
| --- | ---: |
| staging/sm | 269 |
| built-ins/Atomics | 230 |
| intl402/DurationFormat | 212 |
| intl402/NumberFormat | 174 |
| language/expressions | 155 |
| built-ins/Array | 97 |
| language/statements | 79 |
| built-ins/Proxy | 65 |
| built-ins/String | 54 |

Of the 26 remaining JSC-only passes in built-ins/RegExp, 24 have a cross-realm case name. Across Test262, the Swift shell reported an execution budget limit in 121 JSC-only scenarios. Multi-agent Atomics, secondary realms and parts of Intl remain open.

## WebKit interpreter-profile stress suite

The upstream driver ran its stress and Mozilla plans with JIT disabled. Lockdown configurations are a subset of the full profile. The same plan seed and ten-second timeout were used on both shells. Co-running test jobs can affect individual timeout verdicts.

| Configurations | Total | Previous Swift passes | Current Swift passes | JSC passes | Both passed | JSC alone passed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| All plans | 25,045 | 5,203 | 10,940 | 25,023 | 10,940 | 14,083 |
| Lockdown subset | 4,842 | 1,288 | 2,938 | 4,839 | 2,938 | 1,901 |

Compared with the previous published run, 5,740 stress configurations started passing and 3 stopped passing. 3 ended with `Exception: SwiftHarness: test limit: host callback nesting`.

The upstream expectations counted 143 nonzero Swift exits and 145 nonzero JSC exits as passes. The case records include the actual subprocess status. [Paired plans](stress-comparison.tsv.gz) · [Paired totals](stress-comparison.json) · [Swift exits](stress-summary.json) · [JSC exits](jsc/stress-summary.json)

## Build and verification

WebKit `WebKit-7625.2.8.11.9` at `5e62f67e97ebccc9da92e1ab166cfe640767dea4`, Test262 import `4249661388e5d3f92a85186213da140a6481490f`, macOS arm64, Apple Swift 6.4.2, native JSC framework 22625.2.8.11.9. Both native references were rerun with `--useJIT=false` and reused across Swift builds in this series. The suite sources and expectations were unmodified. The stress harness uses the existing standalone-shell driver patch. [Run instructions](../../../README.md) · [Driver patch](../swift-profile.patch)

All 286 bundled differential cases matched. All ten Swift tests passed in debug and release. All thirteen Python runner tests and the strict-memory-safety audit passed. The CLDR 48 locale table reproduced byte for byte from the pinned inputs.

Swift release test shell SHA-256 `fe69ed9e8577185831456537cbac03f57b682dd8c25b9075f26deb70656e1a46`. Swift source and package manifest SHA-256 `7c7ac6d10750d2f10501bd5ca46df2bc452c3d487f0973603a4fc47ead18f46b`. The source hash covers each sorted relative path, a zero byte, its contents and another zero byte.
