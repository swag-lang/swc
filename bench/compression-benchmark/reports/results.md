# Compression presets on the Silesia corpus

| Item | Value |
|---|---|
| `swc` | 0.1.1201-dev, built from commit 7c5ddce655 |
| Date | 2026-12-24 |
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64, a shared virtual machine |
| Run | one runtime worker pinned to one core |

12 files, 211938580 bytes

| Preset | Packed / input | Encode MB/s | Decode MB/s |
|---|---:|---:|---:|
| snappy-fastest | 0.661 | 562 | 1426 |
| snappy-fast | 0.483 | 286 | 813 |
| snappy | 0.472 | 276 | 877 |
| lz4-fastest | 0.631 | 519 | 1757 |
| lz4-fast | 0.493 | 328 | 1779 |
| lz4 | 0.469 | 263 | 1741 |
| lz4-compact | 0.407 | 83 | 1628 |
| lz4-frame | 0.473 | 259 | 1022 |
| zstd-fast | 0.469 | 219 | 385 |
| zstd-balanced | 0.378 | 174 | 328 |
| zstd-compact | 0.336 | 121 | 367 |
| zstd-best | 0.327 | 121 | 342 |
| zlib | 0.322 | 39 | 442 |
| zlib-fixed | 0.366 | 35 | 442 |
| zlib-store | 1.000 | 1761 | 3695 |
