# One GPU layer under Pixel and Prism

The goal is one access to the graphics card for the whole tree, and no OpenGL left. A new module, `std/gpu`, sits under
Pixel. Pixel, GUI and Prism draw with the same device, and every shader is written in Swag.

## Target

```text
prism     3D engine: scenes, materials, light, streaming ──→ compiler (swc)
gui       windows, controls, the Canvas view
pixel     2D drawing, text, images; keeps its CPU renderer
gpu       device, memory, commands, pipelines, windows output, SoftGpu, Canvas steps
core
```

| Module | Holds | Does not know |
| --- | --- | --- |
| `gpu` | Vulkan, later Direct3D 12, `SoftGpu` and `CpuDevice`, the steps of `Canvas` | `Pixel.Image`, GUI windows, scenes, the cook cache, the compiler |
| `pixel` | One 2D renderer over `gpu`, its shaders in Swag, and `RenderCpu` | 3D |
| `gui` | Windows shown by `gpu`, and the view of a `Canvas` | Prism |
| `prism` | The engine alone | Vulkan |

Rules:

1. **One device in a program.** An image drawn by Prism is a texture of the interface: no exchange between two APIs, no copy.
2. **Shaders are compiled with the program.** Only Prism plugs `swc` in, for the material variants known while it runs.
3. **`gpu` stays small.** It declares what it needs, such as "give me this shader" or "keep this pipeline", and Prism answers.
4. **Vulkan 1.3 is required.** A computer without a suitable device is not supported: the program stops with a clear error. No
   other renderer takes over. `RenderCpu`, `CpuDevice` and `SoftGpu` serve the tests, the drawing without a window and the code that asks
   for them.
5. **The GPU comes first.** No step makes the work of a device heavier to simplify the code.
6. **Everything is done and checked in the cloud.** No step waits for a graphics card. The checks run on Linux with lavapipe, the Vulkan
   driver that draws on the processor, under Xvfb and with the validation layers. The code for Windows is checked by `sema --os windows`, which runs
   nothing.

## Order

Each step leaves `master` working and is useful alone. The entries follow the order: 001 and 002 untangle Prism, 003 makes the module,
004 to 007 bring Pixel and GUI to it, 008 makes it the default, 009 to 011 remove what is left.

## Entries

### design.gpu.001 — Take the embedded compiler out of the device

- Tags: #refactor #optim #gpu #build
- Done: the device takes a shader compiler from Prism's renderer. A device without one can use precompiled stages or
  cooked shaders and reports a missing compiler on a cache miss. The Canvas example has no symbols from `std/compiler`.

### design.gpu.002 — Leave the cook cache, streaming and Pixel out of the device

- Tags: #refactor #design #gpu #api
- Done: the device owns native texel readbacks and exports native handles. Prism adapts them to Pixel. Transfer
  retirement, shader and pipeline stores, and profile reporting use interfaces or callbacks supplied by Prism.
  The device code depends on Core and the system bindings.
- Related: design.gpu.001

### design.gpu.003 — Move the device into `std/gpu`

- Tags: #refactor #gpu #api #build
- Done: `std/gpu` contains the device backends, tests, and recording part of Canvas. It imports Core and the system bindings.
  GUI owns the Canvas view and runner. `examples/scripts/gpu-compute.swgs` uses only `gpu`, and the Canvas example uses `gui` and `gpu`.
- Related: design.gpu.002, std.softgpu.001

### design.gpu.004 — Show a window with the device

- Tags: #feature #gpu #ui #windows #linux
- Done: `Gpu.VulkanWindow` presents an XCB swapchain on Linux. An Xvfb test compares the displayed colors before and after resize,
  closes the window, and checks for Vulkan validation errors and state mismatches.
- Done: the Windows backend imports DirectComposition buffers from the matching D3D11 adapter and presents after a shared GPU fence.
  The layer keeps the native window frame, shadow and premultiplied transparency. Windows semantic checking passes.
- Requires: Windows 11 build 22000 and WDDM 2.0 for the composition swapchain API. A native Windows driver run is still needed.
- Related: design.gpu.003

