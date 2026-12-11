# JetStream 2.2 measurements on Apple M5 Pro

Each row gives the source revision or SHA-256 source fingerprint of the Swift build. The inventory used a 90-second deadline per process. Development runs used extended deadlines and shared the machine with other work. A paused run supplies peak RSS only. An em dash means no measurement was plotted.

The 1.25× target uses the median wall time of three interleaved fresh processes per engine, including follow-up trials for workloads that completed in the inventory. For the remaining workloads, the graphs use the inventory or the most recently completed scored development run, preferring an uninterrupted run.

[Inventory measurements](jetstream-2.2-apple-m5-pro-c7b1632.json) · [Development and verification trials](jetstream-2.2-apple-m5-pro-timeout-workloads.json)

| Workload | Swift s | JSC s | Swift peak MiB | JSC peak MiB | Swift/JSC | Outcome | Method | Swift revision or fingerprint |
|---|---:|---:|---:|---:|---:|---|---|---|
| Air | 24.285 | 1.819 | 94.3 | 281.4 | 13.350× | Above target | 3 per engine | `sha256:3e7cfe5159da` |
| Basic | 42.925 | 2.299 | 78.6 | 274.0 | 18.673× | Above target | 3 per engine | `sha256:42fe1c674eee` |
| ML | 3081.274 | 23.037 | 251.3 | 124.4 | — | Scored, unverified | Development | `sha256:9bcbef3dad98` |
| Babylon | 134.316 | 2.121 | 81.3 | 170.0 | 63.313× | Above target | 3 per engine | `39d6487d5ca0` |
| cdjs | 788.349 | 6.187 | 277.5 | 199.4 | — | Scored, unverified | Development | `sha256:3794e7f90a14` |
| first-inspector-code-load | 0.838 | 0.889 | 244.9 | 315.7 | 0.942× | Met target | 3 per engine | `sha256:70cd248e28db` |
| multi-inspector-code-load | 0.576 | 0.240 | 172.5 | 256.8 | 2.398× | Above target | 3 per engine | `sha256:70cd248e28db` |
| Box2D | 534.927 | 5.979 | 146.0 | 65.7 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| octane-code-load | 9.236 | 0.252 | 400.1 | 72.3 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto | 59.875 | 3.577 | 54.4 | 17.5 | 16.737× | Above target | 3 per engine | `sha256:70cd248e28db` |
| delta-blue | 515.270 | 6.687 | 181.0 | 65.3 | — | Scored, unverified | Development | `sha256:3794e7f90a14` |
| earley-boyer | — | 3.972 | 241.2 | 275.8 | — | Scored, unverified | Development | `30e807e93e18` |
| gbemu | — | 19.818 | 280.1 | 50.1 | — | Scored, unverified | Development | `30e807e93e18` |
| mandreel | — | 66.985 | 356.4 | 163.3 | — | Scored, unverified | Development | `f655700cd480` |
| navier-stokes | 3.737 | 3.691 | 23.9 | 9.5 | 1.013× | Met target | 3 per engine | `sha256:42fe1c674eee` |
| pdfjs | — | 8.383 | 376.2 | 338.2 | — | Scored, unverified | Development | `30e807e93e18` |
| raytrace | 1253.611 | 8.859 | 221.2 | 272.4 | — | Scored, unverified | Development | `sha256:1612f9aee7fe` |
| regexp | — | 9.329 | 186.0 | 162.9 | — | Scored, unverified | Development | `30e807e93e18` |
| richards | — | 9.917 | 46.8 | 18.1 | — | Scored, unverified | Development | `02940ee4f076` |
| splay | — | 4.878 | — | 306.4 | — | Error / no score | Inventory | `c7b1632` |
| typescript | — | 15.226 | — | 130.8 | — | Error / no score | Inventory | `c7b1632` |
| octane-zlib | — | 61.623 | 41.8 | 13.8 | — | Scored, unverified | Development | `a0b1bfe9ac29` |
| FlightPlanner | 63.248 | 1.142 | 356.4 | 491.4 | 55.376× | Above target | 3 per engine | `sha256:42fe1c674eee` |
| OfflineAssembler | — | — | 332.3 | 47.6 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| UniPoker | 540.136 | 7.053 | 98.1 | 94.6 | — | Scored, unverified | Development | `0dd2cc1ae215` |
| ai-astar | 227.507 | 2.808 | 327.3 | 148.0 | 81.034× | Above target | 3 per engine | `sha256:a8422c0bc87b` |
| gaussian-blur | 24.120 | 19.416 | 45.4 | 41.2 | 1.242× | Met target | 3 per engine | `5e313a89b9e1` |
| stanford-crypto-aes | 286.271 | 11.649 | 113.4 | 196.2 | — | Scored, unverified | Development | `30e807e93e18` |
| stanford-crypto-pbkdf2 | 78.581 | 5.403 | 65.2 | 108.5 | 14.543× | Above target | 3 per engine | `d7e33a936028` |
| stanford-crypto-sha256 | 104.861 | 5.908 | 56.6 | 108.4 | 17.749× | Above target | 3 per engine | `49f9fcf4b83b` |
| json-stringify-inspector | 11.823 | 0.172 | 516.5 | 221.2 | — | Scored, unverified | Inventory | `c7b1632` |
| json-parse-inspector | — | 0.260 | — | 307.8 | — | Error / no score | Inventory | `c7b1632` |
| async-fs | 566.564 | 12.585 | 361.3 | 45.7 | — | Scored, unverified | Development | `02640783bda0` |
| float-mm.c | 133.643 | 200.199 | 89.4 | 9.8 | 0.668× | Met target | 3 per engine | `5e313a89b9e1` |
| hash-map | — | 13.356 | 295.2 | 85.2 | — | Scored, unverified | Development | `f801e8df6bfa` |
| 3d-cube-SP | 67.114 | 4.492 | 55.4 | 272.2 | 14.939× | Above target | 3 per engine | `sha256:ef9f2cbeadd4` |
| 3d-raytrace-SP | — | 8.222 | 83.5 | 85.5 | — | Scored, unverified | Development | `30e807e93e18` |
| base64-SP | 8.261 | 6.464 | 44.6 | 274.1 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto-aes-SP | 365.673 | 8.090 | 82.1 | 189.5 | — | Scored, unverified | Development | `30e807e93e18` |
| crypto-md5-SP | 11.472 | 13.199 | 42.3 | 43.4 | — | Scored, unverified | Inventory | `c7b1632` |
| crypto-sha1-SP | 24.609 | 14.424 | 42.9 | 45.6 | — | Scored, unverified | Inventory | `c7b1632` |
| date-format-tofte-SP | 450.938 | 6.981 | 267.1 | 306.6 | — | Scored, unverified | Development | `sha256:13c7d65a45f9` |
| date-format-xparb-SP | 499.261 | 4.932 | 203.2 | 272.9 | — | Scored, unverified | Development | `sha256:687712b2d03a` |
| n-body-SP | 6.085 | 5.895 | 39.7 | 9.4 | 1.032× | Met target | 3 per engine | `sha256:42fe1c674eee` |
| regex-dna-SP | 6.512 | 20.439 | 112.4 | 43.5 | — | Scored, unverified | Inventory | `c7b1632` |
| string-unpack-code-SP | 73.507 | 0.926 | 124.9 | 139.7 | — | Scored, unverified | Inventory | `c7b1632` |
| tagcloud-SP | 186.548 | 2.871 | 481.1 | 280.4 | 64.977× | Above target | 3 per engine | `137df5ab9077` |
| HashSet-wasm | 342.976 | 7.233 | 48.7 | 9.5 | 47.417× | Above target | 3 per engine | `38c056e71ae2` |
| tsf-wasm | 505.489 | 17.716 | 1810.3 | 362.8 | — | Scored, unverified | Development | `d03bff75ee2c` |
| quicksort-wasm | 8.628 | 0.249 | 20.8 | 7.4 | — | Scored, unverified | Inventory | `c7b1632` |
| gcc-loops-wasm | — | 82.867 | 50.0 | 10.3 | — | Scored, unverified | Development | `15e8748a104b` |
| richards-wasm | — | 10.539 | — | 208.2 | — | Error / no score | Inventory | `c7b1632` |
| WSL | — | 213.016 | 1030.6 | 267.0 | — | Scored, unverified | Development | `30e807e93e18` |
| acorn-wtb | 102.931 | 2.568 | 667.2 | 400.3 | 40.087× | Above target | 3 per engine | `sha256:a8422c0bc87b` |
| babylon-wtb | 69.880 | 1.582 | 1075.4 | 301.4 | 44.178× | Above target | 3 per engine | `f27c86e91b70` |
| chai-wtb | 12.176 | 0.883 | 515.3 | 301.2 | 13.791× | Above target | 3 per engine | `sha256:3e7cfe5159da` |
| coffeescript-wtb | 335.044 | 38.434 | 906.4 | 293.9 | — | Scored, unverified | Development | `30e807e93e18` |
| espree-wtb | — | 7.779 | 1048.8 | 310.2 | — | Scored, unverified | Development | `94853f75bdf7` |
| jshint-wtb | 43.619 | 0.971 | 764.8 | 413.5 | 44.900× | Above target | 3 per engine | `e64dd5c34735` |
| lebab-wtb | 56.874 | 1.195 | 605.5 | 420.7 | 47.606× | Above target | 3 per engine | `sha256:3e7cfe5159da` |
| prepack-wtb | 59.145 | 1.182 | 799.7 | 341.0 | 50.031× | Above target | 3 per engine | `a43e29abf42f` |
| uglify-js-wtb | 82.373 | 1.471 | 774.5 | 462.2 | 56.017× | Above target | 3 per engine | `9463ac05dbdf` |
