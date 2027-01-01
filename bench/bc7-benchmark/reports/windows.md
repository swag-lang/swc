# BC7 on Windows

Revision `7fbbb861ec`, including encoder and probe commit `ac649418bc`; native Release.
Intel Core i7-13700H, 14 cores / 20 threads; NVIDIA RTX 4050 Laptop, driver 32.0.15.5599;
Intel Iris Xe, driver 32.0.101.5768. Five warm samples per adapter. These short runs are
indicative, not a distribution across images, machines or fresh processes. Host times include
GPU upload, dispatch, wait and readback. Device startup is separate; the first GPU sample
includes pipeline preparation. The 64 × 64 measurements preceded the 2048 × 2048 runs, so
the latter may have benefited from driver caches.

| Input and adapter | CPU first / p50 / p95 (ms) | GPU first / p50 / p95 (ms) | Device startup (ms) |
| --- | ---: | ---: | ---: |
| 64 × 64, RTX 4050 | 0.268 / 0.194 / 0.389 | 292.766 / 3.752 / 4.057 | 683.112 |
| 64 × 64, Iris Xe | 0.320 / 0.200 / 0.600 | 858.105 / 2.468 / 2.613 | 1718.948 |
| 2048 × 2048, RTX 4050 | 58.441 / 58.882 / 59.979 | 14.373 / 9.337 / 9.670 | 1762.462 |
| 2048 × 2048, Iris Xe | 56.280 / 56.190 / 56.510 | 52.893 / 25.794 / 32.927 | 1703.160 |
| 2048 × 2048 cutout, RTX 4050 | 53.726 / 52.617 / 54.297 | 13.414 / 8.896 / 9.221 | 1762.165 |
| 2048 × 2048 cutout, Iris Xe | 53.096 / 52.184 / 52.350 | 34.452 / 17.139 / 21.586 | 1689.755 |

The 64 × 64 input was `flighthelmet-metalparts-basecolor.png` in Pixel's fixtures, RGBA input
hash `586095807853079669`. CPU PSNR was 44.255 dB and GPU PSNR 39.117 dB. The 2048 × 2048
input was the opaque default of `generate.py`, RGBA input hash `7079766810736849318`;
CPU PSNR was 37.839 dB and GPU PSNR 34.320 dB. The GPU mode 6 result is therefore not within
the 0.5 dB quality target, despite its lower warm time on this large synthetic image. The
64 × 64 result is slower on both GPUs even before including startup. Large real textures, other
alpha patterns and more warm and cold runs remain to be measured.

The cutout input was generated with `generate.py --alpha`, RGBA input hash
`7558356097832658971`; CPU PSNR was 36.442 dB and GPU PSNR was 28.438 dB. CPU blocks hash
`15753429590127373587`, GPU blocks hash `3717971052438916214`, identical on both adapters.
These are measurements of the earlier mode 6-only encoder, before the later mode search.

Shader hash was `12809712373580680220`. The 64 × 64 CPU blocks hash was
`10351834990956912273` and GPU hash `18417240517136470360`; the 2048 × 2048 CPU hash was
`12406248705263261385` and GPU hash `16333733060090562812`. Both GPUs returned the same
GPU hashes. The 64 × 64 GPU blocks also matched SoftGpu.

The hardware integration test's block comparisons passed on both GPUs, but the test as a
whole failed its zero-validation-message assertion. The Windows session identified Vulkan
loader warnings about layer manifests and missing Steam and Epic overlay manifests. This
failure is distinct from the block comparison and remains to be resolved with validation
enabled. The same test passed on both adapters with `--tag Pixel.DisableVulkanValidation`,
on revision `3d707ca1e9`.
