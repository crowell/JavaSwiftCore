# JavaSwiftCore

JavaSwiftCore is a Swift interpreter targeting the observable behavior of JavaScript in JIT-disabled WebKit. It runs scripts independently of JavaScriptCore. Compatibility is partial. The project builds a command-line interpreter, an upstream test shell and an experimental page-script backend for macOS WebKit MiniBrowser.

The standalone interpreter matched JIT-disabled JavaScriptCore’s verdict on all 102,362 default Test262 scenarios in WebKit-7625.2.8.11.9. Both engines passed 86,966 and failed 15,396. In the full WebKit stress run, JSC alone passed 2,800 of 25,072 configurations, including 368 in the lockdown subset. [Test262, stress and lockdown results for the current interpreter](TestResults/WebKit-7625.2.8.11.9/standalone-runs/ac64cff35acf/summary.md) · [Extended lockdown and watchdog comparisons on the first-push build](TestResults/WebKit-7625.2.8.11.9/standalone-runs/cfeef638430a/summary.md)

## Run a script

The Swift package requires Swift 6.2 or newer and targets macOS 11 or newer. The differential runner also needs Python 3 and a WebKit JSC shell with the test-realm API and runtime options.

~~~sh
swift run swiftjs -e 'const twice = x => x * 2; [1, 2, 3].map(twice)'
python3 Tools/compare.py -e 'try { throw new TypeError("bad input") } catch (e) { e.name }'
python3 Tools/compare.py
python3 Tools/compare.py -e 'let log=[]; Promise.resolve(4).then(x=>log.push(x)); log.push(1);' --after-jobs 'log'
~~~

The CLI accepts an expression, a UTF-8 file, or standard input and prints a JSON result. The second command compares one script with JSC. The third compares the bundled corpus. The fourth compares a second script after both hosts drain promise jobs in the original realm. Pass file paths to compare your own scripts. The runner uses the JSC environment variable, a jsc executable on PATH, or the macOS framework helper. Select another build with the --jsc option.

## Interactive shell

Run `swift run swiftjs-jsc` to start a REPL. It keeps one JavaScript realm and echoes results in JSC’s console format.

~~~text
>>> const twice = x => x * 2;
undefined
>>> [1, 2, 3].map(twice)
[2,4,6]
>>> quit()
~~~

The `...` prompt continues an incomplete expression or statement. Use `quit()` or Ctrl-D to exit. To execute a script before opening the prompt, run `swift run swiftjs-jsc -i script.js`.

## Verify the corpus

GitHub Actions executes every corpus script in Swift and compares its serialized value or exception with a recording from the pinned JIT-disabled WebKit build. Recording and replay use `America/Los_Angeles` so the local-date tests exercise daylight-saving transitions. A separate step executes every script in the runner’s system JSC and reports differences between the two WebKit releases. A shell failure, timeout or malformed response fails either step. Run the same Swift check locally after `swift build`. Regenerating the recording requires the native executable and framework identified in the release receipt.

~~~sh
python3 Tools/pinned_corpus.py check-swift --interpreter .build/debug/swiftjs
python3 Tools/pinned_corpus.py record --jsc-library-dir /path/to/pinned/WebKitBuild/Release
~~~

The Swift library exposes a JavaScriptRealm. Separate calls to evaluate on the same realm share lexical bindings, globals, functions and object identities. The host can call `drainJobs()` between evaluations to run queued promise reactions. The host can call `runReadyTasks()` to deliver pending atomic notifications and perform a microtask checkpoint after each. The convenience evaluate function creates a fresh realm. The swiftjs-jsc executable starts with a fresh realm and preserves individual file boundaries and strict-mode settings. Its test host can create additional realms with independent globals, lexical bindings and intrinsic objects. Objects passed between these realms retain their identity. It accepts local ECMAScript modules with `-m` or `--module-file`. The library exposes host callbacks for resolving and reading modules. The standalone shell resolves relative paths and local file URLs.

## JetStream 2.2 benchmarks

The benchmark used the unmodified JetStream 2.2 shell driver on an Apple M5 Pro with 64 GiB of RAM and macOS 27.2.1. The Swift release build came from `a38a9b3` with Swift 6.4.2. The comparison used Apple's system JSC framework `22625.2.8.11.9` with its JavaScript, RegExp and WebAssembly JIT tiers disabled. The shell driver selects 62 workloads. [Upstream source](https://github.com/WebKit/JetStream/tree/332d8ee1e4d5c40d9492c56f6865e64a9525ee9f) · [JetStream scoring and browser workload descriptions](https://browserbench.org/JetStream2.2/in-depth.html)

**Default CLI run.** Neither engine produced a suite score. Swift stopped during preload because the 11.65 MiB FlightPlanner source exceeds the shell's 8 MiB input limit. System JSC finished 19 workloads before reaching the 30-minute deadline in `OfflineAssembler`, at 1.26 GiB peak RSS.

**Individual workload runs.** Each shell attempted all 62 workloads in fresh processes with JetStream's original iteration counts and a 60-second deadline per process. Both completed 2 workloads, JSC alone completed 55, and neither completed 5. Swift hit the deadline on 23 workloads and reported its object limit on 27. JSC hit the deadline on 5 workloads. Swift's highest observed peak RSS was 4.36 GiB when `multi-inspector-code-load` hit the deadline.

| Workload | Swift score | JSC score | Swift wall | JSC wall | Swift peak RSS | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `json-stringify-inspector` | 2.181 | 1,352.480 | 51.54 s | 0.121 s | 886.9 MiB | 221.2 MiB |
| `quicksort-wasm` | 35.824 | 404.226 | 9.78 s | 0.163 s | 18.7 MiB | 7.5 MiB |

**Five-iteration runs.** The upstream CLI’s iteration override produced paired results for 1 of 7 selected workloads. These scores describe the five-iteration profile.

| Workload | Swift score | JSC score | Swift wall | JSC wall | Swift peak RSS | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `richards` | 0.441 | 85.228 | 56.82 s | 0.304 s | 32.9 MiB | 7.8 MiB |

Wall time includes shell startup, loading and execution. Peak RSS measures the entire process through macOS. Each engine ran once per workload, in alternating engine order, with normal background activity on the host. The raw report lists every workload, including errors, timeouts and results omitted from the table. [Full measurement report](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-a38a9b3.json)

~~~sh
git clone --single-branch --branch JetStream2.2 https://github.com/WebKit/JetStream.git .build/jetstream-2.2
git -C .build/jetstream-2.2 checkout 332d8ee1e4d5c40d9492c56f6865e64a9525ee9f
swift build -c release --product swiftjs-jsc
swift_shell="$(swift build -c release --show-bin-path)/swiftjs-jsc"
python3 Tools/benchmark_jetstream.py --suite .build/jetstream-2.2 --swift-shell "$swift_shell" \
    --revision "$(git rev-parse HEAD)" --timeout 1800 --output .build/jetstream-2.2-default
python3 Tools/benchmark_jetstream.py --suite .build/jetstream-2.2 --swift-shell "$swift_shell" \
    --revision "$(git rev-parse HEAD)" --isolated --timeout 60 --output .build/jetstream-2.2-results
python3 Tools/benchmark_jetstream.py --suite .build/jetstream-2.2 --swift-shell "$swift_shell" \
    --revision "$(git rev-parse HEAD)" --isolated --iterations 5 --timeout 60 \
    --test 3d-cube-SP --test richards --test navier-stokes --test crypto-md5-SP \
    --test async-fs --test json-parse-inspector --test cdjs --output .build/jetstream-2.2-five
~~~

### Interpreter optimization results

