# BC7 CPU and GPU benchmark

This probe encodes the same image with Pixel's parallel CPU BC7 encoder and the Vulkan
compute encoder. It decodes both outputs and reports RGBA PSNR in 8-bit sample space as
well as host time to completed, readable blocks. A PSNR difference at most 0.5 dB is the
project's quality target; do not claim a speedup at equivalent quality when it is larger.
Inspect cutout coverage and texture appearance separately: RGBA PSNR alone does not establish
equivalent visual quality.

Build the checkout-local compiler with `python tools/tool.py swc`. From the repository root,
run the following in PowerShell, replacing the image with an absolute path to a 2048 × 2048
texture. Repeat with representative opaque, multicolored, noisy and alpha textures. Use the
same input, compiler, worker limit and machine for both encoders.

For a reproducible synthetic input, this command creates a new 2048 × 2048 PNG without extra
dependencies. Add `--alpha` and choose another filename for a binary cutout variant. The tool
refuses to overwrite a file. These inputs supplement real textures; they do not represent a
complete image corpus.

The latest physical-device comparison is in [reports/windows.md](reports/windows.md).

```powershell
python bench/bc7-benchmark/generate.py C:\absolute\path\bc7-opaque.png
```

```powershell
$env:SWAG_VULKAN_ADAPTER = "NVIDIA"
& .\tools\compiler\swc\.output\release\swc.exe run -f bench/bc7-benchmark/bc7.swgs -e native -bc release --run-arg 'C:\absolute\path\texture.png' --run-arg gpu --run-arg 5
```

The `gpu` backend requires a physical Vulkan compute adapter and fails if none is available.
Select the adapter using `SWAG_VULKAN_ADAPTER`; run once per adapter. Use `softgpu` with a
small image for a correctness check. It prints `quality_only=true` and omits all timing fields. For example,
on Linux from the repository root:

```sh
tools/compiler/swc/.output/release/swc run -f bench/bc7-benchmark/bc7.swgs -e native -bc release --run-arg "$PWD/std/modules/pixel/tests/fixtures/png/basi0g08.png" --run-arg softgpu --run-arg 1
```

Each process runs one first sample followed by the requested number of warm samples, from 1
to 100. CPU and GPU calls alternate, CPU first. Image loading, conversion to RGBA8, hashing,
decoding and PSNR are outside the timing. Each GPU sample includes upload, dispatch, wait,
readback and output construction. The first call also allocates the buffers and prepares the
pipeline. Warm samples reuse the device and encoder.
The encoder retains its last buffers for images that fit when their combined upload and
readback sizes stay within 1/64 of available host memory. Larger allocations are released
after the call. The shader writes to device-local memory before a separate readback copy. Device startup and encoder opening are printed separately.
The CPU call uses the encoder's default parallel worker pool. Times are nanoseconds, with
nearest-rank p50 and p95 of the warm samples. Five warm samples are a quick check; use at least
20 for a performance report and repeat in fresh processes on an otherwise idle machine.

The output identifies the adapter and driver, image dimensions, hash of the converted input,
shader hash, and hashes of both compressed results. All later samples must match their first
result. The mode rows count blocks in modes zero through seven, in order. PSNR is calculated
across all four channels, including opaque alpha; an exact match is
reported as 99 dB. The CPU and GPU hashes need not match. Report image source, image hash,
revision, OS, CPU, GPU, driver, worker count and all timing and quality fields with results.
The shader and CPU search the same BC7 mode families using different fitting algorithms, so
their quality and compressed bytes can differ.

## Prism cooking on physical Vulkan hardware

Run from the repository root with the adapter selected as above.

```powershell
python tools/tool.py std test prism -bc release --test-file bc7cook.hardware.swg --test-tag integration.image.compute.hardware --no-test-jit
```

This opt-in test loads the three 2048 × 2048 images in the Avocado GLB fixture.
It also starts new chains at 1024 and 512 using Prism's mip filter. Each trial
calls `TextureCook.cook` on decoded pixels. The CPU path encodes every level.
The Vulkan path encodes the opaque base level and uses the CPU for reduced
levels. The test checks that GPU encoding actually ran and the reduced levels
match byte for byte. It re-encodes and verifies the base bytes outside the timed
region to report RGBA PSNR.

Only the first Vulkan sample of the first image includes device opening. Disk
and driver caches may already be populated. The remaining cases reuse that
device. Times are microseconds, with five warm samples per case after the
first pair. These measurements exclude scene loading, pack publication and
streaming. They measure serial cooking of one chain at a time.
