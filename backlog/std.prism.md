# `std/prism`

`prism` is the 3D rendering module, the counterpart of `std/pixel` for 2D. It owns the scene
model, asset import, the renderer, and the GPU abstraction under them.

The module is split in two by one rule. The **device layer** (`src/device/<api>/`) is the only
code that may import a graphics API module such as `Ogl`, a future Vulkan binding, or Direct3D 12.
Each backend implements one portable device contract. Everything else is **portable** and sees
only that contract: shaders as backend-neutral assets, frame and pass scheduling, the renderer,
the scene, and import. A new backend must not require a change above the device layer. A portable
feature must not reach past the contract to a backend.

The first goal is narrow: Swag Scope opens a simple glTF scene and shows it, rendered by
`prism` through its OpenGL backend. The proof of concept reads each frame back and hands it to
`std/gui` as an image; std.prism.004 removes that copy. The viewer side is
tracked in [app.scope.model.md](app.scope.model.md). Entries after std.prism.008 describe the
modern engine that the first slice must not prevent; they are not part of that slice.

### std.prism.001 — Enforce the device-layer boundary with a test

- Evidence: `bin/std/modules/prism` keeps every `Ogl` call under `src/device/ogl/`, but nothing
  checks it. `src/device/selection.swg` is the only portable-facing file that names a backend.
- Next: add a functional test that scans the module sources and fails when a file outside
  `src/device/<api>/` imports or names a graphics API module.
- Done when: the test rejects a deliberate `using Ogl` placed in a portable file.
- Related: std.prism.002

### std.prism.002 — Test the device contract against a recording device

- Evidence: `Prism.IDevice` and `Prism.CommandList` exist, but only the OpenGL backend exercises
  them, so a portable change cannot be tested without a driver.
- Next: add a recording stub that implements `Prism.IDevice` in the tests, and assert the command
  stream the renderer records for a known scene (passes, pipelines, uniforms, draws).
- Done when: renderer changes are covered by a functional test that needs no graphics driver.
- Related: std.prism.001, std.prism.008

### std.prism.003 — Validate the OpenGL device backend on Windows

- Evidence: `Prism.OglDevice` renders into offscreen targets of a private OpenGL 3.3 context
  borrowed from `Pixel.RenderOgl`. Its integration tests (`ogldevice.swg`, `renderer.swg`,
  `view.swg`, tag `integration.renderer.opengl`) pass on Linux with EGL; they have not run on
  Windows, where the context comes from a hidden WGL window.
- Next: run the three integration tests on Windows and fix what differs.
- Done when: the tests pass on Windows and Linux.
- Related: std.prism.002, std.prism.004

### std.prism.004 — Hand rendered frames to `std/gui` without a CPU copy

- Evidence: `Prism.View` renders on its own thread with its own context, then reads each frame
  back into a `Pixel.Image` that the GUI uploads again. Windows can already share OpenGL contexts
  across threads (`renderogl.sharing.win32.swg`, `RenderOglPeerContext`, `RenderOglSharedFence`,
  used by `gui/src/controls/pdf/pdfraster.win32.swg`); Linux has no equivalent, and `std/gui` has
  no control that shows an externally rendered GPU texture.
- Next: open the view's context in the GUI renderer's share group and publish the color texture
  with a fence instead of reading it back. Specify the smallest generic surface contract in
  `std/gui` (acquire the latest ready frame, release it, resize) so that `gui` never depends on
  `prism`. Add the GLX or EGL share group needed on Linux.
- Done when: Swag Scope shows a `prism` scene on Windows and Linux with no readback in the frame
  path, and the interface stays responsive while it renders.
- Related: std.prism.003, app.scope.model.001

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

### std.prism.007 — Shade with normal, occlusion and emissive maps

- Evidence: `Prism.Renderer` draws a scene through the device contract only, with GGX
  metallic-roughness shading, one directional light that follows the camera, a sky and ground
  ambient term, base color textures and 4x MSAA. It ignores normal, occlusion,
  metallic-roughness and emissive textures, alpha modes, and vertex colors.
- Next: import those maps in std.prism.006 and sample them in `renderer/shaders/forward.frag`,
  generating tangents when a primitive has none.
- Done when: a published glTF sample that uses every map renders with each map visibly applied.
- Related: std.prism.006, std.prism.008

### std.prism.008 — Render deterministically without a GPU for tests

- Evidence: repository headless tests and goldens use the CPU renderer of `std/pixel`, so a
  `prism` golden cannot depend on a graphics driver. The OpenGL integration tests already run on
  a sandbox without a GPU through Mesa's software rasterizer behind EGL, but its output is not
  guaranteed to match across Mesa versions or Windows drivers.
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