The Swift release build avoids copying heap objects on common property operations, scans string literals in contiguous spans, and builds JSON output in a single UTF-16 buffer. WebAssembly caches instruction metadata at validation time and reads or writes a multi-byte value within a sparse page in one lookup. The collector can reclaim objects during a running Promise job while preserving references held by active callbacks and queued jobs.

The paired reruns for the first optimization pass use the same JetStream revision, Mac, and JIT-disabled system JSC as the baseline. Each measurement starts a fresh process with a 120-second deadline. The tests use the original JetStream iteration counts unless the row specifies five iterations. The table reports median wall time and median peak RSS from two runs per engine, with one run per engine for Air. The host was also running compatibility checks during these measurements.

| Workload | Baseline Swift wall | Optimized Swift wall | JSC wall | Baseline Swift peak RSS | Optimized Swift peak RSS | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `json-stringify-inspector` | 88.24 s | 27.50 s | 0.277 s | 897.9 MiB | 484.1 MiB | 222.5 MiB |
| `quicksort-wasm` | 15.83 s | 12.56 s | 0.254 s | 19.7 MiB | 20.3 MiB | 7.6 MiB |
| `richards` (five iterations) | 91.99 s | 58.81 s | 0.392 s | 33.4 MiB | 33.1 MiB | 8.0 MiB |
| `Air` (five iterations) | Object limit | 15.80 s | 0.190 s | 798.0 MiB at failure | 211.0 MiB | 45.2 MiB |

At the original iteration counts, Air, Basic, and `3d-cube-SP` reached the 60-second deadline. The baseline stopped at the object limit on all three. `json-parse-inspector` still exceeds the 250,000-object limit. Its live heap contained 264,443 objects at the failure. FlightPlanner and `acorn-wtb` reached the deadline after the shell’s data-read limit was raised to accommodate their inputs. The optimized default CLI run reached its 120-second deadline without a suite score. A separate run with terminal output confirmed that it reached WSL. [Optimization measurement report](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-optimized.json)

Profiling WSL showed that the Swift RegExp engine rebuilt the entire legacy input before each match. WSL’s lexer invokes RegExp on the remaining source at each token. The matcher now reads UTF-16 code units directly from long strings in legacy mode and keeps Unicode indexing for Unicode mode.

Across two focused runs using JetStream’s unmodified WSL lexer and standard library, Swift tokenized the 81,486-unit source in a median of 7.99 seconds at 154.2 MiB median peak RSS. JIT-disabled JSC took 72.00 seconds at 26.2 MiB. Every completed run produced 30,136 tokens with the same checksum of their text. The earlier Swift build reached the 120-second deadline in this tokenizer run. The official WSL workload also builds and runs programs and still reached the 60-second deadline. The final release reached WSL in the default CLI run and hit the 120-second deadline there.

### Property access, lexing and WebAssembly dispatch

Instruments Time Profiler found the interpreter copying whole heap objects during ordinary property reads in Richards. The interpreter now looks up the property directly in its heap slot. The WebAssembly loop reads the scalar fields used by common instructions, and the JavaScript lexer reuses punctuation strings and decodes short decimal integers without creating temporary strings.

The table compares the Swift release immediately before and after these changes with system JSC on the same Apple M5 Pro. Each cell reports the median of three fresh shell processes running the upstream JetStream 2.2 CLI. The runs interleaved engines, disabled the JIT, and measured end-to-end wall time and process peak RSS. JSON stringify and quicksort used their default iteration counts.

| Workload | Swift before | Swift after | Speedup | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `json-stringify-inspector` | 13.15 s | 8.28 s | 1.59× | 0.109 s | 434.7 → 423.2 MiB | 221.0 MiB |
| `quicksort-wasm` | 7.88 s | 5.41 s | 1.46× | 0.165 s | 19.5 → 19.6 MiB | 7.1 MiB |
| `richards` (five iterations) | 38.74 s | 29.70 s | 1.30× | 0.289 s | 32.7 → 32.7 MiB | 7.6 MiB |
| `Air` (five iterations) | 9.21 s | 8.54 s | 1.08× | 0.103 s | 184.8 → 190.0 MiB | 45.0 MiB |

JSON stringify used 11.4 MiB less median peak memory. Air used 5.2 MiB more. The exact timed Swift binary matched a fresh JIT-disabled WebKit JSC run on all 102,362 Test262 verdicts. Both shells passed 86,966 and failed 15,396. The raw report includes CPU time, workload scores, executable hashes and individual peak RSS readings. [Paired JetStream measurements](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-property-access.json)

### Regular-expression search

The Swift matcher uses a single forward scan for short, equal-width alternatives made of ASCII character classes or literals. It also skips positions where every alternative would fail on its first character. On JetStream’s regex-dna-SP, three-second macOS CPU samples found the general backtracking loop in 2,034 of 2,230 interpreter-thread samples before these changes and 92 of 2,174 afterward.

These are medians of three interleaved runs per engine on the Apple M5 Pro, comparing the preceding property-access optimization to this release. Each run launched the unmodified JetStream 2.2 CLI in a fresh process. Both shells ran with the JIT disabled.

| Workload | Iterations | Swift before | Swift after | Speedup | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `regex-dna-SP` | 120 (default) | 146.72 s | 4.55 s | 32.27× | 10.913 s | 87.8 → 90.4 MiB | 43.2 MiB |
| `regex-dna-SP` | 5 | 5.83 s | 0.21 s | 27.74× | 0.484 s | 34.2 → 35.2 MiB | 17.4 MiB |
| `regexp` | 5 | 13.36 s | 12.63 s | 1.06× | 0.360 s | 209.6 → 206.2 MiB | 43.6 MiB |
| `string-unpack-code-SP` | 5 | 1.83 s | 1.79 s | 1.02× | 0.039 s | 44.9 → 44.7 MiB | 17.4 MiB |
| `json-stringify-inspector` | 20 (default) | 8.40 s | 8.23 s | 1.02× | 0.112 s | 429.7 → 423.0 MiB | 231.6 MiB |

All 22,880 targeted RegExp observations matched live system JSC, including match ranges, capture indices and `lastIndex`. A separate 80-case probe started searches inside a surrogate pair. Differences fell from 60 to 16. The remaining differences involved empty matches or assertions. The timed Swift binary also matched all 102,362 verdicts from the preceding pinned JIT-disabled WebKit JSC run. [Individual timings, memory measurements and profiler counts](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-regexp.json)

### Array writes, local assignments and string methods

Overwriting an existing writable array element now updates its storage in place. Creating or reconfiguring a property also updates one heap object in place. Functions with a known local layout reuse the resolved slot for assignments. String methods dispatch using the built-in’s full name. In three-second macOS CPU samples, property definition fell from 14.0% to 0.7% of SHA-1 interpreter samples. On Base64, Swift’s collection split routine appeared in 191 samples before the change and 0 afterward.

Each row reports medians from three fresh processes per engine on the Apple M5 Pro. Swift before is the preceding RegExp release. Both Swift builds and live system JSC ran the same upstream CLI and iteration counts with the JIT disabled. Times include startup. Memory is peak process RSS.

| Workload | Iterations | Swift before | Swift after | Speedup | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `crypto-sha1-SP` | 5 | 57.01 s | 33.96 s | 1.68× | 0.392 s | 36.8 → 28.1 MiB | 14.9 MiB |
| `base64-SP` | 5 | 28.23 s | 13.80 s | 2.05× | 0.181 s | 283.4 → 284.5 MiB | 40.6 MiB |
| `n-body-SP` | 5 | 25.15 s | 17.08 s | 1.47× | 0.274 s | 20.4 → 20.5 MiB | 7.2 MiB |
| `date-format-xparb-SP` | 5 | 14.46 s | 12.43 s | 1.16× | 0.134 s | 160.5 → 149.9 MiB | 40.7 MiB |
| `string-unpack-code-SP` | 120 (default) | 41.69 s | 40.70 s | 1.02× | 0.545 s | 569.2 → 568.6 MiB | 139.4 MiB |
| `quicksort-wasm` | 120 (default) | 5.31 s | 5.27 s | 1.01× | 0.161 s | 19.6 → 20.0 MiB | 7.1 MiB |

