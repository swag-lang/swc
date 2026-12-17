# Zstandard compression levels

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. The Swag benchmark CLI now exposes `Fast`, `Balanced`, `Compact`, and
`BestCompression`. All frames in this comparison were produced by Swag. Installed libzstd 1.5.7
was used only as a decode performance reference; it was not added to Swag or the benchmark tool.

Each input used the same compiler and Release runner. Encode rate is the median of three
interleaved calls, each encoding the input three times. Packed ratio is final frame size divided
by input size. For decode, both libraries decoded the same Swag frame into preallocated output
buffers; each of three interleaved trials decoded 1 GiB. Every Swag and libzstd output matched
the original input.

| Input | Level | Packed ratio | Encode MiB/s | Swag decode MiB/s | libzstd decode MiB/s |
| --- | --- | ---: | ---: | ---: | ---: |
| X-Ray | Fast | 100.00% | 6,222 | 13,721 | 14,633 |
| X-Ray | Balanced | 77.07% | 294 | 471 | 1,243 |
| X-Ray | Compact | 75.46% | 150 | 454 | 1,203 |
| X-Ray | BestCompression | 75.47% | 149 | 444 | 1,206 |
| Dickens | Fast | 63.44% | 247 | 487 | 1,238 |
| Dickens | Balanced | 46.73% | 211 | 453 | 1,143 |
| Dickens | Compact | 41.20% | 172 | 472 | 1,344 |
| Dickens | BestCompression | 38.77% | 159 | 493 | 1,379 |
| Webster | Fast | 49.19% | 297 | 572 | 1,270 |
| Webster | Balanced | 37.67% | 279 | 520 | 1,329 |
| Webster | Compact | 32.38% | 188 | 553 | 1,527 |
| Webster | BestCompression | 30.77% | 189 | 602 | 1,496 |

`BestCompression` saved about 2.4 percentage points over `Compact` on Dickens and 1.6 points on
Webster. It had nearly the same encode rate as Compact on Webster, but was slower on Dickens.
On X-Ray it did not improve the packed size. Swag decode rates are close across these levels for
text frames; for X-Ray, compressing the data instead of storing a raw block makes decode much
slower. The native reference is 2.6–2.7x faster on the compressed X-Ray frame and 2.3–2.8x on
text.

These are in-memory corpus results, not cold-cache or I/O measurements. The Swag-only LZ4,
Snappy, and allocation measurements are linked from the benchmark README.
