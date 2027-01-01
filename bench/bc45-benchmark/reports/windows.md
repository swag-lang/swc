# BC4 and BC5 on Windows

Prism hardware test on `d886d108e5` (encoder `878d001913`), native Release.
The Release compiler was built from the same commit (swc 0.1.1203).
The CPU was an Intel Core i7-13700H with 14 cores and 20 threads.
NVIDIA RTX 4050 Laptop (`4318:10401:2329460736`) and Intel Iris Xe
(`32902:42912:1660552`). Both adapters passed all byte comparisons and state checks.
The original protocol and command are in bench/bc45-benchmark/README.md at that revision.

## Warm p50 in microseconds

Each adapter has its own CPU baseline from the same run. Lower is faster.

| Side | Case | CPU with RTX | RTX | CPU with Iris | Iris |
| ---: | --- | ---: | ---: | ---: | ---: |
| 2048 | CookNormal | 2392 | 5172 | 2336 | 4387 |
| 2048 | CookRed | 1611 | 4585 | 1466 | 3002 |
| 2048 | XY | 995 | 3492 | 1047 | 2791 |
| 2048 | XYZ | 1271 | 3820 | 1386 | 3303 |
| 2048 | Red | 679 | 3281 | 743 | 1911 |
| 1024 | CookNormal | 648 | 1379 | 787 | 1427 |
| 1024 | CookRed | 486 | 1185 | 534 | 950 |
| 1024 | XY | 258 | 808 | 271 | 808 |
| 1024 | XYZ | 305 | 919 | 322 | 979 |
| 1024 | Red | 154 | 799 | 172 | 551 |
| 512 | CookNormal | 274 | 498 | 343 | 686 |
| 512 | CookRed | 216 | 406 | 263 | 488 |
| 512 | XY | 99 | 240 | 103 | 349 |
| 512 | XYZ | 101 | 258 | 115 | 448 |
| 512 | Red | 84 | 217 | 93 | 296 |
| 256 | CookNormal | 123 | 192 | 140 | 412 |
| 256 | CookRed | 96 | 180 | 89 | 273 |
| 256 | XY | 53 | 121 | 65 | 255 |
| 256 | XYZ | 54 | 125 | 72 | 272 |
| 256 | Red | 30 | 105 | 43 | 246 |

At 2048, CookNormal p95 reached 2652 µs on CPU and 5511 µs on RTX,
2910 µs on CPU and 8461 µs on Iris. The first call including Vulkan startup
took 1886 ms on RTX and 1849 ms on Iris, against 5.9 and 6.0 ms on CPU.

## Routing

Keep CPU cooking for BC4 and normal maps. No measured size favored a GPU in this
host-to-host workflow. One laptop and two source maps cannot establish a threshold
for larger textures, other machines or inputs already resident on the GPU.