The measured Swift executable matched all 102,362 verdicts from the recorded JIT-disabled WebKit JSC run. Both engines passed 86,966 scenarios and failed 15,396. [Raw JetStream timings, peak memory and profiler counts](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-assignments.json)

### Numeric helper calls and global name lookups

Small, straight-line JavaScript helpers can now run arithmetic over reusable numeric registers. The runtime checks operand types and sends calls that need coercion through ordinary evaluation. Calls to ordinary functions in the same realm also take a shorter dispatch path. Repeated global reads from a function reuse the property slot while its scope chain and global property layout remain valid.

On MD5, scope allocation fell from 6.0% to 0.05% of the interpreter thread’s samples. Evaluating scalar helpers still appeared in 740 of 2,104 samples in the optimized profile. The table shows median wall time and peak RSS from three fresh processes per engine on the Apple M5 Pro. Swift before is the preceding assignment optimization. JSC ran with the JIT disabled.

| Workload | Iterations | Swift before | Swift after | Speedup | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `crypto-md5-SP` | 5 | 38.60 s | 11.77 s | 3.28× | 0.382 s | 32.3 → 31.0 MiB | 15.2 MiB |
| `crypto-sha1-SP` | 5 | 36.55 s | 16.47 s | 2.22× | 0.411 s | 28.3 → 27.8 MiB | 14.8 MiB |
| `base64-SP` | 5 | 13.63 s | 13.13 s | 1.04× | 0.191 s | 284.2 → 286.2 MiB | 40.5 MiB |
| `quicksort-wasm` | 120 (default) | 5.49 s | 5.60 s | 0.98× | 0.172 s | 19.6 → 19.6 MiB | 7.1 MiB |

At the default 120 iterations, one full MD5 run took 274.09 s and 361.2 MiB in Swift, versus 8.31 s and 43.2 MiB in JSC.

A separate native-code comparison ran five million chained SHA-1 message blocks with the same 80-round algorithm in optimized Swift and C++. Across seven alternating runs, Swift took 0.632 s and C++ took 0.658 s. Both produced the independently verified digest. This comparison measures the arithmetic loop in isolation. JetStream also exercises JavaScript call dispatch, value representation and property access.

The measured interpreter matched all 102,362 verdicts from the recorded JIT-disabled WebKit JSC run, including 15,396 shared failures. [Raw JetStream trials, native comparison sources and CPU samples](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-numeric-calls.json)

### Nested arithmetic helpers in MD5

Of the original 740 MD5 samples in scalar helper evaluation, 206 were in name lookup, 194 in other array operations and 72 in heap-object access. Only 44 were in the numeric evaluator. MD5 repeatedly calls helpers such as `md5_cmn`, `safe_add` and `bit_rol`. The Swift interpreter now resolves eligible chains once per closure and evaluates them in one reusable register array. If JavaScript replaces a helper or an operand requires coercion, the interpreter can return to ordinary evaluation.

In fresh three-second macOS profiles on the Apple M5 Pro, scalar evaluation appeared in 777 of 2,259 interpreter-thread samples before the change (34.4%) and 4 of 2,129 afterward (0.19%). The general assignment store appeared in 299 samples in the optimized profile.

The default MD5 row is one full 120-iteration run per engine. The other rows are medians of three fresh processes per engine. All runs used the unmodified JetStream 2.2 shell driver. Times include startup and peak RSS is for the entire process. JSC’s JavaScript, RegExp and WebAssembly JITs were disabled. Seven single-workload trials were repeated after the host slept. The reported wall times exclude those interrupted attempts.

| Workload | Swift before | Swift after | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| `crypto-md5-SP` (120 iterations) | 277.79 s | 180.12 s | 7.648 s | 362.2 → 360.2 MiB | 43.3 MiB |
| `crypto-md5-SP` (5 iterations) | 11.01 s | 7.62 s | 0.336 s | 30.8 → 31.1 MiB | 15.5 MiB |
| `crypto-sha1-SP` (5 iterations) | 16.23 s | 15.62 s | 0.364 s | 27.4 → 27.3 MiB | 15.0 MiB |
| `base64-SP` (5 iterations) | 12.54 s | 12.51 s | 0.171 s | 284.2 → 284.0 MiB | 40.9 MiB |
| `quicksort-wasm` (default) | 5.21 s | 5.13 s | 0.151 s | 19.0 → 19.2 MiB | 7.4 MiB |

The full MD5 run was 1.54× faster in Swift, with 97.7 seconds saved. The optimized Swift run still took 23.6× as long as JSC and used 8.3× its peak RSS.

The unfiltered 62-workload CLI also ran on both engines. Both reached the 120-second comparison deadline before producing a suite score.

The timed Swift executable matched all 102,362 recorded JIT-disabled WebKit JSC Test262 verdicts, including 15,396 shared failures. [Individual JetStream runs, profiler counts and compatibility checks](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-nested-helpers.json)

### Indexed assignments in MD5

JetStream MD5 updates a word array with `bin[i >> 5] |= …`, appending one word per four characters. In the previous profile, 272 of the 299 samples in assignment were inside the generic property setter, including 103 in property definition. The Swift interpreter now keeps numeric array indices through a compound update and can overwrite or append directly in packed storage. It checks the receiver again after evaluating the right-hand side. Appends also check the prototype chain for inherited indexed behavior.

In matched three-second profiles, `JavaScriptRealm.store` went from 329 of 2,279 interpreter-thread samples (14.4%) to 37 of 2,080 (1.8%). In the optimized profile, 480 samples were attributed to call instructions and 276 to local variable reads.

The table compares the preceding nested-helper build and the new release on the same Apple M5 Pro. Default MD5 ran once per engine at 120 iterations. The other rows show medians of three interleaved runs per engine. Times include process startup. Peak memory is whole-process RSS. The system JSC shell confirmed all JavaScript, RegExp and WebAssembly JIT flags were disabled.

| Workload | Swift before | Swift after | JSC wall | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| `crypto-md5-SP` (120 iterations) | 187.77 s | 159.08 s | 8.733 s | 362.0 → 361.7 MiB | 43.4 MiB |
| `crypto-md5-SP` (5 iterations) | 8.13 s | 6.75 s | 0.384 s | 31.4 → 31.3 MiB | 15.5 MiB |
| `crypto-sha1-SP` (5 iterations) | 16.84 s | 15.34 s | 0.422 s | 28.2 → 28.1 MiB | 15.2 MiB |
| `base64-SP` (5 iterations) | 13.62 s | 13.59 s | 0.195 s | 286.9 → 285.2 MiB | 40.8 MiB |
| `quicksort-wasm` (default) | 5.79 s | 5.64 s | 0.172 s | 19.7 → 19.7 MiB | 7.4 MiB |

The full MD5 run saved 28.69 s (15.3% less elapsed time). Swift took 18.2× JSC’s time. Finishing within 20% of JSC on this run would require 10.48 s or less.

Both engines reached the 120-second deadline on the unfiltered 62-workload CLI without a suite score. The timed release matched all 102,362 recorded JIT-disabled JSC Test262 verdicts, including 15,396 shared failures. [Individual trials, CPU samples and validation results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-indexed-assignments.json)

