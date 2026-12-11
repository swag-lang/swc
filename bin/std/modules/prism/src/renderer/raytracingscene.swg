#global internal

using Core, Core.Math

// What the ray tracing scene keeps of one primitive the renderer uploaded.
struct RayPrimitive
{
    traced:       bool                            // Whether rays see it: transparent materials let them through.
    opaque:       bool                            // Whether its hits are final without reading its alpha.
    material:     u32                             // Record in the material table.
    vertices:     Descriptor                      // Its vertex buffer in the buffer table.
    indices:      Descriptor                      // Its index buffer in the buffer table.
    vertexBuffer: BufferHandle                    // The renderer's buffers the bottom level is built from.
    indexBuffer:  BufferHandle
    bottom:       AccelerationStructureHandle     // Its bottom level, once traced.
}

// One instance of the top level: a traced primitive placed by an instance of the render world.
struct RayInstance
{
    transform: Matrix4x4     // Object to world, for row vectors.
    primitive: u32           // Index of the primitive in the renderer.
    mirrored:  bool          // Whether the transform mirrors the primitive, which flips its facing.
}

// The record of one instance of the top level that hit shading reads, two texels: see the top
// of `lighting/shaders/raytracing.glsl`. The custom index of the instance names it.
struct RayInstanceRecord
{
    vertices: u32         // Index of the vertex buffer in the buffer table.
    indices:  u32         // Index of the index buffer in the buffer table.
    material: u32         // Record in the material table.
    flags:    u32
    unused:   [4] u32
}

#assert(#sizeof(RayInstanceRecord) == 32)

// The simplified material hit shading reads, four texels: see `lighting/shaders/raytracing.glsl`.
struct RayMaterialRecord
{
    baseColor:        Vector4     // Linear base color and opacity.
    emissive:         Vector3     // Emitted radiance, the strength applied.
    alphaCutoff:      f32
    metallic:         f32
    roughness:        f32
    emissiveSampler:  u32         // Index in the sampler table.
    unused:           u32
    baseColorTexture: u32         // Index in the texture table, zero for none.
    baseColorSampler: u32
    emissiveTexture:  u32
    flags:            u32         // RayMaterialRecord.Masked and its siblings.
}

#assert(#sizeof(RayMaterialRecord) == 64)

impl RayMaterialRecord
{
    const Masked      = 1_u32     // Its alpha decides whether a ray passes.
    const Blend       = 2_u32     // Rays pass through it.
    const DoubleSided = 4_u32     // Both faces are front faces.
    const Unlit       = 8_u32     // It shows its base color whatever the light.

    // Returns the record of `material`, whose base color and emissive maps are the given table
    // entries, zero for none. Only the first texture coordinates are read, without transform.
    func from(material: Material, baseColorTexture, baseColorSampler, emissiveTexture, emissiveSampler: u32)->RayMaterialRecord
    {
        var result: #returntype
        with material
        {
            result.baseColor   = .baseColor
            result.emissive    = .emissive * .emissiveStrength
            result.alphaCutoff = .alphaMode == .Mask ? .alphaCutoff : 0
            result.metallic    = .metallic
            result.roughness   = .roughness
            result.flags       = (.alphaMode == .Mask ? Masked : 0) |
                                 (.alphaMode == .Blend ? Blend : 0) |
                                 (.doubleSided ? DoubleSided : 0) |
                                 (.unlit ? Unlit : 0)
        }

        result.baseColorTexture = baseColorTexture
        result.baseColorSampler = baseColorSampler
        result.emissiveTexture  = emissiveTexture
        result.emissiveSampler  = emissiveSampler
        return result
    }
}

