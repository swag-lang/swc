#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// An overlay that declares one draw pass and remembers what the renderer told it.
struct ProbeOverlay
{
    declared: u32
    released: u32
    slot:     u32     // Frame slot given to the last `declare`.
    context:  OverlayContext
}

impl IRenderOverlay for ProbeOverlay
{
    mtd impl declare(_: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail
    {
        .declared += 1
        .slot     = context.frameSlot
        .context = deref context
        discard graph.addDraw("probe", me)
    }

    mtd impl release(_: IDevice)
    {
        .released += 1
    }
}

impl IOverlayRecorder for ProbeOverlay
{
    mtd impl record(commands: *CommandList)
    {
        commands.draw(6)
    }
}

// Overlays draw in the passes they declare between the forward pass and the output, into the scene color
// they keep, and a frame without overlays has no such pass.
#test
{
    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let baked = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(device.submissions.count == baked + 3)

    var probe:    ProbeOverlay
    let overlays: [1] IRenderOverlay = [ref probe]
    renderer.settings.exposure = {0.5}
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(device.submissions.count == baked + 7 and probe.declared == 1 and probe.released == 0)

    // The overlay pass resumes the scene color the forward pass drew into.
    let forward = device.submissions[baked + 4].commands
    let drawn   = device.submissions[baked + 5].commands
    Swag.require(drawn[0].kind == .BeginPass and drawn[0].keep and drawn[0].target.id == forward[0].target.id)
    Swag.require(drawn[1].kind == .Draw and drawn[1].count == 6 and drawn[2].kind == .EndPass)

    let range = camera.depthRange()
    Swag.require(probe.context.width == 16 and probe.context.height == 8 and probe.context.exposure == 0.5)
    Swag.require(probe.context.nearPlane == range.nearPlane and probe.context.farPlane == range.farPlane)
    requireVector(probe.context.eye, camera.position())
    let identity = probe.context.viewProjection.multiplied(probe.context.inverseViewProjection)
    requireMatrix(identity, Matrix4x4.createIdentity(), 0.001)

    // The second frame of the renderer takes the second of its two slots, the same in both calls.
    Swag.require(probe.context.framesInFlight == 2 and probe.context.frameIndex == 1)
    Swag.require(probe.context.frameSlot == 1 and probe.slot == 1)
}
