# Module, array and Intl checks

The unmodified four-million-iteration module `modules/module-assert-access-namespace.js` completed in 53.887 seconds on Swift and 1.802 seconds on the installed no-JIT JSC. Both returned exit 0 with empty output under the same 120-second deadline. Swift previously timed out on this module. [Timing and exits](module-120s.json) · [Array mutation and accessor comparisons](counted-comparison.json)

Of nine upstream lockdown cases rerun against installed JSC, both engines passed eight. The Japanese date-interval part source still differed. [Per-configuration exits and diagnostics](ordinary.json)

A separate comparison against pinned no-JIT JSC matched all 525 currency formatting observations, 331 of 340 hour formatting observations, and 378 of 396 segmentation observations. Each observation includes the formatted string or segments and their corresponding parts. [Currency](currencies.json) · [Hour widths](hours.json) · [Segmentation](segments.json)

An independent rerun of the unchanged module with the pinned JSC build and a 120-second deadline passed in both engines. Swift took 69.94 seconds and JSC took 1.564 seconds. Both exited successfully with empty output. [Paired run](pinned-module-120s.json)
