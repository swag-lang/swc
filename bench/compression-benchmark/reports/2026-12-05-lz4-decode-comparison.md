# LZ4 decode comparison

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This compares Swag's LZ4 raw-block decoder with installed `liblz4` 1.10.0
(`LZ4_decompress_safe`) as a performance reference. The reference library was used only by the
temporary benchmark harness; no external codec dependency or implementation was added to Swag.

For each Silesia input and Swag preset, both implementations decoded the same Swag-produced raw
blocks into preallocated output buffers. Each of five interleaved trials decoded 1 GiB of output;
the table reports median elapsed time. Both outputs matched the original input.

| Input | Preset | Swag | liblz4 | Swag throughput gap |
| --- | --- | ---: | ---: | ---: |
| X-Ray | Default | 293.6 ms | 206.6 ms | 42.2% slower |
| X-Ray | Fast | 19.7 ms | 19.1 ms | 2.9% slower |
| X-Ray | Compact | 394.2 ms | 309.8 ms | 27.2% slower |
| Dickens | Default | 381.0 ms | 344.7 ms | 10.5% slower |
| Dickens | Fast | 370.9 ms | 316.2 ms | 17.3% slower |
| Dickens | Compact | 334.3 ms | 285.7 ms | 17.0% slower |
| Webster | Default | 357.2 ms | 278.8 ms | 28.1% slower |
| Webster | Fast | 366.7 ms | 268.2 ms | 36.8% slower |
| Webster | Compact | 373.2 ms | 269.5 ms | 38.5% slower |

Fast X-Ray decoding is effectively at parity. Compact and Default leave more room, especially on
X-Ray and Webster; Dickens is closer. This makes the longer match-copy path a promising area for a
new Swag-only optimization. The times are in-memory repeated decodes, so they do not model I/O or
cold-cache workloads. The Swag-only preset ratio and encode/decode results are in
`2026-12-05-lz4-presets.md`.
