# LZ4 Frame owned decode reserve

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. This report measures Swag's LZ4 Frame decoder before and after a bounded
preallocation on the owned-output path.

The frame header supplies the decoded content size. After validating that size against the caller's
output limit, the owned decoder now reserves the complete size once for multi-block frames up to
128 MiB. This avoids repeated array growth and copying as decoded blocks are appended. Caller-buffer
decoding is unchanged.

## Measurements

Both runners were built in Release with the same Swag compiler (0.1.1186). Silesia contains 12 inputs
and 210,806,959 source bytes. We used 12 randomized, interleaved trials with six timed rounds per
process. Synthetic repeated and random inputs were 1, 16, and 64 MiB. Baseline and candidate output
bytes matched exactly in all checks.

| Workload and API | Aggregate change | Paired mean change (95% CI) |
| --- | ---: | ---: |
| Silesia, owned decode | +46.06% | +45.93% [+34.68%, +57.18%] |
| Synthetic, owned decode | +47.57% | +47.69% [+35.20%, +60.18%] |
| Silesia, caller-buffer control | +1.18% | [-1.52%, +4.02%] |
| Synthetic, caller-buffer control | -0.47% | [-2.38%, +1.56%] |

Owned-decode gains ranged from +11.4% to +71.7% across the 12 Silesia files. The caller-buffer
control showed no measurable change, as expected because that path already writes into reserved
caller memory. The frame bytes and compression settings did not change.
