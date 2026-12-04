# Standalone Swift release checks

The executable SHA-256 is `a8e9e4e9836ac8666b1e5229d878d5972951e3135740228e45052b2e23f1a915`. The pinned native reference is WebKit-7625.2.8.11.9 with JIT disabled. Full upstream profile reports are written to their own directories when both engines finish.

All 65 Swift unit tests and the Swift safety audit passed. Both native shells and Swift agreed on 917 division observations, 70 BigInt size-boundary checks and 86 parser observations. Of 266 numeric conversion observations, 265 matched. JSC converts a lone plus sign to zero while this executable threw SyntaxError. The workspace parser subsequently adopted JSC’s order for trimming whitespace and handling a sign. [Division results](arithmetic-and-grammar/division-comparison.json) · [Conversions](arithmetic-and-grammar/digits-comparison.json) · [Size boundaries](arithmetic-and-grammar/limits-comparison.json) · [Parser results](arithmetic-and-grammar/more-comparison.json) · [Swift unit tests](arithmetic-and-grammar/unit.log) · [Safety check](arithmetic-and-grammar/safety.log)

The unmodified upstream lockdown configurations for optional catch binding, invalid enumeration targets, trailing commas in patterns, trailing commas in parameters and generator syntax all passed on both this executable and the installed JSC control. [Configuration exits and output](arithmetic-and-grammar/grammar-plans.json)

## Full lockdown profile

At 10 seconds per configuration, both engines passed 4,295 of 4,847. Only pinned JSC passed 534, Swift alone passed one, and both failed 17. Of the paired passes, 4,294 had identical exits and output. [Totals](lockdown/stress-comparison.json) · [Every configuration](lockdown/stress-comparison.tsv.gz)
