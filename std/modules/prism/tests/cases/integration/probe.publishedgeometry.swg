#global private

using Core, Core.Math

// Focus queries use the traced geometry even when a moving camera forces a
// new measurement during an outstanding proxy transfer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    var scene: Scene
    scene.materials.add(lambertian({1, 1, 1}))
    var walls: Array!{Primitive}
    for depth in [2_f32, 5_f32, 9_f32]
    {
        var wall = primitiveOf(0)
        addQuad(ref wall, {-10, -10, -depth}, {20, 0, 0}, {0, 20, 0})
        walls.add(#move wall)
    }

    placeMesh(ref scene, #move walls)
    var world: RenderWorld
    world.extract(ref scene)

    var rays: RayScene
    defer rays.release(device)
    rays.materials.resize(2)
    rays.emits.resize(2)
    rays.animated.resize(2)
    rays.primitives.resize(3)
    rays.spans.resize(3)
    rays.emission.resize(3)
    rays.errors.resize(3)
    rays.deformation.resize(3)
    for wall, index in scene.meshes[0].primitives
    {
        let streams = GeometryStreams.build(wall)
        rays.stage(cast(u32, index), streams.view(wall.indices.toSlice()), 0)
    }

    rays.awaitStaged()
    Swag.require(expect rays.update(device))
    expect rays.prepareFocusTestPlacements(device, ref world)

    let perspective = Matrix4x4.createPerspective(Math.ConstF32.Pi / 4, 1, 0.1, 100)
    var volume: ProbeVolume
    volume.setLayout({})
    volume.adaptView(ref rays, perspective)
    Swag.require(Math.abs(volume.focus.center.z + 2) < 0.001)

    let depths: [4] f32 = [2, 5, 9, 2]
    for transition in 3
    {
        var gate = Sync.Event.create()
        var worker: Swag.Work
        Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
        defer
        {
            gate.signal()
            worker.wait()
            device.drainStreamTransfers()
        }

        let revision = rays.revision
        let instances = rays.instanceRevision
        let published = rays.primitiveArray.buffer
        let oldDepth = depths[transition]
        let newDepth = depths[transition + 1]
        let camera = Matrix4x4.createLookAt({}, {cast(f32, transition + 1) * 0.025, 0, -1}, {0, 1, 0})
        let projection = camera.multiplied(perspective)
        if transition < 2
        {
            rays.withdraw(cast(u32, transition))
        }
        else
        {
            let wall = ref scene.meshes[0].primitives[0]
            let streams = GeometryStreams.build(wall)
            rays.stage(0, streams.view(wall.indices.toSlice()), 0)
            rays.awaitStaged()
        }

        Swag.require(not expect rays.update(device, asyncTransfer: true))
        Swag.require(rays.pendingUpload and rays.proxyTransfer and not device.streamDone(rays.proxyTransfer))
        Swag.require(rays.compacted == (transition == 1))
        if transition == 2
        {
            rays.rebindStreamedMaterial(2, 1)
        }

        expect rays.prepareFocusTestPlacements(device, ref world)
        Swag.require(rays.primitivesChanged == (transition == 2))
        Swag.require(rays.instanceRevision == instances and rays.revision == revision and rays.primitiveArray.buffer.id == published.id)
        volume.adaptView(ref rays, projection)
        Console.printf("held transition %: focus z %, expected -%\n", transition, volume.focus.center.z, oldDepth)
        Swag.require(Math.abs(volume.focus.center.z + oldDepth) < 0.001, "focus advanced ahead of the traced geometry")

        gate.signal()
        worker.wait()
        device.drainStreamTransfers()
        Swag.require(expect rays.update(device, asyncTransfer: true))
        expect rays.prepareFocusTestPlacements(device, ref world)
        Swag.require(rays.revision == revision + 1 and rays.primitiveArray.buffer.id != published.id)
        Swag.require(not rays.primitivesChanged and rays.focusPrimitives.isEmpty() and rays.focusNodes.isEmpty())
        volume.adaptView(ref rays, projection)
        Swag.require(Math.abs(volume.focus.center.z + newDepth) < 0.001, "focus did not use the published geometry")
    }
}

private impl RayScene
{
    mtd prepareFocusTestPlacements(device: IDevice, world: *const RenderWorld) fail
    {
        try .preparePlacements(device, world)
    }
}
