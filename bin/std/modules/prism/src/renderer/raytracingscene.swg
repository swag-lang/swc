#global internal

using Core, Core.Math

// One instance of the top level, as [[RayTracingScene.prepareFrame]] lists it from the instance
// records of a [[RayScene]].
struct RayPlacement
{
    transform: [12] f32     // Rows of the object to world transform, three by four.
    primitive: u32          // Primitive of the scene, whose bottom level the instance places.
}

// The acceleration structures of a [[RayScene]], on a device with ray queries: with them the
// scene is the one traced scene of the renderer, which the path tracer, the emissive lighting and
// the probe volume all trace through `shaders/raytrace.glsl`.
//
// The bottom levels are built once per upload, one per primitive of the scene, from a copy of its
// vertex positions and of its triangle records in record order: the primitive index of a hit,
// added to the first record of its primitive, is the record the software walk would find. A
// masked primitive is not opaque, so that its candidates are tested against their alpha. The top
// level holds one instance per instance record of the frame, in the order of the records, with
// the record as its custom index. It is rebuilt, for fast builds, whenever the scene prepares a
// frame, since instances come and go. [[RayScene.useStructures]] then names it in the frame
// constants, and `traceClosest` and `traceAny` trace it instead of walking the hierarchies.
//
// Facing is not read from the structures: `traceSurface` finds it from the triangle, so a
// mirrored instance needs no flag. Skinned and morphed instances are traced in their rest pose,
// as the hierarchies trace them.
#[Swag.NoCopy]
struct RayTracingScene
{
    positions:      BufferHandle                           // Positions of every vertex of the scene, three floats each.
    indices:        BufferHandle                           // Three vertex indices per triangle record, in record order.
    bottoms:        Array!{AccelerationStructureHandle}    // One per primitive, invalid for a primitive without triangles.
    pending:        bool                                   // Whether the bottom levels still need their build.
    placements:     Array!{RayPlacement}                   // Instances of the top level of the frame.
    instanceBuffer: BufferHandle                           // An AccelerationInstance per placement.
    top:            AccelerationStructureHandle
    topEntry:       Descriptor                             // The top level in the acceleration structure table.
    capacity:       u32                                    // Instances the top level and its buffer hold.
    rebuild:        bool                                   // Whether the next frame builds the top level.
    bottomsPass:    RayTracingScenePass
    topPass:        RayTracingScenePass
}

// Records the builds of a [[RayTracingScene]]: its bottom levels, or its top level.
struct RayTracingScenePass
{
    scene:   maybe *RayTracingScene     // Set by RayTracingScene.declare.
    bottoms: bool
}

impl IRenderPass for RayTracingScenePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let scene = unwrap .scene
        if .bottoms
        {
            for bottom in scene.bottoms where bottom.isValid()
            {
                commands.buildAccelerationStructure(bottom)
            }
        }
        else
        {
            commands.buildAccelerationStructure(scene.top, cast(u32, scene.placements.count))
        }
    }
}

impl RayTracingScene
{
    // Reports whether `device` traces acceleration structures with ray queries.
    func isSupported(device: IDevice)->bool => device.features().rayQuery

    mtd opDrop()
    {
        Swag.assert(not .positions.isValid() and not .top.isValid(), "release the ray tracing scene before dropping it")
    }

    // Reports whether the bottom levels exist.
    mtd const isBuilt()->bool => .positions.isValid()

    // Returns the table entry of the top level of the frame, zero when the frame places nothing.
    mtd const frameTop()->u32 => .placements.count and .topEntry.isValid() ? .topEntry.index : 0

    // Destroys every structure and buffer.
    mtd release(device: IDevice)
    {
        for bottom in .bottoms where bottom.isValid()
        {
            device.destroyAccelerationStructure(bottom)
        }

        .bottoms.clear()
        .releaseTop(device)
        device.destroyBuffer(.positions)
        device.destroyBuffer(.indices)
        .positions = {}
        .indices   = {}
        .pending   = false
        .placements.clear()
    }

