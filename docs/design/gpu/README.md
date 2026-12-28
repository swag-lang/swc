# One GPU layer under Pixel and Prism

A desktop application owns one Vulkan device. Pixel draws its interface on that device, Canvas
records graphics and compute work on it, and Prism supplies scene textures that Pixel samples
directly. Pixel also supplies the explicit CPU renderer used by headless applications and goldens.

| Module | Responsibility |
| --- | --- |
| [Gpu](../../../std/modules/gpu/module.swg) | Devices, resource handles, uploads, command recording, queues, presentation and Canvas stages. |
| [Pixel](../../../std/modules/pixel/module.swg) | Images, vector drawing, glyph atlases and the Vulkan and CPU painter implementations. |
| [GUI](../../../std/modules/gui/module.swg) | Windows, controls, Canvas views and application lifetime. |
| [Prism](../../../std/modules/prism/module.swg) | Scenes, material variants, streaming, lighting and the shader and pipeline stores. |

## Ownership and presentation

GUI owns the device and the window outputs, and destroys the outputs before closing the device.
Window rendering moves through the application thread. The application opens Vulkan 1.3 when it
creates its first native window. A startup error identifies the unavailable loader, driver, device,
version or capability.

Linux uses an XCB swapchain. Windows uses DirectComposition through shared D3D11 textures and fence
timelines. That presentation API requires Windows 11 build 22000 and a compatible WDDM 2.0 adapter.
The [window output contract](../../../std/modules/gpu/help/02-window-output.md) describes the two host paths.

Prism.View lends its finished color target to the GUI painter. The presenter hands the lease back
with the graphics ticket from its last use. The owner polls the preceding producer ticket before
submitting another frame. Initial uploads, material preparation and explicit picking can occupy the
owner thread. The independent View worker can publish an explicit CPU readback for offscreen clients.

## Shaders and resources

Ordinary Pixel, GUI and Canvas stages are compiled with the program. Prism installs a compiler and
stores for material variants that are discovered during scene rendering. Gpu takes those services
through interfaces and keeps its dependency on Core and the system bindings.

Both renderers create resources and record barriers through Gpu. Frame rings hold submission tickets
for resource reuse. Pixel pools painter targets by size and format. Prism's render graph pools and
aliases attachments by pass lifetime. The shared conversion from an owned Gpu readback to a Pixel
image lives in Pixel, alongside its row order and pixel formats.

Start with the [device contract](../../../std/modules/gpu/help/01-device-contract.md), the
[standalone compute example](../../../examples/scripts/gpu-compute.swgs), or the
[Canvas shader showcase](../../../examples/scripts/shaders.swgs).

## Windowless compute

[ComputeContext](../../../std/modules/gpu/src/computecontext.swg) records a named compute function
against a borrowed device. The compiler checks the declared parameter type. Named synchronous
helpers can automatically use read-only storage when a record exceeds the device's push budget.
The helpers manage input transfer, run the shader and publish a private output after completion.
Named `Canvas.Context.dispatch` uses the same storage variant for oversized arguments.
Its mapped argument buffer survives until `begin` or `close` invalidates the list. The device
keeps that buffer alive through submissions already accepted on its queue.
[The typed example](../../../examples/scripts/gpu-compute-typed.swgs) uses SoftGpu by default
and accepts `hardware` to require a physical adapter. The context counts recorded dispatches,
pipeline creation and reuse, and the host bytes, submissions and waits of synchronous buffer calls.

[ResidentCompute](../../../std/modules/gpu/src/residentcompute.swg) records a bounded sequence of
passes on one graphics-queue list, orders their declared whole-resource dependencies and retains
device data until observation. Submit and retire the ticket explicitly when the next consumer
stays on device. Observe a buffer to copy once at the end and publish the completed host bytes.
[The typed resident example](../../../examples/scripts/gpu-resident-compute.swgs) uploads a slice,
allocates one intermediate, records two named passes and observes the final values. Typed resident
buffers carry their element counts and ownership, and the two-buffer transform supplies descriptors,
rounds the extent and derives the read/write dependencies. `bindLayer` exposes one layer of a
2D storage array to `Swag.Shader.image2D` with local coordinates and orders transitions at
that layer. `bindLayerRange` exposes a contiguous range to `Swag.Shader.image2DArray` when
the range contains multiple layers. Nonidentical ranges that overlap use mip-wide barriers.
The recorder rejects a known mismatch between the shader image dimension and the view
before it records the pass.
`Gpu.createStorageTextureLayers` offers the same restricted views through the optional
`Gpu.IStorageTextureLayers` device interface.

The [explicit GPU loop](../../../examples/scripts/parallel-compute-gpu.swgs) uses the fixed-array subset of `parallel for #gpu`. The compiler emits guarded SPIR-V for
supported arithmetic and bitwise expressions of the absolute index. The example links Gpu
to supply the optional hardware provider. If Vulkan cannot open a suitable adapter, the demo reports
the startup reason and exits cleanly.
The GPU also supports checked unsigned sum, minimum and maximum reductions over one contiguous input,
bounded rectangular outputs for `Swag.grid2` and volumetric outputs for `Swag.grid3`.
Rectangular kernels can read immediate neighbors with clamped, periodic, mirrored or constant
borders. A forced unsigned map can use two independent read-only inputs. A missing provider or
device fails the forced operation before it changes the destination. Each reduction includes the
initial value once and publishes it after merging.

