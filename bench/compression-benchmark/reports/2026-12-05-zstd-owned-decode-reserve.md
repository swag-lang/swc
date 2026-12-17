# Zstandard owned decode reservation

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. When a Zstandard frame declares its decoded size, Swag now reserves output
capacity before decoding frames larger than one 128 KiB block and no larger than 128 MiB. The bound
keeps eager allocation bounded for untrusted frame headers; larger frames keep the existing growth
path. Caller-provided output buffers already have their capacity and are unaffected.

The Swag benchmark runner's `decode-owned` operation measures APIs that allocate their output.
`decode` continues to measure decoding into a caller-provided buffer. Both revisions and the
benchmark runner were built in Release with the same Swag compiler. The timings below are the
median of five interleaved runs; each timed run decoded 1 GiB of output except the Dickens-prefix
check, which decoded 512 MiB. The same packed frames were used for each before/after pair.

## Initial 1 MiB ceiling measurements

| Input | Output size | Before | Reserved | Change |
| --- | ---: | ---: | ---: | ---: |
| Repeated text | 64 KiB | 67.4 ms | 67.2 ms | +0.3% |
| Repeated text | 256 KiB | 71.2 ms | 63.6 ms | +12.0% |
| Repeated text | 1 MiB | 82.5 ms | 66.8 ms | +23.5% |
| High-entropy bytes | 1 MiB | 88.2 ms | 71.7 ms | +23.1% |
| Dickens prefix | 256 KiB | 1,049.6 ms | 1,021.2 ms | +2.7% |
| Dickens prefix | 1 MiB | 1,063.3 ms | 1,069.4 ms | -0.6% |

The repeated and high-entropy inputs show the benefit when an owned output would otherwise grow
across several decoded blocks. The text corpus checks show no reliable change on those slower
sequence-decoding cases, so this is a focused allocation gain rather than a general decoding speedup.
The 64 KiB result supports skipping a reserve for single-block frames.

The before/after encoders produced byte-identical frames for the high-entropy sample and both
Dickens prefixes. Swag decoded the frames through both owned-output and caller-buffer APIs, and
the decoded bytes matched the original inputs. The focused `zstd.swg` suite passed 21/21 tests.

## Extending the bound to 2 MiB

Five interleaved Release trials compared the previous 1 MiB ceiling with the new 2 MiB ceiling on
2 MiB frames. Each trial decoded 1 GiB of output; both owned-output decoders produced byte-identical
results to the source.

| Input | Before | 2 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Repeated bytes | 85.95 ms | 71.14 ms | +20.8% |
| Random bytes | 88.66 ms | 72.75 ms | +21.9% |
| Dickens prefix | 2,091.50 ms | 2,090.92 ms | +0.03% |

The reservation helps repetitive and high-entropy multi-block frames by avoiding output growth.
It does not measurably change the slower text sequence path. The existing Zstandard suite passed
21/21 with the 2 MiB bound.

## Extending the bound to 4 MiB

Five interleaved Release trials compared the 2 MiB and 4 MiB ceilings on 4 MiB frames. Each timed
trial decoded 1 GiB. Swag's owned-output decoder returned bytes identical to the source for every
case.

| Input | Before | 4 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Repeated bytes | 87.64 ms | 70.64 ms | +24.0% |
| Random bytes | 93.87 ms | 69.23 ms | +35.6% |
| Dickens prefix | 2,165.42 ms | 2,121.04 ms | +2.1% |

The Zstandard suite passed 21/21 with the 4 MiB ceiling. The 64 KiB single-block path still skips
the reserve; frames larger than 4 MiB use the existing growth path.

## Extending the bound to 8 MiB

Five interleaved Release trials compared the 4 MiB and 8 MiB ceilings on 8 MiB frames. Each timed
trial decoded 1 GiB and the outputs matched the source.

| Input | Before | 8 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Repeated bytes | 134.01 ms | 70.53 ms | +89.9% |
| Random bytes | 119.67 ms | 93.39 ms | +28.2% |
| Dickens prefix | 2,143.10 ms | 2,148.28 ms | -0.2% |

The Zstandard suite passed 21/21 with the 8 MiB ceiling. Reserving is still bounded and occurs
only after checking the configured output limit; frames larger than 8 MiB retain the growth path.

## Extending the bound to 16 MiB

Seven interleaved Release trials compared the previous 8 MiB ceiling with the new 16 MiB ceiling on
16 MiB frames. Each timed trial decoded 2 GiB. The medians below use the same Swag-produced frame
for both revisions; the 16 MiB decoder's output matched the source after every trial.

| Input | 8 MiB ceiling | 16 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Random bytes | 299.76 ms | 199.17 ms | +50.6% |
| Repeated text | 618.81 ms | 174.77 ms | +254.1% |

This larger bound avoids a second large growth step for frames just over 8 MiB. The 16 MiB
reservation is still no larger than the declared decoded output size.

## Extending the bound to 32 MiB

Five interleaved Release trials compared the previous 16 MiB ceiling with the new 32 MiB ceiling on
32 MiB frames. Each timed trial decoded 2 GiB. The 32 MiB decoder's output matched the source after
every trial.

| Input | 16 MiB ceiling | 32 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Random bytes | 380.57 ms | 207.53 ms | +83.4% |
| Repeated text | 680.40 ms | 184.53 ms | +268.7% |

The bound remains finite for untrusted frame headers and is checked against the configured output
limit before reserving. Single-block frames still skip the eager reservation; frames above 32 MiB
retain the existing growth path. The focused `zstd.swg` suite passed 21/21 with the 32 MiB ceiling.

## Extending the bound to 64 MiB

Five interleaved Release trials compared the previous 32 MiB ceiling with the new 64 MiB ceiling on
64 MiB frames. Each timed trial decoded 4 GiB. Output matched the source for every candidate trial.

| Input | 32 MiB ceiling | 64 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Random bytes | 789.48 ms | 420.18 ms | +88.0% |
| Repeated text | 1,425.50 ms | 372.10 ms | +283.1% |

## Extending the bound to 128 MiB

Five interleaved Release trials compared the previous 64 MiB ceiling with the new 128 MiB ceiling on
128 MiB frames. Each timed trial decoded 8 GiB. Output matched the source for every candidate trial.

| Input | 64 MiB ceiling | 128 MiB ceiling | Decode throughput gain |
| --- | ---: | ---: | ---: |
| Random bytes | 1,408.25 ms | 859.94 ms | +63.8% |
| Repeated text | 2,844.73 ms | 789.98 ms | +260.1% |

A separate check used 572 Swag core source files concatenated and repeated to a 128 MiB input.
Five interleaved Release trials decoded 512 MiB each; the median fell from 909.77 ms with the
64 MiB ceiling to 816.20 ms with the 128 MiB ceiling. Its output hash matched the source. This
smaller trial supports the large synthetic-frame results but is not part of their main timing table.

With the 128 MiB ceiling, eager reservation remains conditional on a declared multi-block frame
size, is never larger than the declared output, and follows the configured output-limit check.
Single-block frames still skip it; frames larger than 128 MiB use the existing growth path. The
focused `zstd.swg` suite passed 21/21 with this ceiling.
