# Swift interpreter and JIT-disabled JavaScriptCore

Both engines passed 86,964 of 102,362 scenarios in all 53,293 Test262 files with default proposal settings and a ten-second CPU watchdog. Swift alone passed 40, JSC alone passed zero and both failed 15,358. [Full comparison](test262/test262-summary.json) · [Every scenario](test262/test262-cases.jsonl.gz)

The ten-second lockdown comparison covered all 4,847 configurations. Both engines passed 4,352, JSC alone passed 477, Swift alone passed one and both failed 17. [Lockdown comparison](lockdown/stress-comparison.json) · [Every configuration](lockdown/stress-comparison.tsv.gz)
