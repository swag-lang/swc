# Zstandard FSE sequence lookahead

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. The sequence decoder now loads the next literal, offset, and match FSE
entries before copying the current sequence. This overlaps table lookup latency with literal and
match output copies. The implementation is Swag-only and does not change the Zstandard frame or
decoded bytes.

## Decode measurement

The baseline and candidate used the same Release compiler rebuilt from the synchronized Swag
sources. The benchmark decoded Swag `zstd-fast` frames for all 12 Silesia inputs (210,806,959
source bytes), using caller-provided output buffers and four repetitions per input in each of nine
randomized paired trials. Each output was checked against the source with SHA-256.

The paired aggregate speed change was +4.73% on average, with a median of +3.93% and a 95%
confidence interval of [+1.72%, +7.74%]. All twelve per-file median changes were positive:

| Input | Decode speed change |
| --- | ---: |
| Dickens | +4.72% |
| Mozilla | +4.04% |
| Mr | +1.34% |
| NCI | +3.54% |
| Ooffice | +9.19% |
| OSDB | +6.00% |
| Reymont | +4.42% |
| Samba | +2.05% |
| Sao | +0.51% |
| Webster | +2.26% |
| X-Ray | +2.09% |
| XML | +5.70% |

The candidate passed all 21 focused Zstandard tests. The full benchmark also verified matching
decoded output hashes for both builds.
