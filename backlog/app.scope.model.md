# Swag Scope 3D Model Viewer Backlog

Swag Scope shows glTF and Wavefront OBJ scenes in a model viewer under
`bin/apps/modules/swagscope/src/viewers/model/`; STL and PLY files still open only as text or
binary. Import, the scene model, and rendering belong to the `std/prism` module in
[std.prism.md](std.prism.md); the viewer owns navigation, inspection, and presentation. Like every
Scope surface it follows the Silence charter: nothing on screen but the model, every command in
the lens.

The first slice, a simple glTF scene opened and shown through `prism`, works on Linux;
app.scope.model.001 tracks its validation on Windows, and later entries build on it.

### app.scope.model.001 — Validate the glTF model viewer on Windows

- Evidence: the `model` viewer plugin (`swagscope/src/viewers/model/viewer.swg`) imports `.gltf`
  and `.glb` files in the background, renders them with `Prism.View` on a worker thread at the
  display density, frames the scene with an orbit camera that turns on a left drag and dollies on
  the wheel, and reports node, mesh and triangle counts in localized strings.
  `tests/cases/functional/viewers/model/viewer.swg` (tag `integration.renderer.vulkan`) checks the
  counts and rendered pixels of the Scope scene fixture, and the located failure of a malformed
  file. `tests/cases/integration/viewers/model/prismscenes.swg` opens 30 complete Prism glTF
  fixtures through the same viewer, including the authored camera of Crytek Sponza, and checks
  that a rendered image reaches the viewport. It also checks two distinct malformed glTF files.
- Next: keep validating the windowed Vulkan presentation and file opening from Explorer on Windows,
  alongside the off-screen fixture suite.
- Done when: the viewer test passes on Windows and Linux, and a glTF file opened from the Explorer
  on Windows shows its scene.
- Related: std.prism.004, std.prism.006, std.prism.030

### app.scope.model.002 — Navigate the camera with pointer, keyboard, and standard views

- Evidence: the first slice only orbits around the scene bounds.
- Progress: the mouse orbits and zooms at the pointer or looks in place in first person. A
  middle drag pans. In either mode, held keys move the camera with time-based acceleration and
  braking, and Shift plus the arrow keys rotates it around the active pivot with no translation
  from earlier movement. The reading line, options and lens share the commands that choose a mode
  and restore the opening camera.
- Next: resolve the pointer against the rendered depth of animated and streamed geometry,
  add fit to selection, the six axis views and an isometric view, and perspective and
  orthographic projection.
- Done when: every movement is reachable from the keyboard and the lens, navigation never loses
  the model, and opening a file starts with its authored or fitted camera.
- Related: app.scope.model.001, app.scope.viewers.003

### app.scope.model.003 — Inspect the scene structure and statistics

- Evidence: a model viewer is used to check a file, not only to look at it, and the first slice
  exposes no node, mesh, or material facts.
- Next: add a node tree with selection synchronized to the view, and facts for the file and the
  selection: node, mesh, primitive, vertex, and triangle counts, materials, texture sizes and
  formats, bounds and units, and the glTF extensions used or ignored.
- Done when: selecting a node in the tree or the view highlights it in both, its facts can be
  copied, and the counts match the importer on every fixture.
- Related: app.scope.model.001, app.scope.viewers.006

### app.scope.model.004 — Show inspection display modes

- Evidence: shading alone hides broken normals, UV seams, and stray geometry.
- Progress: the bounds of each placed mesh and of the scene, the vertex normals as lines (one
  vertex out of every so many past 65536), the wireframe (outline and creases of each primitive)
  are drawn through `Prism.DebugDraw` (std.prism.027) as retained batches written when the scene
  shows (`viewers/model/debugviews.swg`). The first page of the options sheet links to each group
  and shows its settings.
  The groups are Light (environment background, exposure, environment rotation), Grid (grid,
  cell, major cell), Overlays (bounds, normals, wireframe, mode label, log), Performance (render
  quality, frame rate) and Animation
  when the scene has clips. Every on-off option is a `ViewSwitch` with a toggle and
  a Show/Hide lens command (G, B, N and W for the grid, bounds, normals and wireframe), the
  exposure and the environment rotation are lens commands each way. Debug Display gates all
  inspection drawings and text while remembering
  the individual switches. The frame rate is on by default. The timing line shows
  the display cadence and Prism's measured CPU work and GPU pass time. Text uses six viewport
  anchors. Each log holds five lines, positions the newest line nearest its anchor, and expires
  each line independently. Model preparation and first-frame readiness use the log. The Vulkan
  tests of the viewer run on Linux under lavapipe.