`Swag.chooseCompute` compares native work, startup, pipeline creation, transfers, submission and
visibility costs without opening a device. Pixel's `ImageBatch` accepts a workload-specific profile
for opt-in Auto selection. A small host job or a batch without a profile uses CPU. The native and
device variants read the same immutable input, so Auto may recover from a failed device attempt
before returning any output. `Pixel.ImageBatchTrace` reports the reason, actual device, transfers,
barriers, submissions and waits for completed batches. `Swag.setParallelComputeProfile` opts proven
affine fills, bitwise maps and strict scalar `f32` maps into the same calculation. The `f32`
grid path accepts one or two immutable sources and immediate neighbors with clamp, wrap,
mirror or a literal `sampleOr` border. A pointwise `Swag.grid3` map may use one or two
immutable `f32` inputs. The estimate counts every input upload and the final readback.
`#cpu` bypasses placement.
`Gpu.withParallelAutoCompute` lazily reuses its device and exact cached pipelines within a scope.
`Swag.traceParallelPlacement` reports the last eligible loop's reason and any error that led to
native execution. Without a selected provider the original loop runs on the native pool.

Compare soft and physical execution separately. Use the checkout's Release compiler from the
repository root. These commands exercise Fluid and all six scenes offscreen, the explicit
parallel loop on hardware, and the Pixel compute fixtures.

```text
swc test -f examples/scripts/shaders.swgs -bc release -e native
python tools/tool.py std test gpu -bc release --test-tag integration.compute.parallel.hardware
python tools/tool.py std test pixel -bc release --test-tag integration.image.compute.hardware
```

Set `SWAG_TEST_FLUID_VULKAN=1` for the first command to require a physical adapter and enable
validation. Set `SWAG_TEST_FLUID_TRACE=1` to print the pressure dispatches, barriers, copies and
waits. On a multi-adapter host, set `SWAG_VULKAN_ADAPTER` to a case-sensitive substring of the
adapter name to run each test on the intended device. The [image compute benchmark](../../../bench/image-compute-benchmark/README.md) measures
through completion and host visibility.

The [parallel CPU example](../../../examples/scripts/parallel-compute.swgs) computes the same 13
integers, `100 + 3*i`, as the standalone Vulkan example and checks the exact output. It uses only
the runtime and can run without a display or Vulkan installation. The Vulkan example records the
device commands explicitly and uses a separate invocation.

The [windowless Pixel example](../../../examples/scripts/pixel-compute.swgs) uses the CPU image
operations to crop, resize, invert and count grayscale samples. It checks both the exact image
and the histogram, so a change in a stage is visible at the point where host code reads it. The
[resident Pixel batch](../../../examples/scripts/pixel-compute-batch.swgs) compares CPU and forced
GPU placement for crop, resize, gamma and histogram.

## Validation

`Gpu.DeviceFeatures.supportsStrictFloat32()` reports whether an adapter can honor
`Swag.Shader.StrictFloat32`. Portable placement checks these modes before shader
execution and can recover on CPU before publishing output.

Linux window integration uses Xvfb with lavapipe and the Khronos validation layer. It exercises
resize, shared Canvas and Prism frames, and the startup path without a usable driver. Windows
semantic checks cover the native presentation path. Wine runs the Windows offscreen Vulkan and
startup tests. Active DirectComposition presentation needs a native Windows driver with compatible
D3D11 texture and fence imports.

The [Pixel coverage matrix](../../../std/modules/pixel/tests/image-processing-coverage.md) lists the CPU oracles and the device evidence
required for each operation family.

Run the [headless compute check](../../../tools/std/gpu/headless-compute.py) on glibc Linux to
exercise the compute examples in separate native processes without a usable Vulkan ICD.
It verifies that the Pixel batch selects CPU in Auto and that the forced GPU loop reports the
unavailable device. It keeps the loader trace and output for each process.

```sh
python tools/std/gpu/headless-compute.py --output-dir /absolute/path/to/new-headless-results
```

On x86-64 Linux, add `--without-loader` to run a second pass in a Bubblewrap filesystem with the
native executable and its glibc libraries. This exercises the missing `libvulkan.so.1` path.
Pass `--software-icd /path/to/manifest.json` to check the explicit Vulkan fill on a software adapter
and verify that the forced GPU loop rejects that adapter.

The [Fluid fixture](../../../tools/std/gpu/fluid.swgs) counts stores on SoftGpu, compares the
five stages against CPU stencils, and records the Canvas pressure commands. The Vulkan selection
compares the same texels and padding by reading back each stage. The
[scene fixture](../../../tools/std/gpu/shader-scenes.swgs) renders and reads back one offscreen
frame from each of the six scenes. Run its Vulkan selection on a host with the intended adapter
and the Khronos validation layer. Select the fixture file so the tests loaded from the showcase
run separately. Append `--run-arg "scene=Black Hole"` to check a single scene.

```sh
swc test -f tools/std/gpu/fluid.swgs --test-file fluid.swgs --test-tag integration.renderer.vulkan -e native -bc release
swc test -f tools/std/gpu/shader-scenes.swgs --test-file shader-scenes.swgs --test-tag integration.renderer.vulkan -e native -bc release
```
