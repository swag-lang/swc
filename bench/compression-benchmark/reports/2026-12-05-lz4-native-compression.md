# LZ4 compression reference

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This compares Swag's LZ4 presets with installed liblz4 1.10.0 as a size and
performance reference. The native library was used only in the temporary comparison harness; the
Swag codec and benchmark runner remain implemented in Swag without a native codec dependency.

Both encoders ran one-shot on the same Silesia inputs. Swag used its default, Fast, and Compact
presets. liblz4 used `LZ4_compress_default`, `LZ4_compress_fast` with acceleration 4, and
`LZ4_compress_HC` at level 9. Rates are medians of five interleaved calls, each encoding the
input three times. Packed ratio is final block size divided by source size. Swag and native
blocks were decoded and matched their original bytes.

| Input | Encoder / level | Packed ratio | Encode MiB/s |
| --- | --- | ---: | ---: |
| X-Ray | Swag Default | 93.10% | 386 |
| X-Ray | Swag Fast | 100.39% | 10,982 |
| X-Ray | Swag Compact | 86.00% | 101 |
| X-Ray | liblz4 default | 99.01% | 1,982 |
| X-Ray | liblz4 fast, acceleration 4 | 100.27% | 2,609 |
| X-Ray | liblz4 HC, level 9 | 84.67% | 54 |
| Dickens | Swag Default | 61.70% | 360 |
| Dickens | Swag Fast | 63.12% | 302 |
| Dickens | Swag Compact | 51.18% | 126 |
| Dickens | liblz4 default | 63.72% | 525 |
| Dickens | liblz4 fast, acceleration 4 | 73.19% | 660 |
| Dickens | liblz4 HC, level 9 | 43.97% | 28 |
| Webster | Swag Default | 48.32% | 357 |
| Webster | Swag Fast | 49.44% | 384 |
| Webster | Swag Compact | 39.41% | 164 |
| Webster | liblz4 default | 49.14% | 571 |
| Webster | liblz4 fast, acceleration 4 | 55.11% | 638 |
| Webster | liblz4 HC, level 9 | 34.22% | 38 |

Swag Fast is much quicker than liblz4's fast compressor on X-Ray's literal-only data, with a
similar packed size. On text, Swag Default is more compact than liblz4 default, but runs 1.5–1.6x
slower. Swag Compact stays faster than liblz4 HC level 9 while producing larger blocks: about
7.2 percentage points on Dickens and 5.2 on Webster.

The rate and ratio pairs make the tradeoffs explicit: Fast prioritizes throughput, Compact
prioritizes size, and Default is a middle choice. The native implementation remains a comparator
only; no native code was added to the Swag implementation.

## Full Silesia corpus

The aggregate includes all 12 Silesia files (210,806,959 input bytes). Each encoder processed
every file three times, with encoder order shuffled per input; rates use total input bytes divided
by summed encode time. Every Swag and native output was decoded by its own implementation and
matched the source.

| Encoder | Packed ratio | Encode MiB/s |
| --- | ---: | ---: |
| Swag LZ4 | 46.95% | 451 |
| Swag LZ4 Fast | 48.01% | 501 |
| Swag LZ4 Compact | 40.77% | 177 |
| liblz4 default | 47.72% | 772 |
| liblz4 fast, acceleration 4 | 51.56% | 916 |
| liblz4 HC, level 9 | 36.86% | 44 |

On the full corpus, Swag Default produces slightly smaller output than liblz4 default, while
liblz4 encodes 1.7x faster. Swag Fast gives a 3.55-point size advantage over liblz4 acceleration
4, while liblz4 is 1.8x faster. Swag Compact encodes about 4x faster than HC level 9, at a cost
of 3.91 percentage points in packed size.

## Full-corpus decode

Swag produced all 12 Silesia input blocks for each preset. Swag and liblz4 both decoded the same
blocks into preallocated output buffers. Each block was repeated until each decoder had processed
just under 1 GiB for that file, totaling 11.89 GiB per preset. All 36 Swag outputs and native
decodes matched their original files. The rates below are aggregate decoded bytes divided by summed
in-memory decode time.

| Preset | Swag decode MiB/s | liblz4 decode MiB/s | liblz4 speedup |
| --- | ---: | ---: | ---: |
| Default | 2,837 | 3,798 | 1.34x |
| Fast | 2,990 | 4,130 | 1.38x |
| Compact | 3,030 | 3,993 | 1.32x |

Across the corpus, the Swag decoder is 32–38% slower than liblz4 on these Swag-produced blocks.
This aggregate gap is smaller than the Webster-specific result, while confirming the X-Ray Fast
near-parity case is not representative of the whole corpus.
