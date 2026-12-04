# Observable behavior in JIT-disabled WebKit

On December 1, 2026, the standalone Swift interpreter passed **22,932 of 102,362** Test262 scenarios, up from 2 on the original subset. **64,060** scenarios passed on the native JSC reference and failed on Swift. WebKit browser embedding remains unimplemented.

## Full Test262 comparison

| Outcome | Scenarios |
| --- | ---: |
| Both engines passed | 22,930 |
| Only native JSC passed | 64,060 |
| Only Swift passed | 2 |
| Both engines failed | 15,370 |

Both drivers scheduled all 53,293 source files and reported zero files skipped. Of the shared passes, 19,887 are positive scenarios, 3,028 specify an expected parse exception and 15 specify an expected runtime exception. WebKit’s runner checks the expected exception class. These counts do not establish identical failure behavior.

The native reference passed 86,990 scenarios. Both runs ignored the import’s configuration and expectations. That includes cases for experimental features unavailable in the installed native framework. The native reference used a ten-second watchdog and reported 2 execution terminations. The two Swift-only passes are the default and strict modes of `fn-name-lhs-cover.js`, which checks function name inference.

### Largest gaps among positive scenarios

Each row counts scenarios passed by native JSC and failed by Swift, grouped by upstream test directory. Directory names identify the subject of a test. An unimplemented dependency in the harness or another language feature can cause an individual failure.

| Test directory | Scenarios |
| --- | ---: |
| language/statements/class | 7,345 |
| language/expressions/class | 6,808 |
| built-ins/RegExp | 3,368 |
| built-ins/TypedArray | 2,858 |
| built-ins/Array | 2,367 |
| language/statements/for-await-of | 2,251 |
| staging/sm | 2,133 |
| language/expressions/object | 1,470 |

## WebKit interpreter-profile stress tests

The driver completed all **25,045** scheduled configurations. It reported **461 passed** and **24,584 failed**. Within the `.lockdown` configuration, 187 of 4,842 passed. These are shell-level configurations. No WebKit browser process ran the Swift interpreter.

Of the stress passes, 401 recorded a zero process exit and 60 recorded a nonzero exit. Some upstream tests expect a failing subprocess and can accept an unsupported-feature diagnostic. The per-plan table preserves both the exit code and the verdict. The driver applied its platform selection and exercised the public test manifests, including cases that request JSC-specific facilities.

## Build and reproduction

- WebKit release `WebKit-7625.2.8.11.9`, commit `5e62f67e97ebccc9da92e1ab166cfe640767dea4`
- Bundled Test262 import `4249661388e5d3f92a85186213da140a6481490f`
- Native JSC framework `22625.2.8.11.9`. Both standalone executables ran on arm64 macOS 27.2.1 with Swift 6.4.2
- Release Swift test-shell SHA-256 `907081f674305a2c1410d0880fba7f35bd3e1c04ad0f882a411a9185c378c21c`
- Manifest and Swift source SHA-256 `f0fed4b3efbcd89ff3efb2871f96d9a05f074d1081067518ed993d0a46ac20b6`, over sorted relative paths, a zero byte, file contents and a zero byte for each file

The top-level README gives the command for running the paired Test262 comparison. This report used 12 Swift driver workers and 8 native driver workers. The native shell verified that useJIT was disabled. The Swift shell has no JIT. Both ran the unmodified upstream harness and test files.

For the stress run, the cached WebKit driver applied the two previously recorded adjustments for the Swift test shell and escaped logging. The upstream tests and expectations were unchanged. The driver used the following options from the root of the pinned WebKit checkout. `product/jsc` is a copy of the release `swiftjs-jsc` binary, and RUBYLIB included highline 2.1.0.

~~~sh
SWIFT_TEST_SHELL=1 Tools/Scripts/run-javascriptcore-tests \
  --root=/absolute/path/to/product --no-build --no-copy --no-fail-fast \
  --jsc-stress --mozilla-tests --no-jit-stress-tests --no-retry \
  --child-processes=8 --max-timeout=10 --json-output=/absolute/path/to/driver.json
~~~

The project safety audit passed. All eight Swift tests passed in debug and release. All nine Python runner tests passed. All 126 differential scripts in the project corpus matched the native reference. The same pinned Test262 assertion harness also rejected deliberately incorrect signed-zero and exception-class assertions on both engines.

[Paired Test262 counts](test262-summary.json) · [All Test262 outcomes](test262-cases.jsonl.gz) · [Stress counts](stress-summary.json) · [Every stress plan](stress-cases.tsv.gz) · [Driver adjustments](../swift-profile.patch) · [Original run](../summary.txt)
