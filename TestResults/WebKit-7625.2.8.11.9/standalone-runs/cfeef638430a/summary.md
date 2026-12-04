# Standalone JavaSwiftCore compatibility

The complete default-feature Test262 run on arm64 macOS 27.2.1 with Apple Swift 6.4.2 produced matching verdicts for 102,362 of 102,362 scenarios across 53,293 files. The upstream harness ran every mode with its expectation and skip lists disabled. Both shells received `--useJIT=false --watchdog=0`, matching the upstream runner’s default CPU deadline setting. The native shell confirmed the JIT was disabled. [Run settings, executable hashes and totals](test262/test262-summary.json) · [Every scenario and its first diagnostic](test262/test262-cases.jsonl.gz)

| Test262 run | Both passed | JSC alone passed | Swift alone passed | Both failed |
| --- | ---: | ---: | ---: | ---: |
| Upstream default | 86,966 | 0 | 0 | 15,396 |
| Ten-second CPU watchdog | 86,964 | 0 | 2 | 15,396 |

The bounded comparison uses the same executable, JSC framework and test import. [Bounded totals](test262-10s/test262-summary.json) · [Bounded per-scenario results](test262-10s/test262-cases.jsonl.gz)

The bounded run recorded a watchdog on the following differing verdicts.

- `test/staging/sm/regress/regress-1507322-deep-weakmap.js`, default, JSC.
- `test/staging/sm/regress/regress-1507322-deep-weakmap.js`, strict mode, JSC.

Both engines failed 15,396 scenarios. This includes 13,264 scenarios in the two Temporal directories with the proposal disabled. Among the shared failures, 15,330 had identical first diagnostic lines. The harness reports a single verdict per scenario and can stop at its first failed assertion.

All 74 Swift release tests and 70 shell and runner tests passed. All 312 project corpus scripts matched the pinned JSC. The Swift safety audit passed. [Release tests](focused/unit.log) · [Shell and runner tests](focused/runner.log) · [Differential corpus](focused/corpus.log) · [Safety audit](focused/safety.log) · [Standalone shell linkage](focused/linkage.txt)

## WebKit stress and lockdown

Each configuration combines a script, shell options and WebKit’s pass condition. One script can appear in several configurations. The lockdown subset selects plan names ending in `.lockdown`. WebKit disables the JIT, generational and concurrent collection and interpreter inline caches for that profile. Some other switches exercise its native allocator and object representations. Both launchers receive the same test plan. The reports include actual process exits and output comparisons.

| Profile | Swift build | Configurations | Both passed | JSC alone passed | Swift alone passed | Both failed | Same exit and output on passes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [Full no-JIT stress, 10 s](stress/stress-comparison.tsv.gz) | [`cfeef638430a`](stress/stress-comparison.json) | 25,072 | 22,042 | 3,002 | 4 | 24 | 21,856 |
| [Lockdown, 10 s](lockdown/stress-comparison.tsv.gz) | [`cfeef638430a`](lockdown/stress-comparison.json) | 4,847 | 4,356 | 463 | 1 | 27 | 4,355 |
| [Lockdown, 120 s](lockdown-120s/stress-comparison.tsv.gz) | [`cfeef638430a`](lockdown-120s/stress-comparison.json) | 4,847 | 4,571 | 276 | 0 | 0 | 4,570 |
| [Wasm interpreter, 30 s](wasm-no-jit/stress-comparison.tsv.gz) | [`cfeef638430a`](wasm-no-jit/stress-comparison.json) | 1,079 | 836 | 238 | 0 | 5 | 836 |

In the full ten-second stress profile, 3,002 configurations passed only in JSC. Of those, 1,817 reached the Swift wall-clock timeout. Among the 22,042 paired passes, 21,856 had identical output and exit status. [Per-configuration output and exit comparison](stress/stress-comparison.tsv.gz) · [First Swift diagnostics](stress/stress-cases.tsv.gz)

On the release build, the ten-second lockdown run recorded 292 Swift timeouts among the 463 configurations JSC alone passed. Another 19 reported unsupported shell options and 17 reported execution limits, including parser nesting and regular-expression matching work. [Per-configuration Swift diagnostics](lockdown/stress-cases.tsv.gz)

In the 120-second lockdown run on `cfeef638430a`, 91 JSC-only passes reached the Swift launcher’s wall-clock timeout, 137 exited with code 3 and 48 exited with code 2. The latter include 20 unsupported shell-option configurations and 26 interpreter resource limits. [Every lockdown configuration](lockdown-120s/stress-comparison.tsv.gz) · [First Swift diagnostic and output hash](lockdown-120s/stress-cases.tsv.gz)

The compared WebKit revision was `5e62f67e97ebccc9da92e1ab166cfe640767dea4`. The Swift executable SHA-256 was `cfeef638430a84a8e97fa2539cd13c3526c27c1ae38ab1a848a337d6d7b2cc81`. [Swift binary checksum](binary.sha256) · [Swift source checksums](sources.sha256)
