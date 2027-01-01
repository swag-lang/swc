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

## Multi-mode search

Revision `88ba6b3943`, including encoder commit `7b1a8564c4`, used the same machine and
five warm samples. The shader hash was `5766493530632106659`. Both adapters produced the
same GPU blocks and passed the physical parity test with validation disabled.

| Input and adapter | CPU p50 / p95 (ms) | GPU first / p50 / p95 (ms) | CPU / GPU PSNR (dB) |
| --- | ---: | ---: | ---: |
| 64 × 64 fixture, RTX 4050 | 0.26 / 0.52 | 1618 / 6.96 / 7.28 | 44.25 / 44.69 |
| 64 × 64 fixture, Iris Xe | 0.25 / 0.76 | 2757 / 13.76 / 19.16 | 44.25 / 44.69 |
| 256 × 256 opaque, RTX 4050 | 0.95 / 1.07 | 20.6 / 9.51 / 10.05 | 41.23 / 41.67 |
| 256 × 256 opaque, Iris Xe | 1.18 / 2.69 | 37.8 / 16.81 / 17.07 | 41.23 / 41.67 |
| 256 × 256 cutout, RTX 4050 | 0.98 / 1.04 | 20.0 / 10.14 / 10.24 | 39.97 / 40.11 |
| 256 × 256 cutout, Iris Xe | 1.43 / 1.61 | 36.6 / 17.15 / 20.86 | 39.97 / 40.11 |
| 512 × 512 opaque, RTX 4050 | 3.44 / 3.98 | 35.2 / 24.79 / 25.04 | 40.73 / 41.23 |
| 512 × 512 opaque, Iris Xe | 6.51 / 7.31 | 81.0 / 49.11 / 58.94 | 40.73 / 41.23 |
| 512 × 512 cutout, RTX 4050 | 3.78 / 4.73 | 36.4 / 25.41 / 25.68 | 39.44 / 39.62 |
| 512 × 512 cutout, Iris Xe | 3.23 / 5.14 | 111.4 / 44.80 / 54.59 | 39.44 / 39.62 |

The 64 × 64 input was the same FlightHelmet fixture as above. The other inputs were generated
with `generate.py` and `--size`, adding `--alpha` for cutout. In table order their converted
input hashes were `586095807853079669`, `12394308815201087916`, `2053000104018891438`,
`1396740930751475468`, and `15203461509640918325`; GPU block hashes were
`7444184955446568184`, `8911146148299284819`, `2127870914940102030`,
`3029239360075433612`, and `6752003862326673280`. The 2048 × 2048 test was not run: the
512 × 512 Iris p95 was close to the agreed 60 ms cutoff for attempting a larger dispatch.
Quality improved, but the warm GPU encoding remained slower than the CPU in these cases.

## Adaptive partition search

Revision `c5bfc8875f`, including `3dfd7b4318`, on the same adapters and five warm samples.
The shader hash was `3723099297300502249`; parity passed on both adapters with Vulkan
validation disabled. The 2048 × 2048 runs completed without an observed stability issue.
The 64 × 64 input was the FlightHelmet fixture; the others were generated as above.

| Input and adapter | CPU p50 (ms) | GPU first / p50 / p95 (ms) | CPU / GPU PSNR (dB) |
| --- | ---: | ---: | ---: |
| 64 × 64 fixture, RTX 4050 | 0.27 | 1653 / 4.76 / 5.71 | 44.25 / 44.35 |
| 64 × 64 fixture, Iris Xe | 0.61 | 2818 / 12.04 / 28.41 | 44.25 / 44.35 |
| 256 × 256 opaque, RTX 4050 | 0.97 | 16.7 / 7.30 / 8.00 | 41.23 / 41.22 |
| 256 × 256 opaque, Iris Xe | 1.09 | 22.9 / 9.13 / 14.85 | 41.23 / 41.22 |
| 256 × 256 cutout, RTX 4050 | 0.99 | 16.8 / 6.67 / 7.27 | 39.97 / 39.91 |
| 256 × 256 cutout, Iris Xe | 1.38 | 19.0 / 9.52 / 12.22 | 39.97 / 39.91 |
| 512 × 512 opaque, RTX 4050 | 3.19 | 25.7 / 15.68 / 15.98 | 40.73 / 40.76 |
| 512 × 512 opaque, Iris Xe | 3.51 | 38.0 / 30.38 / 34.98 | 40.73 / 40.76 |
| 512 × 512 cutout, RTX 4050 | 2.84 | 24.6 / 14.97 / 15.07 | 39.44 / 39.40 |
| 512 × 512 cutout, Iris Xe | 3.09 | 46.7 / 24.83 / 28.14 | 39.44 / 39.40 |
| 2048 × 2048 opaque, RTX 4050 | 55.2 | 194 / 152.2 / 152.9 | 37.84 / 37.86 |
| 2048 × 2048 opaque, Iris Xe | 57.8 | 429 / 405.4 / 420.1 | 37.84 / 37.86 |
| 2048 × 2048 cutout, RTX 4050 | 51.6 | 199 / 149.7 / 150.9 | 36.44 / 36.34 |
| 2048 × 2048 cutout, Iris Xe | 51.1 | 390 / 365.3 / 383.3 | 36.44 / 36.34 |

