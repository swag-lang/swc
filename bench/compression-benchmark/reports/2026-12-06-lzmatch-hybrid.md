# Hybrid SIMD match-length scan

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. `matchLengthUnrolled` keeps its scalar comparisons for the first 16 bytes of a
match, which makes short matches exit early. For each later 16-byte block, it compares bytes with
Swag SIMD vectors, extracts the equality mask, and locates the first differing byte. The match
format and selected match lengths remain unchanged.

The comparison used all 12 Silesia files (210,806,959 source bytes), Release builds, five
interleaved trials, and one encode per file per trial. Each output block was SHA-256 hashed;
baseline and candidate hashes were identical for every file and preset. Rates aggregate total input
bytes divided by summed per-file encode times. LZ4 and Snappy compare the Swag `master` build to the
hybrid helper. Zstandard compares the validated sequence fast-path build to the same build with
the hybrid helper enabled.

| Preset | Before | Hybrid SIMD | Change |
| --- | ---: | ---: | ---: |
| LZ4 Fast | 616.2 MiB/s | 625.5 MiB/s | +1.51% |
| LZ4 Fastest | 968.7 MiB/s | 967.7 MiB/s | -0.10% |
| Snappy Fast | 528.9 MiB/s | 542.9 MiB/s | +2.63% |
| Snappy Fastest | 1,094.3 MiB/s | 1,087.6 MiB/s | -0.62% |
| Zstandard Balanced | 352.2 MiB/s | 352.3 MiB/s | +0.04% |
| Zstandard Compact | 247.8 MiB/s | 246.8 MiB/s | -0.42% |
| Zstandard Best | 227.6 MiB/s | 230.8 MiB/s | +1.44% |

The hybrid path avoids the earlier full-width SIMD candidate's 3.9% regression on Zstandard
Balanced while retaining small gains on LZ4 Fast, Snappy Fast, and Zstandard Best. Negative changes
are within the observed timing variation. No compression parameter or external codec was used.
