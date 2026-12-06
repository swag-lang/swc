# Zstandard sequence fast paths

Date: 2026-12-06. These changes reduce repeated work inside Swag's Zstandard encoder and decoder.
They do not change compression presets, frame format, or encoded output. The implementation remains
in Swag and adds no external codec dependency.

## Medium literal runs during decode

The sequence decoder now copies 17–32 literal bytes with two unaligned 16-byte SIMD loads and
stores when the source has 32 readable bytes and the following match covers any store tail. The
existing scalar/runtime copy path handles every other case. This replaces a generic `memcpy` call
for a bounded length range without changing the decoded bytes.

The test decoded the same Swag `zstd-fast` frames for all 12 Silesia files (210,806,959 source
bytes). Both builds used Release caller-buffer decoding; each of five interleaved trials decoded
each frame three times. Rates are aggregate output bytes divided by summed in-memory time.

| Build | Decode rate |
| --- | ---: |
| Baseline | 785.2 MiB/s |
| SIMD literal-copy path | 816.5 MiB/s |

The aggregate gain is 3.98%. All twelve decoded outputs matched their sources by SHA-256. The
per-file median changes were positive across the corpus:

| Input | Decode speed change |
| --- | ---: |
| Dickens | +2.73% |
| Mozilla | +5.37% |
| Mr | +1.74% |
| NCI | +4.72% |
| Ooffice | +4.13% |
| OSDB | +3.67% |
| Reymont | +2.18% |
| Samba | +2.89% |
| Sao | +2.48% |
| Webster | +5.24% |
| X-Ray | +2.38% |
| XML | +5.24% |

## Reuse adaptive encoder symbols

Adaptive sequence encoding now stores each literal, offset, and match symbol during the frequency
pass, then reuses those three values during reverse bit writing. The symbols occupy the same packed
fields as the frequency tables. All twelve files produced byte-identical frames at each tested
level over five interleaved trials.

| Swag level | Baseline | Cached symbols | Change |
| --- | ---: | ---: | ---: |
| Balanced | 347.3 MiB/s | 350.4 MiB/s | +0.90% |
| Compact | 242.7 MiB/s | 247.0 MiB/s | +1.75% |
| Best | 227.9 MiB/s | 229.4 MiB/s | +0.63% |

These are encoding measurements over the same 12-file Silesia corpus. The cache uses four bytes per
sequence only on the adaptive path; the predefined fast path does not populate it.

## Probes not retained

Two other Swag-only candidates were removed after same-runner comparisons: a special LZ4 path for
medium extended literals was 4.4–4.6% slower on Dickens and Webster, and a precomputed pair table
for Deflate literals was 2.0–7.0% slower on the tested Silesia streams. Both candidate outputs
were verified before rejection.
