#global internal

using Core, Core.Math

// An array of four-float elements that a vertex shader reads by index.
//
// This is the one place that decides how such an array reaches the GPU: a storage buffer of
// device memory, named by its entry in the bindless buffer table, which the shader indexes with
// `bufferAt`. A compute pass can fill the same buffer without a change to the code that fills
// or indexes the array.
struct ElementArray
{
    buffer:         BufferHandle
    descriptor:     Descriptor     // Entry of `buffer` in the buffer table.
    count:          u64            // Elements the buffer holds.
    concurrentRead: bool           // Graphics uploads and compute can access the buffer.
}

impl ElementArray
{
    const SnapshotHeadroom = 4 * 1024 * 1024 / #sizeof(Vector4)

    // Copies `elements` to the GPU, creating the storage or growing it when it is too small.
    // A growing array can reserve extra elements within the binding range and memory budget.
    mtd write(device: IDevice, elements: [..] const Vector4, headroom = 0_u64) fail
    {
        if not elements.count
        {
            return
        }

        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        if elements.count > .count
        {
            let extra = Math.min(headroom, elements.count / 4)
            try .replace(device, elements.count + extra, bytes, minimumCapacity: elements.count)
            return
        }

        try device.writeBuffer(.buffer, 0, bytes)
    }

    // Copies `elements` to the GPU, of which the storage already holds the first `kept`: writes the
    // others in place or grows the storage, reserving room for future appends where possible.
    // Vulkan copies the preserved prefix on the GPU and stages only the new elements.
    mtd writeGrowing(device: IDevice, elements: [..] const Vector4, kept: u64) fail
    {
        if elements.count <= .count
        {
            if kept < elements.count
            {
                try .writeAt(device, kept, elements[kept until elements.count])
            }

            return
        }

        let capacity = Math.max(elements.count, .count * 2)
        if device is VulkanDevice as vulkan where kept
        {
            var replacement = ElementArray{concurrentRead: .concurrentRead}
            defer #fail replacement.release(device)
            try replacement.replace(device, capacity, [], minimumCapacity: elements.count)
            try replacement.writeAfterCopy(vulkan, .buffer, elements, kept)
            .release(device)
            deref me = replacement
            return
        }

        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        try .replace(device, capacity, bytes, minimumCapacity: elements.count)
    }

    // Appends past the published prefix when there is room. Otherwise fills a replacement,
    // taking the common prefix from the published buffer. Compaction always replaces it.
    mtd writeSnapshot(device: *VulkanDevice, published: *ElementArray, elements: [..] const Vector4, kept: u64, appendOnly: bool) fail
        where ends any Gpu.VulkanStreamBatch.copies
    {
        .concurrentRead = published.concurrentRead
        if appendOnly and elements.count <= published.count
        {
            if kept < elements.count
            {
                try published.writeAt(device, kept, elements[kept until elements.count])
            }

            return
        }

        if not kept
        {
            try .write(device, elements)
            return
        }

        let capacity = elements.count + (appendOnly ? SnapshotHeadroom : 0)
        // The prefix copy and the appended elements initialize every range this snapshot reads.
        try .replace(device, capacity, [], minimumCapacity: elements.count, streamDestination: device.capturesTransfers())
        try .writeAfterCopy(device, published.buffer, elements, kept)
    }

    // Publishes a replacement after its transfer completed, or keeps the buffer just extended.
    mtd publishSnapshot(device: IDevice, pending: *ElementArray)
    {
        if pending.buffer.isValid()
        {
            .release(device)
            deref me      = deref pending
            deref pending = {}
        }
    }