### String method calls in MD5

Of the previous MD5 profile’s 480 call samples, 208 passed through general invocation. String comparisons and constructor checks appeared repeatedly on that path. A separate call count found 15,824 calls to `String.prototype.charCodeAt` per verified hash. The interpreter now reads a UTF-16 code unit directly when the resolved method is that builtin, the receiver is a primitive string, and the single argument is already a number. The ordinary path handles overrides, proxies, construction, and guest code run by coercion.

In fresh three-second macOS samples, call instructions accounted for 526 of 2,260 (23.3%) interpreter-thread samples before the change and 326 of 2,173 (15.0%) afterward. Samples inside general invocation beneath those calls fell from 213 to 0. These are stack samples taken during MD5 execution. The following timings came from separate, unprofiled processes.

All three executables ran the same unmodified JetStream 2.2 checkout on an Apple M5 Pro. The 120-iteration MD5 row uses one fresh process per engine. The remaining rows use medians of three interleaved trials. RSS is the peak resident memory of the whole process. The JSC shell confirmed that its JavaScript, RegExp, and WebAssembly JIT tiers were disabled.

| Workload | Swift before | Swift after | JSC | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| `crypto-md5-SP` (120 iterations) | 162.92 s | 141.85 s | 8.572 s | 362.6 → 361.7 MiB | 43.3 MiB |
| `crypto-md5-SP` (5 iterations) | 6.57 s | 5.95 s | 0.369 s | 31.1 → 31.6 MiB | 15.5 MiB |
| `crypto-sha1-SP` (5 iterations) | 14.93 s | 14.46 s | 0.408 s | 27.9 → 28.3 MiB | 15.1 MiB |
| `base64-SP` (5 iterations) | 12.99 s | 10.94 s | 0.193 s | 284.8 → 289.3 MiB | 40.9 MiB |
| `quicksort-wasm` (default) | 5.55 s | 5.52 s | 0.170 s | 19.9 → 19.8 MiB | 7.4 MiB |

Default MD5 saved 21.07 s (12.9% less wall time). Swift took 16.5× JSC’s time and used 8.3× its peak RSS. Finishing within 20% of JSC’s elapsed time requires 10.29 s or less, a further 13.8× speedup from this release.

Base64 also repeatedly calls `charCodeAt` in both encoding and decoding. Its five-iteration median wall time fell 15.8%, while median peak RSS rose 4.5 MiB. The before and after wall-time ranges for the WebAssembly quicksort control overlapped.

Both engines reached the 120-second deadline on the unfiltered 62-workload CLI before producing an overall score. The measured Swift binary matched 102,362 recorded JIT-disabled JSC Test262 verdicts, including 15,396 shared failures. [Individual trials, profile breakdown, and validation results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-call-dispatch.json)

### Numeric loops and peak memory

The 120-iteration JetStream 2.2 MD5 workload ran in 8.11 s on this release and 8.46 s on JIT-disabled system JSC. The preceding Swift release took 143.89 s on the same Mac. This is a 17.7× speedup from the preceding release. Peak RSS fell from 361.3 to 33.2 MiB. JSC used 43.3 MiB.

The interpreter now keeps consecutive numeric assignments in registers, including calls to eligible arithmetic helpers. It recognizes a sum assembled from high bits, low bits, and a carry, and evaluates it with Swift’s wrapping 32-bit addition while charging the original instruction cost. Counted loops can update packed array elements in batches and scan a UTF-16 string one leaf at a time. The interpreter checks method and helper bindings and falls back to ordinary bytecode for getters, proxies, coercions, or unsupported operands. The collector also tracks packed array growth so a small number of large arrays can trigger a collection.

All timings are end-to-end on the Apple M5 Pro with unmodified JetStream 2.2. Rows show median wall time and peak resident memory from three fresh processes per engine, except for the single 120-iteration measurement of the prior Swift release. JSC reported that its JavaScript, RegExp, and WebAssembly JIT tiers were disabled.

| Workload | Swift before | Swift after | JSC | Swift speedup | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `crypto-md5-SP` (120 iterations) | 143.886 s | 8.114 s | 8.459 s | 17.73× | 361.3 → 33.2 MiB | 43.3 MiB |
| `crypto-md5-SP` (5 iterations) | 5.890 s | 0.375 s | 0.369 s | 15.71× | 31.9 → 24.6 MiB | 15.5 MiB |
| `crypto-sha1-SP` (5 iterations) | 14.390 s | 13.159 s | 0.405 s | 1.09× | 28.2 → 22.8 MiB | 15.1 MiB |
| `base64-SP` (5 iterations) | 10.454 s | 10.707 s | 0.184 s | 0.98× | 289.4 → 291.6 MiB | 40.8 MiB |
| `quicksort-wasm` (default) | 5.487 s | 5.373 s | 0.168 s | 1.02× | 20.0 → 19.9 MiB | 7.4 MiB |

Individual 120-iteration MD5 times were 8.22 s, 8.11 s, 7.76 s for Swift and 8.46 s, 8.46 s, 8.22 s for JSC. The 10× target was 14.39 s. The within-20% target was 10.15 s.

The SHA-1 median fell 8.6%. Base64’s median rose 2.4%, and its before and after trial ranges overlapped. Swift still took 32.5× JSC’s time on SHA-1 and 58.3× on Base64.

The unfiltered 62-workload CLI reached its 120-second deadline in both engines without a suite score. The timed release matched 102,362 recorded JIT-disabled JSC Test262 verdicts, including 15,396 shared failures. The live numeric differential produced 5,720 matching output records. [Trials, profiles, and validation results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-numeric-loops.json)

### Base64 and SHA-1 loops

On the Apple M5 Pro, the default 120-iteration JetStream 2.2 workloads ran **45.3× faster for Base64** and **19.5× faster for SHA-1** than Swift checkpoint `22d1d20`. JSC ran with all seven reported JIT options disabled.

| Workload (iterations) | Swift before | Swift after | JSC | Swift speedup | Swift time / JSC time | Swift peak RSS, before → after | JSC peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `base64-SP` (120) | 267.379 s | 5.903 s | 4.155 s | 45.30× | 1.42× | 297.9 → 39.7 MiB | 274.2 MiB |
| `base64-SP` (5) | 10.579 s | 0.266 s | 0.182 s | 39.73× | 1.46× | 288.9 → 24.4 MiB | 40.8 MiB |
| `crypto-sha1-SP` (120) | 332.690 s | 17.050 s | 9.196 s | 19.51× | 1.85× | 36.0 → 45.1 MiB | 43.5 MiB |
| `crypto-sha1-SP` (5) | 12.922 s | 0.769 s | 0.395 s | 16.80× | 1.95× | 22.3 → 23.3 MiB | 15.1 MiB |

Each timed process ran one upstream workload and passed its result check. Times include startup. Peak RSS covers the lifetime of the process. Values are medians of three interleaved runs per engine, except for the single 120-iteration starting Swift trial per workload. Compilation overlapped part of those two starting trials. The five-iteration comparisons and all final Swift and JSC trials ran separately from compilation, profiling, and validation.

The Base64 profile attributed 422 of 2,149 interpreter-thread samples to arithmetic dispatch and 234 to named property reads. The interpreter now batches primitive UTF-16 appends, checks the actual string methods and lookup tables, and publishes the resulting string and random state together. SHA-1 spent 532 of 2,223 samples in calls and another 385 resolving callees. Its eligible loops now resolve arithmetic helpers once per activation, keep intermediate numbers in registers, and publish array writes at batch boundaries. Accessors, changed helpers, and values requiring coercion use ordinary bytecode.

