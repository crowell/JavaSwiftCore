# JetStream 2.2 timeout workloads on Apple M5 Pro

The complete 124-process inventory recorded 48 Swift timeouts. Both shells used default upstream iterations and `--useJIT=false --watchdog=0`. The inventory deadline was 90 seconds.

## Three-run verification

The first HashSet-wasm comparison and the interrupted Air comparison on December 6 overlapped Spotlight indexing. The raw trials are recorded under `excluded_nonidle_series`. Fresh comparisons after that event also sample external CPU use before and during each timed engine process.

4 of 48 workloads met the target. 18 measured above target. 26 have no completed six-run comparison.

Before this change, 4 workloads had met the target on published revisions through `65f69e13f9b3`.

Each entry uses three interleaved fresh processes per engine with valid workload and total scores. The table shows the newest tested main revision where available, otherwise the latest measured development revision. A commit publishing an optimization shows its measured candidate. The JSON retains other revisions and individual trials. The threshold uses the unrounded wall-time ratio. Peak RSS is in MiB.

| Workload | Swift median s | JSC median s | Swift peak RSS | JSC peak RSS | Swift/JSC | Tested revision | Status |
|---|---:|---:|---:|---:|---:|---|---|
| Air | 25.225 | 1.840 | 93.3 | 281.5 | 13.708 | `sha256:4055fe7c8b09` | over target |
| Basic | 42.925 | 2.299 | 78.6 | 274.0 | 18.673 | `sha256:42fe1c674eee` | over target |
| ML | — | — | — | — | — | — | unverified |
| Babylon | 134.316 | 2.121 | 81.3 | 170.0 | 63.313 | `39d6487d5ca0` | over target |
| cdjs | — | — | — | — | — | — | unverified |
| Box2D | — | — | — | — | — | — | unverified |
| crypto | 59.875 | 3.577 | 54.4 | 17.5 | 16.737 | `sha256:70cd248e28db` | over target |
| delta-blue | — | — | — | — | — | — | unverified |
| earley-boyer | — | — | — | — | — | — | unverified |
| gbemu | — | — | — | — | — | — | unverified |
| mandreel | — | — | — | — | — | — | unverified |
| navier-stokes | 3.737 | 3.691 | 23.9 | 9.5 | 1.013 | `sha256:42fe1c674eee` | pass |
| pdfjs | — | — | — | — | — | — | unverified |
| raytrace | — | — | — | — | — | — | unverified |
| regexp | — | — | — | — | — | — | unverified |
| richards | — | — | — | — | — | — | unverified |
| octane-zlib | — | — | — | — | — | — | unverified |
| FlightPlanner | 63.248 | 1.142 | 356.4 | 491.4 | 55.376 | `sha256:42fe1c674eee` | over target |
| OfflineAssembler | — | — | — | — | — | — | unverified |
| UniPoker | — | — | — | — | — | — | unverified |
| ai-astar | 227.507 | 2.808 | 327.3 | 148.0 | 81.034 | `sha256:a8422c0bc87b` | over target |
| gaussian-blur | 24.120 | 19.416 | 45.4 | 41.2 | 1.242 | `5e313a89b9e1` (published) | pass |
| stanford-crypto-aes | — | — | — | — | — | — | unverified |
| stanford-crypto-pbkdf2 | 78.581 | 5.403 | 65.2 | 108.5 | 14.543 | `d7e33a936028` (development) | over target |
| stanford-crypto-sha256 | 104.861 | 5.908 | 56.6 | 108.4 | 17.749 | `49f9fcf4b83b` (published) | over target |
| async-fs | — | — | — | — | — | — | unverified |
| float-mm.c | 133.643 | 200.199 | 89.4 | 9.8 | 0.668 | `5e313a89b9e1` (published) | pass |
| hash-map | — | — | — | — | — | — | unverified |
| 3d-cube-SP | 67.114 | 4.492 | 55.4 | 272.2 | 14.939 | `sha256:ef9f2cbeadd4` | over target |
| 3d-raytrace-SP | — | — | — | — | — | — | unverified |
| crypto-aes-SP | — | — | — | — | — | — | unverified |
| date-format-tofte-SP | — | — | — | — | — | — | unverified |
| date-format-xparb-SP | — | — | — | — | — | — | unverified |
| n-body-SP | 6.085 | 5.895 | 39.7 | 9.4 | 1.032 | `sha256:42fe1c674eee` | pass |
| tagcloud-SP | 186.548 | 2.871 | 481.1 | 280.4 | 64.977 | `137df5ab9077` | over target |
| HashSet-wasm | 342.976 | 7.233 | 48.7 | 9.5 | 47.417 | `38c056e71ae2` (published) | over target |
| tsf-wasm | — | — | — | — | — | — | unverified |
| gcc-loops-wasm | — | — | — | — | — | — | unverified |
| WSL | — | — | — | — | — | — | unverified |
| acorn-wtb | 102.931 | 2.568 | 667.2 | 400.3 | 40.087 | `sha256:a8422c0bc87b` | over target |
| babylon-wtb | 69.880 | 1.582 | 1075.4 | 301.4 | 44.178 | `f27c86e91b70` (development) | over target |
| chai-wtb | 12.278 | 0.903 | 506.9 | 301.6 | 13.597 | `sha256:4055fe7c8b09` | over target |
| coffeescript-wtb | — | — | — | — | — | — | unverified |
| espree-wtb | — | — | — | — | — | — | unverified |
| jshint-wtb | 43.619 | 0.971 | 764.8 | 413.5 | 44.900 | `e64dd5c34735` (published) | over target |
| lebab-wtb | 56.166 | 1.189 | 576.9 | 420.7 | 47.238 | `sha256:4055fe7c8b09` | over target |
| prepack-wtb | 59.145 | 1.182 | 799.7 | 341.0 | 50.031 | `a43e29abf42f` (development) | over target |
| uglify-js-wtb | 82.373 | 1.471 | 774.5 | 462.2 | 56.017 | `9463ac05dbdf` (published) | over target |

Comparisons made while two CPU-intensive project workers were running are retained under `background_load_history` in the JSON. They are excluded from target counts. Each timing window records whether the two workers were paused or had already exited. Workers paused by the runner are resumed afterward.

## Combined release verification

