# Benchmarks

Everything that measures lives here: the benchmark programs, their inputs, the instructions
to run them, and the reports of the measurements they produced. A benchmark's reports sit in
its own `reports/` folder, and each report names the benchmark that produced it.

| Benchmark | Measures | Reports |
| --- | --- | --- |
| [codegen-benchmark/](codegen-benchmark/README.md) | Generated code quality against reference compilers | |
| [compression-benchmark/](compression-benchmark/README.md) | Codecs: Deflate, LZ4, Snappy, Zstandard | [reports/](compression-benchmark/reports/) |
| [edit-build-benchmark/](edit-build-benchmark/README.md) | Clean, unchanged and one-edit build times | |
| [pdf-benchmark/](pdf-benchmark/README.md) | PDF rasterization and saving on the CPU | |
| [render-benchmark/](render-benchmark/README.md) | Prism rendering cost and image quality | [reports/](render-benchmark/reports/) |
| [serialization-benchmark/](serialization-benchmark/README.md) | TagBin against other serialization formats | |
| [video-benchmark/](video-benchmark/README.md) | Video decoding | |
| [reference/tagbin/](reference/tagbin/README.md) | Independent TagBin codec and golden vectors, the interop oracle | |

Run commands from the repository root. A report that cannot be reproduced from the repository,
because it depends on a local archive, says so at its top.

Reports of campaigns that no benchmark here produced (cryptography, compiler safety) are in
[docs/campaigns/](../docs/campaigns/README.md).
