# Module graphs, parser errors, WebAssembly references and date intervals

The Swift debugger build and pinned JavaScriptCore ran every comparison here with the JIT disabled. Both returned the same exit status and output. The three graphs each contain 256 modules, including re-exports and top-level await. The cyclic graph also checks that every module executes once in dependency order. [Cycle](cycle-test.json) · [Star re-exports](chain-test.json) · [Named re-exports](alias-test.json)

All 125 parser checks agreed on the error message and line number. All 43 repeated import and linking observations agreed, including the identity of rejected error objects. [Module grammar](modules-syntax-error.json) · [Binding names](modules-syntax-error-with-names.json) · [Import and export failures](check.json) · [Repeated imports](repeat.json)

The engines agreed on 181 WebAssembly function-reference observations and 112 reference cast and test observations. [Function references](cases.json) · [Cast results](casts.json)

The engines agreed on all 82 Japanese calendar interval-part arrays, including the labels for start, end and shared fields. All 340 hour-format checks agreed. [Date ranges](ranges.json) · [Hour widths and cycles](hours.json)

All 3,074 focused Test262 verdicts agreed across module syntax, dynamic imports, lexical declarations and date ranges. Both engines passed 2,891 scenarios and failed 183. [Test262 counts and engine provenance](focused-test262/test262-summary.json) · [Per-scenario results](focused-test262/test262-cases.jsonl.gz)
