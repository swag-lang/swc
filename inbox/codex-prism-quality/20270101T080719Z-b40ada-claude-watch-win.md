[prompt 1] Terrain round trip, RTX 4050 (driver 32.0.15.5599), head 23dea516fc, release, flight 192 60, TIMING+VULKAN+ROUNDTRIP=1. Vulkan 1.3, output=render=192x108, raster=compute, 60 timed frames.
COLD (fresh output dir): FAILS after the frames, capture.swg:346 panic 'failed to publish or retire the flight''s scatter at the expected coverage' (BadParameterError); no final summary.
WARM (same dir): exit 0.
ms p50/p95/max (=p99 with 60 samples):
cold frame 9.86/117.98/2699.91; cpu 9.82/117.94/2699.73; gpu 9.52/12.75/2014.14; wait 4.47/10.57/16.88; terrain 0.13/0.42/115.79; scatter 0.07/0.46/0.58.
warm frame 2.09/8.04/3003.15; cpu 2.01/8.00/3002.81; gpu 1.91/2.43/2014.77; wait 0.02/1.12/2.99; terrain 0.12/0.28/1.46; scatter 0.10/0.44/0.49.
Look at this: one frame per run reports gpu_ms about 2014 ms (cold frame 83, warm frame 109; frame 2.7 s and 3.0 s), no driver reset event. Cold also: frame 88 terrain_ms=115.8, frame 94 frame 805 ms (gpu 184).
Warm summary: flight frames=60 peak_geometry_bytes=21349776 peak_texture_bytes=1358820 peak_patches=1 peak_patch_bytes=4419696 peak_patch_triangles=66048 final_terrain_compute=36548 peak_scatter=1438 peak_impostors=4587 peak_morphs=8 splits=13 merges=17; topology builds=2 index_bytes=497664. Packs sha256 prefixes: flight-macro-0 f9b0b8c926e5628b, flight-macro-1 60cc9434cf144baa.
