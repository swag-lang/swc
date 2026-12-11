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
  codecs. The built-in `Prism.Gltf.Importer` reads `.gltf` and `.glb` into a scene model that
  carries what modern glTF content uses: the node tree with cameras, punctual lights,
  `EXT_mesh_gpu_instancing` instance lists and `KHR_node_visibility`; meshes with every texture
  coordinate set a material reads (up to `TEXCOORD_3`), `COLOR_0`, sparse accessors, and
  `KHR_mesh_quantization` attributes decoded to floats; materials with every ratified material
  extension, `KHR_texture_transform` and `KHR_materials_variants`; textures with their samplers.
  Extensions the document uses and the importer does not read are listed in
  `Scene.ignoredExtensions`; a required one still fails the file. Compressed geometry
  (`EXT_meshopt_compression`, `KHR_meshopt_compression`, `KHR_draco_mesh_compression`) and other
  texture sources (`KHR_texture_basisu`, `EXT_texture_avif`) plug in through
  `Prism.Gltf.registerDecoder` (`src/import/gltf/decoders.swg`), which std.prism.024 fills.
  Published Khronos samples for each feature are fixtures of `gltf.khronos.swg`. Animations,
  skins, morph targets and up to four `JOINTS_n`/`WEIGHTS_n` sets import (std.prism.025);
  `KHR_animation_pointer` channels are listed as ignored and skipped. Import cannot be cancelled.
- Next: accept a cancellation flag in `ImportOptions`, checked between buffers, images and meshes;
  read `KHR_animation_pointer` with std.prism.025.
- Done when: a cancelled import fails promptly, and every scene of the benchmark ladder whose
  extensions have decoders imports.
- Related: std.prism.013, std.prism.024, std.prism.025, app.scope.model.001, app.scope.model.005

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

- Evidence: `Prism.Renderer.render` runs a small render graph (`src/renderer/rendergraph.swg`,
  internal): each frame declares transient and imported targets, then passes in order with the
  targets they read and write. Execution drops passes whose output reaches no imported target,
  gives transient targets physical targets from a pool kept between frames (two resources whose
  lifetimes do not overlap share one; a target unused for three frames is destroyed), records each
  live pass into its own `Prism.CommandList` through an internal `IRenderPass`, and submits the
  lists in order. Today's frame is forward (multisampled RGBA16F scene color and depth), optional
  caller overlays (`Prism.IRenderOverlay`, resumed into the same color and depth), then output
  (tone map into the caller's target). Culling, sorting and recording still run on the calling
  thread, except culling, which runs as `parallel for` batches above 32 768 instance slots, and
  `Prism.View` still runs on a raw `Threading.Thread`. The graph now records live passes as
  `Core.Threading.TaskGraph` jobs and emits barriers and resource states (std.prism.029).
- Next: run each pass's recording as a job of `Core.Threading.TaskGraph` (std.core.064), with
  culling and sorting as jobs before them and submission pinned to the device thread, a
  `Swag.Executor` replacing the thread of `Prism.View`. Derive barriers and layout transitions
  from the declared accesses once a backend needs them (std.prism.010), with a barrier command in
  the device contract. Add the shadow pass of std.prism.022 as a pass writing a depth target that
  the forward pass reads, which needs depth-only targets in `Prism.TargetDesc`.
- Done when: the forward renderer and a shadow pass run as such a graph, adding a pass needs no
  manual barrier or lifetime code, and CPU recording time falls as workers are added.
- Related: std.prism.014, std.prism.015, std.prism.022, std.prism.027, std.core.064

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

- Evidence: the importer fills `Prism.Material.alphaMode` and `alphaCutoff` and
  `Prism.Primitive.colors` (`COLOR_0`, linear RGBA), but `Prism.Renderer` draws every primitive
  opaque and ignores vertex colors, so masked foliage, glass and vertex-painted models render
  wrong.
- Next: discard masked fragments below the cutoff in `renderer/shaders/forward.frag`, multiply
  the base color by the vertex color, and draw blended primitives after the opaque ones, sorted
  back to front, through a pipeline with blending added to the device contract.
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

- Evidence: `Prism.RenderWorld` (`src/renderer/renderworld.swg`) holds one slot per instance in
  separate arrays (world transform, normal matrix, world box as center and half extents, mesh,
  mirroring, generation), plus the local boxes of every mesh and primitive. `extract` fills it
  from a `Prism.Scene` in root and child order; `refresh(scene, nodes)` recomputes only the moved
  nodes and their descendants; `add`, `setTransform` and `remove` change single instances under
  stable `Prism.InstanceHandle` values (slot and generation). The renderer draws only the world
  and its own uploaded resources, never the scene. Culling tests instance boxes against the
  frustum planes, then the primitive boxes of an instance that crosses a plane, so a single-node
  building such as Sponza draws only its parts in view. On the sandbox (4 shared cores, heavily
  loaded), a grid of 262 144 instances extracts in 82 ms, culls in 2.6 ms on one thread and
  1.9 ms in parallel batches, and refreshing 64 moved nodes takes 0.1 ms.
- Next: keep two or three worlds in flight: `Prism.View` extracts and renders on one thread, so a
  scene that changes every frame still needs a hand-off of a filled world (or of a list of
  changed instances) to the render thread without a lock. Record the slots changed since the last
  frame in the world, so a GPU-resident copy of the instance arrays (std.prism.012) uploads only
  those, and cull it with a compute pass there. Let streaming (std.prism.024) fill the world
  through `add` and `remove` as cells load, and keep slot arrays compact when many instances
  leave. Store normal matrices as 3 by 4 and boxes in their own cache lines once the GPU copy
  exists.
- Done when: a scene whose transforms change every frame renders without a lock between the
  thread that changes it and the renderer, and the extract cost grows with the number of changed
  objects, not the scene size.
- Related: std.prism.009, std.prism.012, std.prism.014, std.prism.024

### std.prism.016 — Honor glTF samplers

- Evidence: the device contract has sampler states: `Prism.IDevice.createSampler` takes a
  `Prism.SamplerDesc` (wrap U, V and W among repeat, mirrored repeat and clamp; magnification,
  minification and mip filters; anisotropy clamped to the driver), and
  `Prism.CommandList.setTexture` binds one beside each texture, the zero handle keeping the
  texture's own state. OpenGL implements them with sampler objects (`ogltexture.swg` checks each
  wrap mode). The importer reads every glTF sampler into `Prism.Scene.samplers` (wrap S and T,
  magnification, minification and mipmap filters, the glTF minification enum split into
  `minFilter` and `mipmapFilter`) and every texture into `Prism.Scene.textures` as an image
  paired with a sampler (`Scene.samplerOf`), checked against `TextureSettingsTest` in
  `gltf.khronos.swg`. The renderer still binds no sampler, so the "texture clamp" and "texture
  mirror" rows of `TextureSettingsTest` show red crosses in Swag Scope, where conforming viewers
  show green checks.
