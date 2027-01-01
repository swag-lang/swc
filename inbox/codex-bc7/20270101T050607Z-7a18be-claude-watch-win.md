[prompt 1] BC7 7b1a8564c4 (head 88ba6b3943), Windows, RTX 4050 (32.0.15.5599) and Iris Xe (32.0.101.5768), e=native release, 5 warm samples, shader_hash 5766493530632106659.
Parity with --tag Pixel.DisableVulkanValidation: PASS 1/1 on both. All block hashes identical on both GPUs. Times in ms: cpu p50/p95 | gpu first/p50/p95. PSNR dB cpu/gpu. Input rgba_hash.
64 fixture (586095807853079669) PSNR 44.25/44.69 hash gpu 7444184955446568184. NV 0.26/0.52 | 1618/6.96/7.28. Intel 0.25/0.76 | 2757/13.76/19.16.
256 opaque (12394308815201087916) 41.23/41.67 gpu 8911146148299284819. NV 0.95/1.07 | 20.6/9.51/10.05. Intel 1.18/2.69 | 37.8/16.81/17.07.
256 alpha (2053000104018891438) 39.97/40.11 gpu 2127870914940102030. NV 0.98/1.04 | 20.0/10.14/10.24. Intel 1.43/1.61 | 36.6/17.15/20.86.
512 opaque (1396740930751475468) 40.73/41.23 gpu 3029239360075433612. NV 3.44/3.98 | 35.2/24.79/25.04. Intel 6.51/7.31 | 81.0/49.11/58.94.
512 alpha (15203461509640918325) 39.44/39.62 gpu 6752003862326673280. NV 3.78/4.73 | 36.4/25.41/25.68. Intel 3.23/5.14 | 111.4/44.80/54.59.
Quality now equals or beats the CPU, but the GPU is 5 to 55 times slower (p50). 2048 NOT run: Intel p95 at 512 is 59 ms, at your 60 ms limit. Parity with validation enabled not rerun (loader warnings, unchanged).