- Next: draw the views with the palette roles of the active theme instead of fixed colors, make
  the normals and wireframe follow a playing animation, build the batches on the import worker
  for very large scenes, and add unlit base color, normals as colors and a UV checker.
- Done when: each mode is a lens command, modes combine where it makes sense, and goldens cover
  them with one theme per scenario.
- Related: app.scope.model.001, std.prism.008

### app.scope.model.005 — Open STL and PLY models

- Evidence: STL and PLY are common for scans, 3D printing, and exchange and still need importers.
- Next: register Prism importers for ASCII and binary STL and PLY, including point clouds. The
  model viewer derives selectors from the registered formats.
- Done when: published STL and PLY fixtures open with correct geometry, materials where present,
  and counts in the inspector.
- Related: app.scope.model.001, app.scope.model.003, std.prism.006

### app.scope.model.006 — Qualify Explorer thumbnails for STL and PLY

- Evidence: model thumbnails use the Prism importers. STL and PLY still need registered importers.
- Next: qualify the thumbnail callback with STL and PLY fixtures as their importers land.
- Done when: STL and PLY fixtures get bounded thumbnails using the viewer's default framing,
  and malformed files fall back to their file icons.
- Related: app.scope.model.005, std.prism.008

### app.scope.model.007 — Play glTF animations

- Evidence: glTF carries node, skin, and morph target animations that a static view does not
  show.
- Progress: the viewer plays the first clip of a scene in a loop as soon as it shows, through
  `Prism.View.setAnimation`; the options sheet pauses and resumes it and picks another clip by
  name.
- Next: add a timeline with seek and loop control, and list every clip with its duration in the
  inspector.
- Done when: animated fixtures play at their authored timing, seek exactly, and the inspector
  lists every clip with its duration.
- Related: app.scope.model.001

### app.scope.model.008 — Show a reference grid under the model

- Evidence: a model floating on the background gives no sense of its scale or orientation.
- Progress: the grid of std.prism.027 starts hidden. The reading line, options sheet, lens
  and G shortcut control it while Debug Display is enabled. The options set the minor cell, on a
  1-2-5 series or Auto, which follows the scene radius, and the minor cells per major cell.
- Done when: the grid appears under every glTF fixture at a readable density, and a viewer test
  checks the toggle and the settings.
- Related: std.prism.027

### app.scope.model.009 — Light the model with a chosen environment

- Evidence: the viewer always showed the theme color behind the model and lit it with the
  default studio, with no way to judge a material under other light or exposure.
- Progress: Lighting offers a physical sky with a solar time, scene lighting with environment
  controls, and a neutral light for inspecting geometry. Daylight starts at noon. Exposure
  compensation is available in Daylight and Scene Lighting. These settings belong to the open
  model and reach the render thread through
  `Prism.View.setRenderSettings`. `Prism.View.setEnvironment` lights the view with any
  equirectangular panorama and goes back to the studio with an empty image.
- Next: offer the HDR and EXR panoramas of the folder, or a dropped one, as the environment,
  for the open view.
- Done when: a panorama chosen in the viewer lights and surrounds the model, and a viewer test
  checks the background, exposure and rotation settings.
- Related: std.prism.019

### app.scope.model.010 — Check temporal lighting in the live model viewer

- Evidence: a window capture at 2104×1548 showed trails behind the limbs of
  `rigged-figure.glb` and temporally unstable shading in Crytek Sponza. Captures below the
  High preset's pixel cap exercised a different temporal resolve and did not reveal the
  upscaler's missing depth rejection.
- Progress: the upscaler rejects reprojected depth disagreements and drops the moving
  silhouette's history when it reveals the background. The native Vulkan integration
  compares the first uncovered frame with the same view after settling.
- Review: `--orbit-preview` opens the requested scene in a separate review session and
  repeats the same path with rotation, forward, backward and lateral movement, and stops.
  The diagnostic flags select probe data or a screen-space view on that same path.
  `--window-rect` keeps paired recordings at the same physical position and dimensions.