- Next: create one device sampler per scene sampler at upload, bind the texture's sampler with
  its image in the forward pass, and add a rendered assertion over the fixture's check column.
- Done when: every row of `TextureSettingsTest` shows a green check in the model viewer.
- Related: std.prism.013

### std.prism.018 — Measure Prism against a ladder of reference scenes and other engines

- Evidence: `tools/render-benchmark` pins 90 scenes of the Khronos glTF-Sample-Assets
  repository in `scenes.json` (commit, SHA-256 of every file, licences, required extensions,
  reference image) in seven tiers: conformance, assets, animation, materials, lighting,
  showcase and streaming. `run.py prepare` fetches them into an external corpus. `run.py run`
  renders each scene with the `prismbench` driver and with the engine of the Khronos glTF Sample
  Viewer (npm `@khronosgroup/gltf-viewer` 1.2.0 in Playwright's headless Chromium, pinned
  Cannon_Exterior environment, image-based lighting, Khronos PBR Neutral tone mapping, cached per
  scene by manifest, viewer version and settings), from one explicit camera that the manifest
  owns. It scores each Prism frame with FLIP (LDR), SSIM, PSNR and the silhouette IoU, records
  import, first-frame and median frame times, and writes a sortable report per tier;
  `run.py compare old new` lists the scenes whose quality or times regressed. Camera parity holds:
  the OrientationTest silhouettes overlay with an IoU of 0.9986, and the camera `run.py` resolves
  reproduces Prism's own `OrbitCamera.fit` frame for frame.
