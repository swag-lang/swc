# Benchmarks

Everything that measures lives here: the benchmark programs, their inputs and the instructions to run
them. Each benchmark keeps the results of its last measure in its `reports/` folder, and each report names
the version of `swc` that gave it. Replace a result when you measure again: Git keeps the old ones.

| Benchmark | Measures | Results |
| --- | --- | --- |
| [bc45-benchmark/](bc45-benchmark/README.md) | CPU and Vulkan BC4 and BC5 encoding and Prism cooking | [reports/](bc45-benchmark/reports/) |
| [bc7-benchmark/](bc7-benchmark/README.md) | CPU and Vulkan BC7 quality and encoding time | [reports/](bc7-benchmark/reports/) |
| [codegen-benchmark/](codegen-benchmark/README.md) | Generated code and compile times against reference compilers | [reports/](codegen-benchmark/reports/) |
| [compression-benchmark/](compression-benchmark/README.md) | Codecs: Deflate, LZ4, Snappy, Zstandard | [reports/](compression-benchmark/reports/) |
| [edit-build-benchmark/](edit-build-benchmark/README.md) | Clean, unchanged and one-edit build times | [reports/](edit-build-benchmark/reports/) |
| [parallel-compute-benchmark/](parallel-compute-benchmark/README.md) | Affine fill on serial CPU, native pool, strict GPU and scoped Auto | Printed by the probe |
| [pdf-benchmark/](pdf-benchmark/README.md) | PDF rasterization and saving on the CPU | [reports/](pdf-benchmark/reports/) |
| [prism-cook-benchmark/](prism-cook-benchmark/) | Cooking of large Prism meshes and textures | `run.py` writes them where asked |
| [render-benchmark/](render-benchmark/README.md) | Prism rendering cost and image quality | [reports/](render-benchmark/reports/) |
| [serialization-benchmark/](serialization-benchmark/README.md) | TagBin against other serialization formats | [reports/](serialization-benchmark/reports/) |
| [video-benchmark/](video-benchmark/README.md) | Video decoding | [reports/](video-benchmark/reports/) |

Run commands from the repository root. A report that cannot be reproduced from the repository,
because it depends on a local archive or on a GPU of its host, says so.

## Prism cook-cache checks

The functional tests for quota enforcement, direct reads, shared publications, mount loss,
adaptive storage and interrupted conversions run with the module tests.

```sh
python3 tools/tool.py std test prism -bc release --no-test-jit \
  --test-file assets/cook/ --test-file assets/streaming/filesource.swg \
  --test-file cases/functional/renderer.cookrecovery.swg \
  --test-file cases/functional/environmentcache.swg \
  --test-file cases/functional/hlodcook.streaming.swg
```

For a large mesh, build the benchmark with `prism-cook-benchmark/stage_probe.py` and cook the
mesh in a fresh cache. Use `probe.py --cook-memory-budget BYTES` to set the CPU workspace
budget. The trace reports the budget, peak reserved bytes and peak process RSS. The full
hierarchy probe fails if the budget forces a preview or classic levels.

Pass the resulting `prism-mesh-<key>.swagpack` and the staged Release
test executable to the compaction benchmark. It copies the original into a new workspace,
checks range reads in both representations and verifies that restoration returns the same
SHA-256.

```sh
python3 bench/prism-cook-benchmark/compact_cache.py /path/to/prism.test \
  /path/to/prism-mesh-KEY.swagpack /path/to/compaction-results
```
