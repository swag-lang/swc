# Texture residency under camera motion

This replay compares whole-mip streaming with virtual base-color pages under the same 2 MiB
texture cap. A 256 × 256 orthographic view moves across a 2,048 × 2,048 procedural RGBA8 facade.
It sees 1/64 of the map and requests mip zero. The 80-frame route pans, pauses, reverses and
teleports to a patch it has left behind. The camera holds for the last 16 frames after each
teleport.

The benchmark writes a whole-mip KTX2 and a virtual page pack from the same source with Prism's
linear-light mip filter. It checks the unbounded whole-mip chain against an eager reference at
both ends of the route. Each measured leg starts with a fresh renderer and 24 warm-up draws at
the first position. The default order is whole mips, virtual pages, virtual pages, whole mips.
The two delivery paths use Prism's regular image or page streamer. Virtual feedback is
serviced once after each image is read. The page atlas reserves 22 fine slots and packs the
coarse tail into its own layer.

Run from the repository root with the Release compiler.

```sh
python3 bench/render-benchmark/residency/run.py --backend vulkan --output /tmp/prism-residency
```

Set `SWAG_PRISM_VALIDATION=1` for a validation replay. Use `--backend cpu --frames 8` for a short
software check, or `--reuse` to skip rebuilding an unchanged executable. Keep at least 256 MiB
of free space after the inputs and executable have been written for the Vulkan shader cache.

`samples.csv` records each frame's camera position, mean absolute display RGB error against
the eager reference, visible mip deficit, fraction of the view covered by resident mip-zero
texels, and device bytes for the active texture allocation. It records whole-device used bytes
separately where Vulkan provides them. The console reports the first frame at or below two RGB
levels of error after each teleport. A frame count of zero means the destination was already
available on the teleport frame.

Submit timings are CPU wall time in the render call. Draw/read timings include a blocking
image readback, and page service is measured separately. The physical texture sizes come from
the device's allocation requirements sampled after each draw. This scenario covers one
base-color facade at one source texel per output pixel. The remaining scenarios and hardware
measurements are tracked under `std.prism.validation.036`.
