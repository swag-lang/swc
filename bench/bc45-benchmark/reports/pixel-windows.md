# Pixel BC4 and BC5 on Windows

Intel Core i7-13700H, 14 cores and 20 threads. Native Release swc 0.1.1203.
The [standalone benchmark](../README.md) compares complete host-to-host calls
on Avocado. Each GPU run has its own CPU baseline. All block bytes must match
for every sample, including the first pair before the twenty measured pairs.

## Changes measured

- Reference `fd6d12a596` uses RGBA uploads, shared block storage and a device-local destination.
- A (`a2eeaf3281`) and B (`ec5d3881bd`) wrote directly into readback memory.
  RTX 4050 BC5 at 2048 took 47,155 and 37,685 µs respectively. This path was discarded.
- C (`5a13b95c93`) restored device-local writes with a copy and used specialized SIMD packing.
  BC5 at 2048 dropped to 2,832 µs on RTX and 2,849 µs on Iris.
  The three-channel case rose to 4,828 and 3,592 µs respectively.
- D (`f7d61d73d1`, encoder `7ac3c44b57`) uses vector reads from RGBA for complete
  XYZ rows and retains C's compact upload for the one- and two-channel cases.
  The partial-row fallback repeats the final texel.

## Warm times in microseconds

The reference column is GPU p50 from the original Pixel probe on the same laptop.
Gray and RgbXY were added later. CPU and GPU p50 in the next two columns are
paired runs of D. GPU p95 was collected for the 2048 cases. A dash means no
measurement was recorded. Smaller times are better.

### NVIDIA RTX 4050 Laptop

| Side | Case | Reference GPU | CPU | GPU | GPU p95 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 2048 | XYZ | 3816 | 1224 | 3638 | 3881 |
| 2048 | XY | 3595 | 1022 | 2777 | 3119 |
| 2048 | RgbXY | - | 1443 | 2761 | 2940 |
| 2048 | Red | 3240 | 642 | 1825 | 2002 |
| 2048 | Gray | - | 5706 | 1410 | 1623 |
| 1024 | XYZ | 886 | 303 | 898 | - |
| 1024 | XY | 840 | 301 | 665 | - |
| 1024 | RgbXY | - | 302 | 626 | - |
| 1024 | Red | 794 | 152 | 338 | - |
| 1024 | Gray | - | 1417 | 327 | - |
| 512 | XYZ | 275 | 81 | 247 | - |
| 512 | XY | 245 | 83 | 189 | - |
| 512 | RgbXY | - | 132 | 191 | - |
| 512 | Red | 218 | 62 | 135 | - |
| 512 | Gray | - | 383 | 132 | - |
| 256 | XYZ | 117 | 45 | 114 | - |
| 256 | XY | 109 | 48 | 100 | - |
| 256 | RgbXY | - | 62 | 96 | - |
| 256 | Red | 98 | 26 | 80 | - |
| 256 | Gray | - | 122 | 79 | - |

### Intel Iris Xe

| Side | Case | Reference GPU | CPU | GPU | GPU p95 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 2048 | XYZ | 3087 | 1371 | 4082 | 4400 |
| 2048 | XY | 3321 | 1150 | 2703 | 4054 |
| 2048 | RgbXY | - | 1477 | 2676 | 3972 |
| 2048 | Red | 1907 | 670 | 2054 | 2207 |
| 2048 | Gray | - | 5722 | 1508 | 1742 |
| 1024 | XYZ | 846 | 328 | 838 | - |
| 1024 | XY | 806 | 311 | 766 | - |
| 1024 | RgbXY | - | 354 | 781 | - |
| 1024 | Red | 546 | 158 | 411 | - |
| 1024 | Gray | - | 1415 | 354 | - |
| 512 | XYZ | 444 | 105 | 403 | - |
| 512 | XY | 444 | 81 | 382 | - |
| 512 | RgbXY | - | 165 | 339 | - |
| 512 | Red | 299 | 69 | 256 | - |
| 512 | Gray | - | 393 | 273 | - |
| 256 | XYZ | 280 | 83 | 269 | - |
| 256 | XY | 257 | 53 | 263 | - |
| 256 | RgbXY | - | 111 | 267 | - |
| 256 | Red | 193 | 41 | 210 | - |
| 256 | Gray | - | 146 | 239 | - |

### Iris Xe repeats at 2048

Two additional runs used the same D build. All entries below are GPU p50 in
microseconds. The median column is the median of three run medians. XYZ varied
enough that its small improvement over the single reference run is inconclusive.

| Case | First | Repeat 1 | Repeat 2 | Median | Reference GPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| XYZ | 4082 | 2942 | 3004 | 3004 | 3087 |
| XY | 2703 | 2639 | 2751 | 2703 | 3321 |
| RgbXY | 2676 | 3036 | 3571 | 3036 | - |
| Red | 2054 | 1664 | 1687 | 1687 | 1907 |
| Gray | 1508 | 1313 | 1336 | 1336 | - |

## Interpretation

BC4 from Gray8 avoids an RGBA conversion in the GPU path. It beat the current
CPU implementation at every tested size on RTX and from 512 on Iris.
These timings include conversion and transfers. They do not measure shader
throughput alone. With RGBA8 or RGB8 sources the parallel CPU encoder won every
comparison. One laptop and two maps do not establish a general routing threshold.
