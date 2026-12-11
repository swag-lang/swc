# `std/prism`

`prism` is the planned 3D rendering module, the counterpart of `std/pixel` for 2D. It will own
the scene model, asset import, the renderer, and the GPU abstraction under them.

The module is split in two by one rule. The **device layer** (`src/device/<api>/`) is the only
code that may import a graphics API module such as `Ogl`, a future Vulkan binding, or Direct3D 12.
Each backend implements one portable device contract. Everything else is **portable** and sees
only that contract: shaders as backend-neutral assets, frame and pass scheduling, the renderer,
the scene, and import. A new backend must not require a change above the device layer. A portable
feature must not reach past the contract to a backend.

The first goal is narrow: Swag Scope opens a simple glTF scene and shows it, rendered by
`prism` through its OpenGL backend and handed to `std/gui` without a CPU copy. The viewer side is
tracked in [app.scope.model.md](app.scope.model.md). Entries after std.prism.008 describe the
modern engine that the first slice must not prevent; they are not part of that slice.

### std.prism.001 — Create the module and enforce the device-layer boundary

- Evidence: `bin/std/modules` has no 3D module. `std/pixel` mixes its OpenGL renderer and its
  portable painter in one tree, and nothing checks which files may import `Ogl`.
- Next: add `bin/std/modules/prism` with `module.swg`, a portable tree, and `src/device/ogl/`.
  Add a test that fails when a file outside `src/device/` imports a graphics API module.
- Done when: the empty module builds in `release` and `devmode`, and the boundary test rejects a
  deliberate `using Ogl` placed in a portable file.
- Related: std.prism.002

### std.prism.002 — Define the portable GPU device contract

- Evidence: `Pixel.IRenderer` is a 2D immediate-mode painter interface. It has no buffers,
  pipelines, depth targets, or command recording, so it cannot carry a 3D renderer.
- Next: specify `Prism.IDevice` in the explicit style of Vulkan and Direct3D 12: buffers, textures,
  samplers, shader modules, pipeline states, offscreen color and depth targets, command lists
  recorded then submitted, and fences. Resources are handles, not backend objects. Write down
  which parts OpenGL emulates (command lists replayed on submit, implicit barriers) so that
  explicit APIs are the reference model and OpenGL is the reduced case.
- Done when: the contract and its ownership, threading, and failure rules are documented in the
  module, and a portable test records and submits a clear-and-draw command list against a
  recording stub device.
- Related: std.prism.001, std.prism.003, std.prism.010

### std.prism.003 — Implement the OpenGL device backend

- Evidence: `std/ogl` exposes OpenGL up to 4.6 and `std/pixel` already creates contexts and
  offscreen targets with it.
- Next: implement `Prism.IDevice` over OpenGL 4.5 core with direct state access: buffers,
  immutable textures, framebuffer objects with depth, program pipelines, vertex input, and fence
  sync. Keep every `Ogl` call in `src/device/ogl/`.
- Done when: the backend runs the std.prism.002 command list test on a real context on Windows
  and Linux and reads back the expected pixels.
- Related: std.prism.002, std.prism.004

### std.prism.004 — Hand rendered frames to `std/gui` without a CPU copy

- Evidence: Windows already shares OpenGL contexts across threads.
  `renderogl.sharing.win32.swg` defines `RenderOglPeerContext` and `RenderOglSharedFence`, and
  the PDF rasterizer (`gui/src/controls/pdf/pdfraster.win32.swg`) uses them. There is no Linux
  equivalent, and `std/gui` has no control that shows an externally rendered GPU texture.
- Next: render each `prism` frame on its own thread in a context shared with the GUI renderer,
  and publish the color texture with a fence. Specify the smallest generic surface contract in
  `std/gui` (acquire the latest ready frame, release it, resize, forward input) so that `gui`
  never depends on `prism`. Add the GLX or EGL share group needed on Linux.
- Done when: a GUI test window shows an animated `prism` scene while the interface stays
  responsive, on Windows and Linux, with no readback in the frame path.
- Related: std.prism.003, app.scope.model.001

### std.prism.005 — Define the portable scene model

- Evidence: there is no Swag type for a node hierarchy, mesh, material, camera, or light.
- Next: add a data-oriented scene: nodes with local and world transforms, meshes with indexed
  primitives and vertex attributes, metallic-roughness materials with texture references,
  perspective and orthographic cameras, punctual lights, and world bounds. Keep the scene free of
  any device handle; the renderer owns the GPU copies.
