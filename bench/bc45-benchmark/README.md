# Pixel BC4 and BC5 on CPU and Vulkan

Build the Release compiler with `python tools/tool.py swc`. From the repository root,
run `python bench/bc45-benchmark/run.py` on each physical Vulkan adapter. On Windows,
select an adapter with `$env:SWAG_VULKAN_ADAPTER = "NVIDIA"` or `"Intel"`.

The launcher extracts the Avocado PNGs into a temporary directory. Pixel copies
roughness from green to red for BC4 (Red) and uses the normal map for BC5 (XY)
and BC5 plus BC4 (XYZ). These three cases start with RGBA8 pixels.
Gray repeats Red with the same samples in Gray8. RgbRed and RgbXY repeat Red
and XY from RGB8.
CPU and GPU receive the same input format in each pair. The timings include any
conversion the encoder performs. Pixel halves both maps with area filtering between sizes.
Image preparation and byte comparisons are outside the timers. The benchmark
checks every output against the CPU and rejects software adapters.

Each case reports its first pair separately, then the nearest-rank p50 and p95 in
microseconds over twenty pairs with alternating order. GPU timing includes host
packing, upload, submission, synchronization, readback and owned output. Device
startup is excluded. Compare the same adapter, source images and compiler.

Run `python bench/bc45-benchmark/run.py --large` to add 4096 × 4096 color
inputs. The probe tiles each Avocado image twice on each axis. This keeps
the same four-by-four blocks and measures scaling on a larger buffer. It
does not add new source content.

Run `python bench/bc45-benchmark/run.py --rgba` for a short comparison of
BC5 (XY) and BC4 (Red) from RGBA8 only. It measures the tiled 4096 maps
first and the native 2048 maps second. The pair count, output checks and
timing boundaries are unchanged. Compare runs using the same mode because
the order and amount of work can affect results.

Run `python bench/bc45-benchmark/run.py --sweep` to measure the four color
cases from 2048 to 4096 in steps of 256. Each input is a top-left crop
of the tiled image. The crop keeps the original texels and block alignment,
but the relative frequency of blocks changes with size. Compare repeated
runs on each adapter before choosing a crossover. This option replaces
the usual size series and cannot be combined with `--large`.

To compare band counts, run
`python bench/bc45-benchmark/run.py --bands 2 4 8`. The override applies only
to large BC4 and BC5 color inputs. Bands are groups of complete block rows,
except for the final partial row. The benchmark checks the whole concatenated
output against the CPU at every setting.

The [color input results](reports/color-windows.md) cover RGB8 and RGBA8.
The [Pixel Windows results](reports/pixel-windows.md) compare GPU variants with the CPU.
The [original Windows report](reports/windows.md) used the historical harness
at revision d886d108e5. Its cooking measurements are separate from this Pixel probe.
