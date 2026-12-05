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

JavaSwiftCore (`c7b1632`) and JIT-disabled JavaScriptCore on an Apple M5 Pro. Each bar shows the median of three runs of 120 iterations.

<img src="docs/images/jetstream-time.svg" width="352" alt="Wall time in seconds, Swift versus JSC. Base64, 5.90 versus 4.16. SHA-1, 17.05 versus 9.20."> <img src="docs/images/jetstream-memory.svg" width="352" alt="Peak resident memory in MiB, Swift versus JSC. Base64, 39.7 versus 274.2. SHA-1, 45.1 versus 43.5.">

[Raw benchmark results](TestResults/benchmarks/jetstream-2.2-apple-m5-pro-base64-sha1.json)
