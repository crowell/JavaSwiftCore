# Full Test262 comparison against pinned JSC

Each profile ran all 102,362 scenarios from 53,293 files on Swift executable `796e1b394247c3c935b991bc03d5514bc3efc190f32c5943a1b5fac675f19b4c` and the no-JIT JSC built from WebKit-7625.2.8.11.9. The proposal profiles enable Temporal, ShadowRealm and explicit resource management. The third profile also enables deferred imports. Each subdirectory contains every paired scenario and its verdict.

| Profile | Both passed | Only JSC passed | Only Swift passed | Both failed |
| --- | ---: | ---: | ---: | ---: |
| [pinned-test262](pinned-test262/test262-summary.json) | 86,964 | 0 | 70 | 15,328 |
| [pinned-proposals](pinned-proposals/test262-summary.json) | 99,866 | 0 | 1,000 | 1,496 |
| [pinned-proposals-with-defer](pinned-proposals-with-defer/test262-summary.json) | 100,074 | 0 | 1,000 | 1,288 |

## Full stress suite

The full pinned no-JIT stress run completed all 25,072 configurations with a ten-second deadline per process. Both engines passed 21,013, only JSC passed 3,938, only Swift passed 12, and both failed 109. Paired passes with identical exit and output totaled 20,822. [Totals](stress/stress-comparison.json) · [Every configuration](stress/stress-comparison.tsv.gz)