The timed Swift build matched all 102,362 recorded JIT-disabled WebKit JSC Test262 verdicts, including 15,396 shared failures. All 6,116 live differential outputs matched system JSC. [Individual trials, CPU samples, and validation results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-base64-sha1.json)

## Run page JavaScript in macOS MiniBrowser

The patched WK2 MiniBrowser uses JavaSwiftCore by default. Each WebCore document owns a Swift realm shared by classic scripts, inline and external modules, event handlers, timers, JavaScript URLs and application-injected scripts. Each named `WKContentWorld` has its own Swift globals, wrappers, listeners, timers, import map and module cache for that document. A navigation creates fresh realms. `WKWebView.evaluateJavaScript` and `callAsyncJavaScript` run in the requested world. Asynchronous calls receive Foundation argument graphs and settle through the page event loop. JavaSwiftCore parses each module, discovers its dependencies, links the graph and executes its bytecode. Dynamic imports, JSON import attributes and top-level await use the same Swift realm. JavaSwiftCore parses and merges import maps, resolves scoped and prefix mappings, and supplies integrity metadata. WebCore provides the URL parser and fetches resources with its usual CSP, CORS, MIME and integrity checks. Relative imports use the final response URL after redirects. Concurrent imports share pending requests and reuse parsed modules. Classic page scripts and import maps reach Swift as source text. WebCore also passes speculation rules directly to its rules parser. Document rules match link URLs using the Swift regular-expression engine. A live HTTPS fixture verifies that a matching link is prefetched and a nonmatching link is skipped. Style-triggered speculation rules and native animation microtasks share the document’s Swift promise-job queue. WebCore can queue this work during layout before installing page-script bindings.

From the JavaSwiftCore checkout, set the WebKit path to the pinned WebKit-7625.2.8.11.9 release and run the following commands.

~~~sh
webkit=/absolute/path/to/WebKit
python3 Tools/prepare_minibrowser.py --webkit "$webkit"
"$webkit/Tools/Scripts/build-webkit" --release --only="Everything up to MiniBrowser" --architecture="$(uname -m)" WK_MINIBROWSER_WK2_ONLY=YES
python3 Tools/test_minibrowser.py --webkit "$webkit"
python3 Tools/test_minibrowser_background.py --webkit "$webkit"
~~~

The `WK_MINIBROWSER_WK2_ONLY=YES` build uses WKWebView for every MiniBrowser window and drops WebKitLegacy from the framework dependency chain. Omit that setting to build the original WK1 and WK2 development profiles. The preparation command also upgrades checkouts with any earlier patch stage. Rerun preparation and the WebKit build after changing the interpreter or its WebKit bindings. The browser test serves its fixtures on loopback and runs MiniBrowser with both engines. It checks a shared binding across script types, redirected dependencies, asynchronous imports, real event dispatch, JavaScript links, and a fresh realm on reload. A separate page exercises blocked inline code, denied string compilation, an incorrect module MIME type and a failed integrity check. The module-graph test checks cycles, repeated syntax errors and allowed and denied cross-origin requests.

For an interactive run, serve the fixture directory with `python3 -m http.server 8000 --bind 127.0.0.1 --directory Integration/WebKit` and run the following in a second terminal with the same `webkit` path.

~~~sh
"$webkit/Tools/Scripts/run-minibrowser" --release -- --url http://127.0.0.1:8000/smoke.html -UseWebKit2ByDefault YES -JavaSwiftCoreClassicScriptsEnabled YES
~~~

The window title should become **JavaSwiftCore — page scripts passed**. The MiniBrowser feature is named **JavaSwiftCore page scripts**. Reload after switching engines. Passing `-JavaSwiftCoreClassicScriptsEnabled NO` selects JavaScriptCore for comparison. Starting MiniBrowser in Swift mode disables the C++ JIT for its WebContent process pool. That process setting lasts until the browser exits.

JavaSwiftCore uses Swift’s C++ interoperability to call WebCore for 181 distinct DOM member names generated from WebKit’s Web IDL. Scripts can create elements, document fragments and character data, traverse mixed node trees, read and write text, insert or remove children, query CSS selectors, read attributes and measure live layout. The Swift bindings expose a live, identity-preserving `childNodes` list and static `querySelectorAll()` results with indexed access, property descriptors and iteration. The generator also binds 246 reflected HTML attributes across 57 interfaces using WebKit’s own IDL getter and setter selection. For example, `img.src` resolves against the document URL, `label.htmlFor` updates the native `for` attribute, and `button.disabled` reflects attribute presence. WebCore runs scripts inserted into the document through its normal script-element lifecycle. The Swift setter for script-element text uses WebCore’s Trusted Types check. Swift owns the JavaScript wrappers and their prototypes. WebCore owns the rendered document and supplies the values. The page also has `window`, `self`, `document.title`, and HTML element clicks. WebCore generates the available event-handler names directly from its Web IDL, including build flags, document settings, and secure-context checks. Markup handlers, event-handler properties, and registered listeners run on WebCore events. The bridge exposes the event type, targets, cancellation and propagation controls. WebCore invokes Swift listeners directly and schedules timeout and interval callbacks through native DOM timers. Swift runs those callbacks and drains its promise jobs and microtasks. The document policy gates string compilation. DOM coverage and ECMAScript compatibility are partial, and the interpreter's resource limits apply. Web Inspector evaluations still use JavaScriptCore. Swift-mode CSS selector queries and style rules use WebCore’s selector interpreter, including `:has()` and cached queries.

Dedicated, shared, and service workers each have a Swift realm for the lifetime of their WebCore global scope. Classic workers support `importScripts()`, and module workers use WebKit’s module fetcher. Windows and workers can construct URLPattern objects, test URLs, and read named captures from WebCore’s URL parser and the Swift regular-expression engine. The Swift window fixture runs all 367 URLPattern cases from the pinned Web Platform Tests. WebCore checks available native stack space while Swift parses nested scripts. Workers can exchange messages and transferable ports and buffers, start timers, and fetch resources. Service workers can extend events with `waitUntil()`, intercept requests with `respondWith()`, and register static routes with `InstallEvent.addRoutes()`. WebKit’s network process selects the route for each request. WebKit handles thread scheduling, termination, origin checks, and service worker registration.

Audio and CSS paint worklets run module code, constructors and callbacks in their own Swift realms. The CSS Painting API must be enabled in MiniBrowser for paint worklets. The background tests exercise real worker connections, a service worker fetch, offline audio sample output and an onscreen paint callback. Paint supports a subset of the 2D drawing API. Audio buffers are copied across the binding on each render quantum, and real-time performance has not been validated. The bridge currently supports ordinary ArrayBuffer transfers and buffered Fetch bodies. Sharing SharedArrayBuffer across these realms and streaming Fetch bodies remain open.

### JavaScriptCore dependency

In Swift mode, worker creation, worklet registration, Fetch, and message ports call WebCore directly. WebKit handles resource loading, security checks, message delivery, painting, and audio rendering. JavaSwiftCore runs the JavaScript callbacks and encodes messages in WebKit’s structured-clone wire format. Transferred ports travel through WebKit’s port channel. Swift also interprets Web IDL options for Fetch, workers, service workers, Web Audio, and worklets. The adapter checks the numeric mapping against WebCore’s native enums at compile time. Swift snapshots binary Fetch bodies and Blob parts. WebCore carries their bytes in native Blobs and shared buffers.

Classic WebDriver runs its synchronous and asynchronous JavaScript functions in the Swift document realm. WebKit’s automation helper serializes node handles there, and native layout queries resolve those handles against the owning document. The BiDi fixture reads page lexical bindings and a rendered DOM node after awaiting a promise. A second fixture checks that a new window has its own realm identifier on `about:blank` and receives a different identifier after navigation.