// The scene that rays are traced against: a bottom level acceleration structure per primitive
// the renderer uploaded, and a top level built each frame from the instances of a render world,
// with the tables hit shading reads.
//
// The renderer lists the record of each material at upload, then, the first time a frame traces,
// adds each primitive with [[RayTracingScene.addPrimitive]], gives the materials their maps with
// [[RayTracingScene.setMaterialMaps]] and calls [[RayTracingScene.uploadMaterials]]. Each frame,
// [[RayTracingScene.prepareFrame]] gathers the instances of the world and writes the instance
// buffer and the records, and [[RayTracingScene.declare]] adds the passes that build the bottom
// levels not built yet and the top level to the frame graph. The top level is rebuilt each frame,
// for fast builds: instances come and go, and a refit would not follow them.
//
// Its bookkeeping is plain data: [[RayTracingScene.gather]] lists the instances of the top level
// and their records from a world, in slot order, one per traced primitive of each live instance.
// A primitive of a transparent material is not traced, so indirect light passes through glass; a
// masked one is traced without the opaque flag, so rays read its alpha. Deformed instances are
// traced in their rest pose. Passes that trace rays (probe updates, path tracing) read the top
// level and the tables through descriptors.
#[Swag.NoCopy]
struct RayTracingScene
{
    primitives: Array!{RayPrimitive}           // One per primitive of the renderer.
    materials:  Array!{RayMaterialRecord}      // One per material of the renderer.
    instances:  Array!{RayInstance}            // Instances of the top level of the frame.
    records:    Array!{RayInstanceRecord}      // Record of each instance, indexed like `instances`.

    // Device part.
    textures:       Array!{RayTextureEntry}         // Table entries of the textures and samplers materials read.
    pending:        Array!{u32}                     // Primitives whose bottom level the next frame builds.
    materialBuffer: BufferHandle                    // The material table.
    materialEntry:  Descriptor
    recordBuffer:   BufferHandle                    // The instance records of the frame.
    recordEntry:    Descriptor
    instanceBuffer: BufferHandle                    // The AccelerationInstance of each instance of the frame.
    top:            AccelerationStructureHandle
    topEntry:       Descriptor
    capacity:       u32                             // Instances the top level and its buffers hold.
    bottomsPass:    RayTracingScenePass
    topPass:        RayTracingScenePass
}

// A texture or a sampler of the renderer and its entry in the table.
struct RayTextureEntry
{
    texture: TextureHandle
    sampler: SamplerHandle
    entry:   Descriptor
}

// Records the builds of a [[RayTracingScene]]: the pending bottom levels, or the top level.
struct RayTracingScenePass
{
    scene:   maybe *RayTracingScene
    bottoms: bool
}

impl IRenderPass for RayTracingScenePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList)
    {
        let scene = unwrap .scene
        if .bottoms
        {
            for primitive in scene.pending
            {
                commands.buildAccelerationStructure(scene.primitives[primitive].bottom)
            }
        }
        else
        {
            commands.buildAccelerationStructure(scene.top, cast(u32, scene.instances.count))
        }
    }
}

