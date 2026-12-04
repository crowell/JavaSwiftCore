# Standalone Swift release verification

After the macOS deployment target and Swift compiler portability fix, both engines ran every scenario in WebKit-7625.2.8.11.9’s default Test262 import again. The upstream harness used no skip or expectation lists. Each shell received `--useJIT=false --watchdog=0`. The native shell verified its JIT setting. The run used arm64 macOS 27.2.1 and Apple Swift 6.4.2. [Run settings and executable identities](test262/test262-summary.json)

| Default Test262 | Count |
| --- | ---: |
| Files | 53,293 |
| Scenarios | 102,362 |
| Both passed | 86,966 |
| Both failed | 15,396 |
| JSC alone passed | 0 |
| Swift alone passed | 0 |

All 102,362 verdicts matched. A shared failure can stop at different assertions or carry different diagnostic text. The per-scenario data includes the file, mode and first diagnostic for each engine. [Full paired results](test262/test262-cases.jsonl.gz)

The release passed the Swift safety audit, all 74 Swift release tests and 73 shell and runner tests. A separate live comparison of returned values and exceptions matched the pinned JSC on all 312 project corpus scripts. [Safety audit](focused/safety.log) · [Swift tests](focused/release-unit.log) · [Shell and runner tests](focused/runner-with-corpus-check.log) · [Live corpus comparison](focused/corpus.log)

The executable SHA-256 was `264b7d88f743aec5263917c8e02a49ceca3755ae46bb3f88518bdde93d389513`. The WebKit revision was `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. [Source checksums](sources.sha256) · [Binary checksum](binary.sha256)

The first-push build has its own complete Test262 and WebKit stress results. Its report lists deadlines, differing verdicts and output differences for the full stress, lockdown and WebAssembly profiles. Those measurements used the executable identified in each row. [First-push stress and lockdown report](../cfeef638430a/summary.md#webkit-stress-and-lockdown)
