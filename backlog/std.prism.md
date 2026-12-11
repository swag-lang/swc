# `std/prism`

`prism` is the 3D rendering module, the counterpart of `std/pixel` for 2D. It owns the scene
model, asset import, the renderer, and the GPU abstraction under them.

The module is split in two by one rule. The **device layer** (`src/device/<api>/`) is the only
code that may import a graphics API module such as `Ogl`, a future Vulkan binding, or Direct3D 12.
Each backend implements one portable device contract. Everything else is **portable** and sees
only that contract: shaders as backend-neutral assets, frame and pass scheduling, the renderer,
the scene, and import. A new backend must not require a change above the device layer. A portable
feature must not reach past the contract to a backend.

Performance and parallelism are design constraints from the first line, not later
optimizations. The long-term target is a game engine, where rendering is one part of a frame whose
CPU work (simulation, animation, physics, audio, streaming) runs on every core. Prism therefore
follows these rules even while the engine is small:

- Prism uses the parallelism of the language and its runtime (`parallel for`, `Swag.Task`,
  `Swag.TaskGroup`, `Swag.Executor`) through the task graph of `std/core`, and never builds a
  scheduler, thread pool or job system of its own. When the runtime falls short, the fix goes into
  `bin/runtime` under [language.parallelism.md](language.parallelism.md), so every Swag program
  gains it.
- A frame is a dependency graph of short jobs scheduled by `Core.Threading.TaskGraph`
  (std.core.064), and the render graph of passes is part of that same graph, not a
  separate scheduler: CPU jobs such as culling or command recording and GPU passes are nodes with
  data edges. Nothing in Prism blocks a worker to wait for another job.
- Rendering never reads the authored `Prism.Scene` while it changes. An extract step copies what
  a frame needs into a render world laid out for iteration (arrays of transforms, bounds, draw
  keys), so simulation of frame N can run while frame N - 1 is recorded and frame N - 2 is on the
  GPU (std.prism.015).
- Commands are recorded in parallel into independent `Prism.CommandList` values, one per job, and
  only submission is serialized, on the thread that owns the device (std.prism.014). The command
  list is backend-neutral data so that this holds for OpenGL, whose context is single-threaded, as
  well as for Vulkan and Direct3D 12.
- The steady state of a frame allocates nothing: per-frame memory comes from frame arenas and
  rings reset when the GPU has finished with the frame.
- Every phase is measured: a frame reports the time of its jobs and passes, and a change to a hot
  path is kept only if it wins in a measurement.

The first goal is narrow: Swag Scope opens a simple glTF scene and shows it, rendered by
`prism` through its OpenGL backend. The proof of concept reads each frame back and hands it to
`std/gui` as an image; std.prism.004 removes that copy. The viewer side is
tracked in [app.scope.model.md](app.scope.model.md). Entries after std.prism.008 describe the
modern engine that the first slice must not prevent; they are not part of that slice.

### std.prism.003 — Validate the OpenGL device backend on Windows

- Evidence: `Prism.OglDevice` renders into offscreen targets of a private OpenGL 3.3 context
  borrowed from `Pixel.RenderOgl`. Its integration tests (`ogldevice.swg`, `renderer.swg`,
  `view.swg`, tag `integration.renderer.opengl`) pass on Linux with EGL; they have not run on
  Windows, where the context comes from a hidden WGL window.
- Next: run the three integration tests on Windows and fix what differs.
- Done when: the tests pass on Windows and Linux.
- Related: std.prism.004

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

### std.prism.006 — Complete glTF 2.0 import

- Evidence: `Prism.Scene.load` selects an importer from a registry shaped like the `std/pixel`
  codecs (`src/import/importer.swg`: `ISceneImporter`, `Scene.registerImporter`, selection by
  content signature, then by extension). The built-in `Prism.Gltf.Importer` reads `.gltf` with
  `data:` or sibling buffers and `.glb`, builds the node tree, meshes, metallic-roughness
  materials with every glTF 2.0 core texture map, tangents, and PNG or JPEG images, and enforces
  `ImportOptions` limits. Its fixtures (`src/tests/datas/cube.gltf`, `cube.glb`, `nodes.gltf`,
  `materialmaps.gltf`) are generated by the repository. A required extension or a sparse
  accessor fails the whole file; ignored optional extensions are not reported; import cannot be
  cancelled; only `TEXCOORD_0` is read, and textures reading another set are dropped.
