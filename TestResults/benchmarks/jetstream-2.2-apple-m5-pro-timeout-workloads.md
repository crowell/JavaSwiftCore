# JetStream 2.2 timeout workloads on Apple M5 Pro

The complete 124-process inventory recorded 48 Swift timeouts. Both shells used default upstream iterations and `--useJIT=false --watchdog=0`. The inventory deadline was 90 seconds.

## Three-run verification

3 of 48 workloads met the target. 0 measured above target. 45 have no completed six-run comparison.

Of the 3 passing workload revisions, 0 are on the history of `origin/main` at `cc20abf5e606`. The others were measured on local development revisions.

Each wall-time and peak-RSS entry below requires three interleaved fresh processes per engine producing individual and total scores. The threshold uses the unrounded wall-time ratio. Peak RSS is in MiB.

| Workload | Swift median s | JSC median s | Swift peak RSS | JSC peak RSS | Swift/JSC | Tested revision | Status |
|---|---:|---:|---:|---:|---:|---|---|
| Air | — | — | — | — | — | — | unverified |
| Basic | — | — | — | — | — | — | unverified |
| ML | — | — | — | — | — | — | unverified |
| Babylon | — | — | — | — | — | — | unverified |
| cdjs | — | — | — | — | — | — | unverified |
| Box2D | — | — | — | — | — | — | unverified |
| crypto | — | — | — | — | — | — | unverified |
| delta-blue | — | — | — | — | — | — | unverified |
| earley-boyer | — | — | — | — | — | — | unverified |
| gbemu | — | — | — | — | — | — | unverified |
| mandreel | — | — | — | — | — | — | unverified |
| navier-stokes | 3.728 | 3.828 | 27.7 | 9.4 | 0.974 | `c57f857261c0` | pass |
| pdfjs | — | — | — | — | — | — | unverified |
| raytrace | — | — | — | — | — | — | unverified |
| regexp | — | — | — | — | — | — | unverified |
| richards | — | — | — | — | — | — | unverified |
| octane-zlib | — | — | — | — | — | — | unverified |
| FlightPlanner | — | — | — | — | — | — | unverified |
| OfflineAssembler | — | — | — | — | — | — | unverified |
| UniPoker | — | — | — | — | — | — | unverified |
| ai-astar | — | — | — | — | — | — | unverified |
| gaussian-blur | 21.386 | 19.379 | 45.6 | 41.2 | 1.104 | `c57f857261c0` | pass |
| stanford-crypto-aes | — | — | — | — | — | — | unverified |
| stanford-crypto-pbkdf2 | — | — | — | — | — | — | unverified |
| stanford-crypto-sha256 | — | — | — | — | — | — | unverified |
| async-fs | — | — | — | — | — | — | unverified |
| float-mm.c | — | — | — | — | — | — | unverified |
| hash-map | — | — | — | — | — | — | unverified |
| 3d-cube-SP | — | — | — | — | — | — | unverified |
| 3d-raytrace-SP | — | — | — | — | — | — | unverified |
| crypto-aes-SP | — | — | — | — | — | — | unverified |
| date-format-tofte-SP | — | — | — | — | — | — | unverified |
| date-format-xparb-SP | — | — | — | — | — | — | unverified |
| n-body-SP | 6.545 | 6.074 | 57.1 | 9.3 | 1.078 | `839593f626ea` | pass |
| tagcloud-SP | — | — | — | — | — | — | unverified |
| HashSet-wasm | — | — | — | — | — | — | unverified |
| tsf-wasm | — | — | — | — | — | — | unverified |
| gcc-loops-wasm | — | — | — | — | — | — | unverified |
| WSL | — | — | — | — | — | — | unverified |
| acorn-wtb | — | — | — | — | — | — | unverified |
| babylon-wtb | — | — | — | — | — | — | unverified |
| chai-wtb | — | — | — | — | — | — | unverified |
| coffeescript-wtb | — | — | — | — | — | — | unverified |
| espree-wtb | — | — | — | — | — | — | unverified |
| jshint-wtb | — | — | — | — | — | — | unverified |
| lebab-wtb | — | — | — | — | — | — | unverified |
| prepack-wtb | — | — | — | — | — | — | unverified |
| uglify-js-wtb | — | — | — | — | — | — | unverified |

Comparisons made while two CPU-intensive project workers were running are retained under `background_load_history` in the JSON. They are excluded from target counts. Each new timing window pauses both workers before the measured process starts and resumes them when the window closes.

Isolated repeats are complete for 3 of 16 previously scored workload and revision pairs.

## Partial isolated comparisons

Each count covers a completed process with a valid score and a recorded worker pause. Wall-time ratios are reported after the sixth process.

| Workload | Swift scored | JSC scored | Swift revision |
|---|---:|---:|---|
| Air | 1/3 | 2/3 | `41ee442313a1` |
| crypto | 1/3 | 1/3 | `9c449836e2ee` |
| float-mm.c | 2/3 | 2/3 | `d022d1b2086a` |

