# Pixel BC4 and BC5 on CPU and Vulkan

Build the Release compiler with `python tools/tool.py swc`. From the repository root,
run `python bench/bc45-benchmark/run.py` on each physical Vulkan adapter. On Windows,
select an adapter with `$env:SWAG_VULKAN_ADAPTER = "NVIDIA"` or `"Intel"`.

The launcher extracts the Avocado PNGs into a temporary directory. Pixel copies
roughness from green to red for BC4 (Red) and uses the normal map for BC5 (XY)
and BC5 plus BC4 (XYZ). These three cases start with RGBA8 pixels.
Gray repeats Red with the same samples in Gray8. RgbXY repeats XY from RGB8.
CPU and GPU receive the same input format in each pair. The timings include any
conversion the encoder performs. Pixel halves both maps with area filtering between sizes.
Image preparation and byte comparisons are outside the timers. The benchmark
checks every output against the CPU and rejects software adapters.

Each case reports its first pair separately, then the nearest-rank p50 and p95 in
microseconds over twenty pairs with alternating order. GPU timing includes host
packing, upload, submission, synchronization, readback and owned output. Device
startup is excluded. Compare the same adapter, source images and compiler.

The [Pixel Windows results](reports/pixel-windows.md) compare GPU variants with the CPU.
The [original Windows report](reports/windows.md) used the historical harness
at revision d886d108e5. Its cooking measurements are separate from this Pixel probe.
