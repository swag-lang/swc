# Compression optimization campaign

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. All retained implementation changes are written in Swag. The benchmark runners
and corpus checks are development tools; no external codec was added to the product.

## Retained change

The Zstandard sequence decoder preloads the next literal, offset, and match FSE entries before
copying the current sequence. On caller-buffer decoding of Swag `zstd-fast` frames for all 12
Silesia inputs (210,806,959 decoded bytes), nine randomized paired trials with four repetitions
per input measured a mean throughput gain of 4.73%, median 3.93%, and 95% confidence interval
[1.72%, 7.74%]. Output SHA-256 hashes matched for every input. The change passed all 21 focused
Zstandard tests and was pushed to `master` as `8a60fe26cb`.

## Rejected candidates

Every candidate below was removed after measurement. Output hashes or encoded-frame hashes were
checked in the paired runs.

| Candidate | Measurement | Decision |
| --- | ---: | --- |
| LZ4 short-distance SIMD match copy | +1.07%, 95% CI [−2.47%, 4.61%] | No established gain |
| LZ4 SIMD match store for distance ≥16 | −6.11%, 95% CI [−7.46%, −4.75%] | Slower |
| Zstandard Huffman tail pair decoding | +0.88%, 95% CI [−0.13%, 1.89%], 24 trials | No established gain |
| Stream single-segment Huffman literals directly into output | Fast −10.42% [−13.21%, −7.62%]; Balanced −8.56% [−11.40%, −5.72%] | Slower despite passing 21 tests |
| Skip Deflate refill for buffered literals | −8.70%, 95% CI [−9.92%, −7.48%] | Slower |
| Start match-length scan with a SIMD compare | LZ4 +0.48% [−7.53%, 8.49%]; Snappy −0.08% [−7.18%, 7.03%]; Zstandard −2.04% [−4.91%, 0.84%] | No established gain |
| Unroll Zstandard checksum by four stripes | +0.30%, 95% CI [−0.53%, 1.14%], 25 trials | No established gain |
| Abandon adaptive Zstandard sequence coding after literal encoding | Balanced −0.69% [−3.81%, 2.43%]; Compact −1.66% [−3.18%, −0.15%]; Best −2.52% [−3.86%, −1.18%] | Slower or inconclusive |
| Abandon Fast sequence coding before literal copy | −1.15%, 95% CI [−2.97%, 0.67%] | No established gain |
| Bound adaptive FSE work by mandatory extra bits | Balanced −0.69% [−3.81%, 2.43%]; Compact −0.85% [−2.62%, 0.92%]; Best −2.05% [−3.83%, −0.26%] | Slower or inconclusive |

## Validation and repository state

The compiler was rebuilt from the synchronized source, including the updated language syntax. The
`compress/` tree is already arranged by family (`deflate`, `gzip`, `lz4`, `shared`, `snappy`,
`zlib`, and `zstd`). No failed candidate remains in the source tree. `master` contains the retained
Zstandard optimization; the worktree is clean apart from the pre-existing untracked `vscode/`
directory.