| Tested release | Workload | Swift s | JSC s | Swift peak MiB | JSC peak MiB | Swift/JSC |
|---|---|---:|---:|---:|---:|---:|
| `5e313a89b9e1` | gaussian-blur | 24.120 | 19.416 | 45.38 | 41.20 | 1.2423 |
| `5e313a89b9e1` | navier-stokes | 4.740 | 3.827 | 30.06 | 9.41 | 1.2386 |
| `5e313a89b9e1` | float-mm.c | 133.643 | 200.199 | 89.41 | 9.81 | 0.6676 |

Isolated repeats are complete for 16 of 16 previously scored workload and revision pairs.

## Partial isolated comparisons

Each count covers a completed process with a valid score and a record of both worker states. Wall-time ratios are reported after the sixth process.

| Workload | Swift scored | JSC scored | Swift revision |
|---|---:|---:|---|
| navier-stokes | 2/3 | 3/3 | `d022d1b2086a` |
| OfflineAssembler | 1/3 | 2/3 | `0dd2cc1ae215` |
| gaussian-blur | 1/3 | 1/3 | `98c225e9f6a3` |
| float-mm.c | 0/3 | 1/3 | `98c225e9f6a3` |

## Changes pushed to main

Each entry compares the public parent and optimized release in three interleaved fresh processes per build. Each passed its result and Swift safety checks. Background-load measurements are marked until repeated. The JetStream acceptance measurements appear above.