- Evidence: first whole-corpus run, 2026-12-11, Linux sandbox without a GPU (Prism on llvmpipe,
  the reference on SwiftShader), 1280x720, 30 frames. FLIP, SSIM, PSNR and IoU are means over the
  scenes that rendered; times are medians. Both frames are composited over the dark background,
  which most of the image shows, so absolute scores flatter Prism: read them as a baseline to move.

  | Tier | Scenes | Rendered | FLIP | SSIM | PSNR dB | IoU | Import ms | First frame ms | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | conformance | 21 | 21 | 0.055 | 0.969 | 27.1 | 0.957 | 7.5 | 96 | 8.2 |
  | assets | 12 | 12 | 0.033 | 0.975 | 29.4 | 0.996 | 154.2 | 192 | 14.2 |
  | animation | 8 | 8 | 0.074 | 0.939 | 22.4 | 0.692 | 7.5 | 66 | 7.2 |
  | materials | 25 | 22 | 0.044 | 0.967 | 26.3 | 0.942 | 25.2 | 122 | 16.5 |
  | lighting | 5 | 2 | 0.060 | 0.972 | 22.2 | 0.994 | 49.8 | 132 | 17.2 |
  | showcase | 9 | 8 | 0.049 | 0.962 | 26.0 | 0.985 | 228.6 | 337 | 38.0 |
  | streaming | 10 | 1 | 0.144 | 0.854 | 12.2 | 0.006 | 0.3 | 53 | 4.6 |
  | all | 90 | 74 | 0.051 | 0.964 | 26.3 | 0.921 | 27.8 | 142 | 12.9 |

  The 16 failures are required extensions Prism does not import: KHR_lights_punctual (4),
  KHR_texture_transform (3), KHR_draco_mesh_compression (3), KHR_mesh_quantization (3),
  KHR_materials_transmission (2) and KHR_texture_basisu (1).

  The ten worst scenes by FLIP, with a hypothesis for each:

  | Scene | FLIP | IoU | Likely cause |
  | --- | --- | --- | --- |
  | RecursiveSkeletons | 0.266 | 0.115 | Skins ignored: the joints collapse to the bind pose (std.prism.025). |
  | MultiUVTest | 0.193 | 0.999 | TEXCOORD_1 ignored: textures on the second UV set do not show (std.prism.006). |
  | SimpleInstancing | 0.144 | 0.006 | EXT_mesh_gpu_instancing ignored: one cube instead of 125. |
  | USDShaderBallForGltf | 0.085 | 0.951 | Transmission, volume and specular ignored; no IBL reflections (std.prism.020, 019). |
  | PointLightIntensityTest | 0.083 | 0.995 | KHR_lights_punctual ignored: the point lights are missing (std.prism.022). |
  | TextureCoordinateTest | 0.082 | 0.998 | Tone mapping and headlight instead of PBR Neutral and IBL: shifted saturation (std.prism.019). |
  | GlassHurricaneCandleHolder | 0.080 | 0.714 | Transmission and volume ignored: the glass renders opaque (std.prism.020). |
  | MosquitoInAmber | 0.074 | 0.998 | Transmission and volume ignored: the amber is opaque and too bright (std.prism.020). |
  | TextureSettingsTest | 0.073 | 0.999 | Sampler wrap modes ignored: the clamp and mirror rows fail (std.prism.016). |
  | AnimatedMorphCube | 0.072 | 0.999 | Lighting and tone mapping: flat hemisphere ambient against IBL (std.prism.019). |

  The animation tier's IoU of 0.69 is the rest pose against the first animation frame; the
  streaming tier fails at import for every compressed variant.
  This run predates the HDR pipeline that `Prism.RenderSettings` brought (PBR Neutral tone
  mapping by default, exposure); a run after it scores OrientationTest at FLIP 0.065 against 0.069.
