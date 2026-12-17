# Snappy literal direct write

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. This report measures a Swag-only optimization in Snappy literal emission.

`writeLiterals` previously appended the tag, each length byte, and the payload through separate
`Array.add` calls. It now computes the encoded span, grows the destination once, writes the tag and
length bytes directly into the reserved storage, copies the literal payload once, and advances the
array count once. The Snappy wire format and API are unchanged.

## Validation

The focused `lzblocks.swg` suite passed with 1/1 test using the freshly rebuilt Release compiler.
For all 12 Silesia inputs and all three Snappy presets, baseline and candidate encoded bytes were
identical, and both implementations decoded back to the source bytes exactly.

## Measurements

Both runners are Release builds using compiler 0.1.1186. The baseline uses the unchanged Snappy
implementation from before this optimization. We ran seven randomized paired trials over 12 Silesia
inputs and the `snappy`, `snappy-fast`, and `snappy-fastest` presets. Each timed invocation encoded
each input three times. The confidence interval is a percentile bootstrap over the seven paired
trial speedups (20,000 resamples).

| Preset | Baseline throughput | Candidate throughput | Paired speedup (95% CI) |
| --- | ---: | ---: | ---: |
| Snappy | 448.5 MiB/s | 466.4 MiB/s | +4.12% [+0.28%, +7.55%] |
| Snappy Fast | 499.5 MiB/s | 517.7 MiB/s | +3.72% [+1.77%, +5.99%] |
| Snappy Fastest | 997.5 MiB/s | 1006.4 MiB/s | +0.94% [-0.92%, +2.63%] |
| All presets, aggregate | 572.9 MiB/s | 591.6 MiB/s | +3.31% [+1.35%, +5.27%] |

Fastest shows no statistically clear gain on its own; its interval includes zero. The combined result
is positive, and the focused correctness checks show no format change.
