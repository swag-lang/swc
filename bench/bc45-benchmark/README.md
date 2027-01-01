# BC4 and BC5 on CPU and Vulkan

Run the [Prism hardware test](../../std/modules/prism/tests/cases/integration/bc45cook.hardware.swg) on each physical adapter.

```sh
python tools/tool.py std test prism -bc release --test-file bc45cook.hardware.swg --test-tag integration.image.compute.hardware --no-test-jit
```

Record the printed adapter, CPU, compiler version, driver, commit and power mode. Keep the
machine idle and repeat the run before setting a routing threshold. A software device or a
silent CPU fallback fails the test. The standalone [Pixel test](../../std/modules/pixel/tests/cases/functional/image/blocks/image.blocks.gpuchannels.swg)
also checks odd dimensions, conversion and palette ties without needing Vulkan.

The input comes from Avocado.glb. Roughness is copied from green to red before measuring.
The normal map supplies XY and XYZ. Each image starts at 2048 squared and is halved
successively to 1024, 512 and 256. Input preparation and byte comparisons are outside the timers.

| Case | Work timed |
| --- | --- |
| Red | Pixel BC4, one level |
| XY | Pixel BC5, one level |
| XYZ | Pixel BC5 followed by BC4, one level, one GPU dispatch |
| CookRed | Prism scalar BC4 chain down to one texel |
| CookNormal | Prism normal BC5 and BC4 chain down to one texel |

GPU times include upload, submission, synchronization, readback and owned output.
Prism uses the selected encoder for level zero and the CPU for filtering and encoding
all smaller levels. These are in-memory cooks. They exclude loading, cache I/O and rendering.
The first CookNormal at 2048 includes opening the device, pipeline setup and table upload.
Subsequent cases reuse the encoder. Each case prints its first pair separately, then
the nearest-rank p50 and p95 in microseconds over twenty pairs with alternating order.
Every pair must match byte for byte, including every cooked level.
