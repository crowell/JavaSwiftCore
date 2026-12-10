<img src="docs/images/interpreter.svg" align="right" width="96" alt="">

# JavaSwiftCore

A standalone JavaScript interpreter written in memory-safe Swift. It runs without a JIT and targets compatibility with WebKit’s JavaScriptCore. [Compatibility results](TestResults/WebKit-7625.2.8.11.9/standalone-runs/ac64cff35acf/summary.md)

## Build

From the checkout, build with Swift 6.2 or later. The package targets macOS 11 or later.

```sh
swift build -c release
```

Run the tests with `swift test`.

## Run

Start the interactive shell and enter a JavaScript expression.

```console
$ .build/release/swiftjs-jsc
>>> [1, 2, 3].map(x => x * 2)
[2,4,6]
>>> quit()
```

Run a one-liner or a script file from the terminal.

```sh
.build/release/swiftjs-jsc -e 'print(6 * 7)'
.build/release/swiftjs-jsc script.js
```

Use `.build/release/swiftjs` when you want the result as JSON.

<details>
<summary>Build and run the experimental WebKit MiniBrowser</summary>

Point `webkit` at a checkout of WebKit tag `WebKit-7625.2.8.11.9`. From the JavaSwiftCore directory, prepare WebKit, build MiniBrowser, and launch the browser smoke test.

```sh
webkit=/absolute/path/to/WebKit
python3 Tools/prepare_minibrowser.py --webkit "$webkit"
"$webkit/Tools/Scripts/build-webkit" --release --only="Everything up to MiniBrowser" --architecture="$(uname -m)" WK_MINIBROWSER_WK2_ONLY=YES
python3 Tools/test_minibrowser.py --webkit "$webkit"
```

</details>

## JetStream 2.2

These graphs track the 62 shell workloads at their upstream iteration counts on an Apple M5 Pro with JSC's JIT disabled. Coverage counts each workload once across the tested Swift revisions. We compare three interleaved fresh-process runs per engine against the 1.25× target. The graphs include follow-up measurements for both inspector code-load workloads alongside the original 48 Swift timeouts.

[Air callback measurements](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-timeout-workloads.md#optimization-in-this-snapshot) show a 3.0% wall-time reduction from 24.704 to 23.972 seconds. Median peak RSS went from 86.3 to 87.5 MiB. Air still took 13.26× JSC’s time. Across the 48 original timeouts, 4 workloads have met the 1.25× target, 13 measured above it and 31 await a complete comparison. The [previous six-workload run](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-timeout-workloads.md#regexp-execution-at-39d6487d5ca0) includes FlightPlanner and Basic.

![JetStream workload coverage. Each named workload shows whether it scored and, where measured, whether it met the time target.](docs/images/jetstream-shell-coverage.svg)

![Wall time in seconds and peak RSS in MiB for each scored Swift workload and JIT-disabled JSC. The first group shows three-run medians and the second shows single runs.](docs/images/jetstream-shell-measurements.svg)

Development runs shared the machine with other work. A paused run contributes peak RSS only. [Exact measurements, run methods, and Swift revisions](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-measurements.md)

<details>
<summary>Reproduce the three-run measurements</summary>

On an idle Mac, build the release shell and run the verifier with a clean JetStream checkout at `332d8ee1e4d5c40d9492c56f6865e64a9525ee9f`. Set `suite` to the checkout path. Close profilers and stop other benchmarks during the run.

```sh
swift build -c release
python3 Tools/verify_jetstream_timeouts.py \
  --inventory TestResults/benchmarks/jetstream-2.2-apple-m5-pro-c7b1632.json \
  --suite "$suite" --swift-shell .build/release/swiftjs-jsc \
  --revision "$(git rev-parse HEAD)" --output .build/jetstream-timeout-verification
```

The verifier selects the original 48 Swift timeouts. Use `--test Air` to select one, or repeat `--test` for several. It starts a fresh process for every trial, alternates the engines, extends the deadline after a timeout, and writes scores, wall times and peak RSS to `report.json` in the output directory. Exit status 0 means every selected workload scored and its Swift/JSC median time ratio was at most 1.25.

For a before-and-after comparison, also pass `--baseline-shell` and `--baseline-revision`. Each round then includes the baseline release, the candidate release, and JIT-disabled JSC. The report includes both Swift/JSC ratios and the baseline-to-candidate speedup.

Both inspector workloads completed in the original inventory, so the timeout verifier skips them. To measure them separately, run the isolated shell benchmark three times and take the median wall time and median peak RSS for each engine and workload. Check that all processes completed with valid scores.

```sh
for round in 1 2 3; do
  python3 Tools/benchmark_jetstream.py --suite "$suite" --swift-shell .build/release/swiftjs-jsc \
    --isolated --test multi-inspector-code-load --test first-inspector-code-load \
    --timeout 14400 --output ".build/inspector-$round"
done
```

</details>

<details>
<summary>Original 90-second inventory at `c7b1632`</summary>

With a 90-second deadline per process, JavaSwiftCore `c7b1632` completed **10 of 62** shell workloads on the Apple M5 Pro. JIT-disabled JSC completed **59 of 62**, including all 10 that completed on Swift.

![One square per workload, grouped by benchmark family. JavaSwiftCore completed 10 of 62. JIT-disabled JSC completed 59 of 62.](docs/images/jetstream-coverage-c7b1632.svg)

[Time, peak memory, and outcomes for all 62 workloads](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-c7b1632.md) · [Raw results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-c7b1632.json)

</details>

<details>
<summary>Repeated Base64 and SHA-1 measurements</summary>

JavaSwiftCore (`c7b1632`) and JIT-disabled JavaScriptCore on an Apple M5 Pro. Each bar shows the median of three runs of 120 iterations.

<img src="docs/images/jetstream-time.svg" width="352" alt="Wall time in seconds, Swift versus JSC. Base64, 5.90 versus 4.16. SHA-1, 17.05 versus 9.20."> <img src="docs/images/jetstream-memory.svg" width="352" alt="Peak resident memory in MiB, Swift versus JSC. Base64, 39.7 versus 274.2. SHA-1, 45.1 versus 43.5.">

[Raw benchmark results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-base64-sha1.json)

</details>
