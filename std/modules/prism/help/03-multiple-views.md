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

## Set display and simulation clocks

Take a [[Prism.RenderViewClockSample]] when the host prepares a view. Keep the last submitted
sample for each view. [[Prism.RenderViewClockSample.elapsedSince]] gives the elapsed durations
for `RenderView.timing`, including time since the last draw when a view skips ticks. For a first
draw or after a camera cut, use the current sample as the baseline.

A fixed-step host can draw twice at the same simulation time. The display clock still advances
and the simulation duration is zero. When the host catches up, the next draw receives the total
simulation time that has elapsed. Update each baseline after its own [[Prism.ViewSubmission]]
reports `.Submitted`, including submissions from a batch with a later failure.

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
to custom passes through a texture table entry, [[Prism.IDevice.createTargetDescriptor]].

## Keep the projection of a host camera

Set `explicitCamera` to a [[Prism.RenderCamera]] when the host owns the pose or projection.
For example, pair the scene camera's projection with the inverse of its node's rigid pose.
The target sets the raster size. Its dimensions do not change the supplied projection.
Give Prism the unjittered projection so its own temporal effects can manage their jitter and
previous matrices. Keep the same view handle across frames and reset it after a camera cut.

```swag
let camera = Prism.RenderCamera{view: cameraToWorld.inverted(),
    projection: authoredCamera.projectionMatrix(viewportAspect)}
let views: [1] Prism.RenderView = [{view: hostView, explicitCamera: ref camera,
                                  target: target, settings: settings}]
try renderer.renderViews(ref world, views)
```

An infinite perspective keeps its open far boundary for geometry culling and picking.
Set [[Prism.RenderCamera.effectsDistance]] to bound the work of light clusters, shadow
cascades and ocean geometry. The distance defaults to 1000 scene units and must be larger
than the near distance. An authored [[Prism.Camera]] with no far distance produces an
infinite perspective matrix.

Use the same explicit camera with [[Prism.Renderer.renderPicking]] to reconstruct picked
surfaces from the unjittered projection.

Use the hit's [[Prism.PickingHit.reference]] for a selection that can outlive the frame.
Resolve it with [[Prism.RenderWorld.resolveInstance]] before changing the instance.
A hand-off mirror keeps the source world's lifetime, so a pick can refer back to the
simulation world. An independently extracted world or a replacement of the same scene
rejects references from the previous world.

## Publish world and view inputs together

Call [[Prism.WorldHandoff.publishFrame]] after the simulation updates the world
and its views. The hand-off copies the camera, timing, particle and other view
inputs for that tick. A full hand-off queue leaves the previous publications
available to the render thread. Try the latest simulation state again when
space becomes available.

Use [[Prism.RenderWorld.setTransforms]] to apply a batch of absolute placements before
publishing the tick. The last live edit for each instance wins. Only effective changes
enter the journal shared by the hand-off and renderer.

```swag
// The simulation thread publishes its current world and views.
let queued = handoff.publishFrame(ref simulationWorld, views, simulationTick)

// The render thread updates its mirror before drawing.
if handoff.receiveFrame(ref renderWorld, ref snapshot) and snapshot.hasFrame()
{
    try renderer.renderViews(ref renderWorld, snapshot.views())
}
```

Keep a [[Prism.WorldFrameSnapshot]] with the render mirror between calls.
[[Prism.WorldFrameSnapshot.simulationTick]] identifies the state drawn or picked.
After committing an origin change, supply `originRevision` with the world and views in the
new coordinates. Both [[Prism.WorldHandoff.publishFrame]] and [[Prism.WorldHandoff.deliverFrame]]
carry the revision with the same packet as the simulation tick. Keep
[[Prism.WorldFrameSnapshot.originRevision]] with delayed results so the host can identify ones
from a previous origin.

The publisher can reuse its CPU input lists after publishing. Keep borrowed
overlay objects, GPU particle systems and device resources available for the
reader. Use [[Prism.ViewSubmission]] tickets to determine when issued GPU work
has finished reading the resources.

## Deliver the last simulation update

Use [[Prism.WorldHandoff.publish]] while the simulation is running. When the producer
is about to pause, use [[Prism.WorldHandoff.deliver]] to wait until the reader has
applied the final state. Keep the reader running on its own thread and continue
requesting frames as needed. Receiving the state leaves the reader to render and
present it through its usual frame loop.

When the host publishes paired world and view inputs, use [[Prism.WorldHandoff.deliverFrame]]
to deliver the final tick, even when both hand-off slots are occupied. Keep the world and view
inputs stable while the producer waits. The reader receives them together with
[[Prism.WorldHandoff.receiveFrame]].

A replacement render mirror requests a whole snapshot before applying further changes.
Keep the producer publishing while the reader switches mirrors. A waiting delivery resends
the final state as a whole snapshot when the replacement mirror requests it.

Detaching or closing a view cancels the wait. A standalone reader can use
[[Prism.WorldHandoff.cancelDelivery]] to do the same, then
[[Prism.WorldHandoff.resumeDelivery]] before accepting another delivery wait.

