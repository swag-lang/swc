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
4. **Pixel asks little of the device.** Its needs are a level below those of Prism, so that a window opens on more computers than
   a 3D scene does.
5. **Speed on the GPU comes first.** No step makes a frame slower on a real device to simplify the code.

## Order

Each step leaves `master` working and is useful alone. The entries follow the order: 001 and 002 untangle Prism, 003 makes the module,
004 to 007 bring Pixel and GUI to it, 008 is the gate, 009 to 011 remove what is left.

## Entries

### design.gpu.001 — Take the embedded compiler out of the device

- Tags: #refactor #optim #gpu #build
- Evidence: on 2026-12-27, a release build of a 13-line script of `Prism.Canvas` takes 5.1 s, 44,334 functions and 15.3 MB. With the call of
  the compiler removed from `stagecompiler.swg`, it takes 2.8 s, 22,988 functions and 9.1 MB. The script never compiles a text.
- Evidence: importing Prism without using it costs 0.1 s and 0.1 MB more than importing GUI, so a smaller module gives no speed by
  itself.
- Next: make the device take the compiler of texts from its caller, as an interface that the renderer of Prism gives when it opens a device. A
  device without one refuses a text with a clear message.
- Done when: a script of `Prism.Canvas` contains no function of `std/compiler`, and the materials of Prism cook as before.

### design.gpu.002 — Leave the cook cache, streaming and Pixel out of the device

- Tags: #refactor #design #gpu #api
- Evidence: `src/device` names `Pixel.Image` and `Pixel.ExternalImage` 18 times, mostly to read a target back. It takes `Prism.Cook` for the
  shaders, the pipelines and the acceleration structures, and `Prism.Streaming` for transfers. It names nothing of GUI.
- Next: return raw texels with their format, and put the cook cache behind an interface of the device that Prism implements. Agree on the
  cache with the session that owns the cook before changing it.
- Done when: `src/device` imports only `core` and the bindings of the system, and names no type of the rest of Prism.
- Related: design.gpu.001

### design.gpu.003 — Move the device into `std/gpu`

- Tags: #refactor #gpu #api #build
- Evidence: the device layer has 54,671 lines of the 277,218 of Prism, 24,618 of them for `SoftGpu`.
- Next: move `src/device`, its tests and its help pages to `std/modules/gpu`, with the steps of `Canvas` (`Context`, `Frame` and the functions
  for shaders). The view and `Canvas.run` go to GUI. Read the module contract first, and warn the other sessions of the date.
- Done when: `std/gpu` depends on `core` and the bindings of the system only, Prism has no device code, a program computes on the GPU with
  `#import("gpu")` alone, and the scripts of `Canvas` import no Prism.
- Related: design.gpu.002, std.softgpu.001

### design.gpu.004 — Show a window with the device

- Tags: #feature #gpu #ui #windows #linux
- Evidence: Vulkan draws no window today: Prism gives its image to OpenGL. On Windows, the GUI presents through a DirectComposition swap chain
  that WGL fills through Direct3D 11 (`surfacecomposition.win32.swg`), which keeps the shadow and the transparency of a window.
- Evidence: two graphics cards in one computer refuse the exchange between Vulkan and OpenGL, and `Canvas` then copies each image
  (`67b43f2825`).
- Next: on Windows, test Vulkan drawing in the texture of the DirectComposition swap chain, imported as external memory, against a Vulkan
  swap chain, whose transparency a driver may not offer. On Linux, use a Vulkan swap chain on XCB.
- Done when: a window with transparency opens, resizes, moves between two screens and two graphics cards, and survives a device loss, on both
  systems, without a flash or a stale image.
- Related: design.gpu.003, platform.portability.066, std.gui.056

### design.gpu.005 — Write the shaders of Pixel in Swag

- Tags: #refactor #gpu #rendering
- Evidence: Pixel has 15 shader files in GLSL, 966 lines, that the driver compiles when a program starts.
- Next: write them in Swag, compiled with the module, and compare each one with `RenderCpu` on the parity scenes.
- Done when: every shader of the 2D renderer is in Swag, and an opened window compiles no text.
- Related: design.gpu.003

### design.gpu.006 — Draw Pixel with the device

- Tags: #feature #gpu #rendering
- Evidence: `RenderOgl` is 5,800 lines without its bindings, behind `Pixel.IRenderer`, which `RenderCpu` also implements. The painter does not
  know which one draws.
- Next: write `RenderGpu` for `IRenderer`: first rectangles and text, then clipping, layers, blur and backdrop, video planes and HDR, compressed
  textures and readback. Keep `RenderOgl` beside it for comparison until design.gpu.008.
- Done when: `RenderGpu` passes every test tagged `integration.renderer.opengl`, renamed for it, within the tolerances of today.
- Related: design.gpu.004, design.gpu.005, std.pixel.034, std.pixel.038

### design.gpu.007 — Share one device between the interface and Prism

- Tags: #feature #optim #memory #gpu #3d
- Evidence: Swag Scope opens a Vulkan device beside the OpenGL context of its window, and exchanges three images with semaphores.
- Next: let the application own the device, give it to `Prism.View` and to `Canvas`, and let the painter draw their targets as textures. State
  which queue and which thread submits, so that a slow 3D frame never holds the interface.
- Done when: Swag Scope and the scripts of `Canvas` draw 3D with one device, no external image and no copy.
- Related: design.gpu.006, std.prism.004

### design.gpu.008 — Compare both renderers on real devices, then switch

- Tags: #validate #optim #gpu #startup #memory #windows #linux
- Evidence: no measure says that Vulkan draws the interface faster. The sure gain is the end of the exchange between two APIs. Opening a small
  window could become slower.
- Next: measure both renderers on Intel, NVIDIA and AMD devices and on a computer with two of them: time to the first image, time of a frame on the
  processor and on the device, memory, and a long scroll. Fix what is slower.
- Done when: `RenderGpu` is no slower than `RenderOgl` in the time of a frame, any loss at the opening is explained and accepted by the
  owner, and it is the default of GUI on both systems.
- Related: design.gpu.006, design.gpu.007

### design.gpu.009 — Decide what a computer without a suitable device shows

- Tags: #design #robustness #gpu #ui
- Evidence: Prism asks for Vulkan 1.3 with dynamic rendering, timeline semaphores, descriptor indexing and depth clip control. An old driver, a
  virtual machine or a remote session may have less. OpenGL is no longer the way out once it is removed.
- Next: list what Pixel really needs from the device, and try `RenderCpu` as the way out for windows on such a computer, with its time for a full
  window at 4K. Direct3D 12 (std.prism.011) is the other candidate on Windows.
- Done when: the owner has chosen, and an application opens and stays usable where no suitable device exists.
- Related: design.gpu.004, std.prism.011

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
