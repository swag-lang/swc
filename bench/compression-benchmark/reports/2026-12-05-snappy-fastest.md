# Snappy `Fastest` evaluation

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. The implementation and generated API page are on `master`.

## Swag implementation

`Snappy.compressFastest` is an opt-in raw-block preset. It shares the 8 KiB fallback and
no-repeat literal path with `Snappy.compressFast`, then uses a sparser matcher
(`LzBlockMatchFinder!{32, true, 16384, 3}`). Existing `compressFast` behavior is preserved.
The encoder and decoder are implemented in Swag; native Snappy was used only as a comparison
and an independent block decoder.

## Measurements

Silesia throughput is weighted over the corpus. Each input used seven interleaved timing trials
with at least three 64 MiB input batches per file. Every produced block round-tripped through the
Swag decoder, and Snappy blocks were also decoded by the native comparator.

| Encoder | Silesia throughput | Packed ratio |
| --- | ---: | ---: |
| Swag `Snappy.compressFast` | 501.2 MiB/s | 48.40% |
| Swag `Snappy.compressFastest` | 592.6 MiB/s | 52.60% |
| Native Snappy comparator | 716.5 MiB/s | 47.93% |

On Silesia, `Fastest` is 18.2% faster than `Fast`, with a 4.20 percentage-point increase in
packed ratio.

On Canterbury, `compressFastest` measured 357.9 MiB/s versus 335.3 MiB/s for `compressFast`
(+6.7%). The packed ratio rose from 50.30% to 53.54%. This uses 44 files, five interleaved trials,
and about 2 MiB of timed input per file (at least one encode); every block decoded byte-for-byte.
The native comparison on that small-file corpus is omitted because per-call FFI overhead dominated
its timings. Overall, `Fastest` trades compression ratio for encoding throughput and remains
slower and less compact than the native comparator on Silesia.

A separate synthetic check confirmed the 8 KiB fallback boundary on incompressible inputs. Seven
interleaved trials encoded 1 GiB per implementation and size; the median rates were:

| Input | Previous 16 KiB fallback | Shipped 8 KiB fallback | Native comparator | Packed ratio |
| --- | ---: | ---: | ---: | ---: |
| Random, 12 KiB | 6,858 MiB/s | 13,581 MiB/s | 10,056 MiB/s | 100.041% for all three |
| Random, 16 KiB | 8,184 MiB/s | 17,662 MiB/s | 12,946 MiB/s | 100.037% for all three |

These short, repeated in-memory inputs isolate the preset overhead and do not predict large-file
throughput.

A later allocation probe reserved the literal block's maximum output before writing its preamble,
avoiding the small-to-large array reallocation on this path. Seven interleaved trials processed
1 GiB per implementation and input; the Snappy output was byte-identical before and after the
change:

| Random input | Before | With reservation | Change |
| --- | ---: | ---: | ---: |
| 12 KiB | 13,621.6 MiB/s | 14,395.7 MiB/s | +5.7% |
| 16 KiB | 17,585.3 MiB/s | 18,367.8 MiB/s | +4.4% |
| 1 MiB | 49,486.6 MiB/s | 50,634.3 MiB/s | +2.3% |

This microbenchmark isolates repeated in-memory encoding; the Silesia and Canterbury corpus
figures above were remeasured after this allocation-only change.

Swag decoder throughput on Silesia outputs was 1,724.8 MiB/s for `Fast` blocks and 1,896.8 MiB/s
for `Fastest` blocks. The native decoder measured 1,206.6 and 1,358.9 MiB/s on those same blocks.

## Rejected probes

- 8 KiB and 32 KiB match tables gave no stable throughput benefit; smaller tables reduced the
  packed ratio.
- A 64 KiB table improved Silesia ratio but slowed periodic inputs.
- `SkipShift=2` was 17.1% faster than the selected `SkipShift=3` preset, but increased the packed
  ratio from 52.60% to 58.46%.
- Half-size repeated-word sampling showed no stable aggregate speedup. Reducing the shared sparse
  sampler to 64 samples missed repeats in `webster`.
- A bulk short-copy decoder path round-tripped correctly but reduced weighted decode throughput
  by about 1.2%.

## Validation

Release `compress/lzblocks.swg` passed 12/12 focused cases, including Fastest round trips,
size boundaries, and match patterns. The generated `std.core.html` page contains the public API;
its audit found no duplicate IDs, unresolved references, or broken links. Formatter and
`git diff --check` passed.
