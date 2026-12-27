# Benchmarks

Everything that measures lives here: the benchmark programs, their inputs and the instructions to run
them. Each benchmark keeps the results of its last measure in its `reports/` folder, and each report names
the version of `swc` that gave it. Replace a result when you measure again: Git keeps the old ones.

| Benchmark | Measures | Results |
| --- | --- | --- |
| [codegen-benchmark/](codegen-benchmark/README.md) | Generated code and compile times against reference compilers | [reports/](codegen-benchmark/reports/) |
| [compression-benchmark/](compression-benchmark/README.md) | Codecs: Deflate, LZ4, Snappy, Zstandard | [reports/](compression-benchmark/reports/) |
| [edit-build-benchmark/](edit-build-benchmark/README.md) | Clean, unchanged and one-edit build times | [reports/](edit-build-benchmark/reports/) |
| [pdf-benchmark/](pdf-benchmark/README.md) | PDF rasterization and saving on the CPU | [reports/](pdf-benchmark/reports/) |
| [prism-cook-benchmark/](prism-cook-benchmark/) | Cooking of large Prism meshes and textures | `run.py` writes them where asked |
| [render-benchmark/](render-benchmark/README.md) | Prism rendering cost and image quality | [reports/](render-benchmark/reports/) |
| [serialization-benchmark/](serialization-benchmark/README.md) | TagBin against other serialization formats | [reports/](serialization-benchmark/reports/) |
| [video-benchmark/](video-benchmark/README.md) | Video decoding | [reports/](video-benchmark/reports/) |

Run commands from the repository root. A report that cannot be reproduced from the repository,
because it depends on a local archive or on a GPU of its host, says so.