WebKit’s injected-bundle object count and explicit garbage collection include the page and isolated Swift worlds. The heap fixture retains 1,024 JavaScript objects, collects, drops the reference, and collects again. It checks that the count falls and that the page still renders. Worker memory-pressure callbacks collect their Swift heaps on the worker thread. The Cocoa memory sampler reports the number of objects in Swift document heaps. Both the sampler and explicit collection passed the live WebContent VM check.

The arm64 macOS release build exercised module imports and DOM events, JavaScript URL navigation and frame replacement, Trusted Types blocking, HTML form validation, binary Fetch and Blob bodies, transferable buffers and ports, dedicated and shared workers, service-worker fetch interception, and audio and paint worklets without creating a JavaScriptCore VM in WebContent. The DOM fixture checks connected and detached wrapper identity, DOM mutation and synchronous execution of a dynamically inserted script. The selector fixture covers exception identity and style invalidation. During the expanded DOM fixture, WebContent called the Swift-to-WebCore adapter 196 times. An earlier trace of the DOM fixture recorded zero hits at 801 callable entry points imported from JavaScriptCore by WebCore and WebKit. The JavaScriptCore control made zero Swift adapter calls and created one main VM. The audio fixture checks the rendered samples. The paint fixture waits for WebKit to invoke the Swift painter on a visible tile.

**The Release MiniBrowser still requires JavaScriptCore.framework.** In the measured arm64 macOS Release build, WebCore directly imported 747 symbols from JavaScriptCore and WebKit imported 91. Linking without the framework leaves references from generated DOM wrappers, Web Inspector evaluation and the C API used by WebExtensions. The macOS Xcode setting `WK_LINK_JAVASCRIPTCORE=NO` selects Swift for documents, workers and worklets at compile time, uses WebCore’s CSS selector interpreter, and removes the explicit framework link and Swift’s implicit framework requests. The `MiniBrowserWithWebKitServices` Xcode scheme builds the WK2 browser, WebCore, WebKit, Web Inspector and the browser services. With the framework link disabled, its build graph has no JavaScriptCore.framework target. WebCore must still resolve all engine symbols before MiniBrowser can launch from these products.

~~~sh
"$webkit/Tools/Scripts/build-webkit" --release --only=MiniBrowserWithWebKitServices --architecture="$(uname -m)" WK_MINIBROWSER_WK2_ONLY=YES WK_LINK_JAVASCRIPTCORE=NO
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-linkage
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page application --behavior-only --require-no-jsc-image
~~~

Use a separate prepared checkout for this build to keep its products separate from the dual-engine control. The linkage check follows the app and its local XPC services. The application check executes scripts, inspects the UI and WebContent processes, and verifies the rendered page.

WebCore and WebKit share the interpreter in `libJavaSwiftCore`. In a process without JavaScriptCore, native clients can execute Swift JavaScript, call the WebKit import-map and regular-expression APIs, search Inspector content, convert ECMAScript numeric strings, create host-class definitions and exchange UTF-16 strings and property-name lists. The shared library also supplies WebKit’s source identifiers, sanitized source URLs and code-block hashes. Swift serializes AVFoundation metadata cues directly into WebCore’s structured-clone format. WebKit’s manifest parser uses Swift to validate language tags and ICU to canonicalize them. It matched the pinned build on 38,285 language-tag inputs. Both engines share a single immutable table of well-known property keys. A native import-map client matched all 217 resolutions in the pinned Web Platform Tests. A separate comparison matched the original engine on 18,021 string-to-number conversions, including non-decimal integer rounding and overflow. On macOS, JavaSwiftCore also parses content-rule URL filters for WebCore’s network filter compiler and captures regular-expression matches for redirect substitutions. The content-rule fixture registers a real rule, loads the rewritten URL and checks the rendered page.

WebGPU uses a separate shared library for WTF and bmalloc. Its standalone test creates and releases a GPU instance without loading JavaScriptCore. Web Inspector’s JSON protocol objects, dispatchers, Cocoa remote inspection transport, agent registry, frontend initialization and command routing, target routing, console message buffering and script stack transport live in `libWebInspectorProtocol`. Swift supplies script URLs, lines, columns and function names to WebCore’s console. Its standalone test registers targets, exercises inspection policy, pauses and resumes a worker target and routes commands and events without loading JavaScriptCore. The original-engine Inspector control also opens Web Inspector, registers an extension and reads the live inspected document through the protocol.

On arm64 macOS, the Swift C API implements construction and type checks for undefined, null, booleans and numbers. Its number encodings matched JavaScriptCore across 131,085 cases. A native JSContext control consumed the Swift representations, including negative zero. WebContent applies the disabled-JIT launch configuration through `libWebKitProcessConfiguration`. Its standalone test checks the launch decision, option finalization and a late debugger request in a process without JavaScriptCore.

The native WKWebView test observed JavaScriptCore mapped in both the UI and WebContent processes. On arm64 macOS, both processes finished the Swift test without a main VM, interpreter opcode tables or a reservation for JavaScriptCore’s object-structure heap. The UI and network processes now skip engine startup in this profile. The UI test observed unfinalized JavaScriptCore options after browsing, and a native embedder control subsequently created a JSContext and evaluated a script. WebContent still initializes native engine options at launch. The Swift page completed without a JavaScriptCore executable allocator or an installed access-fault handler. The original-engine control with its JIT disabled still executed WebAssembly. In the original-engine control, WebContent initialized its interpreter, main VM, structure heap and executable allocator. GPU and Model services keep WebKit’s permanent prohibition on C++ VM creation and entry, including protection of the opcode pages, and skip the structure heap reservation. On arm64e, WebKit retains the original interpreter startup sequence for the hardened Mach exception handler. WebKit’s generated DOM wrappers, Web Inspector and parts of process configuration still reference JavaScriptCore.

The page checks use LLDB to count VM constructions on every thread in each new local WebContent process. They inspect WebCore’s main-VM pointer and watch image-load notifications from launch through completion to detect JavaScriptCore.framework. Use `--require-no-jsc-image` to make the mapped framework a test failure. Use `--behavior-only` to run the same page assertions on a host without debugger access. Script fixtures request a CSS image after checking their results. The application fixture also uses a native WebContent bundle to inspect the live main-VM pointer and loaded images after the scripts finish. On arm64 macOS it also reads the low-level interpreter’s initialization state in both processes and checks the structure heap reservation in each process and the WebContent executable allocator. It then takes a snapshot of the rendered page. These measurements run with `--behavior-only` as well. For the application fixture, combining it with `--require-no-jsc-image` checks the loaded images in both live processes without a debugger. The fixture covers document-start and document-end injection, named-world isolation, asynchronous settlement and rejection, cyclic return values, dates, UTF-16 strings, CSS matching and layout. The HTML and XHTML fixtures count C++ script-source objects while loading a blocking stylesheet, external JavaScript and a module. The HTML fixture also waits for the browser to prefetch a second document over loopback HTTPS. Both source fixtures rendered with zero C++ script-source constructions in Swift mode. The animation fixture waits for a CSS animation to finish and checks which engine queued its native microtask. The worker-error fixture checks uncaught exceptions, parse errors and the identity of a value thrown through nested `importScripts()` calls. The DOM fixture checks live layout, element identity and Web IDL receiver checks, and counts calls from Swift into WebCore. Its JavaScriptCore control expects zero Swift adapter calls and a main VM. The enum-options fixture exercises accepted and rejected Fetch and worker options in both engines. The import-map, HTML form and binary-body probes also count calls to WebKit’s native import-map, regular-expression and ArrayBuffer APIs. The regular-expression API uses the shared Swift engine. These can run independently of a VM. The linkage check follows MiniBrowser and its local WebKit XPC services, including WebContent, networking and GPU processes. It exits unsuccessfully while any of their local binaries links JavaScriptCore.framework.