## Changes pushed to main

Each entry compares the public parent and optimized release in three interleaved fresh processes per build. Each passed its result and Swift safety checks. Background-load measurements are marked until repeated. The JetStream acceptance measurements appear above.

| Public commit | Checked workload | Before s | After s | Before peak MiB | After peak MiB | Release tests |
|---|---|---:|---:|---:|---:|---|
| [a8ded11f24](https://github.com/crowell/JavaSwiftCore/commit/a8ded11f24af1a1cac6d0ba3272aef7537f45dd2) | Array.push, 32,768 checked elements | 1.639 | 0.095 | 26.41 | 13.28 | 95 release regressions |
| [7267ae861c](https://github.com/crowell/JavaSwiftCore/commit/7267ae861c7815acbfd89c6372a961b5261f8673) | chai-wtb, upstream iterations | 73.091 | 56.832 | 771.91 | 773.50 | 96 release regressions |
| [8b15a69bce](https://github.com/crowell/JavaSwiftCore/commit/8b15a69bcea418ceb73426469ad42a7809489872) | Wasm i32 summation, four checked lengths | 0.135 | 0.081 | 11.58 | 11.62 | 97 release regressions |
| [11a1f42bcf](https://github.com/crowell/JavaSwiftCore/commit/11a1f42bcfbf3aa41786466b6695be5cab5cdfc4) | n-body-SP, upstream iterations | 428.893 | 15.834 | 115.50 | 115.61 | 99 release regressions (background load) |
| [267853cb8a](https://github.com/crowell/JavaSwiftCore/commit/267853cb8ab3784e2bb863c67f46ba16ced56215) | n-body-SP, cached field offsets | 15.574 | 8.466 | 117.95 | 106.34 | 100 release regressions |
| [af16ae79fa](https://github.com/crowell/JavaSwiftCore/commit/af16ae79faddec158041740ccee772b2ca2d1c70) | Reverse-filled 128-word numeric scan, checked microbenchmark | 0.274 | 0.251 | 13.12 | 13.36 | 101 release regressions |
| [a2c707ed4e](https://github.com/crowell/JavaSwiftCore/commit/a2c707ed4ecf0e7bcf9fe448d9b345eeffc2cb90) | Checked strided Float32 dot product from float-mm.c | 0.273 | 0.031 | 10.53 | 10.30 | 103 release regressions |
| [7266042b15](https://github.com/crowell/JavaSwiftCore/commit/7266042b1521da954a296940141cda1df801c708) | Checked 4,000-entry FlightPlanner waypoint object literal | 0.406 | 0.146 | 44.17 | 36.64 | 103 release regressions |
| [cc20abf5e6](https://github.com/crowell/JavaSwiftCore/commit/cc20abf5e60646fbb41192b61689734fd118536f) | n-body-SP, batched record slots | 8.030 | 7.258 | 105.70 | 105.55 | 104 release regressions |

## Optimization in this snapshot

The checked `collectioncalls` before-and-after workload measured 0.183955 s and 10.44 MiB on the parent, and 0.139621 s and 10.41 MiB on the candidate. Each median uses three fresh runs with both background workers parked. Tested Swift source SHA-256 `95ba38f3c480d5f0cb6aaadbdf1526d01ec2b2506862f74a5f2d2f2de73d8f9d`.

## Pinned Test262 verdicts

The latest completed check tested `7266042b1521`. Swift matched 102,362 of 102,362 JIT-disabled JSC verdicts. Swift passed 86,966 scenarios. The WebKit pin was `5e62f67e97ebccc9da92e1ab166cfe640767dea4`.

## Single-run development measurements

The JSC column contains a completed reference score when available. Swift columns show the most recent scored development build for that workload. Other jobs ran during development. These timings cannot establish the verification threshold. A timeout supplies only a lower bound. Development wall time includes any pauses for isolated verification. The JSON records those intervals, CPU time, reference attempts, verification history and binary fingerprints.

| Workload | JSC s | JSC peak MiB | Swift s | Swift peak MiB | Swift source revision or digest |
|---|---:|---:|---:|---:|---|
| Air | 2.233 | 281.4 | 138.136 | 125.5 | `32f0a585b9b4` |
| Basic | 2.607 | 273.8 | 422.086 | 177.8 | `02640783bda0` |
| ML | 23.037 | 124.4 | 2298.214 | 231.0 | `sha256:1612f9aee7fe` |
| Babylon | 2.623 | 144.7 | 394.290 | 300.1 | `sha256:9bcbef3dad98` |
| cdjs | 6.187 | 199.4 | 692.978 | 107.9 | `064cdf12f4c7` |
| Box2D | 5.979 | 65.7 | 534.927 | 146.0 | `0dd2cc1ae215` |
| crypto | 4.153 | 17.3 | 52.962 | 47.8 | `02640783bda0` |
| delta-blue | 6.687 | 65.3 | 515.270 | 181.0 | `sha256:3794e7f90a14` |
| earley-boyer | 3.972 | 275.8 | 978.241 | 238.2 | `0dd2cc1ae215` |
| gbemu | 19.818 | 50.1 | 1176.870 | 280.1 | `30e807e93e18` |
| mandreel | 66.985 | 163.3 | 5226.944 | 348.6 | `25351971012f` |
| navier-stokes | 4.258 | 9.4 | 6.955 | 28.4 | `185aa21c6319` |
| pdfjs | 8.383 | 338.2 | 3179.256 | 369.9 | `0dd2cc1ae215` |
| raytrace | 8.859 | 272.4 | 1253.611 | 221.2 | `sha256:1612f9aee7fe` |
| regexp | 9.329 | 162.9 | 580.654 | 175.4 | `0d14d5c1b48c` |
| richards | 9.917 | 18.1 | 3259.005 | 66.9 | `30e807e93e18` |
| octane-zlib | 61.623 | 13.8 | 4336.558 | 41.6 | `f801e8df6bfa` |
| FlightPlanner | 1.333 | 484.6 | 126.291 | 563.6 | `f27c86e91b70` |
| OfflineAssembler | 8522.060 | 47.6 | 934.051 | 332.3 | `0dd2cc1ae215` |
| UniPoker | 7.053 | 94.6 | 540.136 | 98.1 | `0dd2cc1ae215` |
| ai-astar | 3.713 | 128.0 | 761.850 | 1059.8 | `30e807e93e18` |
| gaussian-blur | 25.248 | 41.2 | 33.397 | 62.9 | `065304ee11cb` |
| stanford-crypto-aes | 11.649 | 196.2 | 286.271 | 113.4 | `30e807e93e18` |
| stanford-crypto-pbkdf2 | 8.475 | 72.1 | 113.142 | 61.9 | `3106b0e4f308` |
| stanford-crypto-sha256 | 9.775 | 70.5 | 117.709 | 66.1 | `3106b0e4f308` |
| async-fs | 12.585 | 45.7 | 566.564 | 361.3 | `02640783bda0` |
| float-mm.c | 352.850 | 9.6 | 1251.272 | 89.5 | `a2c707ed4ecf` |
| hash-map | 13.356 | 85.2 | 1658.617 | 302.3 | `48c16d79f438` |
| 3d-cube-SP | 6.353 | 202.0 | 271.233 | 195.5 | `sha256:6c8fa4074365` |
| 3d-raytrace-SP | 8.222 | 85.5 | 445.197 | 83.5 | `30e807e93e18` |
| crypto-aes-SP | 8.090 | 189.5 | 365.673 | 82.1 | `30e807e93e18` |
| date-format-tofte-SP | 6.981 | 306.6 | 450.938 | 267.1 | `sha256:13c7d65a45f9` |
| date-format-xparb-SP | 4.932 | 272.9 | 499.261 | 203.2 | `sha256:687712b2d03a` |
| n-body-SP | 10.716 | 9.4 | 23.073 | 89.5 | `50a309eb9224` |
| tagcloud-SP | 5.590 | 153.1 | 213.094 | 253.5 | `sha256:687712b2d03a` |
| HashSet-wasm | 12.107 | 9.5 | 403.308 | 71.9 | `15e8748a104b` |
| tsf-wasm | 17.716 | 362.8 | 709.746 | 490.5 | `15e8748a104b` |
| gcc-loops-wasm | 82.867 | 10.3 | 935.845 | 50.0 | `15e8748a104b` |
| WSL | 213.016 | 267.0 | 1598.807 | 1030.6 | `30e807e93e18` |
| acorn-wtb | 6.678 | 288.4 | 178.748 | 770.4 | `f27c86e91b70` |
| babylon-wtb | 4.185 | 283.0 | 119.818 | 1140.5 | `f27c86e91b70` |
| chai-wtb | 1.633 | 300.8 | 47.420 | 638.2 | `633e78664f8d` |
| coffeescript-wtb | 38.434 | 293.9 | 335.044 | 906.4 | `30e807e93e18` |
| espree-wtb | 7.779 | 310.2 | 342.759 | 1048.8 | `94853f75bdf7` |
| jshint-wtb | 2.543 | 399.9 | 455.255 | 1199.7 | `6be25b0c1700` |
| lebab-wtb | 2.345 | 410.0 | 142.346 | 848.0 | `71c0988cbaac` |
| prepack-wtb | 2.308 | 345.4 | 89.816 | 822.8 | `32f0a585b9b4` |
| uglify-js-wtb | 2.902 | 375.8 | 128.218 | 928.4 | `91cbd7a57e2f` |

[Machine-readable results](jetstream-2.2-apple-m5-pro-timeout-workloads.json)