Input hashes are the same as the corresponding rows above. GPU block hashes were
`15669284014088930744`, `10331861905435242187`, `5764899315761630354`,
`14897954921643863552`, `15120591752998158014`, `455805566150892331`, and
`12104915802922798526`, in input order. The adaptive search improved GPU time over the
previous multi-mode search at 256 and 512 pixels, but on these images it remained slower
than the CPU even at 2048 pixels.

## Rejected search and index changes

Windows tested `56c8e6c67b` (shader `3133614555364564283`) with five warm samples.
Parity passed on both adapters with validation disabled. The table compares median
GPU times against the adaptive search in `3dfd7b4318`.

| Input | RTX 4050 adaptive / candidate (ms) | Iris Xe adaptive / candidate (ms) | CPU / candidate PSNR (dB) |
| --- | ---: | ---: | ---: |
| 64 × 64 fixture | 4.76 / 6.0 | 12.04 / 6.9 | 44.25 / 44.34 |
| 256 × 256 opaque | 7.30 / 13.4 | 9.13 / 10.6 | 41.23 / 41.21 |
| 256 × 256 cutout | 6.67 / 12.7 | 9.52 / 23.4 | 39.97 / 39.90 |
| 512 × 512 opaque | 15.68 / 38.3 | 30.38 / 27.5 | 40.73 / 40.76 |
| 512 × 512 cutout | 14.97 / 36.5 | 24.83 / 24.9 | 39.44 / 39.39 |

The RTX 4050 took over twice as long at 512 pixels. Iris Xe results varied by
input. Testing stopped before 2048 pixels. Further experiments use the adaptive
search as their baseline.

## Packed texels in workgroup memory

Windows tested `f1f60f42db` at `957c6ee7b5` (shader `17281485941517962717`).
Each workgroup uses 4 KiB for the 64 blocks of packed RGBA8 texels. The search
matches `3dfd7b4318`. Both adapters passed parity with validation disabled.
The block hashes matched the adaptive search and each other, preserving the
PSNR values above. These are five warm samples per case in Release.

| Input | CPU p50 range (ms) | RTX 4050 p50 / p95 (ms) | Iris Xe p50 / p95 (ms) |
| --- | ---: | ---: | ---: |
| 64 × 64 fixture | 0.2–0.4 | 4.0 / 4.2 | 6.6 / 20.0 |
| 256 × 256 opaque | 0.85–1.0 | 5.0 / 5.9 | 12.1 / 14.8 |
| 256 × 256 cutout | 0.85–1.0 | 4.7 / 5.3 | 7.4 / 10.1 |
| 512 × 512 opaque | 2.8–3.6 | 8.6 / 8.7 | 18.6 / 20.5 |
| 512 × 512 cutout | 2.8–3.6 | 9.3 / 9.4 | 18.5 / 24.0 |
| 2048 × 2048 opaque | 51–58 | 68.3 / 82.3 | 267 / 304 |
| 2048 × 2048 cutout | 51–58 | 68.1 / 81.9 | 276 / 277 |

CPU ranges group all runs of the same size. At 2048 pixels the RTX 4050 took
about 45% of its previous time. The Iris Xe improved at 512 and 2048 pixels
but regressed for 256 opaque. The CPU still won at every tested size.

## Partition fits grouped by rank

Windows tested `f99aeaa560` at `4bbdc06d73` (shader `18093513476195779224`).
Each lane records the selected partitions in order before fitting them. The
shortlist uses another 8 KiB per group, bringing the total to 12 KiB. Both
adapters passed parity with validation disabled. GPU block hashes matched
both earlier adaptive variants across devices and inputs.

Five warm samples in Release, with each CPU median from the same run as its GPU.