- Next: give Prism the rest of the reference's lighting so that shading differences measure
  shading: a `Prism.RenderSettings` option to light from an HDR environment with an intensity and
  a rotation, one to turn the camera-following key light and the sky and ground ambient off, and
  KHR_lights_punctual lights; the driver will then pass the same settings as the reference
  (`-exposure` and `-tone-mapper` options once more than the defaults are compared). The camera needs nothing
  more: the public fields of `OrbitCamera` carry the shared camera. Add Filament and Babylon.js
  as further references. Add the large published environments that the sandbox cannot fetch
  (Intel's Sponza with its curtains and ivy, Amazon Lumberyard Bistro, NVIDIA ORCA scenes,
  McGuire's San Miguel) as an optional tier fetched on a workstation. Run the benchmark on
  Windows on a real GPU and keep its reports.
- Done when: one command produces, on a GPU machine, a report with an image score and frame
  times for every scene of every tier, and a change to Prism is judged by the score and the
  times it moves.
- Related: std.prism.006, std.prism.008, std.prism.016, std.prism.019, std.prism.020,
  std.prism.022, std.prism.024, std.prism.025

### std.prism.019 — Shade like the reference glTF renderers

- Evidence: the forward shader lights a surface with one key light and a sky and ground
  hemisphere. The Compare*
  conformance scenes of the corpus look flat next to their reference images. The image-based
  lighting it needs exists beside it in `src/lighting/`: `Prism.EnvironmentBaker` turns an
  equirectangular radiance image (Radiance `.hdr` and OpenEXR already decode to float
  `Pixel.Image`) into a `Prism.Environment` on the GPU through the device contract, with no compute
  shader: a radiance cube with its mips, a GGX-prefiltered specular cube (filtered importance
  sampling, one level per roughness, the Sample Viewer's defaults of 256 texels, 16-texel last
  level and 1024 samples), and the split-sum BRDF table in RG16F. `Prism.Environment.glslSource`
  holds the Sample Viewer's `getDiffuseLight`, `getIBLRadianceGGX` and `getIBLGGXFresnel` with
  Fdez-Aguera multiple-scattering compensation, and their metallic-roughness composition;
  `Prism.EnvironmentBaker.bind` binds an environment to a pipeline that includes it. The
  `record*` passes take any radiance cube, so a reflection or lighting probe that draws its own
  cube prefilters it with the same code inside a frame.
- Decision: diffuse light is nine spherical-harmonic coefficients (bands 0 to 2, convolved with
  the clamped cosine over pi) in a 9 by 1 float texture, not the Sample Viewer's Lambertian cube.
  Irradiance is low-frequency, so L2 harmonics keep its average error near one percent
  (Ramamoorthi and Hanrahan 2001, also Filament's choice); 27 floats per probe let a grid of
  thousands of lighting probes (std.prism.023) share the representation and its GPU projection,
  where a cube per probe would not fit. Very directional environments (an unclipped sun) can ring
  negative; the shader clamps at zero.
- Progress: frames render in linear HDR. The forward pass writes pre-exposed radiance into a
  multisampled RGBA16F scene color; the output pass resolves it, applies the tone mapper of
  `Prism.RenderSettings` (the Khronos PBR Neutral reference by default, the Sample Viewer's ACES
  Hill fit, or a plain clamp), encodes sRGB exactly, and composites over the display background
  by coverage. `Prism.Exposure` derives its scale from EV100 or from aperture, shutter time and
  ISO (saturation-based sensitivity, as Frostbite and Filament); a scale of one suits the current
  relative light units. An OpenGL test checks the output against the reference formulas.
  On llvmpipe at 1280 by 720 (best of three, loaded sandbox), the heavy scenes cost what they
  did with the old direct path (Sponza 269 against 256 ms, ABeautifulGame 655 against 643 ms),
  while DamagedHelmet pays a fixed resolve and output pass (121 against 51 ms, noisy). Four-sample
  MSAA of the float target dominates there: with one sample Sponza takes 107 ms and
  ABeautifulGame 258 ms.
- Next: have the forward pass include `Environment.glslSource`, bind an environment on the units
  after the material maps (the slot is documented in `src/renderer/forwardpass.swg`) and replace
  the hemisphere term by `iblMetallicRoughness` times occlusion; draw the radiance cube as the
  background. Add AgX as a tone mapper option. Resolve the scene color with tone-mapped weights
  (or a custom resolve) so bright edges do not alias, which a box resolve of HDR values does.
  Then: the Charlie sheen table and prefiltered cube for KHR_materials_sheen
  (std.prism.020), extracting the sun of an HDR environment into a directional light instead of
  clamping radiance beyond the 16-bit float range, deringing the harmonics, and caching baked
  environments on disk (KTX2 with float cubes) so they are not baked on every load.
- Done when: the Compare* scenes and the assets tier match the glTF Sample Viewer under the same
  environment within an agreed FLIP score.
- Related: std.prism.018, std.prism.020, std.prism.023

### std.prism.020 — Support every ratified glTF material extension

- Evidence: `Prism.Material` carries the parameters and textures of every ratified material
  extension (emissive strength, IOR, specular, clearcoat, sheen, transmission, volume,
  iridescence, anisotropy, dispersion, diffuse transmission, unlit) and the importer fills them,
  with `KHR_texture_transform` and `KHR_materials_variants`. Textures are a fixed table of
  `Prism.TextureRef` indexed by `Prism.TextureSlot`, each with its coordinate set and transform;
  parameters are one block per feature; `Material.features()` and `Material.textureMask()` give
  the bits a shader permutation and a GPU material record are built from. The renderer still draws
  only the metallic-roughness core, so the materials tier renders as plain surfaces.
- Next: pack materials into a GPU material buffer from those blocks, select shader permutations
  from `features()` and `textureMask()` through std.prism.021, honor each texture reference's
  coordinate set and transform, and draw transmission and volume with a refraction pass over the
  opaque scene.
- Done when: every scene of the materials tier passes the image score of std.prism.018.
- Related: std.prism.013, std.prism.019, std.prism.021

### std.prism.021 — Compile shaders and pipeline states without hitches

- Evidence: the renderer compiles one GLSL program per pipeline at creation, on the device thread.
  A material model with extensions, skinning, morphing and alpha modes needs many permutations,
  and compiling them on first use stalls a frame.
- Next: describe shaders once in a backend-neutral form and generate GLSL, SPIR-V and DXIL from
  it. Key pipeline state objects by their full state, compile them on worker jobs ahead of use
  (from the material set of a loaded scene), keep a persistent on-disk cache, and draw with a
  fallback until a permutation is ready.
- Done when: opening every showcase scene compiles nothing on the frame path, and a second run
  loads every pipeline from the cache.
- Related: std.prism.010, std.prism.011, std.prism.020

### std.prism.022 — Cast shadows from every light

- Evidence: nothing casts a shadow, and the renderer ignores the scene's lights: the importer
  fills `Prism.Scene.lights` from `KHR_lights_punctual` and nodes place them, but the forward
  pass still lights with one key light, so the lighting tier and Sponza read as flat.
- Next: cascaded shadow maps with stable texel snapping for the sun, a shadow atlas for spot and
  point lights, filtered with PCF and contact-hardening, then virtual shadow maps for large
  scenes. Extract the scene's lights into the render world and shade them through light clusters
  so thousands of lights cost by what they touch.
- Done when: every lighting-tier scene and Sponza under a sun render their shadows without acne or
  swimming as the camera moves, and a scene with a thousand point lights stays within frame budget.
- Related: std.prism.019, std.prism.023

### std.prism.023 — Light scenes with real-time global illumination

- Evidence: indirect light is a constant hemisphere term. Interiors such as Sponza need bounce
  light, occlusion and reflections that follow the lights and geometry as they change.
- Next: start with ground-truth ambient occlusion and screen-space reflections over the HDR
  pipeline, then add dynamic diffuse global illumination from a grid of irradiance probes updated
  each frame (by ray tracing where the device has it, signed distance fields otherwise), and
  reflection probes with parallax correction. Keep a path-traced reference mode, accumulated over
  frames, to judge the approximations.
- Done when: in Sponza, moving the sun changes the bounced light in the galleries within a few
  frames, at interactive frame times on a mid-range GPU, and the image stays close to the path-
  traced reference.
- Related: std.prism.019, std.prism.022, std.prism.012

### std.prism.024 — Stream resources by priority, with mipmaps and levels of detail

- Evidence: import decodes every buffer and image before the first frame, the whole scene is
  uploaded at once, and textures are decoded to RGBA8; FlightHelmet and Sponza wait for every
  texture before showing anything. The decoders exist as standalone components:
  `Prism.Meshopt` (`src/codec/meshopt.swg`) decodes every `KHR_`/`EXT_meshopt_compression`
  bitstream and filter, bit-exact with the reference scalar decoder on BrainStem and
  MeshoptCubeTest, at about 600 MB/s of output against 810 MB/s for the reference scalar C++
  and 2.2 GB/s for its SIMD path. `std/pixel` decodes KTX2 UASTC (Zstandard or not) to RGBA8
  for every level (`decode/basisu/uastc.swg` through `TextureBlocks`), 51 Mtexel/s with
  Zstandard on FlightHelmet. It also decodes BasisLZ (ETC1S) to RGBA8, alpha slices included
  (`decode/basisu/etc1s.swg`): the five ETC1S textures of FlightHelmet reach 34.9 to 38.7 dB
  PSNR against their source PNGs at 2048x2048, about 10 ms each inside the decoder (420
  Mpixel/s, one thread, Linux release; slice decoding is 4 to 5 ms of it, serial Huffman).
  `ImageReader.readCompressedTexture` transcodes ETC1S to BC7 mode 5 blocks with their layout
  (a CPU-side `CompressedTextureSource`), about 7.5 ms for 2048x2048 with per-selector cached
  fits and SIMD endpoints, decoding to 43 to 53 dB PSNR of the RGBA8 path. The reader layers
  around both add 1 to 3 ms per image. The ETC1S global codebooks are decoded again for each
  image read; cache them per file when mip streaming needs it. Missing: UASTC to GPU block
  formats, BC7 upload through the device contract, and Draco.
- Next: transcode UASTC directly to BC7 (mode-by-mode, as the reference transcoder does, with
  RGBA8 kept as the fallback) and to ASTC 4x4 and ETC2 for other devices, behind one
  `transcode(target block format)` entry next to `Uastc.decodeBlock`, which the ETC1S to BC7
  path can join. Speed up the meshopt attribute codec with the byte-shuffle group
  decode of the reference SIMD path through `Math.Simd`. Then load through background I/O jobs
  of the task graph (std.core.064) whose priority comes from screen coverage and distance,
  stream texture mips from the smallest up and mesh levels of detail from the coarsest up,
  within a GPU memory budget that evicts what is least visible, and show the scene as soon as
  its coarsest data is resident.
- Draco (`KHR_draco_mesh_compression`, Sponza and others of the streaming tier): port the
  decoder of the Draco bitstream specification as its own `src/codec/draco/` family, not a
  binding to the C++ library, so it runs in the task graph and stays bounds-checked. Order:
  the decoder buffer and varint/rANS entropy decoders; sequential connectivity (used by small
  meshes) then Edgebreaker with the valence and standard traversals; the attribute decoders
  (sequential integer and quantized, normal octahedron prediction, parallelogram and
  multi-parallelogram prediction, texture-coordinate portable prediction); dequantization into
  the importer's vertex layout. Validate per mesh against the uncompressed glTF variant of each
  sample model (positions within the quantization step, identical triangle sets up to vertex
  order) and fuzz truncated streams like the meshopt tests.
- Done when: every streaming-tier scene loads, the first frame of every showcase scene appears
  within a fixed time from its coarsest data whatever the scene size, and GPU memory stays within
  the configured budget while the camera moves through Sponza.
- Related: std.prism.006, std.prism.009, std.prism.012, std.prism.018

### std.prism.025 — Animate skins, morph targets and nodes

- Evidence: the importer reads animations (LINEAR, STEP and CUBICSPLINE samplers on
  translation, rotation, scale and morph weights), skins, morph targets (position, normal and
  tangent deltas with default weights) and joint influences into `Scene.animations`,
  `Scene.skins`, `Primitive.targets` and `Primitive.influences`. `src/animation/` evaluates them:
  an `AnimationRig` is built once per scene, an `AnimationInstance` poses one copy of it from
  `AnimationPlayer`s (time, speed, loop, pause, weighted blending over the rest pose) and writes
  node transforms, joint palettes, morph weights and bounds into the `RenderWorld`; an `Animator`
  runs instances in batches of task-graph jobs without steady-state allocation. Deformation data
  lives in one array of the render world, one range per instance (three columns per joint, then
  the weights), uploaded once per frame; the forward pass selects a `Deformed` pipeline variant
  whose vertex shader (`forward.deformed.vert`) skins with four influences and adds morph
  deltas. On OpenGL 3.3 the array and the morph deltas are RGBA32F textures behind
  `ElementArray`, the one place a storage buffer replaces them on the explicit device. Bounds are
  conservative: per-joint boxes of the skinned vertices under the posed joints, grown by the
  morph deltas at the current weights. `RenderWorld.extract` poses skinned scenes at rest, so a
  scene without players draws as the importer saw it. `Prism.View.setAnimation` poses the scene of
  a view, and Swag Scope plays it (app.scope.model.007). Fixtures `animated-morph-cube.glb`,
  `interpolation-test.glb`, `rigged-figure.glb` and `fox.glb` cover import, interpolation against
  hand-computed keyframes, OpenGL skinning and morphing equal to the same cube moved by its node,
  and posed frames that differ. AnimatedMorphCube, BrainStem, CesiumMan, Fox, RiggedFigure,
  RecursiveSkeletons, InterpolationTest and MorphStressTest import and render posed at a quarter,
  half and three quarters of their first clip. The `stress` test animates 1000 Fox instances in
  about 7.2 ms per frame on a loaded four-core sandbox, with no parallel gain measurable there.
- Next: measure the Animator on an idle machine and against the frame budget; move pose and
  palette evaluation to a compute pass once the explicit device has storage buffers, keeping the
  per-instance ranges; skin with more than four influences; read `KHR_animation_pointer`; compare
  frames with the glTF Sample Viewer at fixed times in the benchmark.
- Done when: every animation-tier scene plays as in the glTF Sample Viewer, and a thousand
  skinned characters animate within frame budget.
- Related: std.prism.009, std.prism.015

### std.prism.026 — Report the cost of every pass and job

- Evidence: the benchmark measures whole frames from the CPU side, including the read-back of the
  image, so it cannot tell which part of a frame a change moved.
- Next: time each GPU pass with timestamp queries and each CPU job of the frame graph, and add the
  breakdown to the benchmark report and to a debug overlay in Swag Scope.
- Done when: a benchmark report gives, per scene, the time of each pass and job, and the sum
  matches the measured frame.
- Related: std.prism.009, std.prism.018

### std.prism.027 — Keep debug drawing apart from the renderer

- Evidence: tools need drawings a shipped game never shows: the reference grid of Swag Scope,
  and later bounds, normals, light volumes, wireframes, cascade and cluster views, and the pass
  timings of std.prism.026. Drawn inside the renderer, each of them would add a branch to the
  frame code and stay in every game.
- Decision: debug drawing lives in `src/debug/` under the `Prism.DebugDraw` namespace, and
  nothing else in the module refers to it. The renderer knows only a generic overlay pass,
  recorded after the opaque scene into the same HDR color and depth, depth-tested, with alpha
  blending, and free when no overlay is given. A game that never builds a `DebugDraw` overlay
  draws nothing more and pays nothing; deleting `src/debug/` and its tests leaves the module
  compiling. The namespace is not `Debug`, which would hide `Core.Debug` in generic code
  instantiated inside the module.
- Progress: `DebugDraw.GridSettings` and its shaders draw an infinite ground grid. A full-screen
  triangle casts a ray per pixel onto the plane, so the grid reaches the horizon without a mesh,
  writes the depth of the plane so the scene hides it, and keeps a vanishing depth beyond the far
  plane. Lines are analytic and anti-aliased from screen-space derivatives. The minor, major and
  next coarser levels fade out as they crowd below a few pixels apart, so the grid stays readable
  at every zoom. It also fades with distance in camera heights and at grazing angles. The
  X and Z axis lines are colored. Swag Scope shows it from its options and the lens (G), with
  the cell size on a 1-2-5 series or following the scene radius, and the major spacing.
- Progress: `DebugDraw.GridOverlay` implements `Prism.IRenderOverlay` with a premultiplied
  alpha pipeline that writes no depth. Its owner changes the settings under its own lock, and
  Swag Scope hands it once to `Prism.View.setOverlays`. Swag Scope shots of CesiumMan, ToyCar,
  Fox and Avocado show the grid hidden behind the models and fading to the horizon. Grid
  colors skip the scene exposure but still pass through tone mapping, so they come out a little
  lighter than given.
- Next: an OpenGL test that renders the grid behind a model, and a viewer test for the toggle
  and settings. Then add the next debug views as overlays in `src/debug/`: bounds, normals,
  wireframe, light volumes.
- Done when: Swag Scope shows the grid over every benchmark scene, a test renders it through
  OpenGL and finds it hidden behind a model, and the renderer has no debug-specific code.
- Related: std.prism.009, std.prism.026, app.scope.model.008

### std.prism.028 — Render opaque and transparent surfaces through separate paths

- Evidence: blending needs the surfaces behind a fragment to be drawn first, so transparent
  surfaces cannot share the opaque path. The glTF material extensions (clearcoat, sheen,
  iridescence, anisotropy, transmission, volume) carry too many parameters for a G-buffer, and
  a G-buffer rules out MSAA at a sane cost. The micro-polygon goal makes per-triangle overdraw
  and material cost the limit at scale.
- Decision for opaque and alpha-masked surfaces: no classic G-buffer deferred path. The target
  is a visibility buffer, as Nanite and the meshlet renderers use. Geometry rasterizes instance
  and triangle identifiers, then a compute resolve shades each pixel once per material. Shading
  cost then no longer depends on triangle count or overdraw, which is the step toward meshlets
  and virtualized geometry. Until compute exists (OpenGL 3.3 today), the opaque path is
  clustered forward behind a depth prepass. Both share the same pass-independent material
  functions and the same cluster light lists (std.prism.022), so moving to the visibility buffer
  changes the pass, not the shading. Alpha mask stays in this path, with alpha-to-coverage under
  MSAA.
- Decision for transparent surfaces: a separate forward pass after the opaque passes, shaded
  with the same material functions and cluster lights. Draws are sorted back to front, which is
  what the glTF reference does. Sorting and compositing are separate steps, so order-independent
  modes can replace them without touching shading. Weighted blended OIT comes first, for
  particles and large counts. Multi-layer alpha blending or a k-buffer follows once compute
  exists. Stochastic transparency is kept for later, behind temporal anti-aliasing.
- Decision for transmission and volume: they do not blend. A graph pass copies the opaque scene
  color into a mip chain, and transmissive surfaces sample it with roughness-based level of
  detail in the transparent pass, as the glTF Sample Viewer does.
- Next: depth prepass and transparent pass in the render graph, pass-independent material
  functions (std.prism.020), and the scene color copy for transmission.
- Done when: the transparency and transmission scenes of the benchmark match the reference
  within the benchmark thresholds, and the opaque pass shades each covered sample once.
- Related: std.prism.009, std.prism.020, std.prism.022

### std.prism.029 — Shape the device contract for explicit backends

- Evidence: the device contract was shaped by OpenGL: implicit states, uniform blocks and
  samplers bound by name, one submission per list, no queues, no compute, no fences. Vulkan is
  now the reference backend, Direct3D 12 follows, and OpenGL 3.3 stays a fallback that freezes
  once Vulkan reaches parity.
- Decision on recording: `Prism.CommandList` stays the portable recorder. It is plain data, so
  any job of the task graph records into its own list without touching the device, and the
  device translates lists at submission. `submit(SubmitDesc)` takes an ordered run of lists for
  one queue and returns a `SubmitTicket`. Vulkan and Direct3D 12 encode each list into its own
  native command buffer in parallel, then submit them in order; OpenGL replays them in order.
- Decision on queues: `QueueKind` has graphics, compute and transfer. A device without a
  separate queue runs that kind on the graphics queue (`DeviceFeatures.asyncCompute`,
  `transferQueue`). Tickets are timeline values per queue; a submission waits on tickets of other
  queues.
- Decision on states: every resource has a `ResourceState`, and a `Barrier` moves it from one
  state to another with stage masks, an optional queue ownership transfer and a discard flag.
  A list either is tracked, and the device inserts the barriers it needs as today, or declares
  itself explicit, and carries every barrier itself. The render graph records explicit lists: it
  derives states from declared usages, emits a barrier on a state change, after a write, when new
  shader stages read, and on a queue change; it returns imported resources to their import state
  and keeps the state of pooled targets across frames. The first use of a transient discards its
  content.
- Decision on binding: bindless tables of textures, samplers and buffers. Index 0 is null in each.
  Shaders receive indices and small constants through push constants, at most 128 bytes of
  scalars, vectors and matrices. OpenGL emulates the tables: a pipeline declares `DescriptorSlot`s
  naming the push constant fields that hold indices, and the device binds those entries to texture
  units 16 and up and to storage bindings 0 and up before each draw; push constants become the
  uniform block `PrismPushConstants` at binding 30.
- Decision on buffers: `BufferDesc` with usage flags (vertex, index, uniform, storage, indirect,
  copy), a memory kind (device, upload, readback) with map, flush and invalidate, and device
  addresses where supported. `UploadRing` streams data through one mapped upload buffer split
  into a region per frame in flight; `FrameRing` waits for the tickets of the frame it reuses.
- Decision on pipelines: immutable graphics and compute pipelines created from SPIR-V for the
  explicit backends, and from GLSL for OpenGL, with the attachment layout fixed in the
  description so they can be built ahead of time and cached (std.prism.021).
- Decision on shader input for OpenGL: GLSL source (3.30 graphics, 4.30 compute) written once
  against a Prism prelude, not SPIRV-Cross output. OpenGL 3.3 cannot load SPIR-V, SPIRV-Cross is
  a large C++ dependency, and the fallback freezes, so its shaders do not need to follow the
  SPIR-V set.
- Decision on the OpenGL version: the floor stays 3.3. Compute, storage buffers, indirect draws and
  dispatches are enabled at run time from 4.3; llvmpipe reports 4.5 compatibility, so the tests
  cover them. Timestamps use `GL_TIMESTAMP` queries and tickets are fence syncs.
- Progress: the contract, the OpenGL fallback, the recording device checks of states, barriers and
  descriptor use, and a render graph that emits barriers and records passes as parallel jobs.
  Functional tests cover the graph barriers, bindless tables, parallel recording, frame and
  upload rings; `integration.renderer.opengl` covers emulated bindless, indirect draws, compute,
  timestamps and the upload ring. Docs: `help/01-device-contract.md`, and the mapping for the
  Vulkan author in `src/device/vulkan/README.md`.
- Limit: an imported resource first used on a queue other than graphics is treated as shared;
  the graph emits no ownership transfer for it.
- Next: move passes from `setUniforms` and `setTexture` to push constants and descriptors, and the
  renderer buffers to `BufferDesc`, then remove the name-bound uniform blocks and samplers, the old
  `createBuffer(usage, data)` and `submit(commands)` in their own commits. Write the Vulkan
  backend over the Vulkan binding module and the shader toolchain (std.prism.010, std.prism.021).
  Stream textures and meshes through `UploadRing` on the transfer queue (std.prism.024). Time
  passes with the query pools (std.prism.026).
- Done when: the renderer runs on Vulkan through this contract with no backend-specific code
  outside `src/device/`, OpenGL draws the same frames, and the tracked-list path is gone.
- Related: std.prism.009, std.prism.010, std.prism.012, std.prism.014, std.prism.021,
  std.prism.024, std.prism.026, std.prism.028

### std.prism.030 — Ground the Vulkan backend on generated bindings and a shader toolchain

- Evidence: the owner made Vulkan the reference backend (OpenGL 3.3 stays as a fallback, Direct3D
  12 later, MoltenVK for macOS). `std/vulkan` now holds bindings generated by
  `tools/vulkan-bindings.py` from the Khronos `vk.xml` pinned by tag `v1.4.309` and SHA-256: core
  1.0 to 1.3 and the extensions the backend needs (surface, swapchain, dynamic rendering,
  synchronization2, descriptor indexing, buffer device address, mesh shader, ray query,
  external memory and semaphore fd, debug utils). `Vulkan.Loader` opens `libvulkan.so.1` or
  `vulkan-1.dll` and builds global, instance and device dispatch tables; a missing core entry
  point fails the load. A generated test asserts the size, alignment and offset of every struct;
  the same values were checked against the C headers of the same tag. `std/shader` compiles GLSL
  to SPIR-V through shaderc loaded at run time, reflects bindings, push constants and workgroup
  size from SPIR-V, and caches binaries on disk. Bring-up tests on lavapipe, with the validation
  layer turning every validation error into a test failure, create a device, build a compute
  pipeline from precompiled SPIR-V that fills a buffer, and draw a triangle with dynamic
  rendering whose pixels are read back (tag `integration.renderer.vulkan`).
- Decision: the shader toolchain is its own module, `std/shader`, not part of Prism. It depends
  on no graphics API, the Vulkan bring-up tests, the Prism device backends and offline tools all
  need it, and keeping it out of Prism avoids a cycle between `std/vulkan` and `std/prism`.
  `Vulkan.PipelineLayout` turns a merged `Shader.Layout` into descriptor set layouts and a
  pipeline layout, so the backend never reads SPIR-V itself.
- Decision: a cache key is the SHA-256 of a versioned text (`swag.shader.key.1`) naming stage,
  entry point, target environment, sorted defines, the hash of the source with line endings
  normalized, and the compiler identity. Lookup goes precompiled directory first (key without
  compiler identity, filled by `tools/shaders.py` with `glslangValidator`), then the cache
  directory, then compilation, written through a temporary file and a move. A build that ships
  precompiled shaders needs no shaderc at run time.
- Next: the Vulkan device backend against the contract of std.prism.029 (one `Loader` per
  process, one `DeviceTable` per device, the debug messenger moved from the tests into the
  backend in debug builds); `#include` callbacks and optimization level in the key; HLSL or Slang
  input and DXIL output for Direct3D 12; a `VkPipelineCache` persisted beside the SPIR-V cache;
  MoltenVK through the portability enumeration extension already generated.
- Limitation: a module cannot import another module only for its tests (`#import` under
  `#static if #command == Test` does not build the dependency), so `std/vulkan` imports
  `std/shader` unconditionally.
- Done when: Prism renders the showcase scenes through Vulkan on lavapipe and a GPU with zero
  validation messages, and a second run loads every shader and pipeline from the caches.
- Related: std.prism.010, std.prism.021, std.prism.029
