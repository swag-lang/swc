# Zstandard Fast decode comparison

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This compares Swag's `Zstd Fast` frame decoder with the installed
`libzstd` 1.5.7 decoder as a performance reference. The external library was used only by the
benchmark harness; Swag source and shipped compression code have no external codec dependency.

The same Swag-produced frame was decoded by both implementations into preallocated output
buffers. Each timed trial decoded 1 GiB by repeating the corresponding Silesia file. Five
interleaved trials were run per implementation and the table reports median elapsed time and
throughput. Decoded output from both implementations was checked against the source bytes.

| Silesia input | Swag median | Swag rate | libzstd median | libzstd rate |
| --- | ---: | ---: | ---: | ---: |
| X-Ray | 68.46 ms | 14,958 MiB/s | 66.31 ms | 15,447 MiB/s |
| Dickens | 2,092.08 ms | 489 MiB/s | 835.30 ms | 1,227 MiB/s |
| Webster | 1,820.05 ms | 562 MiB/s | 873.70 ms | 1,172 MiB/s |

X-Ray decode is close to the reference (3.2% lower throughput for Swag). The two text inputs
show a larger opportunity: Swag is 2.50x slower on Dickens and 2.08x slower on Webster. This
points to sequence decoding and match-copy work on text as the next target; raw or poorly
compressible blocks are already close to the reference. Earlier Swag-only probes of packed FSE
sequence metadata and safe literal stores improved selected cases, while table caching and
other variants did not establish a broader win. The source change that reserves owned output
capacity is separately measured in `2026-12-05-zstd-owned-decode-reserve.md`; it does not explain
this caller-buffer comparison.

Benchmark artifacts and the temporary comparison harness were kept outside the repository. No
external implementation or dependency was added to Swag.