impl RayTracingScene
{
    // Lists the instances of the top level of `world`, with their records.
    //
    // Instances placing a mesh whose primitives the scene does not know are skipped.
    mtd gather(world: *const RenderWorld)
    {
        .instances.clear()
        .records.clear()
        for slot in world.slotCount()
        {
            let mesh = world.meshes[slot]
            if mesh == NoMesh or mesh + 1 >= world.meshFirst.count
            {
                continue
            }

            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1]
            {
                if primitive >= .primitives.count or not .primitives[primitive].traced
                {
                    continue
                }

                let traced = ref .primitives[primitive]
                .instances.add(RayInstance{world.transforms[slot], primitive, world.mirrored[slot]})
                .records.add(RayInstanceRecord{vertices: traced.vertices.index, indices: traced.indices.index, material: traced.material})
            }
        }
    }

    // Returns the bytes of the instance records of the frame.
    mtd const recordBytes()->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, .records.toSlice().buffer), .records.count * #sizeof(RayInstanceRecord))
    }

    // Returns the bytes of the material table.
    mtd const materialBytes()->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, .materials.toSlice().buffer), .materials.count * #sizeof(RayMaterialRecord))
    }

    // Device part ---------------------------------------------------------------------------------

    // Destroys every device object and forgets the primitives; the material records stay, without
    // their maps.
    mtd release(device: IDevice)
    {
        for ref primitive in .primitives
        {
            if primitive.vertices.isValid()
            {
                device.destroyDescriptor(primitive.vertices)
            }

            if primitive.indices.isValid()
            {
                device.destroyDescriptor(primitive.indices)
            }

            if primitive.bottom.isValid()
            {
                device.destroyAccelerationStructure(primitive.bottom)
            }
        }

        for entry in .textures
        {
            device.destroyDescriptor(entry.entry)
        }

        .releaseTop(device)
        if .materialEntry.isValid()
        {
            device.destroyDescriptor(.materialEntry)
        }

        device.destroyBuffer(.materialBuffer)
        .materialBuffer = {}
        .materialEntry  = {}
        for ref record in .materials
        {
            record.baseColorTexture = 0
            record.baseColorSampler = 0
            record.emissiveTexture  = 0
            record.emissiveSampler  = 0
        }

        .primitives.clear()
        .instances.clear()
        .records.clear()
        .textures.clear()
        .pending.clear()
    }

    // Reports whether the scene holds the primitives of the renderer and the material table.
    mtd const isReady()->bool => .materialBuffer.isValid()

    // Adds the next primitive of the renderer: `indexCount` indices of `indices` into
    // `vertexCount` vertices of `vertices`, forward pass vertices, both buffers created with the
    // usages `Storage` and `AccelerationInput`. An untraced primitive gets no bottom level.
    mtd addPrimitive(device: IDevice, vertices: BufferHandle, vertexCount: u32, indices: BufferHandle, indexCount: u32, material: u32, traced, opaque: bool) fail
    {
        .primitives.add(RayPrimitive{traced: traced and indexCount >= 3, opaque: opaque, material: material, vertexBuffer: vertices, indexBuffer: indices})
        let primitive = .primitives.backPtr()
        if not primitive.traced
        {
            return
        }

        primitive.vertices = try device.createBufferDescriptor(vertices, 0, 0)
        primitive.indices  = try device.createBufferDescriptor(indices, 0, 0)
        let geometries: [1] AccelerationGeometry = [{vertexBuffer: vertices,
                                                     vertexStride: cast(u32, #sizeof(Vertex)),
                                                     vertexCount: vertexCount,
                                                     indexBuffer: indices,
                                                     indexCount: indexCount - indexCount % 3,
                                                     opaque: opaque}]
        primitive.bottom = try device.createAccelerationStructure({level: .Bottom, geometries: geometries})
        .pending.add(cast(u32, .primitives.count - 1))
    }

    // Gives material `index` its base color and emissive maps: the given textures and samplers,
    // invalid for none.
    mtd setMaterialMaps(device: IDevice, index: u32, baseColor: TextureHandle, baseColorSampler: SamplerHandle, emissive: TextureHandle, emissiveSampler: SamplerHandle) fail
    {
        let record = ref .materials[index]
        record.baseColorTexture = try .textureEntry(device, baseColor)
        record.emissiveTexture  = try .textureEntry(device, emissive)
        record.baseColorSampler = record.baseColorTexture ? try .samplerEntry(device, baseColorSampler) : 0
        record.emissiveSampler  = record.emissiveTexture ? try .samplerEntry(device, emissiveSampler) : 0
    }

    // Copies the material table to the device, once every material is added.
    mtd uploadMaterials(device: IDevice) fail
    {
        let bytes = .materialBytes()
        .materialBuffer = try device.createBuffer(BufferDesc{size: Math.max(bytes.count, #sizeof(RayMaterialRecord)), usage: .Storage}, bytes)
        .materialEntry  = try device.createBufferDescriptor(.materialBuffer, 0, 0)
    }

    // Gathers the instances of `world`, and writes their records and the instances of the top
    // level to the device, growing the top level when it is too small. Returns whether the frame
    // has anything to trace.
    mtd prepareFrame(device: IDevice, world: *const RenderWorld)->bool fail
    {
        .gather(world)
        if not .instances.count
        {
            return false
        }

        let count = cast(u32, .instances.count)
        if count > .capacity
        {
            .releaseTop(device)
            var capacity = 64_u32
            while capacity < count
            {
                capacity *= 2
            }

            .instanceBuffer = try device.createBuffer(BufferDesc{size: cast(u64, capacity) * #sizeof(AccelerationInstance), usage: .AccelerationInput}, [])
            .recordBuffer   = try device.createBuffer(BufferDesc{size: cast(u64, capacity) * #sizeof(RayInstanceRecord), usage: .Storage}, [])
            .recordEntry    = try device.createBufferDescriptor(.recordBuffer, 0, 0)
            .top            = try device.createAccelerationStructure({level: .Top, instanceBuffer: .instanceBuffer, maxInstances: capacity, preferFastBuild: true})
            .topEntry       = try device.createAccelerationStructureDescriptor(.top)
            .capacity       = capacity
        }

        var placed: Array!{AccelerationInstance}
        placed.reserve(.instances.count)
        for instance, index in .instances
        {
            let bottom = device.accelerationStructureAddress(.primitives[instance.primitive].bottom)
            let flags  = instance.mirrored ? AccelerationInstanceFlags.FlipFacing : .None
            placed.add(AccelerationInstance.from(instance.transform, bottom, cast(u32, index), 0xFF, flags))
        }

        try device.writeBuffer(.instanceBuffer, 0, Swag.makeSlice(cast([*] const u8, placed.toSlice().buffer), placed.count * #sizeof(AccelerationInstance)))
        try device.writeBuffer(.recordBuffer, 0, .recordBytes())
        return true
    }

    // Adds to `graph` the passes that build the bottom levels not built yet, then the top level
    // of the frame, after [[RayTracingScene.prepareFrame]] found instances. Returns the top level,
    // which passes that trace rays read, and adds the recorders to `recorders`.
    mtd declare(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
    {
        var bottoms: Array!{GraphResource}
        if .pending.count
        {
            let pass = graph.addPass("ray scene bottoms", .Compute)
            for primitive in .pending
            {
                let traced = .primitives[primitive]
                bottoms.add(graph.importAccelerationStructure("bottom level", traced.bottom))
                graph.use(pass, graph.importBuffer("ray vertices", traced.vertexBuffer), .AccelerationInput)
                graph.use(pass, graph.importBuffer("ray indices", traced.indexBuffer), .AccelerationInput)
                graph.write(pass, bottoms[bottoms.count - 1])
            }

            .bottomsPass = RayTracingScenePass{scene: me, bottoms: true}
            recorders.add(ref .bottomsPass)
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
        return top
    }

    // Forgets the bottom levels the last frame built, once its graph has run.
    mtd endFrame()
    {
        .pending.clear()
    }

    // Destroys the top level and the buffers of the instances.
    mtd releaseTop(device: IDevice)
    {
        if .topEntry.isValid()
        {
            device.destroyDescriptor(.topEntry)
        }

        if .recordEntry.isValid()
        {
            device.destroyDescriptor(.recordEntry)
        }

        if .top.isValid()
        {
            device.destroyAccelerationStructure(.top)
        }

        device.destroyBuffer(.instanceBuffer)
        device.destroyBuffer(.recordBuffer)
        .top            = {}
        .topEntry       = {}
        .instanceBuffer = {}
        .recordBuffer   = {}
        .recordEntry    = {}
        .capacity       = 0
    }

    // Returns the table entry of `texture`, created once, zero for an invalid texture.
    mtd textureEntry(device: IDevice, texture: TextureHandle)->u32 fail
    {
        if not texture.isValid()
        {
            return 0
        }

        for entry in .textures where entry.texture.id == texture.id
        {
            return entry.entry.index
        }

        .textures.add(RayTextureEntry{texture: texture, entry: try device.createTextureDescriptor(texture)})
        return .textures.backPtr().entry.index
    }

    // Returns the table entry of `sampler`, created once.
    mtd samplerEntry(device: IDevice, sampler: SamplerHandle)->u32 fail
    {
        for entry in .textures where entry.sampler.id == sampler.id and not entry.texture.isValid()
        {
            return entry.entry.index
        }

        .textures.add(RayTextureEntry{sampler: sampler, entry: try device.createSamplerDescriptor(sampler)})
        return .textures.backPtr().entry.index
    }
}
