# Swag Scope 3D Model Viewer Backlog

Swag Scope shows glTF scenes in a model viewer under
`bin/apps/modules/swagscope/src/viewers/model/`; OBJ, STL, and PLY files still open only as text
or binary. Import, the scene model, and rendering belong to the `std/prism` module in
[std.prism.md](std.prism.md); the viewer owns navigation, inspection, and presentation. Like every
Scope surface it follows the Silence charter: nothing on screen but the model, every command in
the lens.

The first slice, a simple glTF scene opened and shown through `prism`, works as a proof of
concept; app.scope.model.001 tracks what it still lacks, and later entries build on it.

### app.scope.model.001 — Finish the glTF model viewer

- Evidence: the `model` viewer plugin (`swagscope/src/viewers/model/viewer.swg`) opens `.gltf`
  and `.glb`, renders the scene with `Prism.View` on a worker thread, frames its bounds with an
  orbit camera that rotates on a left drag and dollies on the wheel, and shows node, mesh and
  triangle counts in its identity. `tests/cases/functional/viewers/model/viewer.swg` (tag
  `integration.renderer.opengl`) opens `tests/datas/viewer.glb` and checks the counts and the
  rendered pixels on Linux. The file is imported on the GUI thread before the view opens; the
  frame is read back and uploaded again each time (std.prism.004); the frame size ignores the
  display scale; the plugin name is not localized; the test has not run on Windows.
- Next: import on a background thread with the viewer's loading state, render at the display
  scale, localize the plugin name and the identity line, and run the viewer test on Windows.
- Done when: a large model opens without freezing the window, the image is sharp on a scaled
  display, and the viewer test passes on Windows and Linux.
- Related: std.prism.003, std.prism.004, std.prism.006

### app.scope.model.002 — Navigate the camera with pointer, keyboard, and standard views

- Evidence: the first slice only orbits around the scene bounds.
- Next: add orbit, pan, and dolly with pointer and keyboard, zoom to the pointer, fit all, fit the
  selection, the six axis views and an isometric view, perspective and orthographic projection,
  and a reset. Save the camera per file with the other viewer state.
- Done when: every movement is reachable from the keyboard and the lens, navigation never loses
  the model, and reopening a file restores its camera.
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
- Next: add wireframe over shading, unlit base color, normals as colors and as line glyphs, a UV
  checker, bounding boxes, and a ground grid with axes, rendered by `prism` and drawn with the
  palette roles of the active theme.
- Done when: each mode is a lens command, modes combine where it makes sense, and goldens cover
  them with one theme per scenario.
- Related: app.scope.model.001, std.prism.007, std.prism.008

### app.scope.model.005 — Open OBJ, STL, and PLY models

- Evidence: these formats are common for scans, 3D printing, and exchange, and they appear in
  folders next to glTF files.
- Next: register `prism` importers (`Prism.Scene.registerImporter`) for OBJ with MTL, ASCII and
  binary STL, and ASCII and binary PLY including point clouds, then add their extensions to the model viewer's
  selectors.
- Done when: published fixtures of each format open with correct geometry, materials where the
  format has them, and counts in the inspector.
- Related: app.scope.model.001, app.scope.model.003, std.prism.006

### app.scope.model.006 — Show model thumbnails in the Explorer

- Evidence: Explorer thumbnails cover images, documents, fonts, and video, but a 3D file shows a
  generic icon.
- Next: render a framed thumbnail of a model through the thumbnail service with the headless
  `prism` path, within the existing thumbnail time and memory limits.
- Done when: glTF, OBJ, STL, and PLY fixtures get thumbnails that match the viewer's default
  framing, and a malformed file falls back to the generic icon.
- Related: app.scope.model.001, std.prism.008

### app.scope.model.007 — Play glTF animations

- Evidence: glTF carries node, skin, and morph target animations that a static view does not
  show.
- Next: add a timeline with play, pause, seek, loop, and clip selection, driven by `prism`
  skinning and morph evaluation.
- Done when: animated fixtures play at their authored timing, seek exactly, and the inspector
  lists every clip with its duration.
- Related: app.scope.model.001, std.prism.007