### design.gpu.005 — Write the shaders of Pixel in Swag

- Tags: #refactor #gpu #rendering
- Done: the window renderer uses stages compiled with Pixel from Swag. Its shader suite covers fills, clipping, layers, glyphs,
  video and HDR. Ordinary GUI and Canvas window startup uses those compiled stages.
- Related: design.gpu.003

### design.gpu.006 — Draw Pixel with the device

- Tags: #feature #gpu #rendering
- Evidence: `RenderOgl` is 5,800 lines without its bindings, behind `Pixel.IRenderer`, which `RenderCpu` also implements. The painter does not
  know which one draws.
- Done: 54 Vulkan cases cover the drawing scenes, persistent clipping, blend modes, cropped readback, worker ownership,
  oversized allocation recovery and stroke scratch reuse. They pass under lavapipe with validation and as Windows
  executables under Wine. The legacy native context, program, sampler and buffer state tests are handled by design.gpu.010.
- Related: design.gpu.004, design.gpu.005, std.pixel.034, std.pixel.038

### design.gpu.007 — Share one device between the interface and Prism

- Tags: #feature #optim #memory #gpu #3d
- Evidence: Swag Scope opens a Vulkan device beside the OpenGL context of its window, and exchanges three images with semaphores.
- Done: Scope and the Canvas showcase render 3D on the application device and sample their textures directly. Scope releases each frame
  with a graphics ticket. Its owner processes one requested 3D frame at a time and polls the preceding producer ticket.
  Cold upload, compilation and picking can still consume time on the owner thread.
- Related: design.gpu.006, std.prism.004

### design.gpu.008 — Make the new renderer the default of GUI

- Tags: #refactor #gpu #ui #windows #linux
- Done: `Application` creates `RenderGpu` for native windows by default. Scope, Capture and Vault passed their Linux qualification
  under Xvfb with lavapipe. Windows passes semantic checks and its executable reports Vulkan startup failures under Wine.
  Presenting a Windows window requires a DirectComposition adapter with Vulkan and D3D11 interop.
- Related: design.gpu.006, design.gpu.007

### design.gpu.009 — Refuse a computer without a suitable device

- Tags: #robustness #gpu #ui
- Done: Vulkan startup failures report the missing loader, driver, device, version or feature. Default GUI and Canvas launches
  report the error and exit with status 1. Interactive Windows launches also display a system message box.
  Tests without a usable driver exercise the ordinary window and Canvas entry points. Software rendering remains explicit.
- Related: design.gpu.008

### design.gpu.010 — Remove OpenGL

- Tags: #refactor #gpu #build
- Evidence: `src/device/ogl` has 28,251 lines, 22,451 of them bindings. It also reaches `application.swg`, `surface.swg` and
  `surfacecomposition.win32.swg` of GUI, the external images of `IRenderer` and of the Vulkan device, the eight Pixel examples, 42 test files, the
  generator `tools/std/ogl` and its data, and pages of the documentation.
- Next: after design.gpu.008 and design.gpu.009, delete the renderer, its bindings, its generator, the WGL and EGL code and the exchange of
  images. Move the examples to `RenderGpu`. Close the entries of `std.ogl` and those that only concern OpenGL.
- Done when: no source, tool, test or page of the repository names OpenGL, WGL, EGL or GLSL, except the readers of files
  that use the numbers of OpenGL, such as KTX, and the SPIR-V instruction set that has GLSL in its name.
- Related: std.ogl.001, std.ogl.002, std.pixel.029, std.pixel.035

### design.gpu.011 — Clean what the move leaves behind

- Tags: #refactor #dedup #doc #api
- Next: once OpenGL is gone, remove from `IRenderer` what served two APIs, find what Prism and Pixel do twice (uploads, atlases, render target pools,
  readback), and write the reference pages of `std/gpu`. Move this document's target to `docs/design` and update the README files.
- Done when: each mechanism of the GPU exists once, the public API of the three modules is reviewed as one contract, and this file has no
  entry left.
- Related: design.gpu.010
