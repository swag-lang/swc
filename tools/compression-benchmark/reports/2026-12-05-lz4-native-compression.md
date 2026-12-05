# LZ4 compression reference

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
