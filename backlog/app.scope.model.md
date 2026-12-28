# Swag Scope 3D Model Viewer Backlog

Swag Scope shows glTF, Wavefront OBJ, FBX, COLLADA, 3D Studio, USD and 3MF scenes in a model viewer under
`apps/modules/swagscope/src/viewers/model/`; STL and PLY meshes open too. Import, the scene model, and rendering belong to the `std/prism` module in
[std.prism.md](std.prism.md); the viewer owns navigation, inspection, and presentation. Like every
Scope surface it follows the Silence charter: nothing on screen but the model, every command in
the lens.

Reference product: [Khronos glTF Sample Viewer](https://github.com/KhronosGroup/glTF-Sample-Viewer). It is feature evidence for this viewer, not a code or runtime dependency.

The first slice, a simple glTF scene opened and shown through `prism`, works on Linux;
app.scope.model.001 tracks its validation on Windows, and later entries build on it.

### app.scope.model.001 — Validate the glTF model viewer on Windows

- Tags: #validate #rendering #windows #3d
- Evidence: the `model` viewer plugin (`swagscope/src/viewers/model/viewer.swg`) imports `.gltf`
  and `.glb` files in the background, renders them with `Prism.View` on a worker thread at the
  display density, frames the scene with an orbit camera that turns on a left drag and dollies on
  the wheel, and reports node, mesh and triangle counts in localized strings.
  `tests/cases/functional/viewers/model/viewer.swg` (tag `integration.renderer.vulkan`) checks the
  counts and rendered pixels of the Scope scene fixture, and the located failure of a malformed
  file. `tests/cases/integration/viewers/model/prismscenes.swg` opens 12 complete Prism glTF
  fixtures through the same viewer and checks that a rendered image reaches the viewport. It also
  checks two distinct malformed glTF files.
- Next: keep validating the windowed Vulkan presentation and file opening from Explorer on Windows,
  alongside the off-screen fixture suite.
- Done when: the viewer test passes on Windows and Linux, and a glTF file opened from the Explorer
  on Windows shows its scene.
- Related: std.prism.004, std.prism.006, std.prism.030

### app.scope.model.002 — Navigate the camera with pointer, keyboard, and standard views

- Tags: #feature #ui #3d
- Evidence: the axis, isometric and orthographic views exist only as commands with arguments
  (`prism.view.camera.preset` and `prism.view.camera.projection.set`), and nothing fits a selection.
- Progress: left drag orbits, right drag looks in place, middle drag pans and the wheel zooms
  at the pointer. Navigation requests the depth under the pointer from the displayed Prism frame
  and applies queued pointer motion in order when the asynchronous pick completes.
  Held keys move with time-based acceleration and braking. Shift plus the arrow keys rotates
  around the active pivot. The reading line and Lens share the recenter command.
- Next: add fit to selection, and offer the axis and isometric views and the projection as
  named choices.
- Done when: every movement is reachable from the keyboard and the lens, navigation never loses
  the model, and opening a file starts with its authored or fitted camera.
- Related: app.scope.model.001, app.scope.viewers.003

### app.scope.model.003 — Inspect the scene structure and statistics

- Tags: #feature #ui #3d
- Evidence: a model viewer is used to check a file, not only to look at it. The reading line counts
  triangles, meshes, nodes, points and lines, and `prism.scene.stats` and `prism.scene.node.list`
  answer automation. The viewer lacks a node tree, selection and material facts.
  The scene summary drops the importer notices that describe material and geometry fallbacks.
- Next: add a node tree with selection synchronized to the view, and facts for the file and the
  selection: node, mesh, primitive, vertex, and triangle counts, materials, texture sizes and
  formats, bounds, units, and the notices issued by the selected importer. Keep notices
  available through the scene inspection command and the viewer.
- Done when: selecting a node in the tree or the view highlights it in both, its facts can be
  copied, the counts match the importer on every fixture, and partial imports expose the
  notice for the omitted feature while keeping the model usable.
- Related: app.scope.model.001, app.scope.viewers.006, std.prism.import.001

### app.scope.model.004 — Show inspection display modes

- Tags: #feature #ui #rendering #3d
- Evidence: shading alone hides broken normals, UV seams, and stray geometry.
- Progress: the bounds of each placed mesh and of the scene, the vertex normals as lines (one
  vertex out of every so many past 65536), the wireframe (outline and creases of each primitive)
  are drawn through `Prism.DebugDraw` (std.prism.027) as retained batches written when the scene
  shows (`viewers/model/debugviews.swg`). The options sheet keeps to what a reader of a model
  changes, as a material inspector of a 3D viewer does: Light (normal or neutral, then
  the sky, solar time, rotation and exposure that apply), Inspect
  (shaded, shading normals, roughness or ambient occlusion, then the bounds and normals), the
  Grid and Wireframe toggles on the first page, Camera, Materials and Animation when the scene has
  some, Quality and Reset. Every drawing is a `ViewSwitch` with its own toggle and Show/Hide lens
  command (G, B and N for the grid, bounds and normals); no master switch gates them. The renderer's
  own buffers (indirect diffuse, reflections and their coverage, bent normals, motion vectors, the
  probe views and the instance BVH) are not options: `scope.model.setDiagnostic` names each of them
  for automation, and the lens lists them under Renderer Diagnostic once something is typed, until
  Prism describes them itself (std.prism.050). Every other renderer setting is in Prism's own
  options: the general options hold the defaults each model opens with until Scope
  quits, and list the shown model's settings first; the options sheet opens them with Renderer
  Options. Settings the viewer drives from its light and inspection controls are hidden there,
  and a setting read on upload waits for the next model instead of reloading the scene. The
  Vulkan tests of the viewer run on Linux under lavapipe.
- Next: draw the views with the palette roles of the active theme instead of fixed colors, make
  the normals and wireframe follow a playing animation, build the batches on the import worker
  for very large scenes, and add unlit base color, normals as colors and a UV checker.
- Done when: each mode is a lens command, modes combine where it makes sense, and goldens cover
  them with one theme per scenario.
- Related: app.scope.model.001, std.prism.008

### app.scope.model.005 — Open STL and PLY models

- Tags: #feature #validate #conformance #3d
- Evidence: STL and PLY are common for scans, 3D printing, and exchange. Prism imports their
  geometry, normals, colors and textures. Colored clouds, and Gaussian splats as the cloud of their
  centres, are drawn as points of a screen-space size. A cloud without colors is a tetrahedron per
  point, which costs four vertices each (std.prism.198). The reading line counts triangles and points.
- Next: open published STL and PLY files, and show counts in the inspector of app.scope.model.003.
- Done when: published STL and PLY fixtures open with correct geometry, materials where present,
  and counts in the inspector.
- Related: app.scope.model.001, app.scope.model.003, std.prism.006, std.prism.198

### app.scope.model.006 — Qualify Explorer thumbnails for STL and PLY

- Tags: #test #validate #security #3d
- Evidence: model thumbnails use the Prism importers, which now include STL and PLY. A scene
  without triangles gets no thumbnail (`viewers/model/thumbnail.swg`), so a colored point cloud has
  none.
- Next: render point clouds, and qualify the thumbnail callback with the STL and PLY fixtures.
- Done when: STL and PLY fixtures get bounded thumbnails using the viewer's default framing,
  and malformed files fall back to their file icons.
- Related: app.scope.model.005, std.prism.008

### app.scope.model.007 — Play glTF animations

- Tags: #feature #ui #3d
- Evidence: glTF carries node, skin, and morph target animations that a static view does not
  show.
- Progress: the viewer plays the first clip of a scene in a loop as soon as it shows, through
  `Prism.View.setAnimation`; the options sheet pauses and resumes it and picks another clip by
  name. `prism.animation.set` seeks and sets the loop, and `prism.animation.get` lists the clips
  with their durations, for commands alone.
- Next: add a timeline with seek and loop control, and list every clip with its duration in the
  inspector.
- Done when: animated fixtures play at their authored timing, seek exactly, and the inspector
  lists every clip with its duration.
- Related: app.scope.model.001

### app.scope.model.008 — Show a reference grid under the model

- Tags: #feature #ui #rendering #3d
- Evidence: a model floating on the background gives no sense of its scale or orientation.
- Progress: the grid of std.prism.027 starts hidden. The reading line, the first page of the
  options sheet, the lens and the G shortcut show and hide it. Its minor cell is the power of ten
  that cuts the scene radius into about ten cells, with a major cell every ten.
- Done when: the grid appears under every glTF fixture at a readable density.
- Related: std.prism.027

### app.scope.model.009 — Light the model with a chosen environment

- Tags: #feature #ui #rendering #image #3d
- Progress: The viewer opens with a photographic HDR environment and the scene's authored
  lights. Light options list scene lighting with HDR, procedural daylight with adjustable
  solar time, and neutral inspection. A Radiance HDR, RGBE or OpenEXR panorama can be loaded
  using the file picker or `scope.model.environment.load file:`. It lights the models opened
  after it too, and the last five are offered again.
  The viewer controls compensation, rotation and whether the sky is on separately.
- The original FBX2glTF Bistro export on the workstation declared stale vertex counts for 285
  Draco primitives. The reference decoder and Prism agreed on the decoded counts. The sample
  was repaired by updating only those accessor counts. Its 150-lux directional light also
  exposed the weak HDR fill in the shadows. The bundled panorama now scales with the brightest
  visible directional light in the scene. A user-supplied panorama keeps its own radiance.
- Next: offer panoramas in the model's folder and panoramas dropped on the model.
- Related: std.prism.materials.001

### app.scope.model.010 — Check temporal lighting in the live model viewer

- Tags: #validate #investigate #gpu #rendering #3d
- Reproduction: use the [Prism comparison archive](../bench/render-benchmark/reports/quality-replay.md)
  for the exact Bistro inputs, sky, camera and two continuous probe paths. Match the
  archived lighting explicitly before comparing a viewer default with a bench capture.
- Evidence: a window capture at 2104×1548 showed trails behind the limbs of
  `rigged-figure.glb` and temporally unstable shading in Crytek Sponza. Captures below the
  High preset's pixel cap exercised a different temporal resolve and did not reveal the
  upscaler's missing depth rejection.
- Progress: the upscaler rejects reprojected depth disagreements and drops the moving
  silhouette's history when it reveals the background. The native Vulkan integration
  compares the first uncovered frame with the same view after settling.
- Review: open the scene through the Swag Scope MCP server and call `prism.view.camera.set` through
  `run_command` with the view's target and saved coordinates. Select a probe or screen-space
  diagnostic with `scope.model.setDiagnostic` and wait for the requested frame before capturing it.

### app.scope.model.011 — Identify the reported Khronos gallery crash

- Tags: #bug #crash #investigate #windows #3d
- Evidence: browsing a Khronos model folder on Windows was reported to crash while generating
  thumbnails. The repository's 18 GLB samples settle with the bounded thumbnail worker. That
  run does not identify the fault in the earlier process.
- Next: capture a stack and the active model paths if the failure recurs with a cold thumbnail
  cache, then reduce the trigger to an Explorer regression or a Prism device test.
- Done when: a reproducer identifies the failing code and a test exercises the corrected path.

### app.scope.model.012 — Stop rendering a still model view

- Tags: #bug #optim #gpu #3d
- Evidence: the model viewer asks for a frame as soon as the last one returns, with no condition
  (`viewers/model/viewer.swg`, `tickFrame` then `requestFrame`). A paused clip under a still camera
  burns its whole GPU frame forever, 85 to 95 ms on the Arc for the Bistro exterior, on a GPU that
  shares memory and power with the rest of the machine.
- Next: stop, or drop to a few frames a second, after enough frames with no change of camera,
  world, settings or streaming (`streamingIdle`) to cover the longest history the renderer keeps
  (the jitter cycle and the temporal filters), and restart on any change.
- Done when: an idle model view leaves the GPU idle, and the first interaction draws its frame
  with no visible delay.
- Related: std.prism.141

### app.scope.model.013 — Measure the packed HDR panorama on Windows

- Tags: #optim #validate #startup #windows #build #image #3d
- Evidence: Scope's 16-row LZ4 blocks save 241,656 bytes in the Linux Release
  executable. The decoded pixels and metadata match the Radiance asset. Linux
  decoder pairs show no slowdown on first use and a lower median on repeats.
- Next: build Windows Release, run the panorama parity test, and compare the
  first model frame with a cold environment cache on the same adapter.
- Done when: Windows saves space and keeps the first model opening within
  baseline timing variance.
- Related: app.scope.model.009

### app.scope.model.014 — Find why a wheel step sometimes shows no second frame on Linux

- Tags: #test #flaky #investigate #rendering #linux #3d
- Evidence: the wheel test of `tests/cases/functional/viewers/model/navigation.swg` failed twice
  in about a hundred runs under lavapipe, in `awaitRequestedFrame`: ten seconds after a zoom the
  view had not shown two more frames, or was stale or loading. Alone or three at a time, 93 runs in
  a row passed.
- Next: the requirement now names the state that failed; read it on the next failure.
- Done when: the failure has a cause, fixed in the view or in the test.

### app.scope.model.015 — Resolve and report Unreal editor package dependencies

- Tags: #feature #conformance #3d
- Evidence: Scope resolves `/Game/`, an explicitly supplied `/Engine/` content directory and
  named project plugin folders. Generic cubes, planes, spheres and template floors keep an engine-only
  blockout viewable when the packages are absent. The viewer reports the standard substitutes
  separately from unresolved references. Lvl_ObstacleAssault still needs the separately acquired
  Lower Sector Modular pack. With its external actors present, Lvl_ThirdPerson can place the
  original cylinder FBX files verified against Unreal's import metadata and the saved convex
  collision of the cube and ramp.
  [Obstacle Assault package notes](https://github.com/Prasham-Desai/ObstacleAssault/blob/2446f986095ca1e571365ee6d36bceb9d55e6bed/README.md#-required-fab-marketplace-assets)
- Evidence: `scope.model.unreal.report` reports package paths, native decoder requirements,
  approximated materials and substituted geometry for an open Unreal preview.
- Evidence: a map under `Plugins/GameFeatures` in ExFrameWork uses the same `/Game` mount as
  the enclosing project. Opened directly, it resolves the project level blocks and the named plugin
  mount from the local `.uplugin` descriptor.
  [ExFrameWork editor project](https://github.com/dxerr/SampleProject/tree/eda0f2b18c7657db9a9d8fc26f7539c204aa250d)
- Next: include more detail about the dependencies that led to a material approximation.
- Done when: a missing pack names its unresolved mount and an absent Oodle decoder identifies
  the required capability. A partial scene remains navigable and identifies its substitutions.
- Related: std.prism.import.001, std.prism.validation.017.

### app.scope.model.016 — Extend coverage of Unreal terrain, foliage and authored surfaces

- Tags: #feature #conformance #3d
- Evidence: Scope sends Landscape heights to Prism as indexed patches, groups serialized static
  and foliage instances by their component, projects decals and sends horizontal water planes and
  ocean components to the existing water renderer. Action Roguelike exercises Landscape components
  and decals. Treatment Station supplies Blueprint decal defaults and water planes.
- Evidence: the UE5.5 Asian Village demo uses older UE4.20 RawMesh geometry. Scope renders 375
  saved foliage placements from six native instance arrays and restores all 64 terrain tiles from
  collision heights. Four unavailable texture heightmaps are shared across the tiles.
  [HybridRPG editor project](https://github.com/FahimKamal/UE5_HybridRPG/tree/e755e25cceb72186b53cf8b177979082cf67d975/HybridRPG/Content/Asian_Village)
- Evidence: the UE5.8 LSMDemo opens its UE5.6 streaming sublevel and saved Level Instance actors,
  including actors saved externally. Its sixteen island patches have local editor collision
  heights that keep the terrain visible without the texture decoder. The shared edges agree at
  all 64 samples along each edge.
  [LSMDemo editor project](https://github.com/Dexied/LSMDemo/tree/56e98fabc9217f08ba2576740df3f3b032a4394f)
- Next: preserve landscape holes, landscape layers that exceed the four-entry tile palette, and
  procedural layer blending beyond the mapped PBR inputs. Check terrain paint and foliage
  placements in the repeatable importer corpus
  (std.prism.validation.017).
- Next: resolve authored decal fade and water material parameters, and evaluate whether supported
  spline water can preserve its shoreline through Prism's existing water geometry.
- Evidence: Action Roguelike's `AnimPerfTests` renders its 24 placements of `SKM_Manny` in the
  saved reference pose from the editor LOD0 sections. The shared mesh has 92,178 triangles.
- Next: evaluate the skeletal bindings Unreal persists separately from the reference geometry
  before extending coverage to animation.
- Done when: each supported source component keeps the authored placement, required render
  inputs and coverage in the view, and remaining omissions are reported by type.
- Related: std.prism.025, std.prism.import.001, std.prism.geometry.002, std.prism.materials.005,
  std.prism.materials.009, std.prism.materials.022, std.prism.validation.017.
