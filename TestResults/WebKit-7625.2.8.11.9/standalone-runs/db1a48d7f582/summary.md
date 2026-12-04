# Module graph release

Pinned JavaScriptCore and Swift ran all 4,847 lockdown configurations with a 120-second deadline each. Both passed 4,466. JSC alone passed 379, Swift alone passed one, and both failed one. Of the JSC-only passes, 93 Swift runs timed out. Both engines passed with the same exit and output in 4,465 configurations. [Counts](lockdown-120s/stress-comparison.json) · [Per-configuration results](lockdown-120s/stress-comparison.tsv.gz) · [Swift diagnostics](lockdown-120s/stress-cases.tsv.gz)

On default Test262, both engines passed 86,962 scenarios, JSC alone passed two, Swift alone passed 68, and both failed 15,330. Both JSC-only passes exercised calendar display names. [Full counts and launcher provenance](test262/test262-summary.json) · [All scenarios](test262/test262-cases.jsonl.gz)

All 70 Swift tests and the strict source safety audit passed on this source snapshot. [Swift tests](unit.log) · [Safety audit](safety.log) · [Source hashes](sources.sha256)
