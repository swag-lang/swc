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

// Large storage growth must leave the published geometry available. It can retire a
// cancelled entrant and can admit another one once the worker's replacement is ready.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var rays: RayScene
    defer rays.release(device)
    rays.emits.resize(1)
    rays.primitives.resize(2)
    rays.spans.resize(2)
    rays.emission.resize(2)
    rays.errors.resize(2)

    var wide: GeometryStreams
    wide.vertices.resize(65_536)
    wide.vertices[0].position = {0, 0, -2}
    wide.vertices[1].position = {1, 0, -2}
    wide.vertices[2].position = {0, 1, -2}
    let indices: [3] u32 = [0, 1, 2]
    scope
    {
        var bytes: Array!{u8}
        encodeGeometry(ref bytes, {}, wide.view(indices))
        var source: Streaming.MemorySource
        source.add("wide proxy", bytes.toSlice())
        var loader  = Streaming.Loader.create({})
        let request = loader.request({source: ref source, resource: "wide proxy", size: bytes.count})
        loader.waitFor(request)
        let geometry = expect geometryOf(loader.data(request))
        rays.stage(0, geometry.view, 0, loader: ref loader, request: request)
        Swag.require(rays.staged[0].sourceClaim.isValid())
        loader.release(request)
        rays.awaitStaged()
        Swag.require(loader.stats().stagingBytes == 0)
    }
    Swag.require(expect rays.update(device))
    Swag.require(rays.vertices.capacity == wide.vertices.count)

    var small: GeometryStreams
    small.vertices.add(wide.vertices.toSlice()[until 3])
    let previous = rays.revision
    let published = rays.primitiveArray.buffer
    let first = rays.vertices[0].position
    let capacity = rays.vertices.capacity
    rays.stage(1, small.view(indices), 0)
    rays.awaitStaged()
    let budget = StreamingFrameBudget{startNs: 10_000_000, frameNs: 16_000_000}
    let started = Time.monotonicTicks()
    Swag.require(not expect rays.update(device, asyncTransfer: true, budget: budget))
    let scheduleMicros = cast(f64, Time.monotonicTicks() - started) * 1_000_000 / cast(f64, Time.monotonicFrequency())
    Console.printf("Scheduled a % byte traced vertex growth in % us\n", capacity * #sizeof(TracedVertex), scheduleMicros)
    Swag.require(rays.hasProxyGrowth() and not rays.pendingUpload and not rays.proxyTransfer)
    Swag.require(rays.revision == previous and rays.primitiveArray.buffer == published and rays.vertices[0].position == first)

    rays.withdraw(1)
    Threading.waitUntil("retire an unused traced storage growth", func|ref rays, device|()->bool
    {
        Swag.require(not expect rays.update(device, asyncTransfer: true))
        return not rays.hasProxyGrowth()
    })
    Swag.require(rays.vertices.capacity == capacity and rays.revision == previous and rays.primitiveArray.buffer == published)

    rays.stage(1, small.view(indices), 0)
    rays.awaitStaged()
    Swag.require(not expect rays.update(device, asyncTransfer: true))
    Swag.require(rays.hasProxyGrowth() and rays.primitiveArray.buffer == published)
    Threading.waitUntil("publish traced proxy after growth", func|ref rays, device|()->bool
    {
        device.drainStreamTransfers()
        return expect rays.update(device, asyncTransfer: true)
    })
    Swag.require(not rays.hasProxyGrowth() and rays.revision == previous + 1 and rays.vertices[0].position == first)
    Swag.require(rays.vertices.count == capacity + 3 and rays.vertices.capacity >= capacity * 2)
    Swag.require(rays.entered.count == 1 and rays.entered[0] == 1 and rays.primitives[0].triangleCount == 1)

    rays.stage(0, wide.view(indices), 0)
    rays.awaitStaged()
    Swag.require(not expect rays.update(device, asyncTransfer: true))
    Swag.require(rays.hasProxyGrowth())
    rays.release(device)
    Swag.require(not rays.hasProxyGrowth())
    Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
}

// While a large compaction copies live geometry, queries still use the published layout.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var rays: RayScene
    defer rays.release(device)
    rays.emits.resize(1)
    rays.primitives.resize(2)
    rays.spans.resize(2)
    rays.emission.resize(2)
    rays.errors.resize(2)
    rays.tlasNodes.add({})

    var wide: GeometryStreams
    wide.vertices.resize(65_536)
    wide.vertices[0].position = {0, 0, -2}
    wide.vertices[1].position = {1, 0, -2}
    wide.vertices[2].position = {0, 1, -2}
    var small: GeometryStreams
    small.vertices.add(wide.vertices.toSlice()[until 3])
    let indices: [3] u32 = [0, 1, 2]
    rays.stage(0, wide.view(indices), 0)
    rays.awaitStaged()
    Swag.require(expect rays.update(device))

    for transition in 2
    {
        rays.stage(1, small.view(indices), 0)
        rays.awaitStaged()
        Swag.require(expect rays.update(device))
        let previous = rays.revision
        let published = rays.primitiveArray.buffer
        let started = Time.monotonicTicks()
        rays.withdraw(1)
        Swag.require(not expect rays.update(device, asyncTransfer: true))
        let elapsed = cast(f64, Time.monotonicTicks() - started) * 1_000_000 / cast(f64, Time.monotonicFrequency())
        Console.printf("Scheduled a % byte traced vertex compaction in % us\n", wide.vertices.count * #sizeof(TracedVertex), elapsed)
        Swag.require(rays.pendingUpload and not rays.compacted and not rays.proxyTransfer)
        Swag.require(rays.revision == previous and rays.primitiveArray.buffer == published)
        let focus = rays.focusGeometry()
        Swag.require(focus.vertices.count == wide.vertices.count + 3 and focus.primitive(1).triangleCount == 1)

        if transition
        {
            rays.release(device)
            Swag.require(not rays.pendingUpload and rays.vertices.isEmpty())
            break
        }

        Threading.waitUntil("publish the compacted traced geometry", func|ref rays, device|()->bool
        {
            device.drainStreamTransfers()
            return expect rays.update(device, asyncTransfer: true)
        })
        Swag.require(rays.compacted and rays.revision == previous + 1 and rays.primitiveArray.buffer != published)
        Swag.require(rays.vertices.count == wide.vertices.count and rays.focusGeometry().primitive(1).triangleCount == 0)
        let record = rays.primitives[0]
        let triangle = rays.triangles[record.firstTriangle]
        Swag.require(rays.vertices[triangle.a].position == wide.vertices[0].position)
    }

    Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
}

