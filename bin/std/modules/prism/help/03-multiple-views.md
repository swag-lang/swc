# Render several views of one scene

Upload a scene once with [[Prism.Renderer.upload]] and extract one [[Prism.RenderWorld]].
Create a handle with [[Prism.Renderer.createView]] for each logical camera. The handle
keeps the view's temporal effects, dynamic resolution and mesh LOD transitions across
frames. Call [[Prism.Renderer.resetView]] after a camera cut and [[Prism.Renderer.destroyView]]
when the camera is retired.

Views use the renderer's shared render graph and reuse compatible intermediate targets. Each
view keeps the history textures it reads in later frames. Screen composition is a render graph
pass that reads the sampled view outputs before writing the display.

## Split a display

Create one sampled [[Prism.TargetHandle]] per camera at the size of its part of the display.
Pass the cameras, targets and render settings to [[Prism.Renderer.renderViews]]. Place the
outputs into a display target with [[Prism.Renderer.composeViews]]. The coordinates start
at the top left and are measured in pixels.

```swag
let gpu: Prism.IDevice = device
let left = try gpu.createTarget({width: 640, height: 720, sampled: true})
defer gpu.destroyTarget(left)
let right = try gpu.createTarget({width: 640, height: 720, sampled: true})
defer gpu.destroyTarget(right)

let leftView = renderer.createView()
defer renderer.destroyView(leftView)
let rightView = renderer.createView()
defer renderer.destroyView(rightView)

let layout: [2] Prism.ViewComposition = [
    {source: left, region: {0, 0, 640, 720}},
    {source: right, region: {640, 0, 640, 720}},
]

var leftSettings: Prism.RenderSettings
var rightSettings: Prism.RenderSettings
rightSettings.neutralLighting = true
let views: [2] Prism.RenderView = [
    {view: leftView, target: left, camera: leftCamera, settings: leftSettings},
    {view: rightView, target: right, camera: rightCamera, settings: rightSettings},
]
try renderer.renderViews(ref world, views)
try renderer.composeViews(display, layout)
```

Keep the handles and targets across frames. Submit the current cameras and settings each
frame. Supply the views' settings to [[Prism.Renderer.upload]] when they use traced passes
so that Prism can prepare one shared traced scene.

## Use a view as a material texture

Create a sampled RGBA8 target for the camera feed. Bind that target through
[[Prism.ViewTexture]] on the receiving raster view. A monitor material can use the emissive
slot with a white emissive factor. The material uses the existing UVs and Prism decodes
the feed's sRGB color when shading it.

```swag
let monitor: [1] Prism.ViewTexture = [{material: monitorMaterial, slot: .Emissive, target: feed}]
let views: [2] Prism.RenderView = [
    {view: feedView, target: feed, camera: securityCamera, settings: feedSettings},
    {view: playerView, target: display, camera: playerCamera, settings: playerSettings, textures: monitor},
]
try renderer.renderViews(ref world, views)
```

Submit producers before views that sample them. For a feed that shows its own monitor, alternate
two targets so the producer can sample the previous frame. A sampled output is also available
to custom passes through [[Prism.CommandList.setTexture]].

## Streaming across cameras

A batch advances the shared streaming budgets once. Each camera contributes what its frustum
can see and at what screen size. The next batch uses that combined demand to prioritize mesh LODs
and texture mips. The same resident mesh can draw a fine LOD in one view and a coarse LOD in
another. Materials sample texture mips according to each view's pixel footprint. Omit an inactive
camera from the batch to drop its demand while keeping its history for later use.
