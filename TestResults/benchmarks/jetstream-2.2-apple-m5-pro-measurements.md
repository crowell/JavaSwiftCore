# JetStream 2.2 measurements on Apple M5 Pro

Each row gives the source revision or SHA-256 source fingerprint of the Swift build. The inventory used a 90-second deadline per process. Development runs used extended deadlines and shared the machine with other work. A paused run supplies peak RSS only. An em dash means no measurement was plotted.

The 1.25× target applies to the original Swift timeouts. Its ratio uses the median wall time of three interleaved fresh processes per engine. For the remaining workloads, the graphs use the inventory or the most recently completed scored development run, preferring an uninterrupted run.

[Inventory measurements](jetstream-2.2-apple-m5-pro-c7b1632.json) · [Development and verification trials](jetstream-2.2-apple-m5-pro-timeout-workloads.json)

| Workload | Swift s | JSC s | Swift peak MiB | JSC peak MiB | Swift/JSC | Outcome | Method | Swift revision or fingerprint |
|---|---:|---:|---:|---:|---:|---|---|---|
| Air | 89.459 | 1.872 | 112.8 | 281.4 | 47.786× | Above target | 3 per engine | `41ee442313a1` |
| Basic | 251.876 | 2.607 | 196.9 | 273.8 | — | Scored, unverified | Development | `8363b26ab767` |
| ML | 3081.274 | 23.037 | 251.3 | 124.4 | — | Scored, unverified | Development | `sha256:9bcbef3dad98` |
| Babylon | 394.290 | 2.623 | 300.1 | 144.7 | — | Scored, unverified | Development | `sha256:9bcbef3dad98` |
| cdjs | 788.349 | 6.187 | 277.5 | 199.4 | — | Scored, unverified | Development | `sha256:3794e7f90a14` |
| first-inspector-code-load | 79.218 | 1.045 | 7640.0 | 315.6 | — | Scored, unverified | Inventory | `c7b1632` |
| multi-inspector-code-load | 74.918 | 0.279 | 7641.5 | 256.5 | — | Scored, unverified | Inventory | `c7b1632` |
| Box2D | 534.927 | 5.979 | 146.0 | 65.7 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| octane-code-load | 9.236 | 0.252 | 400.1 | 72.3 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto | 39.889 | 3.598 | 47.5 | 17.4 | 11.087× | Above target | 3 per engine | `9c449836e2ee` |
| delta-blue | 515.270 | 6.687 | 181.0 | 65.3 | — | Scored, unverified | Development | `sha256:3794e7f90a14` |
| earley-boyer | — | 3.972 | 241.2 | 275.8 | — | Scored, unverified | Development | `30e807e93e18` |
| gbemu | — | 19.818 | 280.1 | 50.1 | — | Scored, unverified | Development | `30e807e93e18` |
| mandreel | — | 66.985 | 356.4 | 163.3 | — | Scored, unverified | Development | `f655700cd480` |
| navier-stokes | 5.330 | 3.823 | 30.1 | 9.4 | 1.394× | Above target | 3 per engine | `e3b094a9e5c0` |
| pdfjs | — | 8.383 | 376.2 | 338.2 | — | Scored, unverified | Development | `30e807e93e18` |
| raytrace | 1253.611 | 8.859 | 221.2 | 272.4 | — | Scored, unverified | Development | `sha256:1612f9aee7fe` |
| regexp | — | 9.329 | 186.0 | 162.9 | — | Scored, unverified | Development | `30e807e93e18` |
| richards | — | 9.917 | 66.9 | 18.1 | — | Scored, unverified | Development | `30e807e93e18` |
| splay | — | 4.878 | — | 306.4 | — | Error / no score | Inventory | `c7b1632` |
| typescript | — | 15.226 | — | 130.8 | — | Error / no score | Inventory | `c7b1632` |
| octane-zlib | — | 61.623 | 41.8 | 13.8 | — | Scored, unverified | Development | `a0b1bfe9ac29` |
| FlightPlanner | 80.148 | 1.241 | 538.0 | 485.0 | 64.574× | Above target | 3 per engine | `e068079bbd90` |
| OfflineAssembler | — | — | 332.3 | 47.6 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| UniPoker | 540.136 | 7.053 | 98.1 | 94.6 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| ai-astar | — | 3.713 | 1059.8 | 128.0 | — | Scored, unverified | Development | `30e807e93e18` |
| gaussian-blur | 21.386 | 19.379 | 45.6 | 41.2 | 1.104× | Met target | 3 per engine | `c57f857261c0` |
| stanford-crypto-aes | 286.271 | 11.649 | 113.4 | 196.2 | — | Scored, unverified | Development | `30e807e93e18` |
| stanford-crypto-pbkdf2 | 68.207 | 8.475 | 63.3 | 72.1 | — | Scored, unverified | Development | `dfc0aa7b653a` |
| stanford-crypto-sha256 | 117.709 | 9.775 | 66.1 | 70.5 | — | Scored, unverified | Development | `3106b0e4f308` |
| json-stringify-inspector | 11.823 | 0.172 | 516.5 | 221.2 | — | Scored, unverified | Inventory | `c7b1632` |
| json-parse-inspector | — | 0.260 | — | 307.8 | — | Error / no score | Inventory | `c7b1632` |
| async-fs | 566.564 | 12.585 | 361.3 | 45.7 | — | Scored, unverified | Development | `02640783bda0` |
| float-mm.c | 116.369 | 196.424 | 70.6 | 9.8 | 0.592× | Met target | 3 per engine | `d022d1b2086a` |
| hash-map | — | 13.356 | 295.2 | 85.2 | — | Scored, unverified | Development | `f801e8df6bfa` |
| 3d-cube-SP | 271.233 | 6.353 | 195.5 | 202.0 | — | Scored, unverified | Development | `sha256:6c8fa4074365` |
| 3d-raytrace-SP | — | 8.222 | 83.5 | 85.5 | — | Scored, unverified | Development | `30e807e93e18` |
| base64-SP | 8.261 | 6.464 | 44.6 | 274.1 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto-aes-SP | 365.673 | 8.090 | 82.1 | 189.5 | — | Scored, unverified | Development | `30e807e93e18` |
| crypto-md5-SP | 11.472 | 13.199 | 42.3 | 43.4 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto-sha1-SP | 24.609 | 14.424 | 42.9 | 45.6 | — | Scored, unverified | Inventory | `c7b1632` |
| date-format-tofte-SP | 450.938 | 6.981 | 267.1 | 306.6 | — | Scored, unverified | Development | `sha256:13c7d65a45f9` |
| date-format-xparb-SP | 499.261 | 4.932 | 203.2 | 272.9 | — | Scored, unverified | Development | `sha256:687712b2d03a` |
| n-body-SP | 7.088 | 5.952 | 105.5 | 9.3 | 1.191× | Met target | 3 per engine | `cc20abf5e606` |
| regex-dna-SP | 6.512 | 20.439 | 112.4 | 43.5 | — | Scored, unverified | Inventory | `c7b1632` |
| string-unpack-code-SP | 73.507 | 0.926 | 124.9 | 139.7 | — | Scored, unverified | Inventory | `c7b1632` |
| tagcloud-SP | 213.094 | 5.590 | 253.5 | 153.1 | — | Scored, unverified | Development | `sha256:687712b2d03a` |
| HashSet-wasm | 200.735 | 12.107 | 71.4 | 9.5 | — | Scored, unverified | Development | `77e60781a04e` |
| tsf-wasm | 505.489 | 17.716 | 1810.3 | 362.8 | — | Scored, unverified | Development | `d03bff75ee2c` |
| quicksort-wasm | 8.628 | 0.249 | 20.8 | 7.4 | — | Scored, unverified | Inventory | `c7b1632` |
| gcc-loops-wasm | — | 82.867 | 50.0 | 10.3 | — | Scored, unverified | Development | `15e8748a104b` |
| richards-wasm | — | 10.539 | — | 208.2 | — | Error / no score | Inventory | `c7b1632` |
| WSL | — | 213.016 | 1030.6 | 267.0 | — | Scored, unverified | Development | `30e807e93e18` |
| acorn-wtb | 178.748 | 6.678 | 770.4 | 288.4 | — | Scored, unverified | Development | `f27c86e91b70` |
| babylon-wtb | 69.880 | 1.582 | 1075.4 | 301.4 | 44.178× | Above target | 3 per engine | `f27c86e91b70` |
| chai-wtb | 59.918 | 0.937 | 597.4 | 301.4 | 63.932× | Above target | 3 per engine | `c57f857261c0` |
| coffeescript-wtb | 335.044 | 38.434 | 906.4 | 293.9 | — | Scored, unverified | Development | `30e807e93e18` |
| espree-wtb | — | 7.779 | 1048.8 | 310.2 | — | Scored, unverified | Development | `94853f75bdf7` |
| jshint-wtb | 455.255 | 2.543 | 1199.7 | 399.9 | — | Scored, unverified | Development | `6be25b0c1700` |
| lebab-wtb | 142.346 | 2.345 | 848.0 | 410.0 | — | Scored, unverified | Development | `71c0988cbaac` |
| prepack-wtb | 59.145 | 1.182 | 799.7 | 341.0 | 50.031× | Above target | 3 per engine | `a43e29abf42f` |
| uglify-js-wtb | 128.218 | 2.902 | 928.4 | 375.8 | — | Scored, unverified | Development | `91cbd7a57e2f` |