private impl RayScene
{
    mtd prepareFocusTestPlacements(device: IDevice, world: *const RenderWorld) fail
    {
        try .preparePlacements(device, world)
    }
}

// A large append can finish or be withdrawn while the published arrays are still readable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var rays: RayScene
    defer rays.release(device)
    rays.emits.resize(1)
    rays.primitives.resize(2)
    rays.spans.resize(2)
    rays.emission.resize(2)
    rays.errors.resize(2)

    let first: [3] Vertex = [{position: {0, 0, -2}}, {position: {1, 0, -2}}, {position: {0, 1, -2}}]
    rays.stage(0, {vertices: first, indices: [0_u32, 1, 2]}, 0)
    rays.awaitStaged()
    Swag.require(expect rays.update(device))

    const TriangleCount = 16_u32
    var wide: GeometryStreams
    wide.vertices.resize(196_608)
    var indices: Array!{u32}
    for index in TriangleCount
    {
        let start = index * 3
        let x     = cast(f32, index) * 2
        wide.vertices[start].position     = {x, 0, -4}
        wide.vertices[start + 1].position = {x + 1, 0, -4}
        wide.vertices[start + 2].position = {x, 1, -4}
        indices.add([start, start + 1, start + 2])
    }

    let buffer = rays.primitiveArray.buffer
    let nodes  = rays.blasNodes.count
    for attempt in 2
    {
        rays.stage(1, wide.view(indices.toSlice()), 0)
        rays.awaitStaged()
        Swag.require(not expect rays.update(device, asyncTransfer: true))
        Swag.require(not rays.pendingUpload and not rays.proxyTransfer and rays.staged.count == 1)
        Swag.require(rays.revision == 1 and rays.primitiveArray.buffer == buffer)
        Swag.require(rays.vertices.count == first.count and rays.vertices[0].position == first[0].position)
        Swag.require(rays.blasNodes.count == nodes and rays.triangles.count == 1)

        if attempt == 0
        {
            rays.withdraw(1)
            Threading.waitUntil("retire an in-flight proxy append", func|ref rays, device|()->bool
            {
                Swag.require(not expect rays.update(device, asyncTransfer: true))
                return rays.retired.isEmpty()
            })
            Swag.require(not rays.pendingUpload and rays.revision == 1 and rays.vertices.count == first.count)
        }
    }

    Threading.waitUntil("publish the appended proxy", func|ref rays, device|()->bool
    {
        device.collectStreamTransfers()
        return expect rays.update(device, asyncTransfer: true)
    })
    Swag.require(rays.revision == 2 and rays.entered.count == 1 and rays.entered[0] == 1)
    let proxy = rays.primitives[1]
    Swag.require(rays.vertices.count == first.count + wide.vertices.count and rays.vertices[0].position == first[0].position)
    Swag.require(proxy.root == nodes and proxy.firstTriangle == 1 and proxy.triangleCount == TriangleCount)
    Swag.require(rays.blasNodes[proxy.root].first == proxy.root + 1)
    for triangle in rays.triangles.toSlice()[1 until]
    {
        Swag.require(triangle.a == first.count + triangle.original * 3 and triangle.c == triangle.a + 2)
    }

    let gpu: IDevice = device
    let vertices  = readFloats(gpu, rays.vertexArray.data.buffer, 0, rays.vertices.count * #sizeof(TracedVertex) / #sizeof(f32))
    let hierarchy = readFloats(gpu, rays.blasNodeArray.buffer, 0, rays.blasNodes.count * #sizeof(Gpu.BvhNode) / #sizeof(f32))
    let triangles = readFloats(gpu, rays.triangleArray.buffer, 0, rays.triangles.count * #sizeof(TracedTriangle) / #sizeof(f32))
    Swag.require(not Memory.compare(vertices.storage(), rays.vertices.storage(), vertices.count * #sizeof(f32)))
    Swag.require(not Memory.compare(hierarchy.storage(), rays.blasNodes.storage(), hierarchy.count * #sizeof(f32)))
    Swag.require(not Memory.compare(triangles.storage(), rays.triangles.storage(), triangles.count * #sizeof(f32)))
    Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
}