| Input | CPU / RTX 4050 p50 (ms) | RTX p95 (ms) | CPU / Iris Xe p50 (ms) | Iris p95 (ms) |
| --- | ---: | ---: | ---: | ---: |
| 64 × 64 fixture | 0.19 / 4.1 | 4.2 | 0.18 / 3.6 | 12.1 |
| 256 × 256 opaque | 1.00 / 4.0 | 4.2 | 1.00 / 4.9 | 6.3 |
| 256 × 256 cutout | 0.92 / 3.4 | 3.6 | 0.99 / 4.9 | 8.8 |
| 512 × 512 opaque | 3.00 / 5.0 | 5.1 | 3.17 / 12.1 | 17.2 |
| 512 × 512 cutout | 2.82 / 5.2 | 5.4 | 2.95 / 12.0 | 14.4 |
| 2048 × 2048 opaque | 55.4 / 34.4 | 35.9 | 55.3 / 168 | 207 |
| 2048 × 2048 cutout | 52.3 / 38.5 | 38.9 | 54.3 / 180 | 184 |

A repeat with 20 warm samples on the RTX 4050 confirmed the advantage at 2048 × 2048.

| Input | CPU p50 / p95 (ms) | RTX p50 / p95 (ms) | CPU / GPU PSNR (dB) | CPU p50 / GPU p50 |
| --- | ---: | ---: | ---: | ---: |
| Opaque | 55.6 / 57.1 | 34.5 / 35.6 | 37.84 / 37.86 | 1.61× |
| Cutout | 51.1 / 53.7 | 38.3 / 38.9 | 36.44 / 36.34 | 1.33× |

The CPU won through 512 pixels and on every Iris Xe input. These runs leave
the crossover between 512 and 2048 on the RTX unresolved. Real textures, mip
chains and startup costs still need an end-to-end cooking comparison.

A relative check on Linux with single-threaded SoftGpu, five warm samples and
the same 256 × 256 opaque input illustrates the limits of simulation. Grouping
fits increased the software median by about 15% over the 4 KiB variant, while
the physical RTX and Iris medians fell by 20% and 60% respectively.

### Intermediate sizes on the RTX 4050

Windows repeated the generated inputs with `f99aeaa560` at `4bbdc06d73`, 20 warm samples.

| Side (px) and content | CPU p50 / p95 (ms) | GPU p50 / p95 (ms) | CPU / GPU PSNR (dB) |
| --- | ---: | ---: | ---: |
| 768 opaque | 7.00 / 7.59 | 8.26 / 9.04 | 40.56 / 40.61 |
| 768 cutout | 6.39 / 7.14 | 8.63 / 9.79 | 39.26 / 39.24 |
| 1024 opaque | 13.38 / 14.59 | 11.83 / 12.32 | 40.60 / 40.65 |
| 1024 cutout | 12.59 / 14.33 | 13.03 / 15.09 | 39.30 / 39.27 |
| 1280 opaque | 21.48 / 22.33 | 15.86 / 16.35 | 40.33 / 40.36 |
| 1280 cutout | 19.43 / 20.85 | 17.36 / 17.90 | 39.03 / 38.98 |
| 1536 opaque | 32.70 / 33.75 | 21.27 / 22.06 | 39.36 / 39.35 |
| 1536 cutout | 29.19 / 30.87 | 23.16 / 24.28 | 38.00 / 37.91 |

The first tested size with lower GPU median and p95 was 1024 for opaque
and 1280 for cutout. At 1024 the Iris Xe still took 40.4 and 41.8 ms
against 12.8 and 12.7 ms on the CPU (five warm samples). The RTX results
assume an open device and prepared pipeline. Device startup alone took
0.6–1.8 s on this setup, far more than the saving on a single image.

## Iterating subset members directly

Windows tested `bbbdeb5021` at `4bd2db0daf` (shader `7441068838481556658`).
Both adapters passed parity. The 1024 and 2048 block hashes matched the previous
shader. RTX runs used 20 warm samples, Iris Xe runs used five.