- Next: add small published Khronos samples with their licences in
  `src/tests/datas/THIRDPARTY.md`, support sparse accessors, report each ignored extension by name
  on the scene, and accept a cancellation flag in `ImportOptions` checked between buffers, images
  and meshes.
- Done when: the published samples import with the expected node, mesh, material and triangle
  counts, a published sample that uses every material map renders with each map visibly applied,
  a sample using an optional extension lists it, and a cancelled import fails promptly.
- Related: std.prism.013, app.scope.model.001, app.scope.model.005

### std.prism.008 — Render deterministically without a GPU for tests

- Evidence: repository headless tests and goldens use the CPU renderer of `std/pixel`, so a
  `prism` golden cannot depend on a graphics driver. The OpenGL integration tests already run on
  a sandbox without a GPU through Mesa's software rasterizer behind EGL, but its output is not
  guaranteed to match across Mesa versions or Windows drivers.
- Next: decide between a CPU backend of `Prism.IDevice`, consistent with `Pixel.RenderCpu`, and a
  Vulkan software driver once std.prism.010 exists. Record the choice and its precision limits.
- Done when: a headless golden renders an imported sample to the same image on every test
  machine.
- Related: std.prism.010

### std.prism.009 — Schedule the frame as one graph of CPU jobs and GPU passes

- Evidence: `Prism.Renderer.render` records one forward pass on the calling thread, and
  `Prism.View` runs it on a raw `Threading.Thread` that polls for requests instead of a runtime
  `Swag.Executor`. Shadows, depth prepasses and post-processing need
  ordered passes, resource lifetimes and barriers, and the CPU work feeding them (culling,
  sorting, recording) must spread over every core.
- Next: express a frame as jobs of `Core.Threading.TaskGraph` (std.core.064): CPU jobs
  that read the render world and record command lists, and GPU passes that declare the targets and
  buffers they read and write. From those declarations derive the order of submission, the
  barriers through the device contract, and the reuse of memory for transient targets. Pin
  submission nodes to the thread that owns the device, a `Swag.Executor` that replaces the thread
  of `Prism.View`.
- Done when: the forward renderer and a shadow pass run as such a graph, adding a pass needs no
  manual barrier or lifetime code, and CPU recording time falls as workers are added.
- Related: std.prism.014, std.prism.015, std.core.064

### std.prism.010 — Add a Vulkan device backend shared with the OpenGL GUI

- Evidence: OpenGL has no multithreaded command recording, and bindless resources and mesh
  shaders exist there only as vendor extensions. Vulkan 1.3 provides dynamic rendering,
  synchronization2, descriptor indexing, and buffer device addresses.
- Next: generate a Vulkan binding module from the Khronos registry as `std/ogl` is, then
  implement `Prism.IDevice` over it in `src/device/vulkan/`. Share the rendered image with the
  OpenGL GUI through `GL_EXT_memory_object` and `GL_EXT_semaphore`.
- Done when: the same scenes render through Vulkan and OpenGL with no change above the device
  layer, and Scope shows the Vulkan result without a CPU copy.
- Related: std.prism.004

### std.prism.011 — Add a Direct3D 12 device backend

- Evidence: Direct3D 12 is the native explicit API on Windows and the reference for some
  drivers and tools.
- Next: implement `Prism.IDevice` in `src/device/d3d12/` and share its output with the OpenGL GUI
  through `WGL_NV_DX_interop2`, or by moving the GUI to the same device.
- Done when: the same scenes render through Direct3D 12 on Windows with no change above the
  device layer.
- Related: std.prism.010

### std.prism.012 — Render large scenes from the GPU

- Evidence: CPU-issued draws and whole-mesh culling stop scaling at millions of triangles or
  many thousands of objects, which a 3D viewer meets with scans and CAD exports.
