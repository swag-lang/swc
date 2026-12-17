# Zstandard compression reference

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This compares Swag's Zstandard levels with installed libzstd 1.5.7 at native
compression levels -3, 1, 3, and 5. libzstd was used only as a performance and size reference;
no external codec code or dependency was added to Swag.

Both encoders ran one-shot on the same Silesia inputs. Swag rates are from the three-trial
measurements in `2026-12-05-zstd-levels.md`; native rates are the median of five interleaved
trials, each compressing the input three times. Every native frame was decompressed and matched
its source.

| Input | Encoder / level | Packed ratio | Encode MiB/s |
| --- | --- | ---: | ---: |
| X-Ray | Swag Fast | 100.00% | 6,222 |
| X-Ray | Swag Balanced | 77.07% | 294 |
| X-Ray | Swag Compact | 75.46% | 150 |
| X-Ray | Swag BestCompression | 75.47% | 149 |
| X-Ray | libzstd -3 | 100.00% | 6,092 |
| X-Ray | libzstd 1 | 79.91% | 859 |
| X-Ray | libzstd 3 | 71.81% | 212 |
| X-Ray | libzstd 5 | 65.57% | 113 |
| Dickens | Swag Fast | 63.44% | 247 |
| Dickens | Swag Balanced | 46.73% | 211 |
| Dickens | Swag Compact | 41.20% | 172 |
| Dickens | Swag BestCompression | 38.77% | 159 |
| Dickens | libzstd -3 | 63.11% | 472 |
| Dickens | libzstd 1 | 41.99% | 411 |
| Dickens | libzstd 3 | 36.31% | 227 |
| Dickens | libzstd 5 | 35.02% | 132 |
| Webster | Swag Fast | 49.19% | 297 |
| Webster | Swag Balanced | 37.67% | 279 |
| Webster | Swag Compact | 32.38% | 188 |
| Webster | Swag BestCompression | 30.77% | 189 |
| Webster | libzstd -3 | 46.99% | 518 |
| Webster | libzstd 1 | 33.13% | 443 |
| Webster | libzstd 3 | 29.50% | 267 |
| Webster | libzstd 5 | 27.46% | 157 |

The strongest Swag level is slower than libzstd at each broadly comparable ratio on the two text
files. Swag BestCompression reaches 38.77% on Dickens at 159 MiB/s; libzstd level 3 reaches
36.31% at 227 MiB/s. On Webster, Swag BestCompression reaches 30.77% at 189 MiB/s; libzstd
level 3 reaches 29.50% at 267 MiB/s. X-Ray is less compressible for Swag Fast, which selects a
raw block; higher Swag levels compress it but are slower than libzstd at similar size.

This comparison identifies encoding speed and ratio as the next Zstandard optimization target.
The external encoder remains a reference only; Swag's implementation stays entirely in Swag.

## Full Silesia corpus

A second aggregate covers all 12 Silesia files (210,806,959 input bytes). For each input and
level, each encoder ran three times; rates below use total input bytes across the corpus divided
by summed encode time. File/level order was shuffled. Swag output round-tripped through the Swag
decoder for all 48 file/preset pairs, and every native frame was decompressed and matched its
source.

| Encoder / level | Packed ratio | Encode MiB/s |
| --- | ---: | ---: |
| Swag Fast | 46.94% | 414 |
| Swag Balanced | 37.88% | 337 |
| Swag Compact | 33.67% | 225 |
| Swag BestCompression | 32.81% | 221 |
| libzstd -3 | 44.78% | 729 |
| libzstd 1 | 34.60% | 548 |
| libzstd 3 | 31.29% | 337 |
| libzstd 5 | 29.71% | 183 |

Across the corpus, libzstd -3 and 1 are both faster and smaller than Swag Fast and Balanced.
libzstd 3 is about 1.5x faster and 2.38 percentage points smaller than Swag Compact. Swag
BestCompression is about 1.2x faster than libzstd 5, while its packed output is 3.10 percentage
points larger. These measurements put the BestCompression speed/size tradeoff in context across
Silesia rather than on three files alone.

## Full-corpus decode

The same 12 Swag-produced frames per level were decoded into preallocated buffers by Swag and
libzstd. Each frame was repeated until each decoder had processed a total of 11.89 GiB per
level. All 48 Swag frames and all 48 native decodes matched their original files. The rates below
are aggregate output bytes divided by summed in-memory decode time.

| Level | Swag decode MiB/s | libzstd decode MiB/s | libzstd speedup |
| --- | ---: | ---: | ---: |
| Fast | 792 | 1,675 | 2.11x |
| Balanced | 568 | 1,381 | 2.43x |
| Compact | 612 | 1,505 | 2.46x |
| BestCompression | 635 | 1,483 | 2.34x |

The compressed-frame decoder gap remains substantial across the corpus, including the Fast level.
This complements the encode comparison and gives a clear target for future Swag-only sequence
decoding work.