## Recover a partially submitted batch

Pass a writable slice of [[Prism.ViewSubmission]] entries to [[Prism.Renderer.renderViews]]
when the host needs to recover from backend or recording errors. Allocate one entry per request.
The renderer clears the entries before validation and fills them in view order.

A submitted entry describes a complete output. Its tickets tell the host when the device has
finished with it. A failed view can still have outstanding tickets. Wait for them before reusing
its target. A skipped view issued no draw. Later views are skipped after the first failed draw,
so a consumer in the batch never samples an incomplete producer.

On retry, keep the same view handles and submit the unfinished suffix. Completed producers can
serve as external inputs to that suffix. Advance simulation on the host's tick, outside rendering
and any retries of the same tick.

## Schedule a batch in the host's frame graph

Use [[Prism.Renderer.scheduleViews]] to draw on the host's device as part of a
[[Core.Threading.TaskGraph]]. The renderer and the caller-owned targets can be used without a
Prism window. Supply simulation or extraction jobs as predecessors, and make any job that
reads the reports depend on the returned completion node. That node marks CPU completion.
Use [[Prism.ViewSubmission.pollReady]] to check the output before handing it to the presenter.

Give successive batches an ordering edge when they use the same renderer. If they share a
report slice, read each batch's reports before the next batch starts, and keep any tickets the
host still needs. The next batch clears the slice after its predecessors finish, including when
a predecessor fails. After a failed graph run, inspect the reports before reusing the targets.

## Streaming across cameras

A batch advances the shared streaming budgets once. Each camera contributes what its frustum
can see and at what screen size. The next batch uses that combined demand to prioritize mesh LODs
and texture mips. The same resident mesh can draw a fine LOD in one view and a coarse LOD in
another. Materials sample texture mips according to each view's pixel footprint. Omit an inactive
camera from the batch to drop its demand while keeping its history for later use.

For dense static primitives imported with [[Prism.ImportOptions.deferMeshBuffers]], Prism can
cook both whole-mesh LODs and independent spatial regions. Each camera uses regional draws when
the visible regions save enough triangles. Whole-mesh LODs cover the view while the pages load
and serve broad views where a single draw costs less. The mesh budget covers both paths.
[[Prism.Renderer.meshStreamingStats]] reports regional residency and draws.

## Control a view from a tool

Bind a [[Prism.ViewCommands]] provider to the camera and view owned by the host. Register
each live view under its own target identifier in a [[Core.Commands.Catalog]]. A tool can
discover the command names with [[Core.Commands.Catalog.entries]] and pass its
arguments, each `name: value`, to [[Core.Commands.Catalog.run]].

```swag
let provider = Prism.ViewCommands{view: view, camera: ref camera,
    cameraChanged: func|view, ref camera|()->Prism.CameraChange
    {
        return {frameRequest: view.request(camera, 640, 480, {0, 0, 0, 1})}
    }}
var catalog: Core.Commands.Catalog
try provider.register(ref catalog, "main", "Main View")
try catalog.run("main", Prism.ViewCommands.Camera.name,
    ["yawDegrees: 20", "pitchDegrees: -15", "distance: 4", "x: 0", "y: 0", "z: 0"])
```

The camera callback schedules a frame. Its [[Prism.CameraChange.frameRequest]] is the
request serial once submitted. Track presentation in the host if the tool needs to know
when those pixels appear. The same target exposes the following operations.

| Command | Result |
|---|---|
| `prism.view.camera.get` | Current world-space pose in scene units and degrees. |
| `prism.view.camera.move` | Frame scheduling after applying orbit, translation, or dolly changes. |
| `prism.view.status` | Requested and completed frame serials, regional mesh draws and the latest failure. |
| `prism.view.cookStats` | Counts of shader, environment, mesh and texture preparation. |
| `prism.view.frameStats` | Last frame measured by the profiler, which can trail the current image. |
| `prism.view.pick` | Instance, world position and device depth at an output pixel. |
| `prism.view.shaderReload` | Shader files that the device watches, pipelines reloaded, and the messages of the compiler for the last save. `rescan: true` reads the files now. |
| `prism.view.virtualShadows` | Pages of the directional lights' virtual shadow maps asked for, cached, drawn, invalidated and evicted in the last completed frame. |

For picking, request editor frames with the `picking` option of [[Prism.View.request]].
Use zero-based output coordinates and supply `frame:` when the caller must match a specific
request. The result distinguishes an unavailable snapshot, an out-of-bounds pixel, and an
in-bounds pixel with no hit. A host that consumes [[Prism.View.takePickingFrame]] can supply
`samplePresentedFrame` so tools sample the snapshot that corresponds to its displayed image.

A remote host can relay the same registrations through [[Core.Mcp.listTargetCommands]]
and [[Core.Mcp.runTargetCommand]]. Remove a view from the catalog before releasing its
provider, camera, or view.
