# Zstandard owned decode reservation

Date: 2026-12-05. When a Zstandard frame declares its decoded size, Swag now reserves output
capacity before decoding frames larger than one 128 KiB block and no larger than 2 MiB. The bound
keeps eager allocation bounded for untrusted frame headers; larger frames keep the existing growth
path. Caller-provided output buffers already have their capacity and are unaffected.

The Swag benchmark runner's `decode-owned` operation measures APIs that allocate their output.
`decode` continues to measure decoding into a caller-provided buffer. Both revisions and the
benchmark runner were built in Release with the same Swag compiler. The timings below are the
median of five interleaved runs; each timed run decoded 1 GiB of output except the Dickens-prefix
check, which decoded 512 MiB. The same packed frames were used for each before/after pair.

## Measurements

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
