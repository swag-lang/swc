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

The [parallel CPU example](../../../examples/scripts/parallel-compute.swgs) computes the same 13
integers, `100 + 3*i`, as the standalone Vulkan example and checks the exact output. It uses only
the runtime and can run without a display or Vulkan installation. The Vulkan example records the
device commands explicitly and uses a separate invocation.

The [windowless Pixel example](../../../examples/scripts/pixel-compute.swgs) uses the CPU image
operations to crop, resize, invert and count grayscale samples. It checks both the exact image
and the histogram, so a change in a stage is visible at the point where host code reads it.

## Validation

Linux window integration uses Xvfb with lavapipe and the Khronos validation layer. It exercises
resize, shared Canvas and Prism frames, and the startup path without a usable driver. Windows
semantic checks cover the native presentation path. Wine runs the Windows offscreen Vulkan and
startup tests. Active DirectComposition presentation needs a native Windows driver with compatible
D3D11 texture and fence imports.

The [Pixel coverage matrix](pixel-coverage.md) lists the CPU oracles and the device evidence
required for each operation family.

Run the [headless compute check](../../../tools/std/gpu/headless-compute.py) on glibc Linux to
exercise the three compute examples in separate native processes without a usable Vulkan ICD.
It checks the loader trace for each process and keeps the trace and command output together.

```sh
python tools/std/gpu/headless-compute.py --output-dir /absolute/path/to/new-headless-results
```

On x86-64 Linux, add `--without-loader` to run a second pass in a Bubblewrap filesystem with the
native executable and its glibc libraries. This exercises the missing `libvulkan.so.1` path.

The [Fluid fixture](../../../tools/std/gpu/fluid.swgs) counts stores on SoftGpu, compares the
five stages against CPU stencils, and records the Canvas pressure commands. The Vulkan selection
compares the same texels and padding by reading back each stage. The
[scene fixture](../../../tools/std/gpu/shader-scenes.swgs) renders and reads back one offscreen
frame from each of the six scenes. Run its Vulkan selection on a host with the intended adapter
and the Khronos validation layer. Append `--run-arg "scene=Black Hole"` to check a single scene.