| Adapter, side (px) and content | CPU p50 / p95 (ms) | GPU p50 / p95 (ms) |
| --- | ---: | ---: |
| RTX 768 opaque | 7.56 / 8.44 | 9.09 / 10.55 |
| RTX 768 cutout | 6.23 / 6.73 | 9.12 / 10.14 |
| RTX 1024 opaque | 13.73 / 15.01 | 12.22 / 12.78 |
| RTX 1024 cutout | 11.75 / 12.73 | 12.59 / 12.97 |
| RTX 1280 opaque | 21.52 / 22.43 | 16.37 / 16.73 |
| RTX 1280 cutout | 19.40 / 20.39 | 17.15 / 17.41 |
| RTX 2048 opaque | 57.20 / 59.33 | 36.70 / 37.28 |
| RTX 2048 cutout | 58.22 / 67.14 | 37.73 / 40.11 |
| Iris Xe 1024 opaque | 13.43 / 14.07 | 33.33 / 37.44 |
| Iris Xe 1024 cutout | 11.93 / 12.10 | 34.51 / 36.39 |
| Iris Xe 2048 opaque | 55.48 / 56.99 | 137.29 / 145.23 |
| Iris Xe 2048 cutout | 52.10 / 54.44 | 144.22 / 147.07 |

The Iris Xe gained roughly 20% at 2048 but remained slower than the CPU.
On the RTX this change slightly increased opaque medians and had mixed
results on cutouts. The first winning sizes stayed the same.

### Avocado mip chains in Prism

