# Standalone JavaScript interpreter

This build passed all 74 Swift tests and the strict Swift safety check. In a focused comparison of 60 unmodified WebKit lockdown configurations exercising host properties and shell intrinsics, both engines passed 57 with identical output. The differences involved array push, private names during destructuring and typed array builtin names. The additional four fixture programs matched exit status and output, including all 683 time-zone region queries and 30 locale observations. [WebKit and fixture outcomes](focused/differential.json) · [Swift tests](focused/unit.log) · [Strict safety check](focused/safety.log) · [Executable](binary.sha256) · [Swift source hashes](sources.sha256)

The full 10-second lockdown comparison covered all 4,847 configurations. Both engines passed 4,403, JSC alone passed 430, and both failed 14. The exit status and output matched in 4,402 of the paired passes. [Totals](lockdown/stress-comparison.json) · [All configurations](lockdown/stress-comparison.tsv.gz)

The complete default-feature Test262 run covered 102,362 scenarios in 53,293 files at ten seconds of CPU per scenario. Both engines passed 86,964, Swift alone passed 64, JSC alone passed zero and both failed 15,334. [Full Test262 counts](test262/test262-summary.json) · [Every scenario](test262/test262-cases.jsonl.gz)

With 120 seconds per configuration, both engines passed 4,555 out of 4,847 lockdown configurations and JSC alone passed 292. The Swift launcher reached its wall-clock limit on 83 of them. [Lockdown counts](lockdown-120s/stress-comparison.json) · [Process exits and output comparisons](lockdown-120s/stress-comparison.tsv.gz)
