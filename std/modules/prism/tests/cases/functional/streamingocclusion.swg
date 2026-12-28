#global private

using Core, Core.Math

// Camera translation needs evidence in the guard tiles and enough depth for the parallax bound.
#test
{
    var device:    RecordingDevice
    let gpu:       IDevice = ref device
    var world:     RenderWorld
    let camera = OrbitCamera{distance: 4, sceneRadius: 20}
    let view   = camera.viewMatrix()
    let lens   = camera.projectionMatrix(1)
    let layout = StreamingDepthLayout.of(64, 64)
    let box    = WorldBox{{}, {0.1, 0.1, 0.1}}
    var occlusion: StreamingOcclusion
    occlusion.snapshot = {layout, camera, view, view.multiplied(lens),
                          {lens.m[0, 0], lens.m[1, 1]}, world.changeOrigin, world.depthRevision, 0, 1, false, {}}
    occlusion.depths.resize(layout.columns * layout.rows)
    for ref depth in occlusion.depths
    {
        deref depth = {0.92, 0.98}
    }

    let frame = CameraFrame{width: layout.width, height: layout.height}
    occlusion.poll(gpu, ref world, ref frame, camera)
    Swag.require(occlusion.usable and occlusion.occludes(box))

    var moved = camera
    moved.target.x = 0.04
    occlusion.poll(gpu, ref world, ref frame, moved)
    Swag.require(occlusion.usable and occlusion.padding == 1 and occlusion.occludes(box))

    let guard = ref occlusion.depths[2 * layout.columns + 2]
    guard.farthest = 1
    Swag.require(not occlusion.occludes(box))
    guard.farthest = 0.98
    guard.nearest  = 0.8
    Swag.require(not occlusion.occludes(box))
}

// An unchanged host projection can reuse depth feedback across jitter, but not a lens shift.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let world: RenderWorld
    let camera = OrbitCamera{distance: 4, sceneRadius: 20}
    let project = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let layout = StreamingDepthLayout.of(64, 64)
    var frame = CameraFrame{width: 64, height: 64, explicitCamera: true, outputProjection: project, viewProjection: project}
    var occlusion: StreamingOcclusion
    occlusion.snapshot = {layout: layout, worldLog: world.changeOrigin, worldRevision: world.depthRevision,
                          serial: 1, explicitCamera: true, outputProjection: project}
    occlusion.depths.resize(layout.columns * layout.rows)
    occlusion.poll(gpu, ref world, ref frame, camera)
    Swag.require(occlusion.usable)

    frame.viewProjection = TemporalState.jittered(project, {0.01, -0.02})
    occlusion.poll(gpu, ref world, ref frame, camera)
    Swag.require(occlusion.usable)

    frame.outputProjection = TemporalState.jittered(project, {0.5, 0})
    occlusion.poll(gpu, ref world, ref frame, camera)
    Swag.require(not occlusion.usable)
}

// Joining the actual triangles covers their diagonal. An opaque draw cannot prove occlusion
// through its back face, nearer than itself, or beyond a projected edge.
#test
{
    let vertices: [4] Vertex = [
        {position: {-2, -2, 0}}, {position: {2, -2, 0}},
        {position: {2, 2, 0}}, {position: {-2, 2, 0}}]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    let surface = OccluderSurface.of({vertices: vertices, indices: indices})
    Swag.require(surface.count == 4)

    let camera  = OrbitCamera{distance: 4, sceneRadius: 20}
    let project = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let front   = Matrix4x4.createTranslation({0, 0, 1})
    let origin  = Matrix4x4.createIdentity()
    let bounds  = OccludedDrawBounds.of({{}, {0.5, 0.5, 0.5}}, origin, project)
    let proof   = surface.project(front, project, false, false)
    let padding = Vector2{0.0625, 0.0625}
    Swag.require(proof.covers(bounds, padding))
    Swag.require(not surface.project(front, project, true, false).covers(bounds, padding))
    Swag.require(not proof.covers(OccludedDrawBounds.of({{0, 0, 1}, {0.5, 0.5, 0.5}}, origin, project), padding))
    Swag.require(not proof.covers(OccludedDrawBounds.of({{2.6, 0, 0}, {0.5, 0.5, 0.5}}, origin, project), padding))
}


// Delayed demand is compared with the producing pose even after several small turns.
// A return to the same pose cannot revive a submission from before a discontinuity.
#test
{
    var culling: GpuCulling
    var frame = CameraFrame{outputWidth: 64, outputHeight: 64}
    var camera = OrbitCamera{distance: 4, sceneRadius: 20}
    culling.updateDemandView(ref frame, camera)
    let before = culling.demandView
    culling.sampledDemandView = before
    culling.measured = true

    camera.yaw = Angle.fromDegrees(8)
    culling.updateDemandView(ref frame, camera)
    let halfway = culling.demandView
    Swag.require(culling.measured)

    camera.yaw = Angle.fromDegrees(16)
    culling.updateDemandView(ref frame, camera)
    Swag.require(not culling.measured)
    Swag.require(culling.demandView.matches(ref halfway) and not culling.demandView.matches(ref before))

    frame.outputWidth = 256
    culling.updateDemandView(ref frame, camera)
    Swag.require(not culling.demandView.matches(ref halfway))

    frame.outputWidth = 64
    camera.yaw = Angle.fromDegrees(0)
    culling.updateDemandView(ref frame, camera)
    Swag.require(not culling.demandView.matches(ref before))

    let returned = culling.demandView
    culling.resetDemandView()
    Swag.require(not culling.demandView.matches(ref returned))
}