~~~sh
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-swift-runtime
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-process-configuration
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page content-rule --behavior-only
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-webgpu
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-inspector-protocol
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-no-webkitlegacy
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --check-linkage
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page application --behavior-only --require-no-jsc-image
python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page static --require-no-jsc-image

for page in static application application-control script-messages script-messages-control inspector-syntax inspector-syntax-control webdriver webdriver-control webdriver-bidi webdriver-bidi-control webdriver-realms webdriver-realms-control heap heap-control manifest manifest-control memory-sampler memory-sampler-control inspector-control sources sources-control url-pattern url-pattern-control url-pattern-worker url-pattern-worker-control service-routes service-routes-control xml-sources xml-sources-control worker-errors worker-errors-control animation animation-control selectors selectors-control dom dom-control enum-options enum-options-control navigation navigation-result navigation-result-control trusted-navigation trusted-navigation-control form form-control modules import-map import-map-control fetch binary-body binary-body-control ports worker worker-fetch shared-worker service-worker paint-worklet audio-worklet control; do
    python3 Tools/check_minibrowser_vm.py --webkit "$webkit" --page "$page" || break
done
~~~

## Upstream compatibility

The full Test262 comparison requires Ruby and a WebKit checkout containing JSTests/test262 and Tools/Scripts. This command runs WebKit’s own driver against both engines and writes paired per-scenario verdicts, diagnostics and summary counts. Choose a fresh output directory for a new run.

~~~sh
swift build -c release
ruby Tools/compare_test262.rb \
    --webkit /path/to/WebKit \
    --swift-shell .build/release/swiftjs-jsc \
    --jsc /path/to/jsc \
    --watchdog-ms 0 --match-verdicts \
    --output .build/test262-comparison
~~~

For a local macOS WebKit build, pass its shell to `--jsc` and its framework directory to `--jsc-library-dir`. The launcher records the JavaScriptCore framework and executable hashes and checks the native JIT setting. When reusing results, the same options verify the reference identity.

The command above verifies that JSC disabled its JIT and selects the upstream Test262 default of no CPU deadline. Omitting `--watchdog-ms` selects the project’s ten-second CPU limit for both shells. On macOS the Swift watchdog measures the executing thread’s CPU time. The driver uses the unmodified Test262 harness, ignores upstream expectations and runs every mode in the import. The report checks the set of paths and modes and counts positive scripts separately from expected-error tests.

With `--match-verdicts`, exit status 0 means both engines received the same verdict on every scenario. Without it, exit status 0 requires both engines to pass every scenario. Exit status 1 identifies an unmet criterion, and status 2 indicates a runner error. The JSON report includes both criteria and the per-scenario file includes each engine’s first diagnostic. A passing negative test establishes that the harness accepted the exception class. Two failing verdicts can have different causes.

The pinned WebKit release is WebKit-7625.2.8.11.9. Results from the interpreter-profile stress suite include JavaScript, WebAssembly and JSC shell tests. The Swift shell requires the Test262 async harness to signal successful completion exactly once and fails pending or rejected tests that never signal success. Some upstream expected-failure cases accept any failing subprocess, including an unsupported shell mode. The report records both shell exit codes and compares the full captured output on paired passes. A test can print a failed assertion and still exit successfully. Output differences and plans without uniquely attributable output are counted separately. [Earlier standalone compatibility results](TestResults/WebKit-7625.2.8.11.9/standalone-coverage/summary.md) · [Previous paired results and stress profile](TestResults/WebKit-7625.2.8.11.9/engine-parity/summary.md)

The standalone shell supports `--useExplicitResourceManagement=1` for `using`, `await using`, disposable stacks, iterator disposal and suppressed errors. The `--useTemporal=1` option enables nanosecond-precision instants, ISO date arithmetic, time-zone transitions and calendar-relative duration comparison, totals and rounding. Non-ISO calendar operations still have gaps. The `--useShadowRealm=1` option enables isolated globals, callable wrappers and module export imports. Child realms inherit the selected language features. The experimental iterator methods use JSC’s `--useIteratorChunking=1`, `--useIteratorIncludes=1` and `--useIteratorJoin=1` switches. Child realms and test agents inherit these switches.

To compare an opt-in feature, add `--feature Temporal --test-only test/built-ins/Temporal` to the command above and choose a fresh output directory. The runner also accepts `--feature import-defer`, `--feature ShadowRealm`, `--feature explicit-resource-management` and repeated `--test-only` paths. Its JSON summary records the feature switches and watchdog applied to each launched shell. Use a separate output directory and `--watchdog-ms N` to reproduce a timeout with a different deadline.

Each new Test262 run records its executable hash, arguments, WebKit revision and result hash beside the upstream YAML. The comparison checks those records before reusing a run. Older YAML without a launch record is identified as such in the summary.

The test shell implements the observable no-JIT behavior of JSC’s optimization hints, tier queries, `testLoopCount`, `load`, `loadString` and nested microtask checkpoints. The paired stress runner uses the same no-JIT settings, upstream plans and ten-second wall-clock timeout on both engines. It seeds the Ruby driver so that WebKit selects the same randomized plan options for both shells. It preserves exit statuses, including timeouts accepted by upstream expectations. It needs the Ruby dependencies used by WebKit, a `timeout` or `gtimeout` executable, and the recorded driver adjustments for the standalone Swift shell. [Driver patch](TestResults/WebKit-7625.2.8.11.9/swift-profile.patch)

From JavaSwiftCore, apply the patch once to a fresh checkout of the pinned revision.

~~~sh
git -C /path/to/WebKit apply "$PWD/TestResults/WebKit-7625.2.8.11.9/swift-profile.patch"
~~~

Run the comparison against that patched checkout.

~~~sh
python3 Tools/compare_stress.py --webkit /path/to/WebKit \
    --swift-shell .build/release/swiftjs-jsc --jsc /path/to/jsc \
    --output .build/stress-comparison --jobs 8 --timeout 10
~~~

The ten-second wall-clock cap above is the project’s comparison setting. WebKit’s own driver starts with 120 seconds and scales its effective timeout with worker count. For a separate longer comparison, use `--timeout 120 --watchdog-ms 120000` and a fresh output directory. The Swift shell receives the elapsed-time allowance for agent waits and timers through `SWIFTJS_AGENT_WAIT_MS`. The launcher records both limits and each upstream plan can still supply its own CPU watchdog.

Add `--wasm-no-jit` to select WebKit’s separately scheduled WebAssembly interpreter tests. The upstream driver generates the `.wasm-no-jit` configurations when its full platform inventory is enabled. Both launchers still pass `--useJIT=false`.

The Swift interpreter executes WebAssembly modules in safe Swift. MiniBrowser uses WebCore’s process settings and the current document or worker content security policy to control compilation. The verification report includes the complete 1,079-configuration WebAssembly run, the TypedArray prototype suite, and both MiniBrowser controls. [Interpreter and browser verification](TestResults/WebKit-7625.2.8.11.9/runtime-verification/summary.md)

Add `--lockdown-only` to run every WebKit lockdown configuration on both shells. WebKit assigns different plan IDs to this filtered run, so use a fresh output directory and a native reference generated with the same option.

The comparison exits successfully only when both shells pass every scheduled configuration with the same exit status and identical captured output. The JSON report also gives the upstream verdict counts. Scripts that print dates, timings or machine-dependent values can pass their own assertions and still produce different bytes.

