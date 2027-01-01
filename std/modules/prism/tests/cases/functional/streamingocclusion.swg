#global #[Swag.StrictSafety]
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

    // Alternate hidden and exposed boxes across worker batches. The next
    // measure without a depth snapshot must also reset every hidden flag.
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    world.transforms.add(Matrix4x4.createIdentity())
    world.boxes.add(box)
    world.meshes.add(0)
    world.jointCounts.add(0)
    world.weightCounts.add(0)
    world.primitiveBoxes.add(box)
    world.primitiveBoxes.add(WorldBox{{}, {5, 5, 5}})
    var draws: Array!{DrawItem}
    for number in 8193_u32
    {
        draws.add({0, number % 2})
    }

    renderer.measureDraws(ref world, draws.toSlice(), view.multiplied(lens), {0, 0, 4}, 64, 4096, ref occlusion)
    for measure, number in renderer.streamMeasures
    {
        Swag.require(measure.hidden == (number % 2 == 0) and measure.seen != measure.hidden)
    }

    renderer.measureDraws(ref world, draws.toSlice(), view.multiplied(lens), {0, 0, 4}, 64, 4096, null)
    for measure in renderer.streamMeasures
    {
        Swag.require(not measure.hidden and measure.seen)
    }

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

// Draw demand may skip eager primitives only while no depth feedback needs their bounds.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let meshes = MeshStreaming.create(null, false)
    let images = ImageStreaming.create({}, null, false)
    renderer.meshStreaming = meshes
    renderer.imageStreaming = images
    defer
    {
        renderer.meshStreaming = null
        renderer.imageStreaming = null
        MeshStreaming.close(meshes)
        ImageStreaming.close(images)
    }

    renderer.primitives.resize(3)
    renderer.primitives[2].material = 1
    meshes.byPrimitive.add([MeshStreaming.NotStreamed, 0, MeshStreaming.NotStreamed])
    meshes.meshes.resize(1)
    images.texelScales.resize(3)
    images.useFirst.add([0, 0, 1])
    images.uses.resize(1)

    var world: RenderWorld
    let box = WorldBox{{}, {0.1, 0.1, 0.1}}
    world.transforms.add(Matrix4x4.createIdentity())
    world.boxes.add(box)
    world.meshes.add(0)
    world.jointCounts.add(0)
    world.weightCounts.add(0)
    world.primitiveBoxes.add([box, box, box])
    var draws: Array!{DrawItem}
    for number in 8193_u32
    {
        draws.add({0, number % 3})
    }

    let camera = OrbitCamera{distance: 4, sceneRadius: 20}
    let view = camera.viewMatrix()
    let lens = camera.projectionMatrix(1)
    let projection = view.multiplied(lens)
    for count in [3_u64, draws.count]
    {
        renderer.measureDraws(ref world, draws.toSlice()[0 until count], projection, {0, 0, 4}, 64, 4096, null)
        for measure, number in renderer.streamMeasures
        {
            Swag.require(not measure.hidden and measure.seen == (number % 3 != 0))
        }
    }

    let layout = StreamingDepthLayout.of(64, 64)
    var occlusion: StreamingOcclusion
    occlusion.snapshot = {layout, camera, view, projection, {lens.m[0, 0], lens.m[1, 1]}, world.changeOrigin, world.depthRevision, 0, 1, false, {}}
    occlusion.depths.resize(layout.columns * layout.rows)
    for ref depth in occlusion.depths
    {
        deref depth = {0.92, 0.98}
    }
    let gpu: IDevice = ref device
    let frame = CameraFrame{width: layout.width, height: layout.height}
    occlusion.poll(gpu, ref world, ref frame, camera)
    Swag.require(occlusion.usable and occlusion.occludes(box))
    renderer.measureDraws(ref world, draws.toSlice(), projection, {0, 0, 4}, 64, 4096, ref occlusion)
    for measure in renderer.streamMeasures
    {
        Swag.require(measure.hidden and not measure.seen)
    }

    // A skipped draw must not retain the hidden flag from the previous frame.
    renderer.measureDraws(ref world, draws.toSlice(), projection, {0, 0, 4}, 64, 4096, null)
    for measure, number in renderer.streamMeasures
    {
        Swag.require(not measure.hidden and measure.seen == (number % 3 != 0))
    }

    // When every primitive streams, the common path keeps measuring every draw.
    meshes.meshes.resize(3)
    meshes.byPrimitive[0] = 1
    meshes.byPrimitive[2] = 2
    renderer.measureDraws(ref world, draws.toSlice(), projection, {0, 0, 4}, 64, 4096, null)
    for measure in renderer.streamMeasures
    {
        Swag.require(measure.seen and not measure.hidden)
    }
}