    // Creates the storage. Extra room for future appends may be dropped under memory pressure.
    // A Vulkan stream destination must receive its used ranges before publication.
    func allocate(device: IDevice, capacity: u64, bytes: [..] const u8, minimumCapacity: u64,
                  concurrentRead = false, streamDestination = false)->struct {buffer: BufferHandle, capacity: u64} fail
    {
        var desc = BufferDesc{size: capacity * #sizeof(Vector4), usage: .Storage}
        catch
        {
            return {try createStorage(device, desc, bytes, concurrentRead, streamDestination), capacity}
        } as error
        {
            if not minimumCapacity or minimumCapacity >= capacity or not (error is GpuMemoryBudgetError)
            {
                fail error
            }
        }

        desc.size = minimumCapacity * #sizeof(Vector4)
        return {try createStorage(device, desc, bytes, concurrentRead, streamDestination), minimumCapacity}
    }

    private func createStorage(device: IDevice, desc: BufferDesc, bytes: [..] const u8, concurrentRead, streamDestination: bool)->BufferHandle fail
    {
        if device is VulkanDevice as vk
        {
            if streamDestination
            {
                Swag.assert(not bytes.count)
                return try vk.createStreamDestination(desc, concurrentRead)
            }

            if concurrentRead
            {
                return try vk.createDeviceBuffer(desc, bytes, concurrentRead: true)
            }
        }

        return try device.createBuffer(desc, bytes)
    }

    // Keeps the current storage valid until the replacement and its descriptor are ready.
    mtd replace(device: IDevice, capacity: u64, bytes: [..] const u8, minimumCapacity: u64 = 0, streamDestination = false) fail
    {
        let range    = device.features().maxStorageBufferBytes
        let limit    = (range ? range : Swag.U64.Max) / #sizeof(Vector4)
        let required = minimumCapacity ? minimumCapacity : capacity
        if required > limit
        {
            fail Errors.OverflowError{Errors.mkString(Format.toString("the storage array requires % elements, exceeding the binding limit of %", required, limit))}
        }

        let {buffer: buffer, capacity: reserved} = try ElementArray.allocate(device, Math.min(capacity, limit), bytes, minimumCapacity, .concurrentRead, streamDestination)
        defer #fail device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        .release(device)
        .buffer     = buffer
        .descriptor = descriptor
        .count      = reserved
    }

    // Copies `elements` to the GPU at element `first` of the storage, which already holds them.
    mtd writeAt(device: IDevice, first: u64, elements: [..] const Vector4) fail
    {
        Swag.assert(first + elements.count <= .count, "the elements pass the end of the storage")
        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        try device.writeBuffer(.buffer, first * #sizeof(Vector4), bytes)
    }

    // Fills a replacement buffer, taking its unchanged prefix from `source`.
    mtd writeAfterCopy(device: *VulkanDevice, source: BufferHandle, elements: [..] const Vector4, kept: u64) fail
        where ends any Gpu.VulkanStreamBatch.copies
    {
        try device.copyUploadBufferPrefix(source, .buffer, kept * #sizeof(Vector4))
        if kept < elements.count
        {
            try .writeAt(device, kept, elements[kept until elements.count])
        }
    }

    // Releases the storage.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.descriptor)
        device.destroyBuffer(.buffer)
        .buffer     = {}
        .descriptor = {}
        .count      = 0
    }
}

// The records of an [[ElementArray]] that changed since it was last written, so that a change
// to a few records writes those records, not the whole array. A record is a run of elements of
// a fixed size; marks are kept as record indices and merged into runs when written.
struct DirtyRecords
{
    indices: Array!{u32}             // Records marked since the last write, in any order, maybe twice.
    whole:   bool                    // Whether every record is written, as after a change of count.
    runs:    Array!{BufferWrite}     // Ranges of the write in progress; keeps its storage.
}

impl DirtyRecords
{
    // Marks record `index` as changed.
    mtd mark(index: u64)
        where ends .indices
    {
        if not .whole
        {
            .indices.add(cast(u32, index))
        }
    }

    // Marks every record as changed.
    mtd markAll()
    {
        .whole = true
        .indices.clear()
    }

    // Reports whether no record changed.
    mtd const isClean()->bool => not .whole and .indices.isEmpty()

    // Writes the changed records of `elements`, each `stride` elements long, to `array`: every
    // run of consecutive marked records as one range, or the whole array when it was marked
    // whole or does not hold `elements` yet. Clears the marks.
    mtd write(device: IDevice, array: *ElementArray, elements: [..] const Vector4, stride: u64, headroom = 0_u64) fail
        where ends .runs
    {
        if .isClean()
        {
            return
        }

        if .whole or elements.count > array.count
        {
            try array.write(device, elements, headroom)
            .whole = false
            .indices.clear()
            return
        }

        if not Slice.isSorted(.indices.toSlice())
        {
            Slice.sort(.indices.toSlice())
        }
        .runs.clear()
        var index = 0_u64
        while index < .indices.count
        {
            // A run ends at the first record past the next one; repeated marks stay in the run.
            let first = .indices[index]
            var last  = first
            while index < .indices.count and .indices[index] <= last + 1
            {
                last  = .indices[index]
                index += 1
            }

            let start = cast(u64, first) * stride
            let count = (cast(u64, last) - first + 1) * stride
            .runs.add(BufferWrite{offset: start * #sizeof(Vector4), data: Swag.makeSlice(cast([*] const u8, elements.buffer + start), count * #sizeof(Vector4))})
        }

        defer .runs.clear()
        try device.writeBufferRanges(array.buffer, .runs.toSlice())
        .indices.clear()
    }
}

// One vertex's first set of four joints and their weights, as the deformed pipeline reads them.
struct SkinVertex
{
    joints:  Vector4     // Joint indices, as exact small integers.
    weights: Vector4     // Weights; with those of the other sets they add up to one.
}

// GPU copy of the deformation data of one primitive.
struct GpuDeformation
{
    skin:        BufferHandle     // `SkinVertex` per vertex, or none.
    influences:  ElementArray     // Joints, then weights, of each influence set past the first, set by set for each vertex.
    extraSets:   s32     // Influence sets in `influences`.
    offsets:     ElementArray     // Morph offsets, target by target, vertex by vertex.
    targetCount: s32
    layout:      Shading.S32x4     // As `Shading.DeformedPush.morphs`.
}

// What the renderer keeps to draw skinned and morphed primitives: the per-primitive data of the
// uploaded scene, and the joint matrices and morph weights of the frame and of the frame before.
//
// The render world gives some instances joint poses rather than joint matrices (see
// [[Prism.RenderWorld.setJointPoses]]). The frame upload lists them, and the palette pass, a
// compute pass of the frame before any draw, multiplies each pose in place by the inverse bind
// matrix of its joint, kept on the GPU for every skin of the uploaded scene. Without compute, the
// upload completes them on the CPU with the same function.
//
// GPU skinning reads the first four joints of a vertex as a vertex attribute, and the sets of four
// past them (`JOINTS_1` to `JOINTS_3` in glTF) from a storage array of the primitive, so that a
// vertex keeps every influence it was given.
//
// The previous frame's array is what the G-buffer pass deforms a vertex with a second time, for
// the motion of the surface; it counts only when it has the layout of the current one, so a world
// whose instances changed since shows no deformation motion for one frame.
//
// A frame writes one of three arrays: the one the frame before last wrote, or, when the frame
// before may still be drawn, the one that frame reads neither as its own nor as its previous, so
// that the upload never reaches an array a frame in flight reads. Frames drawn one after the other
// use two of them; the third is created once frames overlap. The passes of a frame read the
// arrays it captured once its upload was done ([[DeformationFrame]]).
struct DeformationResources
{
    primitives: Array!{GpuDeformation}     // Indexed like `Renderer.primitives`.
    arrays:     [3] DeformationArray       // The frame arrays, written in turn.
    current:    u32                        // Array of the last upload.
    previous:   u32 = 1                    // Array of the upload before.
    uploadSerial: u64                      // Identifies uploads independently of the array they reuse.

    // Joint poses the palette pass completes.
    inverseBinds:    ElementArray        // Inverse bind matrices of every skin of the uploaded scene, three elements each.
    bindColumns:     Array!{Vector4}     // The same on the CPU.
    skinFirst:       Array!{u32}         // First element of each skin in `bindColumns`, then their count.
    palettes:        Array!{Shading.JointPalette}     // Instances of the last upload whose joints hold poses.
    completed:       Array!{Vector4}     // The frame array with its poses completed, without compute.
    palettePipeline: PipelineHandle      // `shaders/jointpalette.swg`, when the device runs compute.
}

// One frame's joint matrices and morph weights on the GPU, and the joint poses its palette pass
// completes.
struct DeformationArray
{
    elements: ElementArray     // Every instance's joint matrices and weights.
    palettes: ElementArray     // The records of the palette pass.
    count:    u64              // Elements the last upload wrote.
    origin:   u64              // Change log of the world the last upload read.
    pending:  u32              // Records the palette pass completes after the last upload.
    serial:   u64              // Upload stored in this array.
}

// The deformation of one frame as its passes read it, captured once its upload was done, so that
// the next frame may upload its own while these passes record.
struct DeformationFrame
{
    buffer:   BufferHandle     // The joint matrices and weights of the frame.
    frame:    u32     // Buffer table entry of `buffer`.
    previous: u32     // Buffer table entry of the previous frame's array, or `frame` when its layout differs.
    shared:   u32     // Elements whose ranges `previous` also holds: those past them are new in the frame.
    palettes: u32     // Buffer table entry of the records of the palette pass.
    binds:    u32     // Buffer table entry of the inverse bind matrices.
    pending:  u32     // Records the palette pass completes in `buffer`.
}

// Completes the joint poses of the frame array in place, before the passes that draw.
struct JointPalettePass
{
    pipeline: PipelineHandle
    frame:    DeformationFrame
}

impl IRenderPass for JointPalettePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        recordPalettes(commands, .pipeline, .frame)
    }
}

// Records the palette pass of `frame` with `pipeline`; the caller places the barriers around it.
func recordPalettes(commands: *CommandList, pipeline: PipelineHandle, frame: DeformationFrame)
    where ends commands.commands
{
    if not frame.pending
    {
        return
    }

    let constants = Shading.JointPalettePush{[frame.frame, frame.binds, frame.palettes, frame.pending]}
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.dispatch(Math.min(frame.pending, DeformationResources.PaletteRowSize), (frame.pending + DeformationResources.PaletteRowSize - 1) / DeformationResources.PaletteRowSize)
}

// The parts of the deformed forward pipeline that differ from the plain one, kept alive while it
// is created.
struct DeformedPipelineDesc
{
    attributes: Array!{VertexAttribute}
}

impl DeformationResources
{
    // Vertex buffer slot of the joint influences, after the plain and extra streams.
    const SkinSlot = 2_u32

    // Source of the palette pass.
    const PaletteShaders = ShaderSources{
        compute: #run swagShader("completeJoints", "jointpalette.swg", #include("shaders/jointpalette.swg")),
        name: "jointpalette.comp"}

    // Most workgroups, one per instance, in one row of the palette pass's dispatch, as
    // `shaders/jointpalette.swg` counts them.
    const PaletteRowSize = 65535_u32

    // Returns the description of a deformed forward pipeline built from the plain one, whose
    // vertex inputs and push constants it extends; `storage` must outlive the returned
    // description. The vertex shader is the plain one with `VertexSource` inserted.
    mtd preparePipeline(desc: PipelineDesc, storage: *DeformedPipelineDesc)->PipelineDesc
        where result from desc or storage
        where ends storage.attributes
    {
        storage.attributes.add(desc.attributes)
        storage.attributes.add(VertexAttribute{location: 8, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.joints))})
        storage.attributes.add(VertexAttribute{location: 9, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.weights))})
        var result = desc
        result.attributes        = storage.attributes.toSlice()
        result.pushConstantBytes = cast(u32, #sizeof(Shading.DeformedPush))
        return result
    }

    // Copies the joint influences and morph offsets of `primitive` to the GPU, as the next
    // uploaded primitive.
    mtd addPrimitive(device: IDevice, primitive: *const Primitive) fail
        where ends .primitives
    {
        .primitives.add(GpuDeformation{})
        let gpu         = .primitives.backPtr()
        let vertexCount = primitive.positions.count
        if not primitive.influences.isEmpty()
        {
            let vertices  = buildSkinVertices(primitive)
            let skinBytes = vertices.count * #sizeof(SkinVertex)
            gpu.skin = try device.createBuffer(BufferDesc{size: Math.max(skinBytes, 4), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, vertices.buffer), skinBytes))
            if primitive.influences.count > 1
            {
                try gpu.influences.write(device, buildExtraInfluences(primitive).toSlice())
                gpu.extraSets = cast(s32, primitive.influences.count - 1)
            }
        }

        if primitive.targets.isEmpty()
        {
            return
        }

        // Offsets of the attributes any target moves, position first.
        var hasPosition, hasNormal, hasTangent: bool
        for target in primitive.targets
        {
            hasPosition = hasPosition or not target.positions.isEmpty()
            hasNormal   = hasNormal or not target.normals.isEmpty()
            hasTangent  = hasTangent or not target.tangents.isEmpty()
        }

        let stride = cast(s32, hasPosition) + cast(s32, hasNormal) + cast(s32, hasTangent)
        if not stride
        {
            return
        }

        let normalSlot  = hasNormal ? cast(s32, hasPosition) : -1
        let tangentSlot = hasTangent ? cast(s32, hasPosition) + cast(s32, hasNormal) : -1
        let count       = primitive.targets.count * vertexCount * cast(u64, stride)
        let row         = cast(u64, RenderWorld.DeformationRow)
        var elements: Array!{Vector4}
        elements.resize((count + row - 1) / row * row)
        for target, index in primitive.targets
        {
            for vertex in vertexCount
            {
                let first = (index * vertexCount + vertex) * cast(u64, stride)
                if not target.positions.isEmpty()
                {
                    let offset = target.positions[vertex]
                    elements[first] = {offset.x, offset.y, offset.z, 0}
                }

                if not target.normals.isEmpty()
                {
                    let offset = target.normals[vertex]
                    elements[first + cast(u64, normalSlot)] = {offset.x, offset.y, offset.z, 0}
                }

                if not target.tangents.isEmpty()
                {
                    let offset = target.tangents[vertex]
                    elements[first + cast(u64, tangentSlot)] = {offset.x, offset.y, offset.z, 0}
                }
            }
        }

        try gpu.offsets.write(device, elements.toSlice())
        gpu.targetCount = cast(s32, primitive.targets.count)
        gpu.layout      = [cast(s32, vertexCount), stride, normalSlot, tangentSlot]
    }

    // Copies the inverse bind matrices of every skin of `scene` to the GPU, replacing those of the
    // scene uploaded before, and creates the palette pass when the device runs compute.
    mtd addSkins(device: IDevice, scene: *const Scene) fail
        where ends .bindColumns
        where ends .skinFirst
    {
        .bindColumns.clear()
        .skinFirst.clear()
        for skin in scene.skins
        {
            .skinFirst.add(cast(u32, .bindColumns.count))
            for matrix in skin.inverseBindMatrices
            {
                .bindColumns.add(jointColumns(matrix))
            }
        }

        .skinFirst.add(cast(u32, .bindColumns.count))
        if .bindColumns.isEmpty()
        {
            return
        }

        let features = device.features()
        if features.compute and features.storageBuffers and not .palettePipeline.isValid()
        {
            .palettePipeline = try device.createComputePipeline({shaders: PaletteShaders,
                                                                 pushConstantBytes: cast(u32, #sizeof(Shading.JointPalettePush))})
        }

        if .palettePipeline.isValid()
        {
            try .inverseBinds.write(device, .bindColumns.toSlice())
        }
    }

    // Reports whether primitive `primitive` is drawn deformed when its instance is.
    mtd const deforms(primitive: u32)->bool
    {
        let gpu = ref .primitives[primitive]
        return gpu.skin.isValid() or gpu.targetCount != 0
    }

    // Copies the joint matrices and morph weights of `world` for the frame, keeping those of the
    // previous frame. With `inFlight`, the frame before may still be drawn: the upload takes the
    // array that frame reads neither as its own nor as its previous.
    //
    // The joints that hold poses are listed for the palette pass, or completed here without
    // compute.
    mtd uploadFrame(device: IDevice, world: *const RenderWorld, inFlight: bool = false) fail
        where ends .completed
        where ends .palettes
    {
        let next = inFlight ? 3 - .current - .previous : .previous
        .previous = .current
        .current  = next

        let data  = world.deformationData()
        let array = ref .arrays[next]
        .uploadSerial += 1
        array.count   = data.count
        array.origin  = world.changeCursor().origin
        array.pending = 0
        array.serial  = .uploadSerial
        .listPalettes(world)
        if .palettes.isEmpty()
        {
            try array.elements.write(device, data)
            return
        }

        if not .palettePipeline.isValid()
        {
            try array.elements.write(device, .completePalettes(data))
            return
        }

        try array.elements.write(device, data)
        try array.palettes.write(device, elementsOf(.palettes.toSlice()))
        array.pending = cast(u32, .palettes.count)
    }

    // Keeps the arrays of the last upload for another view of the same frame, whose passes read
    // the joints that the first view completed.
    mtd shareFrame()
    {
        .arrays[.current].pending = 0
    }

    // Returns the array of the last upload.
    mtd const frameArray()->*const DeformationArray => ref .arrays[.current]

    // Returns the arrays the passes read. Use the current pose for both samples of a
    // view whose last draw did not read this previous upload.
    mtd const captured(keepPrevious = true)->DeformationFrame
    {
        let frame    = ref .arrays[.current]
        let previous = ref .arrays[.previous]
        let entry    = frame.elements.descriptor.index

        // A world only appends ranges until it is cleared, which starts another change log.
        let grown = previous.origin == frame.origin and previous.count < frame.count
        let kept  = keepPrevious and previous.elements.descriptor.isValid() and (previous.count == frame.count or grown)
        var result: #returntype
        result.buffer   = frame.elements.buffer
        result.frame    = entry
        result.previous = kept ? previous.elements.descriptor.index : entry
        result.shared   = cast(u32, kept ? previous.count : frame.count)
        result.palettes = frame.palettes.descriptor.index
        result.binds    = .inverseBinds.descriptor.index
        result.pending  = frame.pending
        return result
    }

    // Lists the live skinned instances of `world` whose joints hold poses of a skin of the
    // uploaded scene.
    mtd listPalettes(world: *const RenderWorld)
        where ends .palettes
    {
        .palettes.clear()
        let skinCount = .skinFirst.isEmpty() ? 0 : cast(u32, .skinFirst.count - 1)
        if not skinCount
        {
            return
        }

        for slot in world.slotCount()
        {
            let skin = world.jointSkins[slot]
            if skin >= skinCount or not world.jointCounts[slot] or world.meshes[slot] == NoMesh
            {
                continue
            }

            let first = .skinFirst[skin]
            let count = Math.min(world.jointCounts[slot], (.skinFirst[skin + 1] - first) / 3)
            .palettes.add(Shading.JointPalette{joints: world.deformFirst[slot], count: count, inverseBind: first})
        }
    }

    // Returns a copy of `data` with the joints of `palettes` completed, as the palette pass does.
    mtd completePalettes(data: [..] const Vector4)->[..] const Vector4
        where ends .completed
    {
        .completed.clear()
        .completed.add(data)
        for record in .palettes
        {
            for joint in record.count
            {
                let element = cast(u64, record.joints + joint * 3)
                let bind    = cast(u64, record.inverseBind + joint * 3)
                let inverse: [3] Shading.F32x4 = [vectorOf(.bindColumns[bind]), vectorOf(.bindColumns[bind + 1]), vectorOf(.bindColumns[bind + 2])]
                for column in 3_u64
                {
                    .completed[element + column] = vector4Of(Shading.productColumn(inverse, vectorOf(.completed[element + column])))
                }
            }
        }

        return .completed.toSlice()
    }

    // Records the vertex buffer of a deformed draw of primitive `primitive` by instance `slot` of
    // `world`, whose plain vertex buffer is `vertices`, and returns the constants the draw pushes
    // after its forward ones, which read the arrays of `frame`. Instanced draws read their ranges from the draw table.
    mtd const bind(commands: *CommandList, world: *const RenderWorld, slot: u32, primitive: u32, vertices: BufferHandle, instanced: bool, frame: DeformationFrame)->Shading.DeformedPush
        where ends commands.commands
    {
        let gpu = ref .primitives[primitive]

        // Without joints, the pipeline still reads joint inputs: it gets the plain vertices, and
        // ignores them.
        let skinned = gpu.skin.isValid()
        commands.setVertexBuffer(SkinSlot, skinned ? gpu.skin : vertices, cast(u32, skinned ? #sizeof(SkinVertex) : #sizeof(Vertex)))
        let targetCount = gpu.offsets.count ? gpu.targetCount : 0
        var uniforms: #returntype
        if instanced
        {
            uniforms.range = [0, skinned ? 1 : 0, 0, targetCount]
        }
        else
        {
            let range = world.deformationOf(slot)
            uniforms.range = [cast(s32, range.joints), skinned ? cast(s32, world.jointCounts[slot]) : 0,
                              cast(s32, range.weights), Math.min(targetCount, cast(s32, world.weightCounts[slot]))]
        }

        uniforms.morphs  = gpu.layout
        uniforms.buffers = [frame.frame, gpu.offsets.descriptor.index, frame.previous, gpu.influences.descriptor.index]
        uniforms.skin    = [skinned ? gpu.extraSets : 0, cast(s32, frame.shared), 0, 0]
        return uniforms
    }

    // Releases the GPU copy of the uploaded scene, keeping the frame array.
    mtd release(device: IDevice)
    {
        for ref gpu in .primitives
        {
            device.destroyBuffer(gpu.skin)
            gpu.influences.release(device)
            gpu.offsets.release(device)
        }

        .primitives.clear()
        .inverseBinds.release(device)
        .bindColumns.clear()
        .skinFirst.clear()
        .palettes.clear()
        for ref array in .arrays
        {
            array.pending = 0
        }
    }

    // Releases everything.
    mtd destroy(device: IDevice)
    {
        .release(device)
        for ref array in .arrays
        {
            array.elements.release(device)
            array.palettes.release(device)
            array.count = 0
        }

        if .palettePipeline.isValid()
        {
            device.destroyPipeline(.palettePipeline)
            .palettePipeline = {}
        }
    }
}

// Returns the first influence set of every vertex of `primitive`, as given.
func buildSkinVertices(primitive: *const Primitive)->Array!{SkinVertex}
{
    var result: #returntype
    result.resize(primitive.positions.count)
    let set = ref primitive.influences[0]
    for ref vertex, index in result
    {
        let joints = set.joints[index * 4 until index * 4 + 4]
        vertex.joints  = {joints[0], joints[1], joints[2], joints[3]}
        vertex.weights = set.weights[index]
    }

    return result
}

// Returns the joints, then the weights, of the influence sets of `primitive` past the first, set
// by set for each vertex, as `shaders/deformedvertex.swg` reads them.
func buildExtraInfluences(primitive: *const Primitive)->Array!{Vector4}
{
    var result: #returntype
    let sets = primitive.influences.count - 1
    result.reserve(primitive.positions.count * sets * 2)
    for index in primitive.positions.count
    {
        for set in primitive.influences[1 to]
        {
            let joints = set.joints[index * 4 until index * 4 + 4]
            result.add(Vector4{joints[0], joints[1], joints[2], joints[3]})
            result.add(set.weights[index])
        }
    }

    return result
}