The stress runner inspects the native JSC executable for the same build marker that WebKit uses to select conditional tests. Both engines receive that selection. A stripped system shell can lack both marker symbols. In that case the driver logs the omission and the profile receipt records `undetermined`. To exercise the verified selection of a local macOS WebKit build, supply its `jsc` executable and `--jsc-library-dir /path/to/WebKitBuild/Release`. The receipt identifies the native feature probe, timeout settings and worker count.

## Implemented language features

- Functions, closures, arrow functions, defaults, destructuring and rest parameters, calls, constructors, mapped and unmapped arguments objects, direct and indirect eval, and dynamic function construction.
- Classes with base and derived constructors, public and private fields, methods and accessors, static initialization blocks, `super`, private brand checks, and `new.target`.
- Synchronous and asynchronous generators, yield delegation, custom iterators, iterator closing, `for await…of`, promises, async functions and FIFO promise jobs.
- Lexical bindings, function and var hoisting, sloppy-mode block functions, deletable eval bindings, shared script realms, blocks, branches, switch, loops, labelled break and continue, return, `with` environments, and exception handling including finally.
- UTF-16 strings and property names, Unicode identifiers, numeric separators and base prefixes, Number and BigInt arithmetic, tagged templates with cached frozen template objects, template substitution, short-circuit operators, logical assignment and optional chaining.
- Object literals, prototype lookup, getters and setters, property descriptors, symbol keys, object rest and spread, destructuring declarations and assignments, sparse arrays and callback-based array methods.
- RegExp literals and constructors, captures, backreferences, lookahead, lookbehind, scoped flags, match indices, Unicode properties, Unicode string sets, and the String matching, searching, replacement and split protocols. The Swift matcher works on UTF-16 and implements backtracking without native regex APIs.
- All twelve typed-array element kinds, ArrayBuffer, resizable buffers, shared buffers, DataView, endian-specific reads and writes, and Uint8Array hex and Base64 methods. Aliased views use a single Swift byte store. The worker-agent host on macOS 15 and newer uses synchronized Swift byte storage for cross-agent Atomics, blocking waits, notifications and asynchronous waiter jobs. Agents execute independently and can broadcast shared buffers. Earlier systems use the single-agent host.
- Module graphs with static imports, live bindings, re-exports, namespace objects, cycles, dynamic imports and top-level await. The shell also loads JSON modules with import attributes.
- Insertion-ordered Map and Set, weak collections, set algebra, grouping, and synchronous iterator helpers. Proxy and Reflect support property, enumeration, prototype and function traps.
- Date arithmetic, host time zones, JSON parsing and serialization with source-aware revivers, exact binary64 decimal formatting, UTF-16 text operations, and additional Array, Math and URI functions.
- Intl.Locale and locale canonicalization, Collator, DisplayNames, ListFormat, NumberFormat, PluralRules, RelativeTimeFormat, DateTimeFormat and Segmenter have partial implementations. Locale data comes from Unicode CLDR 48 and IANA tzdb 2025b. [Locale table generator](Tools/generate_locale_data.py) Duration formatting supports ISO strings, property bags, digital clocks and localized parts. Number formatting includes decimal-string rounding, compact notation and scientific and engineering exponents.

The Swift collector traces reachable objects and lexical environments, including suspended generators. Weak maps and weak sets release dead object keys. WeakRef keeps a dereferenced object alive until the end of the job, and FinalizationRegistry schedules cleanup through the shell task queue. Local symbols are retained conservatively. Remaining differences include language and Intl edge cases, long-running scripts, WebAssembly and WebKit host objects. The CLI reports recognized unsupported operations and resource limits separately. Unimplemented syntax can also produce a JavaScript exception.

## Differential results

The project-owned runner starts fresh processes for each script and verifies the reference shell’s effective useJIT option. Strings compare as UTF-16 units, numbers as binary64 bits with signed zero and a canonical NaN, and BigInts as signed decimal integers. Plain objects and arrays compare as graphs of ordered own data properties, preserving holes, aliases and cycles. Symbol comparisons preserve local identity, descriptions, registered keys and well-known names. The graph format includes Date time values, ordered Map and Set entries, RegExp source, flags and lastIndex, backing bytes, buffer identity, and view offsets and lengths. Returning and throwing a value are distinct outcomes.

The comparison checks exception class and serialized own data, including the message, whenever the Swift result contains the thrown value. A result containing only an exception class is compared by class. The wire format omits diagnostic stacks and source locations. Some returned values, including user functions and objects with accessor properties, exceed that format. A serialization failure, process failure, mismatch, unsupported feature or timeout fails the case.

## Memory safety and execution limits

Every Swift target enables strict memory safety and treats warnings as errors. The audit checks the resolved SwiftPM configuration and scans project Swift sources for safety escape hatches, unreviewed imports and native source files. The interpreter uses the Swift standard library. Its audited Foundation imports provide scalar math, clocks, time zones, Unicode text services and localized formatting in `NumberMath.swift`, `DateHost.swift`, `LunarCalendar.swift`, `HostText.swift` and `HostNumber.swift`. The macOS document bridge uses Foundation for Objective-C interoperability with WebCore. The standalone hosts use Foundation for file and JSON I/O and dedicated threads with 32 MiB stacks for the shells and their worker agents. The agent host uses Dispatch semaphores for waits and Synchronization.Mutex for shared buffer access. The toolchain, Swift runtime, standard library and underlying platform services are trusted dependencies.

~~~sh
python3 Tools/check_safety.py
swift test
swift test -c release
python3 -m unittest discover -s Tests/Runner
python3 Tools/compare.py
~~~

The parser emits bytecode, and the VM keeps its own guest call frames. Realms on one agent share an indexed object heap. Lexical scopes are reclaimed when their final handle is released. Closures, suspended generators and module imports retain the scopes they need. Sweeping releases unreachable objects and empty heap pages while preserving live object identities. Collection is conservative while Swift closures, pending jobs or nested host calls hold guest values.

The library accepts sources up to 512 KiB, bounds its recursive parser at 16 nesting steps, and enforces a two-million-instruction budget per script. The standalone hosts permit 128 nesting steps. The upstream test shell accepts script files up to 8 MiB and data reads up to 32 MiB. It allows up to 32 × 1,048,576 UTF-16 units for string concatenation, padding, repetition and nested eval input, and checks a ten-second watchdog. Agent groups allow up to 32 running workers. Ordinary ArrayBuffers support logical lengths up to 4 GiB. They use zero-filled storage backed on demand in 4 KiB pages. Each agent has a 32 MiB budget for allocated backing storage and reclaims unreachable buffers during collection. Shared buffers allocate their backing storage eagerly and can hold up to 1 MiB in the library or 32 MiB in the shell. Operations that materialize an ordinary buffer as a contiguous byte array also have a 32 MiB limit. The RegExp VM bounds its work and backtracking. Scripts exceeding host limits can still diverge from JSC. Production browser integration remains open.

The checked-in regular-expression Unicode tables are generated from the Unicode 17.0.0 UCD archive and the matching emoji sequence files. The generator takes local copies of those files and the Unicode license. The release interpreter reads its tables directly from Swift constants. [Table generator](Tools/generate_regex_unicode.py) · [Unicode character database](https://www.unicode.org/Public/17.0.0/ucd/UCD.zip) · [Emoji sequences](https://www.unicode.org/Public/17.0.0/emoji/emoji-sequences.txt) · [Emoji ZWJ sequences](https://www.unicode.org/Public/17.0.0/emoji/emoji-zwj-sequences.txt)
