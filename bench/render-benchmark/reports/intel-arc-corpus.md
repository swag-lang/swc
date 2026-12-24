# Prism render corpus on Intel Arc

Compiler: `swc-cpp` 0.1.1193, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

All 90 corpus scenes rendered, produced image scores and returned Vulkan GPU timings. The
[per-pass CSV](intel-arc-corpus-passes.csv) contains the total GPU span and every timed pass,
with median and p95 in milliseconds. Camera parity passed at 0.99708 silhouette IoU for
OrientationTest, above the 0.99 threshold.

## Capture

- Windows 11 build 26300. Core Ultra 9 185H with integrated Intel Arc Graphics (`8086:7d55`),
  Intel driver `32.0.101.8860`, Vulkan `1.4.348`.
- Prism source `123f6a6eec928769c68e42d143129dd38f6e9172`, built with the checkout's Release
  `swc.exe` and the `release` program configuration. The benchmark ran at 640 × 360 with 150
  steady frames per scene and the validation layer disabled. The timing window covers the last
  120 frames. Each scene is one process run.
- Corpus manifest SHA-256 `b040990a9c2bd5c2d3a6fc272d179d03f1b53e20b63c6faa09d9734fcad39c78`.
  The reference used Khronos glTF Sample Viewer 1.2.0 in Chromium `160.0.8195.19` on SwiftShader.
  All reference frames were cached before the Intel Arc runs. Both engines used the manifest's
  cameras, Cannon Exterior panorama, PBR Neutral tone mapping and authored lights.

| Tier | Scenes | Mean FLIP | Mean SSIM | Mean IoU | GPU median / p95 (ms) |
|---|---:|---:|---:|---:|---:|
| Conformance | 21 | 0.01140 | 0.99098 | 0.99041 | 0.2350 / 0.3262 |
| Assets | 12 | 0.00964 | 0.98998 | 0.99254 | 0.2801 / 0.3962 |
| Animation | 8 | 0.01016 | 0.99392 | 0.99144 | 0.1855 / 0.2984 |
| Materials | 25 | 0.01229 | 0.99009 | 0.97471 | 0.4402 / 0.6251 |
| Lighting | 5 | 0.01509 | 0.99060 | 0.99000 | 0.4376 / 0.5448 |
| Showcase | 9 | 0.01269 | 0.98763 | 0.99074 | 0.7289 / 0.9111 |
| Streaming | 10 | 0.01070 | 0.98760 | 0.95668 | 0.4869 / 0.5475 |
| All | 90 | 0.01162 | 0.99003 | 0.98269 | 0.3248 / 0.4386 |

The timing columns take the median across each tier's scene medians and p95s separately. The
image means exclude four captures with the manifest's known reference defect in skinned normals.
FlightHelmet had the highest GPU median at 6.52 ms, with a p95 of 10.96 ms. The corpus lighting
matches the reference configuration, with shadows disabled. The separate
[pixel-cost](intel-arc-pixel-cost.md) and [ray-query](intel-arc-ray-queries.md) reports give timings
for more expensive Sponza lighting configurations.

## Reproduce

Build the Release driver and prepare the pinned corpus using the
[benchmark instructions](../README.md#build-and-run).
Then use `--width 640 --height 360 --frames 150` and pass the reference `--cache` to `run.py run`.
The full local report includes the source images, differences, per-scene scores and per-pass
timings. NVIDIA and AMD captures are still needed with the same options.
