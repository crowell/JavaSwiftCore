# JetStream 2.2 shell results

All 62 workloads ran on the Apple M5 Pro (macOS 27.2.1) using JavaSwiftCore `c7b1632` and system JavaScriptCore `22625.2.8.11.9`. Both engines produced scores on **10 of 62** workloads. [Machine-readable results](jetstream-2.2-apple-m5-pro-c7b1632.json)

| Engine | Completed | Timed out | Error / no score |
| --- | ---: | ---: | ---: |
| JavaSwiftCore | 10 | 48 | 4 |
| JSC (JIT off) | 59 | 3 | 0 |

## Time and peak memory

Each workload ran once per engine in a fresh process, using its upstream iteration count. Engine order alternated by workload. Wall time includes startup. Peak RSS is the maximum resident memory observed for the process. The deadline was 90 seconds per process. JSC reported all seven JIT options disabled. These isolated trials yield per-workload scores.

![Wall time and peak RSS on a logarithmic scale for every workload that finished on either engine. Exact values are in the table below.](../../docs/images/jetstream-measurements-c7b1632.svg)

## Measurements

| Workload | Driver iterations | Swift time (s) | Swift peak (MiB) | JSC time (s) | JSC peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `Air` | 120 | 90.011 (timeout) | 264.8¹ | 2.233 | 281.4 |
| `Basic` | 120 | 90.012 (timeout) | 513.6¹ | 2.607 | 273.8 |
| `ML` | 60 | 90.009 (timeout) | 155.6¹ | 23.037 | 124.4 |
| `Babylon` | 120 | 90.010 (timeout) | 289.4¹ | 2.623 | 144.7 |
| `cdjs` | 60 | 90.011 (timeout) | 201.1¹ | 6.187 | 199.4 |
| `first-inspector-code-load` | 120 | 79.218 | 7,640.0 | 1.045 | 315.6 |
| `multi-inspector-code-load` | 120 | 74.918 | 7,641.5 | 0.279 | 256.5 |
| `Box2D` | 120 | 90.009 (timeout) | 207.8¹ | 5.979 | 65.7 |
| `octane-code-load` | 120 | 9.236 | 400.1 | 0.252 | 72.3 |
| `crypto` | 120 | 90.005 (timeout) | 76.8¹ | 4.153 | 17.3 |
| `delta-blue` | 120 | 90.007 (timeout) | 138.4¹ | 6.687 | 65.3 |
| `earley-boyer` | 120 | 90.008 (timeout) | 408.7¹ | 3.972 | 275.8 |
| `gbemu` | 120 | 90.011 (timeout) | 275.0¹ | 19.818 | 50.1 |
| `mandreel` | 80 | 90.009 (timeout) | 284.4¹ | 66.985 | 163.3 |
| `navier-stokes` | 120 | 90.009 (timeout) | 32.6¹ | 4.258 | 9.4 |
| `pdfjs` | 120 | 90.011 (timeout) | 461.4¹ | 8.383 | 338.2 |
| `raytrace` | 120 | 90.012 (timeout) | 243.7¹ | 8.859 | 272.4 |
| `regexp` | 120 | 90.019 (timeout) | 334.1¹ | 9.329 | 162.9 |
| `richards` | 120 | 90.010 (timeout) | 56.3¹ | 9.917 | 18.1 |
| `splay` | 120 | 3.159 (error / no score) | 606.9¹ | 4.878 | 306.4 |
| `typescript` | 15 | 34.372 (error / no score) | 1,043.6¹ | 15.226 | 130.8 |
| `octane-zlib` | 15 | 90.012 (timeout) | 37.8¹ | 61.623 | 13.8 |
| `FlightPlanner` | 120 | 90.012 (timeout) | 627.5¹ | 1.333 | 484.6 |
| `OfflineAssembler` | 80 | 90.040 (timeout) | 2,292.5¹ | 90.006 (timeout) | 43.1¹ |
| `UniPoker` | 120 | 90.009 (timeout) | 144.4¹ | 7.053 | 94.6 |
| `ai-astar` | 120 | 90.016 (timeout) | 784.1¹ | 3.713 | 128.0 |
| `gaussian-blur` | 120 | 90.009 (timeout) | 30.6¹ | 25.248 | 41.2 |
| `stanford-crypto-aes` | 120 | 90.015 (timeout) | 106.4¹ | 11.649 | 196.2 |
| `stanford-crypto-pbkdf2` | 120 | 90.009 (timeout) | 140.6¹ | 8.475 | 72.1 |
| `stanford-crypto-sha256` | 120 | 90.009 (timeout) | 169.3¹ | 9.775 | 70.5 |
| `json-stringify-inspector` | 20 | 11.823 | 516.5 | 0.172 | 221.2 |
| `json-parse-inspector` | 20 | 4.581 (error / no score) | 802.9¹ | 0.260 | 307.8 |
| `async-fs` | 40 | 90.018 (timeout) | 241.8¹ | 12.585 | 45.7 |
| `float-mm.c` | 15 | 90.014 (timeout) | 40.8¹ | 90.005 (timeout) | 8.9¹ |
| `hash-map` | 120 | 90.020 (timeout) | 372.8¹ | 13.356 | 85.2 |
| `3d-cube-SP` | 120 | 90.011 (timeout) | 183.7¹ | 6.353 | 202.0 |
| `3d-raytrace-SP` | 120 | 90.012 (timeout) | 172.9¹ | 8.222 | 85.5 |
| `base64-SP` | 120 | 8.261 | 44.6 | 6.464 | 274.1 |
| `crypto-aes-SP` | 120 | 90.012 (timeout) | 147.4¹ | 8.090 | 189.5 |
| `crypto-md5-SP` | 120 | 11.472 | 42.3 | 13.199 | 43.4 |
| `crypto-sha1-SP` | 120 | 24.609 | 42.9 | 14.424 | 45.6 |
| `date-format-tofte-SP` | 120 | 90.012 (timeout) | 215.8¹ | 6.981 | 306.6 |
| `date-format-xparb-SP` | 120 | 90.014 (timeout) | 202.1¹ | 4.932 | 272.9 |
| `n-body-SP` | 120 | 90.006 (timeout) | 31.0¹ | 10.716 | 9.4 |
| `regex-dna-SP` | 120 | 6.512 | 112.4 | 20.439 | 43.5 |
| `string-unpack-code-SP` | 120 | 73.507 | 124.9 | 0.926 | 139.7 |
| `tagcloud-SP` | 120 | 90.022 (timeout) | 716.3¹ | 5.590 | 153.1 |
| `HashSet-wasm` | 120 | 90.006 (timeout) | 48.7¹ | 12.107 | 9.5 |
| `tsf-wasm` | 120 | 90.016 (timeout) | 366.2¹ | 17.716 | 362.8 |
| `quicksort-wasm` | 120 | 8.628 | 20.8 | 0.249 | 7.4 |
| `gcc-loops-wasm` | 120 | 90.010 (timeout) | 44.4¹ | 82.867 | 10.3 |
| `richards-wasm` | 120 | 4.771 (error / no score) | 585.9¹ | 10.539 | 208.2 |
| `WSL` | 120 | 90.018 (timeout) | 291.6¹ | 90.009 (timeout) | 52.7¹ |
| `acorn-wtb` | 5 | 90.020 (timeout) | 595.3¹ | 6.678 | 288.4 |
| `babylon-wtb` | 5 | 90.024 (timeout) | 452.2¹ | 4.185 | 283.0 |
| `chai-wtb` | 5 | 90.021 (timeout) | 606.6¹ | 1.633 | 300.8 |
| `coffeescript-wtb` | 5 | 90.022 (timeout) | 628.9¹ | 38.434 | 293.9 |
| `espree-wtb` | 5 | 90.023 (timeout) | 620.9¹ | 7.779 | 310.2 |
| `jshint-wtb` | 5 | 90.024 (timeout) | 606.2¹ | 2.543 | 399.9 |
| `lebab-wtb` | 5 | 90.021 (timeout) | 618.6¹ | 2.345 | 410.0 |
| `prepack-wtb` | 5 | 90.025 (timeout) | 625.2¹ | 2.308 | 345.4 |
| `uglify-js-wtb` | 5 | 90.025 (timeout) | 607.7¹ | 2.902 | 375.8 |

¹ For an unfinished run, elapsed time and peak memory cover only the interval before exit or timeout. The JSON records elapsed time, exit status and the final diagnostic.

## Unscored runs

| Engine | Diagnostic | Workloads |
| --- | --- | ---: |
| JavaSwiftCore | Object limit | 4 |

The JSON also includes a `swift_timeout_queue` for profiling. Each provisional 25% ceiling is 1.25 times the single observed JSC completion time. A deadline on JSC leaves that target open until JSC completes.

## Reproduce

Use a clean [JetStream checkout at the measured revision](https://github.com/WebKit/JetStream/tree/332d8ee1e4d5c40d9492c56f6865e64a9525ee9f) and run these commands from JavaSwiftCore. The runner performs the JIT probe and discovers the shell inventory. Upstream enables `bomb-workers` and `segmentation` only in a browser.

```sh
swift build -c release --product swiftjs-jsc
caffeinate -i nice -n 10 python3 Tools/benchmark_jetstream.py \
  --suite /path/to/JetStream --swift-shell .build/release/swiftjs-jsc \
  --revision "$(git rev-parse HEAD)" --isolated --timeout 90 \
  --output .build/jetstream-all
```

The sweep ran serially at reduced process priority on a shared development machine. Each value is a single observation.
