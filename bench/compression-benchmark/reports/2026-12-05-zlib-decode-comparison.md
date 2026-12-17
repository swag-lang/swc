# Zlib decode comparison

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This compares the Swag Zlib decoder with installed libdeflate 1.23-2 as a
performance reference. The reference library was used only by the temporary benchmark harness;
Swag source contains no external codec dependency.

Swag produced each zlib stream. Both decoders used a preallocated output buffer for the same
stream and decoded 1 GiB by repeating the corresponding Silesia input. Five interleaved trials
were run per decoder; the table gives median elapsed time and throughput. Both outputs matched
the original input.

| Silesia input | Swag median | Swag rate | libdeflate median | libdeflate rate |
| --- | ---: | ---: | ---: | ---: |
| X-Ray | 2,664.9 ms | 384 MiB/s | 1,927.1 ms | 531 MiB/s |
| Dickens | 1,444.7 ms | 709 MiB/s | 1,004.3 ms | 1,020 MiB/s |
| Webster | 1,428.9 ms | 717 MiB/s | 875.2 ms | 1,170 MiB/s |

The reference is 1.38x faster on X-Ray, 1.44x on Dickens, and 1.63x on Webster. The largest
remaining gap is therefore the Deflate Huffman and match decode path on text. Existing Swag-only
probes improved selected cases, but table-width, grouped-literal, distance-table, and match-copy
variants did not establish a broad gain. A fresh five-trial check with a 12-bit literal root table
was 9.0% slower on X-Ray, 3.1% slower on Dickens, and 3.2% slower on Webster than the existing
11-bit table, while doubling that table's space. The 12-bit change was discarded. This comparison
points to a new targeted Inflate change; it does not justify adding libdeflate or another external
library to Swag.