    // Creates the bottom levels of the primitives of `scene`, which the next frame builds.
    mtd build(device: IDevice, scene: *const RayScene) fail
    {
        .release(device)
        defer #fail .release(device)

        var positions: Array!{f32}
        positions.reserve(scene.vertices.count * 3)
        for vertex in scene.vertices
        {
            positions.add([vertex.position.x, vertex.position.y, vertex.position.z])
        }

        var indices: Array!{u32}
        indices.reserve(scene.triangles.count * 3)
        for triangle in scene.triangles
        {
            indices.add([triangle.a, triangle.b, triangle.c])
        }

        let positionBytes = Swag.makeSlice(cast([*] const u8, positions.toSlice().buffer), positions.count * #sizeof(f32))
        let indexBytes    = Swag.makeSlice(cast([*] const u8, indices.toSlice().buffer), indices.count * #sizeof(u32))
        .positions = try device.createBuffer(BufferDesc{size: positionBytes.count, usage: .AccelerationInput}, positionBytes)
        .indices   = try device.createBuffer(BufferDesc{size: indexBytes.count, usage: .AccelerationInput}, indexBytes)

        for primitive in scene.primitives
        {
            if not primitive.triangleCount
            {
                .bottoms.add({})
                continue
            }

            let masked = primitive.material < scene.materials.count and (scene.materials[primitive.material].flags & RayScene.MaskedFlag) != 0
            let geometries: [1] AccelerationGeometry = [{vertexBuffer: .positions,
                                                         vertexCount: cast(u32, scene.vertices.count),
                                                         indexBuffer: .indices,
                                                         indexOffset: cast(u64, primitive.firstTriangle) * 12,
                                                         indexCount: primitive.triangleCount * 3,
                                                         opaque: not masked}]
            .bottoms.add(try device.createAccelerationStructure({level: .Bottom, geometries: geometries}))
        }

        .pending = true
    }

    // Lists the instances of the top level from the instance records of `scene`, prepared for the
    // frame, and writes them to the device, growing the top level when it is too small. The frame
    // then builds the top level.
    mtd prepareFrame(device: IDevice, scene: *const RayScene) fail
    {
        Swag.assert(.isBuilt(), "build the ray tracing scene before preparing a frame")
        .placements.clear()
        .rebuild = false

        // A primitive without triangles is placed by an instance that hits nothing: a mask of
        // zero, over the bottom level of any other primitive.
        var anyBottom: AccelerationStructureHandle
        for bottom in .bottoms where bottom.isValid()
        {
            anyBottom = bottom
            break
        }

        if not scene.instances.count or not anyBottom.isValid()
        {
            return
        }

        for instance in scene.ordered
        {
            var placement = RayPlacement{primitive: instance.primitive}
            for row in 3
            {
                let r = instance.toWorld[row]
                placement.transform[row * 4]     = r.x
                placement.transform[row * 4 + 1] = r.y
                placement.transform[row * 4 + 2] = r.z
                placement.transform[row * 4 + 3] = r.w
            }

            .placements.add(placement)
        }

        let count = cast(u32, .placements.count)
        if count > .capacity
        {
            .releaseTop(device)
            var capacity = 64_u32
            while capacity < count
            {
                capacity *= 2
            }

            .instanceBuffer = try device.createBuffer(BufferDesc{size: cast(u64, capacity) * #sizeof(AccelerationInstance), usage: .AccelerationInput}, [])
            .top            = try device.createAccelerationStructure({level: .Top, instanceBuffer: .instanceBuffer, maxInstances: capacity, preferFastBuild: true})
            .topEntry       = try device.createAccelerationStructureDescriptor(.top)
            .capacity       = capacity
        }

        var placed: Array!{AccelerationInstance}
        placed.reserve(.placements.count)
        for placement, index in .placements
        {
            let bottom = .bottoms[placement.primitive]
            let mask   = bottom.isValid() ? 0xFF_u32 : 0
            var instance: AccelerationInstance
            instance.transform       = placement.transform
            instance.customIndexMask = cast(u32, index) | (mask << 24)
            instance.structure       = device.accelerationStructureAddress(bottom.isValid() ? bottom : anyBottom)
            placed.add(instance)
        }

        try device.writeBuffer(.instanceBuffer, 0, Swag.makeSlice(cast([*] const u8, placed.toSlice().buffer), placed.count * #sizeof(AccelerationInstance)))
        .rebuild = true
    }

    // Adds to `graph` the passes that build the bottom levels not built yet and, when a frame was
    // prepared since the last build, the top level, and their recorders to `recorders`. Returns
    // the top level when the graph builds it, for the passes that trace it, invalid otherwise.
    mtd declare(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
    {
        var bottoms: Array!{GraphResource}
        if .pending
        {
            let pass      = graph.addPass("ray scene bottoms", .Compute)
            let positions = graph.importBuffer("ray positions", .positions)
            let indices   = graph.importBuffer("ray indices", .indices)
            graph.use(pass, positions, .AccelerationInput)
            graph.use(pass, indices, .AccelerationInput)
            for bottom in .bottoms where bottom.isValid()
            {
                bottoms.add(graph.importAccelerationStructure("bottom level", bottom))
                graph.write(pass, bottoms[bottoms.count - 1])
            }

            .bottomsPass = RayTracingScenePass{scene: me, bottoms: true}
            recorders.add(ref .bottomsPass)
            .pending = false
        }

        if not .rebuild
        {
            return {}
        }

        let top       = graph.importAccelerationStructure("top level", .top)
        let instances = graph.importBuffer("ray instances", .instanceBuffer)
        let pass      = graph.addPass("ray scene top", .Compute)
        for bottom in bottoms
        {
            graph.read(pass, bottom)
        }

        graph.use(pass, instances, .AccelerationInput)
        graph.write(pass, top)
        .topPass = RayTracingScenePass{scene: me, bottoms: false}
        recorders.add(ref .topPass)
        .rebuild = false
        return top
    }

    // Destroys the top level and the buffer of its instances.
    mtd releaseTop(device: IDevice)
    {
        if .topEntry.isValid()
        {
            device.destroyDescriptor(.topEntry)
        }

        if .top.isValid()
        {
            device.destroyAccelerationStructure(.top)
        }

        device.destroyBuffer(.instanceBuffer)
        .top            = {}
        .topEntry       = {}
        .instanceBuffer = {}
        .capacity       = 0
        .rebuild        = false
    }
}
