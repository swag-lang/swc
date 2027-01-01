# Pixel BC4 and BC5 on CPU

Run `python bench/bc45-benchmark/run.py` with the Release compiler built.

The launcher extracts the Avocado PNGs into a temporary directory. Pixel copies
roughness from green to red for BC4 (Red) and uses the normal map for BC5 (XY)
and BC5 plus BC4 (XYZ). These three cases start with RGBA8 pixels.
Gray repeats Red with the same samples in Gray8. RgbRed and RgbXY repeat Red
and XY from RGB8.
Each case times encoding to owned output, including any format conversion.
One first call supplies the reference. Each of twenty subsequent outputs
must match every byte. Timings exclude comparison, hashing and fixture setup.
Compare the output hashes across revisions before comparing the nearest-rank
p50 and p95 in microseconds on the same host with the same options.

Use `--large` to include 4096 color inputs tiled twice on each axis.
Use `--rgba` for just RGBA8 to BC4 and BC5 at 4096 and 2048, or
`--sweep` for color crops from 2048 to 4096 in steps of 256.

Use `--extremes` to exercise palette comparison on RGBA8. Before timing,
the script replaces two samples in each channel being encoded with 0 and
255 in every 4x4 block. It keeps the other fourteen Avocado samples.
This synthetic case uses the same dimensions and timing as `--rgba`.

See the [Windows CPU comparison](reports/cpu-windows.md) for SIMD results.

The [Windows Vulkan comparisons](reports/color-windows.md) and
[earlier measurements](reports/windows.md) describe the historical
CPU/GPU benchmark. Use revision ce07b70e66 to reproduce those commands.
