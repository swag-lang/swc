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
[[Prism.ViewTexture]] on the receiving view. A monitor material can use the emissive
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

## Control a view from a tool

Bind a [[Prism.ViewCommands]] provider to the camera and view owned by the host. Register
each live view under its own target identifier in a [[Core.Commands.Catalog]]. A tool can
discover the command names with [[Core.Commands.Catalog.entries]] and pass ordered
argument tokens to [[Core.Commands.Catalog.run]].

```swag
let provider = Prism.ViewCommands{view: view, camera: ref camera,
    cameraChanged: func|view, ref camera|()->Prism.CameraChange
    {
        return {frameRequest: view.request(camera, 640, 480, {0, 0, 0, 1})}
    }}
var catalog: Core.Commands.Catalog
try provider.register(ref catalog, "main", "Main View")
try catalog.run("main", Prism.ViewCommands.Camera.name,
    ["--yaw-degrees=20", "--pitch-degrees=-15", "--distance=4", "--x=0", "--y=0", "--z=0"])
```

The camera callback schedules a frame. Its [[Prism.CameraChange.frameRequest]] is the
request serial once submitted. Track presentation in the host if the tool needs to know
when those pixels appear. [[Prism.ViewCommands.Timings]] returns a snapshot of the last
frame measured by the profiler, which can trail the current image.

A remote host can relay the same registrations through [[Core.Mcp.listTargetCommands]]
and [[Core.Mcp.runTargetCommand]]. Remove a view from the catalog before releasing its
provider, camera, or view.
