# Resident stencil on Cloud Linux

Revision `b122e92446` with checkout Release compiler `0.1.1203-dev`. The host ran Debian 13.6
x86-64 on five visible AMD EPYC 7763 CPUs, with `SWAG_RUNTIME_THREADS=4`. Vulkan used SwiftShader
Device (Subzero), reported as `Vulkan 6880:49374:20971520`. Each row includes 20 fresh processes
and 400 warm samples. The resident and synchronous paths execute eight stencil passes over 8,193
elements and verify every result. Other validation subprocesses shared the machine during sampling.

| Path | Host cold p50 / p95, ms | Device open p50 / p95, ms | Host warm p50 / p95, ms | Warm queue p50 / p95, ms |
| --- | ---: | ---: | ---: | ---: |
| Native pool without an ICD | 0.864 / 1.291 | 0 / 0 | 0.046 / 0.155 | — |
| SwiftShader resident | 118.535 / 695.963 | 109.082 / 686.726 | 0.760 / 21.497 | 0.665 / 18.240 |
| SwiftShader synchronous | 71.528 / 99.454 | 66.394 / 94.420 | 1.028 / 2.902 | 0.533 / 1.029 |

The resident path uploads 32,772 bytes at setup and reads back 32,772 bytes per sample. Its
recorded batch has 17 barriers, one copy, one submission and one wait. The synchronous path
uploads and reads back 262,176 bytes per sample. It has 16 barriers and eight copies, submissions
and waits. Both software Vulkan paths report a 128 MiB peak in driver allocations tracked by Gpu.
The benchmark disables validation for timing. Physical timings are recorded separately.

```sh
export SWAG_RUNTIME_THREADS=4
VK_DRIVER_FILES=/path/to/nonexistent.json python bench/parallel-compute-benchmark/resident.py \
  --backend cpu --cold-runs 20 --elements 8193 --passes 8
VK_DRIVER_FILES=/usr/lib/chromium/vk_swiftshader_icd.json python bench/parallel-compute-benchmark/resident.py \
  --backend vulkan --adapter SwiftShader --cold-runs 20 --elements 8193 --passes 8
```