| Public commit | Checked workload | Before s | After s | Before peak MiB | After peak MiB | Release tests |
|---|---|---:|---:|---:|---:|---|
| [a8ded11f24](https://github.com/crowell/JavaSwiftCore/commit/a8ded11f24af1a1cac6d0ba3272aef7537f45dd2) | Array.push, 32,768 checked elements | 1.639 | 0.095 | 26.41 | 13.28 | 95 release regressions |
| [7267ae861c](https://github.com/crowell/JavaSwiftCore/commit/7267ae861c7815acbfd89c6372a961b5261f8673) | chai-wtb, upstream iterations | 73.091 | 56.832 | 771.91 | 773.50 | 96 release regressions |
| [8b15a69bce](https://github.com/crowell/JavaSwiftCore/commit/8b15a69bcea418ceb73426469ad42a7809489872) | Wasm i32 summation, four checked lengths | 0.135 | 0.081 | 11.58 | 11.62 | 97 release regressions |
| [11a1f42bcf](https://github.com/crowell/JavaSwiftCore/commit/11a1f42bcfbf3aa41786466b6695be5cab5cdfc4) | n-body-SP, upstream iterations | 402.055 | 15.078 | 115.41 | 117.84 | 99 release regressions |
| [267853cb8a](https://github.com/crowell/JavaSwiftCore/commit/267853cb8ab3784e2bb863c67f46ba16ced56215) | n-body-SP, cached field offsets | 15.574 | 8.466 | 117.95 | 106.34 | 100 release regressions |
| [af16ae79fa](https://github.com/crowell/JavaSwiftCore/commit/af16ae79faddec158041740ccee772b2ca2d1c70) | Reverse-filled 128-word numeric scan, checked microbenchmark | 0.274 | 0.251 | 13.12 | 13.36 | 101 release regressions |
| [a2c707ed4e](https://github.com/crowell/JavaSwiftCore/commit/a2c707ed4ecf0e7bcf9fe448d9b345eeffc2cb90) | Checked strided Float32 dot product from float-mm.c | 0.273 | 0.031 | 10.53 | 10.30 | 103 release regressions |
| [7266042b15](https://github.com/crowell/JavaSwiftCore/commit/7266042b1521da954a296940141cda1df801c708) | Checked 4,000-entry FlightPlanner waypoint object literal | 0.406 | 0.146 | 44.17 | 36.64 | 103 release regressions |
| [cc20abf5e6](https://github.com/crowell/JavaSwiftCore/commit/cc20abf5e60646fbb41192b61689734fd118536f) | n-body-SP, batched record slots | 8.030 | 7.258 | 105.70 | 105.55 | 104 release regressions |
| [369c7acbe4](https://github.com/crowell/JavaSwiftCore/commit/369c7acbe436022cc682826a89ddaf6c1b311cd3) | Checked Map.get and Set.has operations from Basic and Air | 0.184 | 0.140 | 10.44 | 10.41 | 105 release regressions |
| [07335e07be](https://github.com/crowell/JavaSwiftCore/commit/07335e07be75e42a9872e53056865dc948b12b06) | Checked post-tested writes to private typed arrays from float-mm.c | 0.203 | 0.145 | 12.77 | 12.61 | 106 release regressions |
| [c6045cc844](https://github.com/crowell/JavaSwiftCore/commit/c6045cc8448d3849e9fa91629c841fbfd7270624) | navier-stokes, batched dense row updates | 177.036 | 55.773 | 42.64 | 41.67 | 107 release regressions |
| [1fad5d3b5e](https://github.com/crowell/JavaSwiftCore/commit/1fad5d3b5e26ee6b0b46078e7323bdc6e7b25108) | Checked forty-by-forty Float32 row updates from float-mm.c | 0.205 | 0.067 | 10.73 | 10.67 | 108 release regressions |
| [98c225e9f6](https://github.com/crowell/JavaSwiftCore/commit/98c225e9f6a332defdf9770fe9d9fe224b7a910e) | navier-stokes, checked numeric loops over dense arrays and typed views | 56.881 | 5.330 | 42.91 | 30.11 | 113 release regressions |
| [6b1fc9fd01](https://github.com/crowell/JavaSwiftCore/commit/6b1fc9fd01c40935bb35aa27dfbe3616d26e1e12) | navier-stokes, filling the packed prefix of pre-sized arrays | 5.335 | 4.972 | 30.62 | 31.14 | 114 release regressions |
| [57c00aaba1](https://github.com/crowell/JavaSwiftCore/commit/57c00aaba150b068fb831caaf06ef07b46139625) | navier-stokes, batched contiguous pre-sized array writes | 4.947 | 4.749 | 30.73 | 30.14 | 115 release regressions |
| [5e313a89b9](https://github.com/crowell/JavaSwiftCore/commit/5e313a89b9e190803d12483fc8c0875676acb124) | gaussian-blur, numeric updates to captured bindings | 26.760 | 24.120 | 45.19 | 45.38 | 116 release regressions |
| [e2c6f0d494](https://github.com/crowell/JavaSwiftCore/commit/e2c6f0d494cc07d03945df1b5f2a81a6c7ccacd4) | Air, guarded case dispatch | 191.617 | 164.540 | 255.95 | 257.09 | 118 release regressions |
| [f912a21a02](https://github.com/crowell/JavaSwiftCore/commit/f912a21a029e31fa910929d7967bf5837b602ca9) | chai-wtb, decoding lexer token ranges | 56.875 | 54.632 | 704.41 | 708.42 | 119 release regressions |
| [9dcbe44d1e](https://github.com/crowell/JavaSwiftCore/commit/9dcbe44d1eff133b1e11e3c87882af75811ee22e) | chai-wtb, checked byte appends | 54.448 | 42.317 | 701.78 | 704.73 | 120 release regressions |
| [1598661051](https://github.com/crowell/JavaSwiftCore/commit/1598661051d3e8d4f33e4d42dcfd8ab6a545dc9d) | Air, switch dispatch across idle polls | 163.704 | 160.735 | 246.03 | 252.64 | 121 release regressions |
| [0c6d5ffd86](https://github.com/crowell/JavaSwiftCore/commit/0c6d5ffd865769d4ef91fce24f215df06716c40e) | chai-wtb, guarded ordinary argument reads | 42.382 | 38.951 | 692.78 | 732.47 | 122 release regressions |
| [7580cfe9ec](https://github.com/crowell/JavaSwiftCore/commit/7580cfe9ec3478caba29cf3531e083c32990c5d1) | Air, named rest parameters in activation slots | 162.655 | 134.588 | 251.05 | 257.17 | 123 release regressions |
| [feebcb1b88](https://github.com/crowell/JavaSwiftCore/commit/feebcb1b88f4aae31028679efb231c50ab17681c) | chai-wtb, checked typed array lengths in numeric loops | 39.073 | 34.064 | 728.97 | 707.27 | 124 release regressions |
| [b1afe8f536](https://github.com/crowell/JavaSwiftCore/commit/b1afe8f536c526dbba7d9ff59c10ccb12947594b) | Air, spread-only rest parameters | 134.121 | 124.892 | 242.12 | 263.20 | 125 release regressions |
| [55e4370600](https://github.com/crowell/JavaSwiftCore/commit/55e43706001bd5ca5978c228fe22474142451657) | chai-wtb, primitive string slice calls | 34.180 | 31.819 | 707.42 | 716.14 | 126 release regressions |
| [71dd55217c](https://github.com/crowell/JavaSwiftCore/commit/71dd55217c69e404b8cab0030230ab38cbe15a1d) | Air, storage for specialized internal slots | 125.389 | 119.294 | 271.34 | 131.42 | 127 release regressions |
| [da9e0c2986](https://github.com/crowell/JavaSwiftCore/commit/da9e0c2986c73dacc7698954bf8349a1a6bb820b) | chai-wtb, checked packed Array.prototype.slice | 29.284 | 27.278 | 546.73 | 551.53 | 128 release regressions |
| [8a8406956c](https://github.com/crowell/JavaSwiftCore/commit/8a8406956cddf8446c839de86ffe02d831a6a993) | Air, prepare strict forwarding calls from ordinary operand reads | 119.462 | 114.387 | 130.66 | 130.56 | 129 release regressions |
| [47ec8b5087](https://github.com/crowell/JavaSwiftCore/commit/47ec8b50870186f7e0a641f3ddd3728622683a8a) | chai-wtb, use packed data elements for argument-list snapshots | 27.162 | 27.009 | 552.17 | 549.23 | 130 release regressions |
| [74dde8eaa0](https://github.com/crowell/JavaSwiftCore/commit/74dde8eaa02aa0d3fa3bfe36a4484eb9db755e5c) | Air, watch the default iterator functions used by rest spreads | 113.637 | 113.473 | 128.42 | 132.69 | 131 release regressions |
| [8687468e6d](https://github.com/crowell/JavaSwiftCore/commit/8687468e6d65c75b6415ab447ba06f5c0746cce8) | Air, allocate lexical arguments only for arrows that can observe them | 114.118 | 107.007 | 133.80 | 121.81 | 132 release regressions |
| [49f9fcf4b8](https://github.com/crowell/JavaSwiftCore/commit/49f9fcf4b83b1c8d1aff9ffc903231041f6aa35a) | stanford-crypto-sha256, fuse numeric rotations and word mixes | 110.314 | 104.861 | 58.33 | 56.61 | 133 release regressions |
| [2a573e7d10](https://github.com/crowell/JavaSwiftCore/commit/2a573e7d1052e3397d1ad1977adb47bf1ac28535) | Air, enter ordinary callees directly through proven strict tail forwarders | 106.565 | 101.739 | 123.42 | 121.66 | 134 release regressions |
| [12381283ca](https://github.com/crowell/JavaSwiftCore/commit/12381283ca823b3af5e7ae4787b6ffc7c1a5002b) | chai-wtb, share immutable binary view descriptions | 27.303 | 27.078 | 553.75 | 546.06 | 135 release regressions |
| [38c056e71a](https://github.com/crowell/JavaSwiftCore/commit/38c056e71ae2508f6652afb902b8fd0afbc43ad4) | chai-wtb, read unescaped arguments length from the active call | 27.152 | 24.374 | 544.25 | 536.08 | 136 release regressions |
| [f96fa44f3d](https://github.com/crowell/JavaSwiftCore/commit/f96fa44f3dc56585730098d72f47df74ef40b900) | Air, complete early returns guarded by primitive comparison getters | 101.318 | 92.994 | 118.30 | 159.91 | 137 release regressions |
| [e64dd5c347](https://github.com/crowell/JavaSwiftCore/commit/e64dd5c3473553d13a73bf86b263c47f4ff9147f) | jshint-wtb, shift ordinary dense arrays in their packed element storage | 214.794 | 43.619 | 783.52 | 764.75 | 138 release regressions |
| [5c782c047f](https://github.com/crowell/JavaSwiftCore/commit/5c782c047f46b3663b69787fb854211807554c24) | Air, direct receiver-field getters | 88.649 | 82.562 | 149.73 | 150.72 | 139 release regressions |

## Optimization in this snapshot

**lebab-wtb took 4.6% less wall time on Swift.** All three rounds improved on the previous build. The new median was 47.24× JSC’s time. The last column counts the rounds in which Swift beat its paired Swift control.

| Workload | Control s | Swift s | JSC s | Control MiB | Swift MiB | JSC MiB | Swift/JSC | Faster rounds |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| lebab-wtb | 58.868 | 56.166 | 1.189 | 613.0 | 576.9 | 420.7 | 47.238× | 3/3 |
| chai-wtb | 12.593 | 12.278 | 0.903 | 515.3 | 506.9 | 301.6 | 13.597× | 2/3 |
| Air | 24.464 | 25.225 | 1.840 | 93.2 | 93.3 | 281.5 | 13.708× | 1/3 |

**Air regressed by 3.1% in this comparison.** Its median rose from 24.464 to 25.225 seconds. The candidate was slower in two of three rounds. The earlier diagnostic run used only 418 layouts on Air, below the threshold for the new frequency table. These runs do not establish why Air slowed down. The change saved 36.1 MiB of median peak RSS on lebab-wtb and improved its time in all three rounds.

Separate CPU profiles found that Swift reference counting, allocation and exclusivity checks together accounted for 50.2% of active samples before and 47.5% after on lebab-wtb, and 53.8% before and 53.0% after on Air. These are shares of all active samples, so they do not measure time saved by the cache.

Each round ran JIT-disabled JSC, Swift control `65f69e13f9b3` and Swift candidate `sha256:4055fe7c8b09` in fresh processes on the same Apple M5 Pro. Wall time and peak RSS are medians of three accepted runs per engine. Trials affected by unrelated CPU load were repeated. Testing and profiling ran separately.

An instrumented full lebab-wtb run on 137df5a recorded 1,789,928 missed transitions after the heap reached its 2,048-layout budget. Over 98% of those misses occurred on the first two fields. The revised cache reserves half of that same budget for repeated transitions. It uses a 16 KiB frequency table only after the initial 1,024 transitions have been allocated. Hash collisions can affect admission. Actual access still checks the key and layout.

The Swift safety check, 217 release tests, 312 corpus comparisons, 84 runner tests and 14,112 generated comparisons passed. Both engines passed 86,966 pinned Test262 scenarios and failed 15,396. All 102,362 verdicts matched.

## Object access at `65f69e13f9b3`

**lebab-wtb took 7.2% less wall time on Swift.** All three rounds improved on the previous build. The new median was 47.61× JSC’s time. The last column counts the rounds in which Swift beat its paired Swift control.

| Workload | Control s | Swift s | JSC s | Control MiB | Swift MiB | JSC MiB | Swift/JSC | Faster rounds |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| lebab-wtb | 61.255 | 56.874 | 1.195 | 604.7 | 605.5 | 420.7 | 47.606× | 3/3 |
| chai-wtb | 12.520 | 12.176 | 0.883 | 519.2 | 515.3 | 301.2 | 13.791× | 3/3 |
| Air | 24.926 | 24.285 | 1.819 | 97.4 | 94.3 | 281.4 | 13.350× | 2/3 |

Air improved in two of three paired rounds. Its median remained above the earlier 23.799 s result on `137df5a`, and peak RSS was 94.3 MiB versus 85.3 MiB then. The new lebab-wtb and chai-wtb medians beat their controls in all three rounds. None of these three workloads met the 1.25× budget.

Each round ran JIT-disabled JSC, Swift control `70ff5dd2d700` and Swift candidate `sha256:3e7cfe5159da` in fresh processes on the same Apple M5 Pro. Wall time and peak RSS are medians of three accepted runs per engine. Trials affected by unrelated CPU load were repeated. Testing and profiling ran separately.

The interpreter now borrows heap objects when resolving calls, property writes and iteration. For ordinary objects it can check properties and compute standard object tags in register bytecode. Calls that could observe a proxy, getter or a custom Symbol.toStringTag retain ordinary dispatch.

The Swift safety check, 215 release tests, 312 corpus comparisons, 84 runner tests and 13,152 generated comparisons passed. Both engines passed 86,966 pinned Test262 scenarios and failed 15,396. All 102,362 verdicts matched.

## Packed vector operations at `70ff5dd2d700`

**3d-cube-SP took 63.6% less wall time on Swift.** All three runs finished faster than their paired controls. The median remained 14.94× JSC’s time against a 1.25× budget of 5.616 seconds.

| Workload | Swift control s | Swift s | JSC s | Control MiB | Swift MiB | JSC MiB | Swift/JSC |
|---|---:|---:|---:|---:|---:|---:|---:|
| 3d-cube-SP | 184.237 | 67.114 | 4.492 | 57.0 | 55.4 | 272.2 | 14.939× |

Each round ran JIT-disabled JSC, Swift control `693ccc1803b6` and Swift candidate `sha256:ef9f2cbeadd4` in fresh processes on the same Apple M5 Pro. Values are medians of three accepted runs per engine. We repeated 38 attempts interrupted by unrelated CPU load. Profiling and regression tests ran separately.

A full profile on the parent found repeated dispatch, lexical loads and heap copies for short vector and matrix operations. The interpreter now appends data elements directly to private array literals and runs guarded products on packed rows. It preserves JavaScript arithmetic order and charges the original instructions. A failed guard returns control to ordinary bytecode. The comparison measures the combined changes. It does not isolate the contribution of the constructor and math guards.

The Swift safety check, 214 release tests, 312 corpus comparisons, 84 runner tests and 11,100 generated comparisons passed. Both engines passed 86,966 pinned Test262 scenarios and failed 15,396. All 102,362 verdicts matched.

## Dense array storage at `693ccc1803b6`

**acorn-wtb now finishes all three trials.** The published shell reached its live-object limit in every attempt, after a median of 52.518 s at 599.6 MiB. Those are measurements to failure. They cannot establish a speedup.

| Workload | Swift s | JSC s | Swift MiB | JSC MiB | Swift/JSC |
|---|---:|---:|---:|---:|---:|
| acorn-wtb | 102.931 | 2.568 | 667.2 | 400.3 | 40.087× |

The scored runs used three interleaved fresh processes per engine on the same idle Apple M5 Pro. JIT-disabled JSC and Swift candidate `sha256:a8422c0bc87b` ran the upstream workload at default iterations. Profiling and tests ran separately.

The 500 × 500 ai-astar graph alone retains 250,000 nodes. The full test shell now permits up to 1,000,000 live objects after collection, up from 250,000. This raises its potential memory use. The compact shell and embedded interpreter retain the original limit.

An independent ai-astar profile on `137df5ab9077` with the higher limit found repeated property checks during array searches and removals. The new code searches packed values after index conversion and removes the last element directly when its descriptor permits. Arrays with holes, accessors and exotic behavior retain ordinary property operations. The equal-limit Swift control series still lacks three uninterrupted rounds, so there is no before-and-after speed claim for these changes.

The Swift safety check, 210 release tests, 312 corpus comparisons, 84 runner tests and 10,284 generated comparisons passed. Both engines passed 86,966 pinned Test262 scenarios and failed 15,396. All 102,362 verdicts matched.

## Register interpreter at `137df5ab9077`

**chai-wtb took 14.582 s on the parent and 12.026 s on the candidate (17.5% less wall time). Median peak RSS went from 503.3 to 516.6 MiB.** lebab-wtb took 70.656 s on the parent and 65.341 s on the candidate (7.5% less wall time). Median peak RSS went from 603.5 to 599.1 MiB. Air took 23.978 s on the parent and 23.799 s on the candidate (0.7% less wall time). Median peak RSS went from 87.8 to 85.3 MiB. Both web workloads improved in all three paired trials. Air improved in two of three. Its median moved by less than 1%, so this run gives no clear evidence of an Air speedup.

Each round ran JIT-disabled JSC, Swift parent `8def025da007` and Swift candidate `sha256:02ab5c4a7a7c` in fresh processes on the same Apple M5 Pro. The table uses three rounds per workload and the median of each metric. CPU sampling, tests and other benchmarks ran separately. The medians exclude 7 attempts interrupted by external CPU load. Each was repeated. Every accepted run produced a valid workload score and a valid total score.

| Workload | Parent s | Swift s | JSC s | Parent MiB | Swift MiB | JSC MiB | Swift/JSC | 1.25× budget s |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| chai-wtb | 14.582 | 12.026 | 0.875 | 503.3 | 516.6 | 300.5 | 13.749× | 1.093 |
| lebab-wtb | 70.656 | 65.341 | 1.185 | 603.5 | 599.1 | 420.7 | 55.119× | 1.482 |
| Air | 23.978 | 23.799 | 1.806 | 87.8 | 85.3 | 281.4 | 13.177× | 2.258 |

All three workloads still exceed the target. The table of 48 timeouts above records each workload's own tested revision.

### Where the time went

On the parent, 59.5% of chai-wtb CPU samples included a proxy operation. On lebab-wtb, separate diagnostic counters recorded 10.9 million ordinary guest frames and 9.85 million suspensions of register execution. A type-query-only experiment changed lebab-wtb from 71.032 to 67.953 s and chai-wtb from 14.936 to 15.129 s. It regressed on every paired chai-wtb trial. The JSON preserves that experiment in the verification history.

The register interpreter can now handle type tests, argument counts, ordinary property operations and short array searches without creating a full VM frame. A proxy, an accessor or a conversion that could run JavaScript transfers control back to the VM. Property checks still run in JavaScript order.

The safety check, 207 release tests, 312 corpus comparisons, 84 runner tests and 12,296 generated comparisons passed. All 102,362 pinned verdicts matched JIT-disabled JSC. Both engines passed 86,966 scenarios and failed 15,396.

## Air callback forwarding at `8def025da007`

**Air used 3.0% less wall time than its parent.** Three rounds ran JIT-disabled JSC, the parent release and the candidate release in that order on the same Apple M5 Pro. Each process ran the complete unmodified workload at its default iteration count. All nine accepted runs produced valid scores. The CPU monitor accepted all nine runs on the first attempt. The earlier 24.338 s result predates the register stack change and comes from a separate series.

| Air engine | Revision | Median wall time | Median peak RSS | Time vs JSC |
|---|---|---:|---:|---:|
| JSC | JIT disabled | 1.808 s | 281.4 MiB | 1.000× |
| Swift parent | `39d6487d5ca0` | 24.704 s | 86.3 MiB | 13.662× |
| Swift candidate | `sha256:9bdb876c841b` | 23.972 s | 87.5 MiB | 13.257× |

The target for this run was 2.260 s. Air still exceeds it. The other rows above retain their own tested revisions.

Separate CPU samples showed nested forwarding calls entering the register interpreter repeatedly. On the parent, 4,216 samples covered the workload and 595 included the inline callback path. Separate instrumented runs counted 427,456 exits at closure creation before the change and 232,297 afterward. Heap allocations fell from 3,558,170 to 2,769,249. Peak RSS increased by 1.2 MiB in the uninstrumented comparison. The interpreter can now keep an unused final arrow argument in the caller until a read requires its identity. Nested forwarders share register storage. If a guard fails, the interpreter creates the arrow once and resumes at the call.

The release passed the Swift safety check, 203 Swift tests, 312 corpus comparisons, 84 runner tests and 9,912 generated comparisons, including 576 callback scenarios covering mutations, exceptions, escaping functions and custom iterators. All 102,362 pinned Test262 verdicts matched JIT-disabled JSC. Both engines passed 86,966 scenarios and failed 15,396.

## RegExp execution at `39d6487d5ca0`

**FlightPlanner took 21.3% less wall time.** It went from 80.332 s and 355.0 MiB peak RSS at `3a34950e0a3c` to 63.248 s and 356.4 MiB on this build. Its time is still 55.38× that of JIT-disabled JSC.

### Same-build verification

Two of the six workloads met the 1.25× time target on this build. These are full JetStream shell workloads with unmodified inputs, upstream iteration counts and result checks. The rows show median wall time in seconds and median peak RSS in MiB.

| Workload | Swift s | JSC s | Swift/JSC | Swift MiB | JSC MiB | Status |
|---|---:|---:|---:|---:|---:|---|
| FlightPlanner | 63.248 | 1.142 | 55.376× | 356.4 | 491.4 | over target |
| Basic | 42.925 | 2.299 | 18.673× | 78.6 | 274.0 | over target |
| Air | 24.841 | 1.806 | 13.759× | 87.6 | 281.4 | over target |
| chai-wtb | 14.899 | 0.893 | 16.685× | 500.2 | 301.6 | over target |
| n-body-SP | 6.085 | 5.895 | 1.032× | 39.7 | 9.4 | pass |
| navier-stokes | 3.737 | 3.691 | 1.013× | 23.9 | 9.5 | pass |

Each round ran fresh JSC and Swift processes on the same idle Apple M5 Pro. For FlightPlanner, each round also ran the parent release between JSC and the new build. All 39 accepted processes produced valid workload and total scores. The runner discarded and repeated 16 attempts after detecting competing CPU use. Profiling and conformance checks ran separately from timing. The [raw report](jetstream-2.2-apple-m5-pro-timeout-workloads.json) includes the trials, excluded attempts and build hashes.

### RegExp execution and correctness

On the parent, 760 of 4,203 CPU samples included the flag getter. An ordinary RegExp now reuses its canonical flags while the original prototype accessors are intact. A non-global string match can enter the normal matcher directly when no user code can intervene. Overrides, proxies and observable conversions still take the general path. The getter did not appear in any of the 3,870 sampled stacks on the new build. Both profiles ran outside the timing window. The candidate profile overlapped Test262 validation.

Comparison with JSC also exposed seven pre-existing discrepancies when a Unicode expression matched an empty string at a UTF-16 cursor inside a surrogate pair. The matcher now preserves that cursor for empty captures and checks lookbehind against the preceding code units. All 2,880 generated RegExp comparisons matched.

The release passed Swift’s safety check, 202 Swift tests, 312 corpus comparisons and 84 runner tests. All 102,362 verdicts matched the pinned JIT-disabled JSC run, including 15,396 shared failures. The source SHA-256 was `42fe1c674eeeb2fe456516a01a96d73a18e609a7995d0f5a25bd5a195f48fba1`. The shell SHA-256 was `cc3ee9f3c9378a841fd387349fa4c03e3d01645eac3931013ef8422894b2a55c`.

## Register stack at `3a34950e0a3c`

**Basic took 56.8% less wall time and 57.1% less peak RSS than the previous Swift release.** It still ran at 18.82× JSC’s time. On this machine it would need to finish in 2.906 seconds to meet the target. Two of six workloads met the target on that release. Air regressed by 4.4%. The medians for chai-wtb, n-body-SP and navier-stokes were 1.1% to 1.4% slower than their parent medians.

Each row is a full, unmodified JetStream 2.2 workload with the upstream iteration count and result checks. Each of three rounds ran JIT-disabled JSC, Swift at `33ea43abff1b` and the candidate in fresh processes on the same idle Apple M5 Pro. The columns show medians. Profiling and conformance checks ran outside these timing windows. All 54 accepted processes produced valid workload and total scores. The [raw report](jetstream-2.2-apple-m5-pro-timeout-workloads.json) records the binaries, individual runs, external CPU checks and excluded trials.

| Workload | Previous s | New s | JSC s | Speedup | Swift/JSC | Previous MiB | New MiB | JSC MiB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Basic | 101.214 | 43.757 | 2.325 | 2.31× | 18.823× | 186.6 | 80.0 | 274.0 |
| Air | 24.338 | 25.417 | 1.831 | 0.96× | 13.879× | 85.2 | 86.9 | 281.5 |
| chai-wtb | 15.127 | 15.288 | 0.894 | 0.99× | 17.100× | 498.4 | 498.5 | 301.1 |
| FlightPlanner | 86.188 | 83.279 | 1.138 | 1.03× | 73.164× | 358.0 | 359.7 | 492.5 |
| n-body-SP | 6.204 | 6.285 | 5.929 | 0.99× | 1.060× | 39.6 | 39.7 | 9.5 |
| navier-stokes | 3.691 | 3.744 | 3.697 | 0.99× | 1.013× | 24.0 | 23.8 | 9.5 |

### What changed in the interpreter

Nested JavaScript calls can now share a buffer of 8-byte registers. The interpreter copies argument cells between windows and stores return positions on a separate stack. It creates ordinary frames if an operation requires the full VM. A failed guard resumes at the unexecuted instruction so a completed property write or callback is never repeated. Object cells hold integer heap IDs. Uncommon values and NaNs that collide with a tag live in Swift-managed storage.

Calls can follow a proven early return using the current argument. Property writes check the receiver’s current layout and descriptors. A fresh synchronous generator consumed immediately by `yield*` can use the same stack if its body cannot yield and both iterator methods are the originals. Real yields and overridden iterator methods still use the ordinary generator protocol.

### Why Basic changed

The following counts come from separate instrumented runs of Basic. They describe interpreter work and do not contribute timing samples. A single fallback can materialize several frames.

| Event | Previous | New | Reduction |
|---|---:|---:|---:|
| Ordinary VM instructions | 222,368,292 | 62,381,455 | 71.9% |
| Ordinary frames created at guest call entry | 15,056,694 | 1,229,546 | 91.8% |
| Register states installed in the VM | 39,118,056 | 5,411,983 | 86.2% |
| Register exits at calls | 30,307,488 | 4,054,847 | 86.6% |
| Generator resumes | 2,474,520 | 528,825 | 78.6% |
| Scope allocations | 20,826,227 | 6,735,514 | 67.7% |
| Heap object appends | 10,621,041 | 4,761,578 | 55.2% |

The register stack release opened 19,178,979 nested register windows and took 19,655,004 guarded returns. The remaining cost includes the register interpreter itself, property lookup, and operations that still require general VM execution. These shell results do not establish browser responsiveness, page-load performance or WebKit compatibility.

### Remaining CPU costs

Each row summarizes three separate two-second sampling windows during a complete run. We counted the leaf frame of each sample once. Reference counting covers retain and release operations. Allocation covers allocating and freeing storage. Access checks cover Swift’s runtime enforcement of exclusive access to mutable state. Other work, including JavaScript dispatch, is outside the total.

| Workload | Samples | Reference counting | Allocation | Access checks | Combined |
|---|---:|---:|---:|---:|---:|
| Basic | 3,892 | 23.7% | 11.5% | 9.2% | 44.4% |
| Air | 4,195 | 23.4% | 13.2% | 12.1% | 48.6% |
| FlightPlanner | 4,203 | 22.8% | 14.0% | 9.6% | 46.4% |

These samples identify costs within Swift. They do not measure how much faster any particular rewrite would be. The Basic profile overlapped Test262 validation. Air and FlightPlanner were profiled afterward. The timing medians exclude all profiling and validation runs.

### Correctness and provenance

The release passed the Swift safety check, 199 Swift tests, 312 corpus comparisons, 84 runner tests and 6,456 generated comparisons with JIT-disabled JSC. It matched all 102,362 pinned JSC verdicts. Both engines passed 86,966 scenarios and failed 15,396.

The measured source SHA-256 was `8fd8445a359bc6109ef3c0e61b0c2a75cfa9e32157df5b2ff5dfa7661172c3fd`. The shell SHA-256 was `614bf6896762a2a127e93745d785df5fd9bf67627697814a350491d71c55b643`.

## Full-workload profiling failures

These fresh development processes exited before producing a workload score. The results above identify the revision for every completed comparison.

| Workload | Tested revision | Exit | Diagnostic |
|---|---|---:|---|
| acorn-wtb | `38c056e71ae2` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| ai-astar | `feebcb1b88f4` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| async-fs | `feebcb1b88f4` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| babylon-wtb | `38c056e71ae2` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| coffeescript-wtb | `38c056e71ae2` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| espree-wtb | `38c056e71ae2` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |
| prepack-wtb | `38c056e71ae2` | 2 | Exception: SwiftHarness: shell I/O or interpreter failure: limit("object limit") |

## Standalone shell heap checks

Each workload below produced a valid score in one full development run of the bounded heap change on parent `38c056e71ae2` (shell SHA-256 `ff57f8b80d3310424b890a8df5427e4b2120d4b578082c0750bb5229e2e6a534`). These runs used upstream iterations and could pause during isolated timing. The three-run table supplies the acceptance measurements.

| Workload | JetStream score | Process CPU s | Peak RSS MiB |
|---|---:|---:|---:|
| acorn-wtb | 0.051 | 161.783 | 749.52 |
| babylon-wtb | 0.208 | 120.639 | 1228.28 |
| coffeescript-wtb | 0.034 | 329.047 | 1335.41 |
| espree-wtb | 0.031 | 170.021 | 875.39 |
| prepack-wtb | 0.388 | 67.633 | 807.11 |

## Changes without a repeatable speedup

These experiments ran three interleaved fresh processes per Swift build. Publication requires a lower median and a faster result in at least two paired runs.

| Workload | Experiment | Parent revision | Candidate source SHA-256 | Before s | After s | Before peak MiB | After peak MiB |
|---|---|---|---|---:|---:|---:|---:|
| Basic | hashwords | `369c7acbe436` | `d7efe44323998ee7` | 182.584 | 182.829 | 463.00 | 478.53 |
| chai-wtb | retry-74dde8eaa02a-guardedreads | `74dde8eaa02a` | `406003feab369698` | 27.289 | 27.338 | 551.14 | 551.55 |
| Air | retry-74dde8eaa02a-operandruns | `74dde8eaa02a` | `dd45597217b82bfe` | 113.405 | 117.200 | 132.77 | 134.14 |
| chai-wtb | retry-9463ac05dbdf-heapsurvivors | `9463ac05dbdf` | `56248972506e5d03` | 27.365 | 27.199 | 559.56 | 547.38 |
| chai-wtb | retry-ade7a0b35296-codeunitapply | `ade7a0b35296` | `ce5bfcf99058d154` | 27.051 | 27.139 | 550.33 | 550.05 |
| Air | retry-e64dd5c34735-ordinarycallsites | `e64dd5c34735` | `a68e48d70b8392f6` | 90.778 | 91.028 | 141.77 | 142.36 |
| Air | retry-e64dd5c34735-resolvedgetters | `e64dd5c34735` | `cecf71b34eb0da9a` | 91.089 | 91.941 | 177.88 | 179.06 |
| Air | retry-f912a21a029e-optionalfields | `f912a21a029e` | `5fd8702a90f3fcae` | 162.912 | 163.322 | 253.23 | 157.20 |
| chai-wtb | retry-f96fa44f3dc5-guardprefixes | `f96fa44f3dc5` | `0b1960dc7d924689` | 24.561 | 24.745 | 560.56 | 550.42 |

## Pinned Test262 verdicts

The latest completed check tested `sha256:4055fe7c8b09`. Swift matched 102,362 of 102,362 JIT-disabled JSC verdicts. Swift passed 86,966 scenarios. The WebKit pin was `5e62f67e97ebccc9da92e1ab166cfe640767dea4`.

## Full-workload profiles

Each profile ran the original workload through its score checks. Native entries count sampling windows. Guest entries count instruction-pointer samples. The JSON includes the engine revision and the most frequently sampled frames. These development runs could pause for isolated timing.

| Workload | Swift source | Profiler | Windows or samples |
|---|---|---|---:|
| 3d-cube-SP | `2a573e7d1052` | native | 8 |
| 3d-raytrace-SP | `2a573e7d1052` | native | 7 |
| Air | `09fc689c8907` | guest | 40,342 |
| Air | `38c056e71ae2` | guest | 22,161 |
| Air | `5c782c047f46` | native | 5 |
| Air | `71dd55217c69` | guest | 40,040 |
| Air | `f96fa44f3dc5` | native | 5 |
| Air | `sha256:078910860af0` | native | 3 |
| Babylon | `feebcb1b88f4` | guest | 52,028 |
| Babylon | `feebcb1b88f4` | native | 9 |
| Basic | `feebcb1b88f4` | guest | 45,882 |
| Basic | `feebcb1b88f4` | native | 8 |
| Box2D | `71dd55217c69` | guest | 105,591 |
| Box2D | `feebcb1b88f4` | native | 13 |
| FlightPlanner | `feebcb1b88f4` | native | 8 |
| HashSet-wasm | `38c056e71ae2` | native | 11 |
| ML | `feebcb1b88f4` | guest | 589,009 |
| ML | `feebcb1b88f4` | native | 35 |
| OfflineAssembler | `feebcb1b88f4` | native | 16 |
| UniPoker | `2a573e7d1052` | native | 11 |
| cdjs | `71dd55217c69` | guest | 242,638 |
| cdjs | `feebcb1b88f4` | native | 18 |
| chai-wtb | `09fc689c8907` | guest | 9,036 |
| chai-wtb | `2193445ce653` | guest | 7,498 |
| chai-wtb | `38c056e71ae2` | guest | 5,127 |
| chai-wtb | `38c056e71ae2` | native | 3 |
| chai-wtb | `71dd55217c69` | guest | 12,706 |
| chai-wtb | `e64dd5c34735` | native | 2 |
| crypto | `71dd55217c69` | guest | 31,805 |
| crypto | `feebcb1b88f4` | native | 7 |
| crypto-aes-SP | `2a573e7d1052` | native | 11 |
| date-format-tofte-SP | `2a573e7d1052` | native | 8 |
| date-format-xparb-SP | `2a573e7d1052` | native | 9 |
| delta-blue | `feebcb1b88f4` | native | 10 |
| earley-boyer | `71dd55217c69` | guest | 162,602 |
| earley-boyer | `feebcb1b88f4` | native | 16 |
| gaussian-blur | `98c225e9f6a3` | native | 3 |
| gbemu | `feebcb1b88f4` | native | 18 |
| gcc-loops-wasm | `feebcb1b88f4` | native | 26 |
| hash-map | `feebcb1b88f4` | native | 13 |
| jshint-wtb | `38c056e71ae2` | native | 9 |
| jshint-wtb | `71dd55217c69` | guest | 80,680 |
| jshint-wtb | `f96fa44f3dc5` | native | 5 |
| lebab-wtb | `9463ac05dbdf` | native | 7 |
| mandreel | `feebcb1b88f4` | native | 62 |
| navier-stokes | `6b1fc9fd01c4` | native | 1 |
| pdfjs | `feebcb1b88f4` | native | 11 |
| raytrace | `71dd55217c69` | guest | 162,250 |
| raytrace | `feebcb1b88f4` | native | 9 |
| regexp | `feebcb1b88f4` | native | 8 |
| richards | `71dd55217c69` | guest | 164,760 |
| richards | `feebcb1b88f4` | native | 14 |
| stanford-crypto-aes | `2a573e7d1052` | native | 9 |
| stanford-crypto-pbkdf2 | `49f9fcf4b83b` | native | 7 |
| stanford-crypto-sha256 | `9463ac05dbdf` | native | 5 |
| tagcloud-SP | `feebcb1b88f4` | native | 8 |
| tsf-wasm | `feebcb1b88f4` | native | 26 |
| uglify-js-wtb | `9463ac05dbdf` | native | 7 |


## Single-run development measurements

The JSC column contains a completed reference score when available. Swift columns show the most recent scored development build for that workload. Other jobs ran during development. These timings cannot establish the verification threshold. A timeout supplies only a lower bound. Development wall time includes any pauses for isolated verification. The JSON records those intervals, CPU time, reference attempts, verification history and binary fingerprints.

| Workload | JSC s | JSC peak MiB | Swift s | Swift peak MiB | Swift source revision or digest |
|---|---:|---:|---:|---:|---|
| Air | 2.233 | 281.4 | 1139.109 | 121.6 | `2d1ff077d314` |
| Basic | 2.607 | 273.8 | 203.172 | 169.0 | `2d1ff077d314` |
| ML | 23.037 | 124.4 | 2298.214 | 231.0 | `sha256:1612f9aee7fe` |
| Babylon | 2.623 | 144.7 | 187.411 | 125.4 | `2d1ff077d314` |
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
| richards | 9.917 | 18.1 | 1645.588 | 46.8 | `02940ee4f076` |
| octane-zlib | 61.623 | 13.8 | 4336.558 | 41.6 | `f801e8df6bfa` |
| FlightPlanner | 1.333 | 484.6 | 126.291 | 563.6 | `f27c86e91b70` |
| OfflineAssembler | 8522.060 | 47.6 | 934.051 | 332.3 | `0dd2cc1ae215` |
| UniPoker | 7.053 | 94.6 | 540.136 | 98.1 | `0dd2cc1ae215` |
| ai-astar | 3.713 | 128.0 | 761.850 | 1059.8 | `30e807e93e18` |
| gaussian-blur | 25.248 | 41.2 | 2557.090 | 58.5 | `1fad5d3b5e26` |
| stanford-crypto-aes | 11.649 | 196.2 | 286.271 | 113.4 | `30e807e93e18` |
| stanford-crypto-pbkdf2 | 8.475 | 72.1 | 68.207 | 63.3 | `dfc0aa7b653a` |
| stanford-crypto-sha256 | 9.775 | 70.5 | 769.333 | 58.0 | `dfc0aa7b653a` |
| async-fs | 12.585 | 45.7 | 566.564 | 361.3 | `02640783bda0` |
| float-mm.c | 352.850 | 9.6 | 1209.014 | 89.0 | `1fad5d3b5e26` |
| hash-map | 13.356 | 85.2 | 2101.703 | 295.2 | `f801e8df6bfa` |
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

## Reverse-order timing checks

Each round ran JSC, optimized Swift, then parent Swift. The medians cover three fresh processes per engine.

| Workload | Tested source | Parent time / RSS | Candidate time / RSS | JSC time / RSS | Swift/JSC | Faster Swift pairs | Outcome |
|---|---|---:|---:|---:|---:|---:|---|
| chai-wtb | `4abf743236d6` | 27.130 s / 548.9 MiB | 27.006 s / 547.9 MiB | 0.932 s / 301.0 MiB | 28.98× | 2/3 | Replicated |
| Air | `01e817ce6932` | 114.060 s / 131.8 MiB | 113.820 s / 131.1 MiB | 1.906 s / 281.4 MiB | 59.72× | 3/3 | Replicated |
| chai-wtb | `f4508295405f` | 27.132 s / 556.0 MiB | 27.033 s / 549.8 MiB | 0.930 s / 300.3 MiB | 29.05× | 2/3 | Replicated |

[Machine-readable results](jetstream-2.2-apple-m5-pro-timeout-workloads.json)