- Done when: a scene can be built in code, its world transforms and bounds are tested, and it is
  usable by both the renderer and a non-rendering inspector.
- Related: std.prism.006, std.prism.007

### std.prism.006 — Import glTF 2.0 scenes

- Evidence: glTF 2.0 is the open interchange format for real-time 3D, and Swag Scope cannot open
  any 3D file today.
- Next: read `.gltf` with embedded or sibling buffers and `.glb`, then build the std.prism.005
  scene: the node tree, meshes, accessors, metallic-roughness materials, and PNG or JPEG textures
  decoded by `std/pixel`. Enforce byte, node, and vertex limits, support cancellation, and report
  each unsupported extension by name instead of failing the whole file.
- Done when: small published glTF samples with recorded licences import with the expected node,
  mesh, material, and triangle counts, and malformed files fail with a located error.
- Related: std.prism.005, app.scope.viewers.011

### std.prism.007 — Render a scene with a minimal forward renderer

- Evidence: the first Scope slice needs a correct picture, not the scalable pipeline.
- Next: draw a std.prism.005 scene through the device contract only: depth testing, MSAA,
  metallic-roughness shading with one directional light and a constant environment term, base
  color, normal, and occlusion textures, and a background from the active GUI palette. Author the
  shaders as portable assets that each backend translates or compiles.
- Done when: an imported sample renders the same picture through the OpenGL backend on Windows
  and Linux, and the renderer contains no backend-specific code.
- Related: std.prism.003, std.prism.006, std.prism.008

### std.prism.008 — Render deterministically without a GPU for tests

- Evidence: repository headless tests and goldens use the CPU renderer of `std/pixel`, so a
  `prism` golden cannot depend on a graphics driver.
- Next: decide between a CPU backend of `Prism.IDevice`, consistent with `Pixel.RenderCpu`, and a
  Vulkan software driver once std.prism.010 exists. Record the choice and its precision limits.
- Done when: a headless golden renders an imported sample to the same image on every test
  machine.
- Related: std.prism.002, std.prism.007

### std.prism.009 — Schedule passes with a frame graph

- Evidence: a single forward pass needs no scheduling, but shadows, depth prepasses, and
  post-processing need resource lifetimes and barriers that hand-written code gets wrong.
- Next: add a portable frame graph in which each pass declares its reads and writes. The graph
  orders passes, derives barriers through the device contract, and reuses memory for transient
  targets.
- Done when: the std.prism.007 renderer runs as a graph of passes, and adding a pass needs no
  manual barrier or resource lifetime code.
- Related: std.prism.002, std.prism.007

### std.prism.010 — Add a Vulkan device backend shared with the OpenGL GUI

- Evidence: OpenGL has no multithreaded command recording, and bindless resources and mesh
  shaders exist there only as vendor extensions. Vulkan 1.3 provides dynamic rendering,
  synchronization2, descriptor indexing, and buffer device addresses.
- Next: generate a Vulkan binding module from the Khronos registry as `std/ogl` is, then
  implement `Prism.IDevice` over it in `src/device/vulkan/`. Share the rendered image with the
  OpenGL GUI through `GL_EXT_memory_object` and `GL_EXT_semaphore`.
- Done when: the same scenes render through Vulkan and OpenGL with no change above the device
  layer, and Scope shows the Vulkan result without a CPU copy.
- Related: std.prism.002, std.prism.004

### std.prism.011 — Add a Direct3D 12 device backend

- Evidence: Direct3D 12 is the native explicit API on Windows and the reference for some
  drivers and tools.
- Next: implement `Prism.IDevice` in `src/device/d3d12/` and share its output with the OpenGL GUI
  through `WGL_NV_DX_interop2`, or by moving the GUI to the same device.
- Done when: the same scenes render through Direct3D 12 on Windows with no change above the
  device layer.
- Related: std.prism.002, std.prism.010

### std.prism.012 — Render large scenes from the GPU

- Evidence: CPU-issued draws and whole-mesh culling stop scaling at millions of triangles or
  many thousands of objects, which a 3D viewer meets with scans and CAD exports.
- Next: keep scene data in GPU buffers, cull with a compute pass (frustum, then occlusion
  against a hierarchical depth pyramid), and issue indirect draws. Split meshes into meshlets
  grouped in a level-of-detail hierarchy.
- Done when: a scene of at least 50 million triangles stays interactive in Scope on a mid-range
  GPU, and the CPU frame cost does not grow with object count.
- Related: std.prism.009, std.prism.010