The [Prism cooking test](../README.md#prism-cooking-on-physical-vulkan-hardware)
passed on the RTX 4050 at `2bc9c4b43e` with shader `7441068838481556658`.
Each row starts a full BC7 chain at the indicated size. The hybrid column uses
the GPU for level zero and the CPU for all other levels. Reduced levels matched
exactly. Times are five warm samples. PSNR covers the base image only.

| Map and side (px) | CPU p50 / p95 (ms) | Hybrid p50 / p95 (ms) | CPU / GPU PSNR (dB) |
| --- | ---: | ---: | ---: |
| Base color 2048 | 17.68 / 18.18 | 17.13 / 17.76 | 53.80 / 53.36 |
| Base color 1024 | 4.43 / 4.62 | 8.82 / 9.34 | 53.49 / 53.05 |
| Base color 512 | 1.66 / 1.71 | 5.19 / 6.19 | 52.55 / 52.22 |
| Metallic roughness 2048 | 16.29 / 18.27 | 13.18 / 13.42 | 50.46 / 50.45 |
| Metallic roughness 1024 | 2.97 / 3.07 | 5.85 / 11.37 | 50.37 / 50.37 |
| Metallic roughness 512 | 0.79 / 0.85 | 3.56 / 3.63 | 50.34 / 50.33 |
| Normal 2048 | 21.71 / 22.87 | 38.09 / 41.55 | 50.17 / 49.90 |
| Normal 1024 | 4.78 / 4.97 | 12.77 / 13.61 | 49.85 / 49.59 |
| Normal 512 | 1.48 / 1.58 | 5.95 / 6.70 | 49.67 / 49.41 |

The first 2048 base-color chain took 1845.42 ms including device opening,
against 17.92 ms on CPU. With the device ready, the three 2048 medians
sum to 55.68 ms on CPU and 68.39 ms hybrid. These sums illustrate the
texture mix and are not batch timings. Even at 2048 a size-only switch
would lose on this set. This test forces BC7 for all three maps, including
the normal map, without material-specific format selection.

## Six KiB of workgroup memory

Windows tested `a7d4b9bdf7` at `842bcca938` (shader `4570236300101836570`).
Four partition IDs share each word. Both adapters passed parity with unchanged
hashes and PSNR. RTX runs used 20 warm samples, Iris Xe runs used five.

| Adapter, side (px) and content | CPU p50 (ms) | GPU p50 / p95 (ms) |
| --- | ---: | ---: |
| RTX 1024 opaque | 14.76 | 12.53 / 15.90 |
| RTX 1024 cutout | 12.24 | 12.67 / 12.95 |
| RTX 1280 opaque | 22.07 | 16.76 / 19.62 |
| RTX 1280 cutout | 19.75 | 17.16 / 17.63 |
| RTX 2048 opaque | 56.91 | 36.71 / 37.39 |
| RTX 2048 cutout | 52.95 | 37.76 / 38.69 |
| Iris Xe 2048 opaque | 58.35 | 102.81 / 111.79 |
| Iris Xe 2048 cutout | 51.97 | 104.63 / 121.94 |

Prism passed on the RTX. Each cell below gives CPU / hybrid median milliseconds
over five warm samples for a full mip chain.

| Avocado map | 512 | 1024 | 2048 |
| --- | ---: | ---: | ---: |
| Base color | 1.6 / 5.0 | 4.2 / 8.7 | 16.3 / 16.9 |
| Metallic roughness | 0.7 / 3.5 | 2.8 / 5.7 | 16.7 / 12.6 |
| Normal | 1.6 / 5.4 | 5.0 / 12.0 | 22.0 / 26.5 |

The normal map gained about 30% at 2048 compared with the previous shader,
but only the metallic roughness map beat the CPU at this size.

## Constant blocks and final crossover check

Windows tested `14d230a448` at `fd34486d3c` (shader `17463175572277246335`).
The direct mode 6 path for constant blocks preserved all nine Avocado hashes
and the generated benchmark output. Both GPUs passed parity. Generated input
times were close to the previous shader on RTX. RTX runs used 20 warm samples,
Iris Xe runs used five.

| Adapter, side (px) and content | CPU p50 (ms) | GPU p50 / p95 (ms) |
| --- | ---: | ---: |
| RTX 1024 opaque | 14.70 | 12.64 / 12.95 |
| RTX 1024 cutout | 12.82 | 12.85 / 13.20 |
| RTX 1280 opaque | 21.65 | 16.78 / 17.25 |
| RTX 1280 cutout | 20.64 | 17.17 / 17.67 |
| RTX 2048 opaque | 58.25 | 36.83 / 38.26 |
| RTX 2048 cutout | 53.64 | 38.35 / 39.51 |
| Iris Xe 2048 opaque | 60.74 | 102.88 / 109.37 |
| Iris Xe 2048 cutout | 51.83 | 97.67 / 105.83 |

Two Prism runs on RTX gave the following 2048 × 2048 warm medians in ms
(five samples per run, including the CPU-generated mip tail).

| Avocado map | Run 1 CPU / hybrid | Run 2 CPU / hybrid | CPU / GPU base PSNR (dB) |
| --- | ---: | ---: | ---: |
| Base color | 16.6 / 17.0 | 17.6 / 16.6 | 53.80 / 53.36 |
| Metallic roughness | 16.0 / 13.1 | 16.3 / 13.0 | 50.46 / 50.45 |
| Normal | 20.5 / 25.9 | 21.4 / 25.3 | 50.17 / 49.90 |

The CPU won every 512 and 1024 chain. At 2048 the base color winner
changed between runs. Only metallic roughness consistently benefited.
Summing the three medians gives 53.1 / 56.0 ms and 55.3 / 54.9 ms.
There is no consistent batch advantage even with a warm device.

For these generated inputs on a warm RTX, 1280 × 1280 is the first tested
size with a clear advantage for both input types. For Prism, retain the CPU
default. Consider the GPU for repeated 2048 opaque data maps only after
checking representative inputs on the target device. Neither an integrated
GPU crossover nor a universal texture-size cutoff follows from these runs.

## Reused buffers and mapped input

Windows tested `bcb4f6bdfc` with the same shader (`17463175572277246335`).
The encoder keeps its last set of input, output and readback buffers when
both byte counts match. The shader reads mapped upload storage directly.
Parity passed on both GPUs. All benchmark and nine Avocado hashes matched.
The first GPU call includes allocation and pipeline preparation after device
opening. Warm calls reuse the buffers. RTX runs used 20 warm samples, Iris
Xe runs used five.

| Adapter, side (px) and content | CPU p50 (ms) | GPU first / p50 / p95 (ms) |
| --- | ---: | ---: |
| RTX 512 opaque | 3.03 | 14.6 / 2.34 / 2.47 |
| RTX 512 cutout | 2.81 | 14.2 / 2.50 / 2.57 |
| RTX 768 opaque | 7.33 | 16.9 / 4.86 / 4.95 |
| RTX 768 cutout | 6.55 | 16.3 / 5.03 / 5.18 |
| RTX 1024 opaque | 13.41 | 25.4 / 8.15 / 8.43 |
| RTX 1024 cutout | 12.37 | 22.6 / 8.56 / 8.69 |
| RTX 1280 opaque | 22.01 | 24.4 / 12.37 / 12.66 |
| RTX 1280 cutout | 20.08 | 26.5 / 13.07 / 13.26 |
| RTX 2048 opaque | 57.43 | 46.6 / 31.29 / 32.03 |
| RTX 2048 cutout | 52.95 | 48.2 / 30.81 / 32.84 |
| Iris Xe 2048 opaque | 58.59 | 136 / 97.6 / 100.1 |
| Iris Xe 2048 cutout | 53.18 | 121 / 98.6 / 113.6 |

Two Prism runs on the RTX gave the following CPU / hybrid warm medians in
milliseconds per full chain. The first 2048 cook including device opening
took 1.81 s. Each warm median covers five samples of the same size.

| Avocado map | 1024 run 1 | 1024 run 2 | 2048 run 1 | 2048 run 2 |
| --- | ---: | ---: | ---: | ---: |
| Base color | 4.4 / 4.3 | 4.3 / 4.1 | 17.7 / 11.7 | 17.3 / 11.3 |
| Metallic roughness | 3.1 / 2.2 | 3.0 / 2.3 | 16.3 / 8.0 | 15.8 / 7.9 |
| Normal | 5.1 / 6.0 | 5.2 / 5.9 | 21.5 / 19.5 | 20.2 / 19.4 |

All three 2048 chains now favored the hybrid path with the buffers ready.
At 512 only metallic roughness showed a small advantage (0.8 / 0.7 ms).
Size changes trigger allocation again, so a sequence of different sizes
can behave differently from these repeated calls.

### Rejected direct output

On Windows `5a3d7e209f` at `fbd9d77619` wrote directly into readback
storage. Block hashes matched, but state tracking failed in Pixel on both
adapters and in two Prism runs on RTX. The 2048 opaque RTX median also
rose from 31.29 to 61.97 ms and cutout from 30.81 to 61.31 ms.
`fe11001b64` restored device-local output with a separate readback copy.

## Reusing larger buffers for smaller images

Windows confirmed `6105bc9e56` with the same shader. Pixel parity passed
on RTX 4050 and Iris Xe with zero state mismatches. Prism passed twice on
RTX, with unchanged hashes. The output remains device-local until copied
back. Each encoder retains one set of buffers when upload and readback
together fit within 1/64 of available host memory.

| Adapter, side (px) and content | CPU p50 (ms) | GPU p50 / p95 (ms) |
| --- | ---: | ---: |
| RTX 256 opaque | 0.92 | 0.88 / 0.92 |
| RTX 256 cutout | 0.88 | 0.88 / 0.95 |
| RTX 384 opaque | 1.79 | 1.47 / 1.54 |
| RTX 384 cutout | 1.66 | 1.55 / 1.60 |
| RTX 512 opaque | 3.02 | 2.39 / 2.52 |
| RTX 512 cutout | 2.95 | 2.42 / 2.47 |
| RTX 1024 opaque | 14.18 | 8.22 / 8.37 |
| RTX 1024 cutout | 12.54 | 8.59 / 8.81 |
| RTX 2048 opaque | 58.19 | 31.32 / 31.83 |
| RTX 2048 cutout | 54.34 | 32.59 / 33.13 |
| Iris Xe 2048 opaque | 59.99 | 94.4 / 98.6 |
| Iris Xe 2048 cutout | 54.20 | 92.8 / 103.9 |

These are 20 warm samples on RTX and five on Iris Xe. On the RTX, 256
was close to even and 384 was the first tested side with a lower GPU
median on both generated inputs. The first call including pipeline setup
after opening the device took 12–15 ms through 512, 21 ms at 1024 and
48 ms at 2048. Keep device opening separate when estimating a cold run.

### Prism on RTX 4050

Each 2048 cell below gives CPU / hybrid warm medians in milliseconds per
full Avocado chain. Each run used five warm samples. Smaller sizes show
the first hybrid call after downsizing, in milliseconds for run 1 / run 2.

| Map | 2048 run 1 | 2048 run 2 | First at 1024 | First at 512 |
| --- | ---: | ---: | ---: | ---: |
| Base color | 18.8 / 11.5 | 18.1 / 11.6 | 4.8 / 4.9 | 2.2 / 2.1 |
| Metallic roughness | 16.3 / 8.1 | 17.2 / 8.1 | 2.4 / 2.5 | 0.7 / 0.7 |
| Normal | 21.1 / 19.4 | 21.5 / 19.7 | 6.3 / 5.9 | 2.3 / 2.2 |

With exact-size reuse in `bcb4f6bdfc`, first calls after downsizing took
9.0, 5.7 and 10.6 ms at 1024 and 5.3, 4.0 and 5.7 ms at 512 in map order.
All three 2048 chains now favored the hybrid path twice. The sum of their
medians fell from 56.2 to 39.0 ms and from 56.8 to 39.4 ms respectively.
This supports testing warm RTX cooking at 2048. The 384 crossover belongs
to the generated benchmark and does not establish a Prism switching rule.
