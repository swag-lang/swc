# Swag Scope 3D Model Viewer Backlog

Swag Scope shows glTF, Wavefront OBJ, FBX, COLLADA, 3D Studio, USD and 3MF scenes in
`apps/modules/swagscope/src/viewers/model/`. STL and PLY meshes open too. The viewer owns navigation,
inspection, and presentation. The `std/prism` module owns common scene import, the scene model,
and rendering. Scope owns the [editor package reader](#appscopemodel015--resolve-package-dependencies-across-installed-content-roots).
See [Prism's validation backlog](std.prism.validation.md#stdprismvalidation017--add-editor-maps-to-scene-import-coverage)
for native map fixtures.

For native editor showcases, start with [direct loading in Prism](std.prism.import.md#stdprismimport044--open-editor-scenes-through-prism).
Resolve package and content dependencies in .015–.022 and .036–.041, then qualify generated
placements, shading, animation and effects in .023–.034 and .042–.052. Test resource limits
in .035 and the full result in [the showcase comparison](std.prism.validation.md#stdprismvalidation037--qualify-interior-and-forest-editor-showcases-in-prism).

The viewer follows the Silence charter and exposes its commands in the Lens.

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
- Evidence: the standard views and the projection are named choices on the camera page of the
  options and in the lens, without keyboard shortcuts of their own, and nothing fits a selection.
- Progress: left drag orbits, right drag looks in place, middle drag pans and the wheel zooms
  at the pointer. Navigation requests the depth under the pointer from the displayed Prism frame
  and applies queued pointer motion in order when the asynchronous pick completes.
  Held keys move with time-based acceleration and braking. Shift plus the arrow keys rotates
  around the active pivot. The reading line and Lens share the recenter command.
- Next: add fit to selection, and give the standard views and the projection their shortcuts.
- Done when: every movement is reachable from the keyboard and the lens, navigation never loses
  the model, and opening a file starts with its authored or fitted camera.
- Related: app.scope.model.001, app.scope.viewers.003

### app.scope.model.003 — Inspect the scene structure and statistics

- Tags: #feature #ui #3d
- Evidence: a model viewer is used to check a file, not only to look at it. The reading line counts
  triangles, meshes, nodes, points and lines, and `prism.scene.stats` and `prism.scene.node.list`
  answer automation. The viewer lacks a node tree, selection and material facts.
  The importer notices are counted on the reading line and listed by `scope.model.notices` only.
- Next: add a node tree with selection synchronized to the view, and facts for the file and the
  selection (scene totals are shown by app.scope.model.053): node, mesh, primitive, vertex, and triangle counts, materials, texture sizes and
  formats, bounds and units, and show the text of the importer notices in the viewer.
- Done when: selecting a node in the tree or the view highlights it in both, its facts can be
  copied, the counts match the importer on every fixture, and partial imports expose the
  notice for the omitted feature while keeping the model usable.
- Related: app.scope.model.001, app.scope.model.053, app.scope.viewers.006, std.prism.import.001

### app.scope.model.004 — Show inspection display modes

- Tags: #feature #ui #rendering #3d
- Evidence: shading alone hides broken normals, UV seams, and stray geometry.
- Progress: the bounds of each placed mesh and of the scene, the vertex normals as lines (one
  vertex out of every so many past 65536) are drawn through `Prism.DebugDraw` (std.prism.027) as
  retained batches, each written by a worker the first time it is asked for
  (`viewers/model/debugviews.swg`). The options sheet keeps to what a reader of a model
  changes, as a material inspector of a 3D viewer does: Light (normal or neutral, then
  the sky, solar time, rotation and exposure that apply), Inspect
  (shaded, shading normals, roughness or ambient occlusion, then the bounds and normals), the
  Grid toggle on the first page, Camera, Materials and Animation when the scene has
  some, Quality and Reset. Every drawing is a `ViewSwitch` with its own toggle and Show/Hide lens
  command (G, B and N for the grid, bounds and normals); no master switch gates them. The renderer's
  own buffers (indirect diffuse, reflections and their coverage, bent normals, motion vectors, the
  probe views and the instance BVH) are not options: `prism.view.render.diagnostic.set` names each of them
  for automation, and the lens lists them under Renderer Diagnostic once something is typed, until
  Prism describes them itself (std.prism.050). Every other renderer setting is in Prism's own
  options: the general options hold the defaults each model opens with until Scope
  quits, and list the shown model's settings first; the options sheet opens them with Renderer
  Options. Settings the viewer drives from its light and inspection controls are hidden there,
  and a setting read on upload waits for the next model instead of reloading the scene. The
  Vulkan tests of the viewer run on Linux under lavapipe.
  The wireframe was removed: the viewer built an edge table of every inline primitive on the CPU
  before the first frame, shown or not. On the Electric Dreams map that is 33 million triangles, and
  the first 4 million were not done after a minute. The `study` layout and the `wireframe` flag of
  Prism's former view-pane configuration existed only for it and went with it.
- Next: draw the views with the palette roles of the active theme instead of fixed colors, make
  the normals follow a playing animation, and add unlit base color and a UV checker.
  Redesign the wireframe in Prism, drawn from the geometry already streamed to the GPU, for example
  from the barycentrics the visibility resolve computes (`visibilityresolve.swg`): no edge table, no
  copy of the geometry, and no cost while it is hidden.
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
- Next: offer panoramas in the model's folder and panoramas dropped on the model.
- Done when: a panorama beside the model can be picked from the light options, and one dropped on
  the model lights it.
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
  diagnostic with `prism.view.render.diagnostic.set` and wait for the requested frame before capturing it.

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
  shares memory and power with the rest of the machine. A test of
  `tests/cases/functional/viewers/model/navigation.swg` requires the continuous requests ("The view
  keeps asking for frames"), and changes with the fix.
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

### app.scope.model.015 — Resolve package dependencies across installed content roots

- Tags: #feature #conformance #robustness #3d
- Evidence: `/Game` and local project plugin mounts, including `Plugins/GameFeatures`, resolve
  from the project. `/Engine` needs `SWAGSCOPE_UNREAL_ENGINE_CONTENT`. The reader also scans
  the engine Plugins directory. Additional external plugin roots need a policy. The audited copy of
  `Lvl_ObstacleAssault` lacks the separately acquired Lower Sector Modular pack.
  [Obstacle Assault dependencies](https://github.com/Prasham-Desai/ObstacleAssault/blob/2446f986095ca1e571365ee6d36bceb9d55e6bed/README.md#-required-fab-marketplace-assets)
- Next: use a map referencing an engine plugin asset and the same project with its optional pack
  present and removed. Record how each intended root is discovered or provided. Check duplicate
  mount names, case-sensitive paths and which package requested each unavailable dependency.
- Done when: both project and installed plugin assets resolve deterministically from the configured
  roots. A missing package, missing mount and ambiguous mount each give an actionable reason.
  Engine stock shapes are identified as substitutions and independent placements remain visible.
- Related: app.scope.model.017, std.prism.import.001, std.prism.validation.017.

### app.scope.model.016 — Preserve landscape holes and surface coverage

- Tags: #feature #conformance #rendering #3d
- Evidence: the Landscape reader emits a full indexed grid from the height texture or saved collision
  heights. No authored visibility cutout reaches that grid. The exposed ground can cover cave mouths,
  tunnels and holes along tile boundaries. The height-only fallback also lacks the authored mask
  when it lives in an unavailable weightmap.
  [Landscape mesh reader](../apps/modules/swagscope/src/viewers/model/unreal/landscape.swg)
- Next: save a two-tile Landscape with a visibility hole spanning the seam and geometry below it.
  Trace the visibility layer allocation and compare any hole information in editor collision data.
- Done when: the hole silhouette agrees with the source editor from above and below, neighboring tiles meet,
  and depth and shadows respect the opening. The report names a missing mask if only height data
  remains available.
- Related: app.scope.model.019, app.scope.model.025, std.prism.geometry.002.

### app.scope.model.017 — Report visible omissions and their causes in editor package previews

- Tags: #bug #conformance #robustness #3d
- Evidence: `scope.model.unreal.report` distinguishes unavailable resources, substitutions,
  approximations and the reference pose. Unhandled scene classes are skipped.
  After 1,024 details the report exposes an overflow count with no breakdown. If there are no
  meshes or water surfaces, even a map with a camera or light fails the scene admission check.
  [Scene admission and component dispatch](../apps/modules/swagscope/src/viewers/model/unreal/scene.swg)
  · [Report limits](../apps/modules/swagscope/src/viewers/model/unreal/report.swg)
- Next: test a valid empty map, a camera-only map and a usable map with an unsupported visible
  component, failed bake, unavailable decoder and missing sidecar. Retain the package, class,
  object identity, dependency and supported fallback through the viewer command or open error.
- Done when: the report distinguishes absent, unsupported, approximated and budget-limited
  content with actionable reasons. Repeated issues can be counted by class or cause, oversize
  reports retain representative examples, and ordinary editor bookkeeping stays out of them.
  A map with no placed geometry explains what was read and why the preview has no geometry.
- Related: app.scope.model.003, app.scope.model.015, std.prism.import.001, std.prism.validation.017.

### app.scope.model.018 — Cover editor package versions, tables and external payloads

- Tags: #feature #conformance #robustness #archive #3d
- Evidence: `Package.decode` accepts legacy header markers -9 through -7, version 4 object versions
  516–522 and version 5 object versions 1003–1018. These gates admit several layouts without proving
  every combination of custom versions. Unversioned packages and compressed tables are rejected.
  Editor bulk supports inline and local trailer data. Legacy bulk also reads adjacent
  .ubulk ranges with explicit offsets. Split exports, nonlocal trailers, optional payloads
  and virtualized sources need independent coverage.
  [Package parser](../apps/modules/swagscope/src/viewers/model/unreal/package.swg)
  · [Bulk payload reader](../apps/modules/swagscope/src/viewers/model/unreal/payload.swg)
- Next: pin native fixtures at the supported version boundaries and just outside them, with a split
  export or bulk sidecar and a trailer payload stored in a virtualized backend. Identify the header,
  custom version, export range or payload source that determines each result.
- Done when: documented editor layouts open with bounded reads, supported external data is resolved
  by its declared offset and identity, and other layouts give a specific version or storage error.
  A missing sidecar reports its name and leaves independent resources usable.
- Related: app.scope.model.017, app.scope.model.020, app.scope.model.036, std.prism.validation.017.

### app.scope.model.019 — Recover available Landscape data without Oodle

- Tags: #feature #conformance #3d
- Evidence: the original Asian Village 5.5 import retained all 64 height patches through
  collision when Oodle was unavailable. With Core's Kraken decoder, the map now imports 91
  images without an external library. The image count alone does not establish per-channel
  weight fidelity. Other Oodle variants can still require an external decoder.
  [5.5 map and sources](https://github.com/FahimKamal/UE5_HybridRPG/tree/e755e25cceb72186b53cf8b177979082cf67d975/HybridRPG/Content/Asian_Village)
  · [Historical sources](https://github.com/FahimKamal/UE5_HybridRPG/tree/2b4ed88749ccad32f49528ba39501b1a717a5460/HybridRPG/Content/Asian_Village)
- Next: make a mixed fixture with readable and blocked tiles and channels. Check explicit,
  verifiably associated texture alternatives and the collision-only path for each affected tile.
  Use Asian Village's original packages and historical PNG sources as separate controls.
- Done when: accessible heights, weights and layer materials survive a blocked neighbor. Collision
  layers are identified as approximate and unavailable source samples are explicit. Tests
  distinguish the original no-decoder map, the PNG control and an optional compatible-decoder run.
- Related: app.scope.model.016, app.scope.model.020, app.scope.model.025, std.prism.validation.017.

### app.scope.model.020 — Import texture source layouts beyond one local 2D image

- Tags: #feature #conformance #image #3d
- Evidence: the texture reader accepts a single-layer, single-slice source without multiple blocks.
  It decodes supported raw sample layouts and PNG or JPEG sources. The `TSCF_UEDELTA` inverse
  filter applies to BGRA8. Sources without editor pixels, array or cube sources, multi-block
  UDIM textures, virtual textures and platform texture data need their own paths.
  [Texture source reader](../apps/modules/swagscope/src/viewers/model/unreal/texture.swg)
- Next: compare source metadata and sampled pixels from a two-block UDIM texture, a cube
  environment and a normal map saved in raw and delta layouts. Classify source layout and pixel
  format separately from payload storage and compression.
- Done when: supported representations retain the correct tile, face or slice, color space and
  normal channels. Unsupported formats or absent source images name the texture and cause.
  A source-layout failure can be reproduced independently of the loading budget and Oodle.
- Related: app.scope.model.018, app.scope.model.019, app.scope.model.029, app.scope.model.036,
  app.scope.model.038.

### app.scope.model.021 — Preserve authored static mesh LODs and define virtualized mesh fallback

- Tags: #feature #conformance #3d
- Evidence: version 4 uses the LOD0 editor source. Version 5 tries `HiResMeshDescription` first and falls
  back to other available editor payloads. The importer does not preserve the authored LOD chain,
  screen-size thresholds or virtualized geometry pages. A source FBX or saved collision can stand in for absent geometry.
  Action Roguelike 5.8 `TestLevel` exposes collision substitutes and unavailable meshes.
  SakuraDays 5.8 stores a second count for the serialized names in its mesh attributes
  and can save a uniform name array once. Reading both forms restores the cafe, houses,
  cherry trees and hills, increasing the saved street from 84,986 to 764,629 triangles.
  [Static mesh reader](../apps/modules/swagscope/src/viewers/model/unreal/mesh.swg)
  · [Action Roguelike TestLevel](https://github.com/TomLooman/ActionRoguelike/blob/42a9f05f678373fddc86346b1470e3147d14ace9/Content/ActionRoguelike/Maps/TestLevel.umap)
- Next: compare a native three-LOD mesh and a virtualized mesh with exposed fallback geometry.
  Resolve authored source order, per-LOD section bindings and build settings. Inventory what remains
  available for an asset with virtualized geometry only before deciding whether to read resource pages.
- Done when: the chosen LOD and each section's material are reproducible at the reference view
  distances. A mesh with virtualized geometry only, or an unsupported one, identifies which source or substitute it used.
  Prism's own mesh cooking can consume the chosen geometry independently of those page formats.
- Related: app.scope.model.018, app.scope.model.036, std.prism.geometry.001.

### app.scope.model.022 — Preserve World Partition placement and selected Data Layers

- Tags: #feature #conformance #3d #streaming
- Evidence: Scope scans the map's `__ExternalActors__` directory and follows saved
  LevelStreaming and Level Instance references. The initial state of a Data Layer only keeps the
  sky light of an idle layer out: its actors are still placed. Runtime cells and HLOD selection are
  not evaluated. No Electric Dreams external actor file names `WorldPartitionHLOD`, so its
  proxies have another source (std.prism.210). LSMDemo exercises a saved external Level Instance
  and its sublevel transform.
  Tormented Shrine stores lantern lights in separate packages from their parent components.
  The importer now resolves these attachments by scoped component identity after reading a level's
  actor packages. Missing, ambiguous and cyclic targets keep level-relative placement with a
  component diagnostic. Sockets and targets in a different level still need coverage.
  [LSMDemo editor project](https://github.com/Dexied/LSMDemo/tree/56e98fabc9217f08ba2576740df3f3b032a4394f)
- Next: save two nested Data Layers with different enabled states, one external actor in each,
  a shared sublevel placed twice, and an HLOD proxy. Compare actor identities and world transforms
  under two layer selections before choosing a supported cell and proxy policy.
- Done when: each selection retains the expected actors and transforms without duplicate HLOD
  and source placements. A missing actor sidecar or skipped streaming form is attributed to its
  level. Ordinary saved sublevels and Level Instances still display.
- Related: app.scope.model.017, app.scope.model.023, app.scope.model.035, std.prism.validation.017.

### app.scope.model.023 — Preserve serialized Blueprint and spline-generated placements

- Tags: #feature #conformance #3d
- Evidence: the reader uses saved components and selected mesh, light and decal template defaults.
  Native construction-script property overrides can reject a component. The component dispatcher
  has no spline-mesh deformation path or general path for a construction script's generated output.
  City of Light opens its saved `UsdStageActor` through the native USD reader and parents the
  stage beneath the saved root component. The authored desk scene imports with seven meshes
  and zero missing dependencies. Stage root files must resolve inside the source project.
  [Component reader](../apps/modules/swagscope/src/viewers/model/unreal/scene.swg)
  · [Native component fields](../apps/modules/swagscope/src/viewers/model/unreal/package.swg)
- Next: compare a parent and child Blueprint with an instanced override, an attached component,
  and a spline mesh with bent geometry and roll. Trace which authored results persist in editor
  data and which need evaluated output exported by the source editor.
- Done when: supported saved results preserve inheritance, explicit overrides, transform hierarchy
  and spline geometry. Components with only unevaluated runtime behavior are identified and nearby
  static components still open.
- Related: app.scope.model.022, app.scope.model.024, app.scope.model.027.

### app.scope.model.024 — Preserve instanced mesh attributes and authored vegetation output

- Tags: #feature #conformance #rendering #3d
- Evidence: the instance reader returns transforms for saved ISM, HISM and foliage instances.
  Per-instance material custom data, random values, mesh paint and culling settings are outside
  that result. Landscape Grass and PCG output that exists only after generation has no import path.
  Asian Village gives a control with 375 saved foliage placements in six instance arrays.
  [Instance reader](../apps/modules/swagscope/src/viewers/model/unreal/instances.swg)
- Next: create an ISM with two different material custom-data values and a Landscape with saved
  foliage, Landscape Grass and PCG. Inspect which transforms and rendering attributes are
  serialized and define the input needed for generation-only placements.
- Done when: saved placement counts, per-instance material variation and transforms match the
  fixture. Generated placements can be supplied as evaluated data or are reported by type.
  A camera-distance test identifies approximated culling and LOD behavior.
- Related: app.scope.model.021, app.scope.model.023, app.scope.model.026.

### app.scope.model.025 — Preserve Landscape weights and procedural material blending

- Tags: #feature #conformance #rendering #3d
- Evidence: the tile palette has four entries. More allocations reject the exact weight path,
  and collision IDs provide only the dominant layer per sample. Static material extraction can
  recover layer PBR inputs, while height, slope and world-aligned blends can differ from the source editor
  even with all textures available. Asian Village is a reference for its automatic slope layer.
  [Weight sampling](../apps/modules/swagscope/src/viewers/model/unreal/landscape.swg)
  · [Landscape graph extraction](../apps/modules/swagscope/src/viewers/model/unreal/landscapematerial.swg)
- Next: save overlapping paint on a two-tile slope with five useful layers and weight, height
  and alpha blends. Measure the live layer count per sample, palette remapping at shared edges
  and weights with a compatible decoder. Determine which signals require a Prism material change.
- Done when: weights and layer identity survive the tile boundary and retain the reference paths,
  slopes and layer transitions within recorded tolerances. An exceeded palette or unsupported
  procedural branch reports the affected layer and fallback.
- Related: app.scope.model.016, app.scope.model.019, app.scope.model.026, std.prism.materials.010.

### app.scope.model.026 — Translate material inputs and name approximated graph branches

- Tags: #feature #conformance #rendering #3d
- Evidence: PBR inputs, inherited parameters, static switches and some functions translate.
  Unsupported signals can leave a representative input, with a generic approximation message.
  When `bUseMaterialAttributes` is active, regular materials trace connected bundle outputs
  through their attribute nodes, static switches and project material functions. Tormented Shrine
  loads 37 images after this change, up from 19. The legacy individual pins still apply when the
  bundle is disabled. Attribute projection still reports approximation.
  FreePalestine's `MI_PrototypeGrid_Gray` now cooks its connected color graph into a Swag
  shader. It resolves the imported `MF_ProcGrid` outputs by their saved IDs, applies the
  instance's static switches and samples the original grid mask in object-aligned projections.
  Scope reports the first unsupported expression when it falls back on an approximated color.
  The city’s `M_Mannequin` parent cooks the camera-dependent base color for Manny and Quinn.
  It follows the nested `ML_BaseColorFallOff` function, desaturation, the two distinct linear
  masks and the instance’s texture overrides. The standalone Quinn Low capture cooks and draws
  the generated shader on Vulkan and settles all 12 visible streamed images. Eye-adaptation
  and diffraction in its emissive graph are still outside the exported surface shader.
  SakuraDays uses HLSL Custom nodes for the plaster, timber, siding, roofs and awnings.
  The importer translates straight-line numeric expressions, constructors, swizzles and texture
  sampling to Swag, keeping the projected UV gradients and the linear pigment atlas. This
  lowers the number of approximate materials on the saved street from 85 to 49.
  The extended material shader also evaluates supported roughness, metallic, occlusion,
  emissive and normal outputs. The cel-shaded materials use the mapped pixel normal and
  its gradients. Procedural paving reads its authored local UV adjustments. Material
  parameter collections supply saved defaults to the daytime view. OrchardWash now evaluates
  its original integer palette, paired leaf strokes and conditional return in a native shader.
  The editor map creates 38 shader assets. Of its 37 remaining material approximation
  reports, 35 record the use of saved collection values. The level sequence still needs
  to drive these values over time.
  Constant texture blends cover a subset of shared UV mappings. Independent roughness and metallic
  transforms cannot both survive the packing path. Vertex-painted layers, material-layer stacks,
  world-aligned or animated sampling, World Position Offset and custom shading need broader
  evaluation.
  Use Electric Dreams' `MI_BeechFern_02` to validate vertex displacement. Its World
  Position Offset first stops at `RotateAboutAxis`. Follow the upstream wind and time
  inputs and compare animated silhouettes, shadow coverage and motion vectors.
  Electric Dreams describes its surfaces with Substrate. The reader now evaluates the whole graph
  of an approximated material, through functions, static switches, static component masks,
  material attributes, Substrate legacy conversions, slabs and decals. Each input becomes a
  constant, a texture with a factor, or an image computed from its textures when it is cooked.
  On `ElectricDreams_Env`, 297 of the 368 materials remain approximate, down from 361. The
  report names every blocked input with the expression that stops it. The first obstacles of
  the remaining ones are:
  world-aligned layers and distance-field occlusion for 117 `M_MS_Default_Material_VT` variants;
  the atmosphere, time and scene depth for 74 mist cards;
  the two-sided foliage model for 68 plants, 48 of which also need more, mostly wind or a
  random value per instance; material attribute layers for 18 cliffs.
  Images grow from 393 to 796, 153 of them for a specular level read from the albedo,
  and 79 of them only inputs of a packed map that no material binds.
  Measured by importing the map without a renderer: no image of the scene was compared.
  [Material translation](../apps/modules/swagscope/src/viewers/model/unreal/material.swg)
  · [Graph reader](../apps/modules/swagscope/src/viewers/model/unreal/materialsource.swg)
- Fixed-camera follow-up on Electric Dreams. The projected bounds of translucent mist cards
  match the rectangular occluders across the trees. Preserve recoverable coverage in a partial
  material bake and evaluate affine UV expressions at texel centers. The mask now reveals the
  fallen trunk and trees once streamed. The static preview assumes normal incidence and full
  distance from intersections and the camera. It uses default coordinates when a runtime
  offset cannot be evaluated. These limitations are reported. Still needed are actual view
  and depth inputs, sky illumination and coverage before the first translucent draw.
  The first trial stopped at 31 s with 789 MiB free and many missing meshes and textures.
- Earlier evidence: the computed images were not yet judged on screen. Two openings of `ElectricDreams_Env` with the graph
  evaluation, without the specular maps, had one frame of 18 s and frames of 3 to 5 s. Two without it stayed at 1 to
  2.9 s. That is too few to name a cause; the compilation of the pipelines took only 0.2 s of a whole trial.
- Electric Dreams, isolated sandstone cliff 03. The active Substrate legacy conversion
  breaks an attribute bundle after a raster switch and a SetMaterialAttributes node.
  Runtime translation can now follow individual channels through that path. A blocked
  override can preview its inherited color, normal or roughness while staying approximate.
  The cliff still needs the world-aligned functions and DistanceFieldApproxAO for the
  full layered result. See std.prism.gi.177 for the scene query. Check per-output
  texture requirements and compare to the source editor.
  In an isolated test remove projected decals together with their materials. Leaving
  the projectors alive with default white materials painted the rock white and set
  roughness to one. This was a fixture error. Recheck with the actual decal materials
  in the full scene. Cold recook at 23 m in Swag Scope completed one mesh and four
  textures. All four settled, using 96 MiB. The lit view retained the rock texture
  and the roughness view showed spatial variation. Median GPU time was 13.09 ms
  over 24 samples after returning to the lit view.
- Next: trace one material instance through its parent, function outputs and texture parameters.
  Use Treatment Station's layered material and a two-UV roughness/metallic fixture to identify
  the first unsupported expression feeding each visible input. Check masked and blended variants.
- Done when: supported bindings retain independently sampled coordinates, color and alpha behavior.
  For each approximated input the report names the material, input, expression or dependency and
  fallback. Untranslatable shader behavior is handed to the renderer contract with a reference case.
- Related: app.scope.model.017, app.scope.model.025, std.prism.materials.010.

### app.scope.model.027 — Import authored water body geometry and shorelines

- Tags: #feature #conformance #rendering #3d
- Evidence: the reader emits horizontal, axis-aligned bounds for supported planes, leaves some
  other surfaces on the mesh path, and maps Water Body Ocean to an ocean at the placed elevation.
  River and lake spline contours, islands and river width, depth and velocity profiles do not reach
  the water surface. The per-body optics and motion mapping is tracked in std.prism.materials.022.
  [Water surface import](../apps/modules/swagscope/src/viewers/model/unreal/surfaces.swg)
- Next: save a curved river, a lake with an island, a rotated plane and an ocean in the same map.
  Map the authored surface boundary, transform and river profile to the Prism scene contract.
  Use Treatment Station's two pools as a bounded-plane control.
- Done when: each body retains its elevation, shoreline and extent, with dry islands and
  authored geometry along the river. Unsupported shapes name the body and the mesh or plane
  fallback used by the preview.
- Related: app.scope.model.023, std.prism.materials.022.

### app.scope.model.028 — Preserve authored decal projection and fade

- Tags: #feature #conformance #rendering #3d
- Evidence: decal components provide a projection box, material and sort order. The reader does
  not map screen-size fade, lifetime fade or explicit receiver response, and its scene output uses
  a single projected material path.
  [Decal source and placement](../apps/modules/swagscope/src/viewers/model/unreal/surfaces.swg)
- Next: author overlapping decals with different priorities, a Blueprint override, a fade size
  and a mesh that rejects decals. Identify which settings can use the existing Prism decal path.
- Done when: coverage, order, enabled receiver surfaces and fade at two reference distances match
  the saved fixture. Unsupported animated fades or material modes are reported by decal.
- Related: app.scope.model.026, std.prism.materials.005.

### app.scope.model.029 — Preserve authored lights, sky, fog and post-process volumes

- Tags: #feature #conformance #rendering #3d
- Evidence: the reader maps common light types and selected photometric properties. The skylight
  contributes intensity, its specified cubemap when it has one, and otherwise a generated daylight
  environment. Multiple height fogs reduce to the densest one. Bounded post-process volumes become
  Prism metering volumes. IES light profiles and volumetric effects need coverage.
  The generated preview for a visible SkyAtmosphere follows the selected directional light's
  color and intensity relative to the default 10 lux. Tormented Shrine uses 0.36 lux.
  The atmospheric background retains its authored luminance tint independently of SkyLight
  intensity, which scales image-based lighting. Unbound post-process volumes blend supported
  color saturation, gamma, gain, shadow gamma and saturation, bloom and vignette in priority order.
  The preview reports visible volumetric cloud layers. Authored atmospheric scattering, cloud
  materials, per-channel saturation and independent highlight grading still need translation.
  AV Environment's Engine sky sphere uses an authored unlit dome material. The importer
  evaluates its emissive expression over sky directions and uses the linear panorama for
  both the background and the sky capture. Other view-dependent or textured sky graphs
  still use the ordinary mesh import path.
  [Scene lighting reader](../apps/modules/swagscope/src/viewers/model/unreal/lighting.swg)
- Next: create an IES spot, a specified cubemap skylight and two overlapping bounded and unbound
  exposure volumes in one map. Sample light units, exposure and sky orientation across a reference camera
  path, then identify which settings are available in the Prism scene contract.
- Done when: the imported light distribution, sky and supported fog and volume settings can be
  compared to the authored values and matched frames. Omissions identify the affected light or
  volume and the preview approximation.
- Related: app.scope.model.020, app.scope.model.030, [Prism post-processing](std.prism.postprocess.md).

### app.scope.model.030 — Extend baked lighting and reflection capture coverage

- Tags: #feature #conformance #rendering #3d
- Evidence: built lighting is restricted to a supported 4.26 rendering layout and matching
  registry custom versions. The reader can attach selected lightmaps, shadow masks, a baked light
  volume and HDR captures. Other versions, virtual-texture lightmaps and multiple attached
  light volumes need coverage.
  [Build data registry reader](../apps/modules/swagscope/src/viewers/model/unreal/builtlighting.swg)
- Next: compare a 4.26 control to a version 5 map with a saved `MapBuildDataRegistry`, generated
  lightmap UVs and two or more captures. Inspect object GUID bindings, atlas types and the stored
  volumetric and virtual-texture variants.
- Done when: supported bakes attach to the correct meshes, light and capture positions across
  levels. Missing or unsupported bake resources report the package and variant, and the map remains
  usable with the supported live lighting.
- Related: app.scope.model.017, app.scope.model.020, app.scope.model.029.

### app.scope.model.031 — Import cinematic cameras and Sequencer camera tracks

- Tags: #feature #conformance #rendering #3d
- Evidence: saved camera transforms, aspect, orthographic dimensions and the serialized horizontal
  FOV of cinematic cameras reach Prism. When the package omits the effective angle, the reader
  can derive it from a saved filmback and focal length. Manual camera exposure and its
  compensation reach the renderer independently of scene metering, and auto-exposure limits
  can blend individually with the scene. The AV Environment junction and track captures
  exercise non-physical manual exposure. Lens crop, focus tracking and Level Sequence camera
  bindings and cuts remain open.
  [Camera reader](../apps/modules/swagscope/src/viewers/model/unreal/camera.swg)
- Next: save ordinary and cinematic cameras at the same transform and a short sequence with
  two cuts and keyed focus and focal length. Trace object bindings and units before adding a
  playback representation for supported tracks.
- Done when: matched frames agree on camera selection, transform, projection and supported lens
  values at the keyframes and on either side of a cut. Unsupported tracks and missing bindings
  are attributed to the sequence and camera.
- Related: app.scope.model.017, app.scope.model.029, app.scope.model.033, std.prism.025.

### app.scope.model.032 — Bind imported skeletal meshes to Prism skins

- Tags: #feature #conformance #3d
- Evidence: supported version 5 skeletal packages expose editor LOD0 triangles in the reference pose.
  The reader skips the reference bones and section weight data when constructing the scene mesh.
  The FreePalestine 5.3 `ClothPlane` package uses the same editor section layout. Its
  882 triangles now import in the saved pose and add 8,820 placed triangles to the city.
  The original cloth simulation still requires an evaluated result or deformation support.
  The city also includes earlier version 5 editor assets with 8-bit weights. Scope now opens Manny
  Simple (92,178 triangles), Quinn (87,280) and the version 4 Mannequin (41,052) in their saved
  reference poses, keeping both material slots on each mesh.
  Action Roguelike version 5 `AnimPerfTests` has 24 SKM_Manny placements sharing a 92,178-triangle mesh
  and reports zero Prism skins and clips.
  [AnimPerfTests map](https://github.com/TomLooman/ActionRoguelike/blob/42a9f05f678373fddc86346b1470e3147d14ace9/Content/ActionRoguelike/Performance/Maps/AnimPerfTests.umap)
  · [Skeletal mesh reader](../apps/modules/swagscope/src/viewers/model/unreal/skeletalmesh.swg)
- Next: resolve the section bone maps and skeleton hierarchy in a two-joint fixture and
  SKM_Manny. Decode normalized influences and inverse binds in Prism coordinates, including
  the section-local to skeleton index mapping. Inventory which other editor versions need readers.
- Done when: the shared mesh retains sections and material slots, its bind pose matches the source editor,
  and set poses deform sampled vertices correctly on multiple placements. Invalid or unavailable
  skin inputs identify the fallback to reference pose.
- Related: app.scope.model.021, app.scope.model.033, std.prism.025.

### app.scope.model.033 — Play authored animation clips

- Tags: #feature #conformance #3d
- Evidence: the current path yields the reference mesh and no `AnimSequence` tracks.
  Skeleton assignment, serialized track codecs, curve channels, additive bases and root motion need
  importer handling. Current support does not evaluate Animation Blueprints or animation graphs.
- Next: bind a native sequence to the two-joint fixture and SKM_Manny using .032. Read the
  saved translation, rotation and scale channels and synchronize sample times. Identify the
  source forms that require codec support or evaluated output from the source editor.
- Done when: selecting a clip reproduces joint poses, timing, looping and supported root motion
  at measured frames. Unknown codecs and missing skeleton bindings name the clip and keep the
  reference-pose mesh usable.
- Related: app.scope.model.031, app.scope.model.032, app.scope.model.034, std.prism.025.

### app.scope.model.034 — Cover morph targets and define rig and cloth preview inputs

- Tags: #feature #design #conformance #3d
- Evidence: skeletal sections emit reference geometry. Morph target deltas, Control Rig and
  procedural animation behavior, and cloth deformation do not reach the Prism scene.
  Prism already has a scene representation for morph targets.
- Next: compare a native skeletal fixture with two morph targets and a saved animation curve.
  Record cloth render bindings and test whether Control Rig and cloth provide saved or baked
  vertex or bone samples suitable for this viewer.
- Done when: supported morph deltas and weights reproduce the reference mesh at several poses.
  The preview contract states which rig and cloth results can be consumed as authored or baked
  data and reports components that require unavailable evaluation.
- Related: app.scope.model.032, app.scope.model.033, std.prism.025.

### app.scope.model.035 — Bound editor map import and hand admitted resources to cooking

- Tags: #optim #test #robustness #memory #3d #streaming
- Evidence: static mesh payloads over 1 MiB and package images over 65,536 pixels stay in their
  package. Prism receives their file ranges with a decoder and reads them on demand, so
  the import writes no temporary file. Counts are bounded by the bytes that hold them, and
  Prism's cook budget decides what is too large. The full version 5 Electric Dreams map, with 15,174
  external actors, 1,852 meshes, 1,994,278 instances and 393 images, imports without a missing
  dependency in about 2 s from a warm file cache, and in about 5 s when no file of the map is
  cached, on a 20-thread laptop without the renderer. Three of its meshes,
  near 11.5 million triangles each, are estimated at 5.8 GiB, which
  a machine cooks only with that much free RAM beyond the reserve. Skeletal, recovered FBX, collision and USD stage meshes are still decoded at
  import. A map of at least 2,048 external actors first shows the scene of its first 512, without the
  lights and sky that later actors bring, and the complete scene replaces it once. Workers read the actor packages and the
  meshes they place in windows of 512, one window ahead of the scene (`unreal/prefetch.swg`). A mesh
  over the inline limit is only scanned for its counts, slots and saved box. Of the warm import,
  listing 10,520 folders takes 0.2 s, reading the first window 0.5 s, waiting for later windows
  0.5 s and placing the actors 0.7 s. Placing spends about 0.3 s on 368 materials and 0.17 s
  opening 1,148 packages. Cold, opening the small actor packages
  takes over 2 s. After the import, the scene summary takes 0.05 s, the extraction of the world
  0.25 s, and the upload 0.3 s of processor time beside it. In Swag Scope,
  the partial scene is displayed 0.9 to 1 s after the viewer opens from a warm file cache, and the
  complete one after 4 to 4.5 s. With the files of the map evicted, two openings showed the partial
  scene after 1.1 and 2.4 s and the complete one after 6.5 and 10.2 s, on a laptop shared with other
  work. Without the partial scene, seven such openings took 4.6 to 15.9 s, 6.3 s in the median. About 0.3 s of it separates the import from the upload, 0.25 s is the
  upload and 0.9 to 1.6 s the first frame, which costs about as much as the next ones. In the
  displayed scene the process holds about 10 GB, and
  half of the samples of the frame thread are in the CPU cut of about 7,000 cluster hierarchies a
  frame (`Renderer.measureMeshClusters`), which the GPU cut is meant to replace. The 5.4
  [Door of Heaven map](https://github.com/Ritvik-io/DoorOfHeaven/tree/0bba3ebd9036e86b12ed2bfd36c3b45bc37a3024)
  with 185 external actors imported 8,644,673 placed triangles, 3,883,165 streamed vertices
  and 54 file-backed images out of 62. The engine sky mesh and HDRIBackdrop were unavailable.
  The version 5 [Obriy landscape](https://github.com/ukma-ue-simulation-course-2026/UE5_Landscape_Project/tree/4d3df82909e0577e3f57dbbbf7701b1670958b87)
  imported 34,843,692 placed triangles, 8,215 instances, 3,207,168 staged vertices and all 14
  images, including the scanned ground textures. Only the engine sky sphere was missing.
- Reproduce shutdown separately. With the full Electric Dreams map open over
  native Release MCP, close stdin after 75–105 s of fixed-camera statistics.
  Repeated runs ended with `error: value is null` and exit code 0xffffffff,
  even when the main surface was destroyed and pumped before returning from
  the server. That experiment was removed. Two safe runs exited cleanly
  at 52 and 107 s, the latter still missing 793 visible meshes. Locate the failing drop with source positions enabled
  under equivalent residency and cover closing both during and after cooking.
- Next: measure with more cold openings whether the meshes of the partial scene, which cook during
  the import, delay the complete scene. Use the Electric Dreams route in [std.prism.210](std.prism.md#stdprism210--keep-electric-dreams-navigable-from-the-first-preview-through-streaming)
  and the memory limits in [std.prism.211](std.prism.md#stdprism211--admit-large-worlds-against-host-and-device-memory-together).
  Time the first displayed response to motion across the scene swap separately from the first
  preview. Bring the lights and the sky of the map into the partial
  scene, which needs a way to find their actors without opening every package. A cache of
  mesh descriptions, keyed by path, size and modification time, would spare most of the 10 s of
  processor time that a warm import still uses. Opening the materials and textures ahead, as the
  meshes are, would mostly help a cold import. Reading the instance transforms ahead does not:
  the time moves from placing to waiting. Cook a mesh larger than the budget in parts, then run a
  scaled actor and texture corpus, starting with Asian Village's 4.7 million placed triangles. Record eager decode memory, time to
  first useful scene, cook publication and texture residency separately. Cancel during decode and
  cook, then reopen.
- Done when: limits give named partial results or located refusals with no broken scene references,
  and cancellation reclaims temporary import and cook state. Reopening the same map yields the
  same counts and valid cache entries under the documented budgets.
- Related: app.scope.model.017, app.scope.model.022, std.prism.import.003, std.prism.streaming.040.

### app.scope.model.036 — Define coverage for cooked packages and containers

- Tags: #design #conformance #archive #3d
- Evidence: the supported entry point is the versioned editor package. The package checks reject
  cooked and unversioned layouts, and the resource readers expect editor mesh and texture data.
  Cooked `.pak` and `.utoc`/`.ucas` resources do not enter this reader. Prism's own scene
  cooking consumes the scene after import.
- Next: cook a small authorized native map and inventory an unencrypted loose build, a PAK
  build and an IoStore build. Check the package schema requirements and runtime mesh sections,
  GPU texture formats, level cells and available fallback geometry. Identify the smallest
  supported target and list other runtime variants as explicit limitations.
- Done when: the supported target, engine versions and required metadata have a documented
  contract and fixture. Other cooked or container inputs give a precise unsupported-format reason
  instead of a generic editor decode failure.
- Related: app.scope.model.018, app.scope.model.020, app.scope.model.021, app.scope.model.022.

### app.scope.model.037 — Define coverage for unsupported scene component families

- Tags: #design #conformance #rendering #3d
- Evidence: scene dispatch recognizes specific component classes. Niagara and Cascade emitters,
  grooms, Geometry Collections, procedural mesh components, and level volumes with visual effects
  have no general import path. Their visible contributions can disappear from a map alongside
  supported placed geometry.
  [Component dispatch](../apps/modules/swagscope/src/viewers/model/unreal/scene.swg)
- Next: use a small native map with each component alongside a supported mesh. Determine which
  components carry reusable authored geometry or parameters, which need a saved evaluation or
  proxy, and which depend on a new renderer representation.
- Done when: the coverage matrix specifies the inputs required for each family and the report
  names each omitted visible class and count in the fixture. The rest of the map stays navigable.
- Related: app.scope.model.017, app.scope.model.023, app.scope.model.034, std.prism.materials.006.

### app.scope.model.038 — Qualify package bulk compression and native decoder diagnostics

- Tags: #test #conformance #robustness #archive #3d
- Evidence: version 5 bulk buffers support stored blocks, LZ4 and independent Kraken blocks in
  Core. The Swag decoder matched reference output for 26,793 blocks from three UE projects.
  Unsupported variants can use a process-adjacent Oodle library or `SWAGSCOPE_OODLE_LIBRARY`.
  Legacy local bulk can use zlib. Meshes, textures and terrain can all request compressed data.
  [Bulk compression and decoder load](../apps/modules/swagscope/src/viewers/model/unreal/payload.swg)
- Next: use stored, LZ4, legacy zlib and Oodle fixtures with known decoded samples. Run with the
  optional decoder absent, with a bad explicit path, with an incompatible library and with a
  compatible one on each supported platform. Exercise an invalid block in a separate case.
- Done when: each supported buffer decodes to the expected bytes and the report distinguishes
  missing decoder, load or ABI failure, unsupported compression and invalid compressed data.
  Failure on one resource keeps unrelated meshes, textures and terrain usable.
- Related: std.core.096, app.scope.model.017, app.scope.model.018, app.scope.model.019, std.prism.validation.017.

### app.scope.model.039 — Select maps and previewable assets from an editor project

- Tags: #feature #ui #3d
- Evidence: opening a `.uproject` tries the configured editor and game maps, then a root
  map matching the project name, then a sole map. Ambiguous projects ask for a specific
  `.umap`. A project without maps shows a gallery of supported meshes.
  [Project entry point](../apps/modules/swagscope/src/viewers/model/unreal/scene.swg)
- Next: create a project with two maps, a plugin map and a default editor map. Define how to list
  candidates from available content mounts and how a direct file open names an unsupported asset.
- Done when: a multi-map project offers its maps through the viewer and command interface, opens
  the chosen map with the correct project and plugin roots, and identifies the supported `.uasset`
  previews available through the same entry point.
- Related: app.scope.model.015, app.scope.model.017, app.scope.model.022.

### app.scope.model.040 — Resolve package redirects and object identities across mounts

- Tags: #feature #conformance #3d
- Evidence: Tormented Shrine uses standalone ObjectRedirector packages for a moved stone pillar,
  floor material and water instance. The mounted reader follows these hard redirects, shares
  resolved meshes and materials with direct references, and bounds cycles.
- Next: Follow CoreRedirect rules and soft object subpaths. Repeat with a plugin of the same
  short name and a missing target.
- Done when: Package, export, outer chain and subobject resolve consistently on Linux and Windows.
  Cycles, stale asset registry entries and mount escapes give a bounded diagnostic with the
  requesting object.
- Related: app.scope.model.015, app.scope.model.018.

### app.scope.model.041 — Preflight a local Fab installation before decoding assets

- Tags: #feature #robustness #ui #3d
- Next: Inspect project and plugin descriptors and enumerate reachable external actors, source art,
  sidecars and plugin content before loading a multi-pack map. Include a Git LFS pointer and a
  truncated payload.
- Done when: Scope lists required and optional missing content, version mismatches, estimated
  working space and the affected levels. Selecting a repaired local root retries only affected
  dependencies without executing project code.
- Related: app.scope.model.015, app.scope.model.017, app.scope.model.039.

### app.scope.model.042 — Preserve large-world coordinates and nested actor pivots

- Tags: #feature #conformance #3d
- Next: Place two instances of a rotated level far from the origin. Include negative and nonuniform
  scales, sockets, absolute transform flags, a pivot offset and a mirrored tangent frame. Compare
  source doubles before conversion to Prism coordinates.
- Done when: Camera, geometry, normals, bounds, lights, picking and decals remain aligned across
  origin changes. Reference landmark deltas and winding stay within documented tolerances.
- Related: app.scope.model.022, std.prism.geometry.081.

### app.scope.model.043 — Distinguish saved PCG output from generation at load time

- Tags: #feature #conformance #3d
- Next: Compare a seeded PCG forest with baked instances, a partitioned PCG actor, a procedural
  foliage volume, Landscape Grass and the same graph with no saved result. Trace generated
  ownership per cell.
- Done when: Saved output appears once with correct transforms and per-instance data. Missing
  evaluation identifies its generator and bounds. A supported baked replacement suppresses
  duplicates when its source is loaded.
- Related: app.scope.model.023, app.scope.model.024.

### app.scope.model.044 — Match scanned material instances and packed channels

- Tags: #feature #conformance #rendering #3d
- Next: Sample a Fab mossy rock, leaf card and wet surface with different Bridge and Fab parent
  revisions. Trace parameter overrides, masks, normal orientation, alpha cutoffs, displacement and
  fuzz through the actual parent graph.
- Done when: Compare linear base color, AO, roughness, metallic, normals, opacity, two-sided
  transmission and silhouette to matched source editor samples. Report any unsupported branch or proxy per
  input, including a missing master material.
- Related: app.scope.model.026, app.scope.model.021.

### app.scope.model.045 — Keep texture precision and sampling through the Prism cook

- Tags: #feature #conformance #image #3d
- Next: Trace G16 height, float HDR, linear masks and sRGB color from TextureSource through
  prepareTexture, staging and device upload. Include differing wrap modes, mip bias, compression
  profiles and an image above the current 8K pixel budget.
- Done when: A numeric ramp, HDR highlights, normal lengths and masked mip coverage survive within
  declared error bounds. Report intentional conversions and size limits. A supported tiled input
  can be viewed without a full-resolution staging copy.
- Related: app.scope.model.020, app.scope.model.035, std.prism.import.002.

### app.scope.model.046 — Recover runtime virtual texture contributions to terrain and assets

- Tags: #feature #conformance #rendering #3d
- Next: Trace a Runtime Virtual Texture volume with a landscape writer, road spline and rock
  sampling its height, normal and color. Separate baked streaming tiles from runtime evaluation.
- Done when: A supported bake or equivalent evaluation preserves projection and blend boundaries
  across tile and cell seams. Missing producers and unsupported runtime samples identify the
  affected surfaces and their fallback.
- Related: app.scope.model.020, app.scope.model.025, app.scope.model.028.

### app.scope.model.047 — Match foliage motion and deformation bounds at distance

- Tags: #feature #conformance #rendering #3d
- Next: Sample a wind-driven canopy and grass at fixed times with vertex colors, Pivot Painter
  textures, custom primitive data and distance fades. Check the same placements through mirrored
  transforms and a shadow pass.
- Done when: Reference poses, leaf opacity, bending, shadow silhouettes and culling bounds remain
  coherent across wind phases and LOD transitions. Unsupported motion is identified when the static
  pose is used.
- Related: app.scope.model.024, app.scope.model.026.

### app.scope.model.048 — Verify visibility and generated geometry in Door of Heaven

- Tags: #investigate #conformance #rendering #3d
- Next: Compare the original map around the door with Prism at target (-0.54, 1.53, -1.42),
  distance 4.65, yaw 180° and pitch 2°. Identify the visible torus and openings above the door by
  actor GUID, generated mesh, material and visibility flags.
- Done when: Each discrepancy is attributed to authored content, missing dependencies, a visibility
  rule, transform, section, culling or shading. A regression fixture preserves the intended result
  without hiding objects by name.
- Related: app.scope.model.017, app.scope.model.022, std.prism.validation.017.

### app.scope.model.049 — Start large maps at a useful viewpoint

- Tags: #feature #ui #3d
- Evidence: the viewer opens on the first imported camera and uses the source editor's default near distance
  for large-map close-ups. The editor's active viewport and selection among several cameras are
  still unknown.
- Next: Compare multiple authored cameras, PlayerStart, editor bookmarks and a scene with only a
  small prop cluster inside a kilometre-scale landscape. Exercise a sky sphere and a hidden object.
- Done when: Opening and resetting the map consistently show the intended subject with usable
  clipping, exposure and navigation speed. The user can still frame the entire map and switch to an
  authored camera.
- Related: app.scope.model.031, app.scope.model.039.

### app.scope.model.050 — Preserve authored scene state beyond camera tracks

- Tags: #feature #conformance #3d
- Evidence: the Sakura Street 5.8 editor map has a 720-second Level Sequence. Prism imports its
  ten keyed light channels, including lamps saved with zero intensity. At 270 seconds the sun
  reaches zero, the moon reaches 0.6 lux, and the seven lamps reach 500 lumens each. The editor
  actor/component locators retain numbered object identities. The sun also follows its authored
  rotation, verified against the source editor direction at five source times including both ends of its
  revolution. The SkyLight track drives the native scene environment, reaching 1.65 in the
  afternoon and 0.50 at midnight. Marked directional lights now drive the visible Prism
  atmosphere without recooking the ambient panorama. At the same capture pose, the mean blue
  channel of an unobstructed midnight sky patch fell from 215 to 179, versus 97 in the source editor.
  Sakura's scalar `NightGlow` and vector `KeyDirection` collection curves drive 99 parameters
  of imported Swag shaders, including windows and lamp glass. Three map material approximations
  remain.
  [Sequence reader](../apps/modules/swagscope/src/viewers/model/unreal/sequence.swg)
- Evidence: float tracks can also preserve unweighted cubic Hermite keys. The reader converts
  tangents from value per source tick to value per second. A tested curve reaches its analytic
  midpoint and holds its final value through the playback end.
- Next: Match atmospheric scattering, clouds and recaptured indirect lighting. Exercise section
  blends, mixed interpolation, weighted tangents, cubic transforms, a nested time range,
  spawnables, visibility, playback settings, legacy bindings and a streamed level with external
  actors. Include an absent object binding and a runtime event.
- Done when: At fixed times, the same actors, lights, material values and layer selections appear
  in Scope and native Prism. Unsupported runtime events are reported without running arbitrary
  scripts.
- Related: app.scope.model.023, app.scope.model.031, app.scope.model.033.

### app.scope.model.051 — Match source mesh build settings and section attributes

- Tags: #feature #conformance #3d
- Next: Compare MeshDescription, RawMesh and fallback representations of one asset with hard edges,
  build scale, negative determinant, UV seams, vertex colors, nondefault lightmap UVs and
  per-component material overrides. Include a degenerate section and a packed level actor.
- Done when: Transformed bounds, triangle winding, tangent signs, recomputed normals, UV channels,
  vertex paint, slot identity, section visibility and shadow flags match reference probes before
  and after cooking. Substitution does not change another placement of the mesh.
- Related: app.scope.model.021, app.scope.model.024, app.scope.model.026.

### app.scope.model.052 — Translate dynamic showcase lighting intent into Prism settings

- Tags: #design #conformance #rendering #3d
- Evidence: the published 5.3 Sponza map has a real-time skylight and a directional light
  with indirect intensity 4. Its unbound post-process volume stores manual exposure with a
  10.5 EV bias and requests the engine texture `/Engine/MapTemplates/lut/LUT_Afternoon`.
  The published project does not include that engine asset.
  Scope loads the selected unbound grading texture through the ordinary content mounts and
  converts a horizontal LUT strip to Prism’s display-referred color cube. The import report
  names the LUT when its package or layout is unavailable. The map uses the engine’s default
  film slope, toe and shoulder. Scope now carries those values and the supported unbound
  overrides into Prism’s log film response. Compare the remaining AP1 gamut processing,
  custom clips and the blending of bounded color grading against explicit source controls.
  City of Light's serialized HDRIBackdrop uses a 4,096 × 2,048 BGRE8 source panorama that
  Scope decodes as linear floating-point radiance and hands to Prism as its sky. Compare
  remaining dome projection, ground and local lighting behavior with the reference capture.
- Next: Capture one indirect interior and a backlit forest with direct light, sky, dynamic GI,
  contact and virtual shadows, reflections, atmosphere, volumetric fog and color grading isolated.
  Map project defaults, per-actor flags, volume overrides and lighting channels to Prism controls.
- Done when: A matched camera and exposure comparison attributes each visible difference to missing
  data, translation or renderer capability. Document Prism equivalents and explicit fallbacks for
  Dynamic global illumination, virtual shadows and unsupported volume effects. No baked contribution is counted twice.
- Related: app.scope.model.029, app.scope.model.030, std.prism.validation.037.

### app.scope.model.053 — Show the statistics of a scene

- Tags: #design #ux #3d
- Evidence: `prism.scene.stats` counts the nodes, meshes, triangles, materials, textures, lights, decals
  and cameras of a scene, and `prism.scene.node.list` and `prism.scene.light.list` list two of these
  families with their values. Only a command reads them: the status bar shows the triangles alone.
- Next: Choose where the result is shown. The first idea is a panel opened from the Lens or from the
  triangle count of the status bar, with a total per family and, on a click, the list of its items.
  The HUD keeps the frame times and the warnings.
- Done when: The viewer shows the totals and the details of every family that a command lists, and both
  read the same operation.
- Related: app.scope.model.003.

### app.scope.model.054 — Cover the editor import rules that have no test

- Tags: #test #3d
- Evidence: these rules were checked on DerelictCorridor against captures of the source editor, and no test holds them:
  translucent materials cast no shadow, barn doors and temperature of a rectangle light, fog density and
  height falloff, ocean placement, mesh paint and its UV set, and the tangents of a material shader.
- Related gap: a decal fades near the ends of its box in Prism (beyond 0.75 of its depth), which the source editor does not do
  for a decal that fades where its surface turns away.
- Next: add one small package fixture by rule to the `unreal*` tests of the model viewer.
- Done when: breaking any of these rules fails a functional test.

### app.scope.model.055 — Run a render setting typed with its arguments in the Lens

- Tags: #bug #test #3d
- Evidence: in `tests/cases/functional/viewers/model/viewer.swg` (tag `integration.renderer.vulkan`), the
  test of the renderer option commands fails on Linux with lavapipe. After
  `window.lens.open(">prism.view.render.set render.globalIllumination.enabled: false")`, and also with
  `quality: Low`, `chosenEntry()` is null and `runChosen` changes nothing. The same command line without
  arguments has a chosen entry, and the same call through `runMcpCommand` applies the setting.
- Next: find whether the Lens or the test is wrong, from how `Gui.Lens.ArgumentResolution` reads the line.
- Done when: the test passes.

### app.scope.model.056 — Keep the Vulkan tests of the viewer independent of the load of the machine

- Tags: #test #flaky
- Evidence: on Linux with lavapipe and other builds running on four cores, 2027-01-02, two tests of
  `viewers/model/viewer.swg` each failed once: the reading line was not yet visible right after the model opened,
  and "the avocado to show its textured materials" passed its 60 seconds. Both passed in the other runs.
- Next: wait for the reading line and measure how long the avocado needs on a loaded machine.
- Done when: the file passes repeatedly with the four cores busy.