- Next: keep scene data in GPU buffers, cull with a compute pass (frustum, then occlusion
  against a hierarchical depth pyramid), and issue indirect draws. Split meshes into meshlets
  grouped in a level-of-detail hierarchy.
- Done when: a scene of at least 50 million triangles stays interactive in Scope on a mid-range
  GPU, and the CPU frame cost does not grow with object count.
- Related: std.prism.009, std.prism.010

### std.prism.013 — Draw alpha modes and vertex colors

- Evidence: `Prism.Renderer` draws every primitive opaque. The glTF importer reads neither a
  material's `alphaMode` and `alphaCutoff` nor the `COLOR_0` attribute, so masked foliage, glass
  and vertex-painted models render wrong.
- Next: import `alphaMode`, `alphaCutoff` and `COLOR_0` into `Prism.Material` and
  `Prism.Primitive`, discard masked fragments below the cutoff in `renderer/shaders/forward.frag`,
  multiply the base color by the vertex color, and draw blended primitives after the opaque ones,
  sorted back to front, through a pipeline with blending added to the device contract.
- Done when: a fixture with an opaque, a masked and a blended primitive and one with vertex
  colors render with the expected coverage and colors in an OpenGL integration test.
- Related: std.prism.006, std.prism.009

### std.prism.014 — Record draw commands in parallel

- Evidence: `Prism.Renderer.render` walks every node and records every draw into one
  `Prism.CommandList` on one thread. `CommandList` is plain backend-neutral data, so lists can
  already be recorded anywhere and submitted later.
- Next: split rendering into extract, prepare and record phases. Cull and sort draws into a
  draw list, then record ranges of it into separate command lists from parallel jobs, and submit
  them in order on the device thread. Copy uniform data into one per-frame ring instead of one
  copy per command list.
- Done when: recording a scene of 100 000 draws scales with the number of workers, and the
  submitted result is identical to single-threaded recording.
- Related: std.prism.009, std.prism.012, std.prism.015

### std.prism.015 — Render from an extracted render world

- Evidence: `Prism.Renderer` reads the authored `Prism.Scene` (node tree, recomputed world
  transforms, materials) while it records, so the scene cannot change during a frame, and
  `Prism.View` hands a whole scene over to its thread.
- Next: define a render world of flat arrays (world transforms, bounds, mesh and material
  references, draw keys) filled by an extract job from the scene, with stable handles so an
  update of a few objects copies only those. Keep two or three render worlds in flight so the
  next frame's simulation and extraction overlap the current frame's recording and the previous
  frame's GPU work.
- Done when: a scene whose transforms change every frame renders without a lock between the
  thread that changes it and the renderer, and the extract cost grows with the number of changed
  objects, not the scene size.
- Related: std.prism.009, std.prism.014

### std.prism.016 — Honor glTF samplers

- Evidence: the importer reads no `samplers` entry, and every texture is sampled with the
  device's default repeat wrap and linear filtering. The Khronos `TextureSettingsTest` fixture
  (`src/tests/datas/khronos/TextureSettingsTest.glb`) shows red crosses on its "texture clamp" and
  "texture mirror" rows in Swag Scope, where conforming viewers show green checks.
- Next: import each texture's sampler (wrap S and T, minification and magnification filters) into
  the scene, create device textures or sampler objects with those modes, and add a rendered
  assertion over the fixture's check column.
- Done when: every row of `TextureSettingsTest` shows a green check in the model viewer.
- Related: std.prism.013

### std.prism.017 — Flip face winding under a mirroring transform

- Evidence: a node whose world transform has a negative determinant keeps counter-clockwise
  front faces, so back-face culling removes the faces that face the viewer. The Khronos
  `NegativeScaleTest` fixture (`src/tests/datas/khronos/NegativeScaleTest.glb`) shows red crosses
  on its "scale -1.0" row in Swag Scope, where conforming viewers show green checks.
- Next: compute the determinant sign of each drawn node's world matrix and select clockwise front
  faces for mirrored nodes, then assert the fixture's check cells in a rendered test.
- Done when: every check cell of `NegativeScaleTest` is green in the model viewer, for single-sided
  and double-sided materials.
- Related: std.prism.013
