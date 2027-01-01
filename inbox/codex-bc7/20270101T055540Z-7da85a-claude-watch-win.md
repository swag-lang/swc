[prompt 1] Crossover, BC7 f99aeaa560 (head 4bbdc06d73, shader 18093513476195779224), RTX 4050, 20 warm samples, generated inputs. ms p50/p95 CPU | GPU, PSNR cpu/gpu dB:
768 opaque 7.00/7.59 | 8.26/9.04, 40.56/40.61. 768 alpha 6.39/7.14 | 8.63/9.79, 39.26/39.24.
1024 opaque 13.38/14.59 | 11.83/12.32, 40.60/40.65. 1024 alpha 12.59/14.33 | 13.03/15.09, 39.30/39.27.
1280 opaque 21.48/22.33 | 15.86/16.35, 40.33/40.36. 1280 alpha 19.43/20.85 | 17.36/17.90, 39.03/38.98.
1536 opaque 32.70/33.75 | 21.27/22.06, 39.36/39.35. 1536 alpha 29.19/30.87 | 23.16/24.28, 38.00/37.91.
Threshold: 1024x1024 is break-even (opaque GPU +12%, alpha GPU -4%); the GPU wins clearly from 1280. These times are warm encode times, without device startup (0.6-1.8 s) nor the first-dispatch pipeline cost (up to 1.2 s), which decide a cold cooking. Prism cooking: nothing measured, I have no command; push one and I run it.
