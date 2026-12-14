#global internal

using Core, Core.Math

// An array of four-float elements that a vertex shader reads by index.
//
// This is the one place that decides how such an array reaches the GPU: a storage buffer of
// device memory, named by its entry in the bindless buffer table, which the shader indexes with
// `prismBuffer`. A compute pass can fill the same buffer without a change to the code that fills
// or indexes the array.
struct ElementArray
{
    buffer:     BufferHandle
    descriptor: Descriptor     // Entry of `buffer` in the buffer table.
    count:      u64            // Elements the buffer holds.
}

impl ElementArray
{
    // Copies `elements` to the GPU, creating the storage or growing it when it is too small.
    mtd write(device: IDevice, elements: [..] const Vector4) fail
    {
        if not elements.count
        {
            return
        }

        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        if elements.count > .count
        {
            try .replace(device, elements.count, bytes)
            return
        }

        try device.writeBuffer(.buffer, 0, bytes)
    }

    // Copies `elements` to the GPU, of which the storage already holds the first `kept`: writes the
    // others in place, or, when they do not fit, grows the storage to at least twice its size and
    // writes them all, so that an array that grows by appending is copied whole only now and then.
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
        let bytes    = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        try .replace(device, capacity, bytes)
    }

    // Keeps the current storage valid until the replacement and its descriptor are ready.
    mtd replace(device: IDevice, capacity: u64, bytes: [..] const u8) fail
    {
        let buffer = try device.createBuffer(BufferDesc{size: capacity * #sizeof(Vector4), usage: .Storage}, bytes)
        defer #fail device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        .release(device)
        .buffer     = buffer
        .descriptor = descriptor
        .count      = capacity
    }

    // Copies `elements` to the GPU at element `first` of the storage, which already holds them.
    mtd writeAt(device: IDevice, first: u64, elements: [..] const Vector4) fail
    {
        Swag.assert(first + elements.count <= .count, "the elements pass the end of the storage")
        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        try device.writeBuffer(.buffer, first * #sizeof(Vector4), bytes)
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
    indices: Array!{u32}     // Records marked since the last write, in any order, maybe twice.
    whole:   bool            // Whether every record is written, as after a change of count.
}

impl DirtyRecords
{
    // Marks record `index` as changed.
    mtd mark(index: u64)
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
    // run of consecutive marked records in one write, or the whole array when it was marked
    // whole or does not hold `elements` yet. Clears the marks.
    mtd write(device: IDevice, array: *ElementArray, elements: [..] const Vector4, stride: u64) fail
    {
        if .isClean()
        {
            return
        }

        if .whole or elements.count > array.count
        {
            try array.write(device, elements)
            .whole = false
            .indices.clear()
            return
        }

        Slice.sort(.indices.toSlice())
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
            try array.writeAt(device, start, Swag.makeSlice(elements.buffer + start, count))
        }

        .indices.clear()
    }
}

// One vertex's four strongest joints and their weights, as the deformed pipeline reads them.
struct SkinVertex
{
    joints:  Vector4     // Joint indices, as exact small integers.
    weights: Vector4     // Weights adding up to one.
}

// The per-draw constants of the deformed pipeline, in std140 layout.
struct DeformUniforms
{
    range:   [4] s32     // The instance's range for a single draw. For an instanced draw, only the primitive's skin flag and morph count.
    layout:  [4] s32     // Vertex count, elements per vertex and target, normal and tangent element or -1.
    buffers: [4] u32     // Buffer table entries of the frame's array, of the morph offsets, and of the previous frame's array.
}

// GPU copy of the deformation data of one primitive.
struct GpuDeformation
{
    skin:        BufferHandle     // `SkinVertex` per vertex, or none.
    offsets:     ElementArray     // Morph offsets, target by target, vertex by vertex.
    targetCount: s32
    layout:      [4] s32     // As `DeformUniforms.layout`.
}

// What the renderer keeps to draw skinned and morphed primitives: the per-primitive data of the
// uploaded scene, and the joint matrices and morph weights of the frame and of the frame before.
//
// GPU skinning reads four joints per vertex. A vertex with more influences keeps its four
// heaviest ones, renormalized; no sample of the benchmark ladder needs more. The previous frame's
// array is what the G-buffer pass deforms a vertex with a second time, for the motion of the
// surface; it counts only when it has the layout of the current one, so a world whose instances
// changed since shows no deformation motion for one frame.
struct DeformationResources
{
    primitives:       Array!{GpuDeformation}     // Indexed like `Renderer.primitives`.
    frame:            ElementArray     // Every instance's joint matrices and weights.
    previous:         ElementArray     // The same, as the previous frame uploaded them.
    frameElements:    u64              // Elements of `frame` the last upload wrote.
    previousElements: u64              // Elements of `previous` the upload before wrote.
    binding:          u32              // Uniform block binding of `DeformUniforms`.
}

// The parts of the deformed forward pipeline that differ from the plain one, kept alive while it
// is created.
struct DeformedPipelineDesc
{
    attributes:    Array!{VertexAttribute}
    uniformBlocks: Array!{string}
    samplers:      Array!{string}
}

impl DeformationResources
{
    // GLSL declarations and `deformVertex`, inserted before the forward vertex shader of a
    // pipeline whose key has `ShaderKey.DeformedBit`.
    const VertexSource = #include("shaders/forward.deformed.vert")

    // Vertex buffer slot of the joint influences, after the plain and extra streams.
    const SkinSlot = 2_u32

    // Returns the description of a deformed forward pipeline built from the plain one, whose
    // vertex inputs and blocks it extends; `storage` must outlive the returned
    // description. The vertex shader is the plain one with `VertexSource` inserted.
    mtd preparePipeline(desc: PipelineDesc, storage: *DeformedPipelineDesc)->PipelineDesc
    {
        storage.attributes.add(desc.attributes)
        storage.attributes.add(VertexAttribute{location: 8, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.joints))})
        storage.attributes.add(VertexAttribute{location: 9, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.weights))})
        storage.uniformBlocks.add(desc.uniformBlocks)
        storage.samplers.add(desc.samplers)
        .binding = cast(u32, storage.uniformBlocks.count)
        storage.uniformBlocks.add("Deform")

        var result = desc
        result.attributes    = storage.attributes.toSlice()
        result.uniformBlocks = storage.uniformBlocks.toSlice()
        result.samplers      = storage.samplers.toSlice()
        return result
    }

    // Copies the joint influences and morph offsets of `primitive` to the GPU, as the next
    // uploaded primitive.
    mtd addPrimitive(device: IDevice, primitive: *const Primitive) fail
    {
        .primitives.add(GpuDeformation{})
        let gpu         = .primitives.backPtr()
        let vertexCount = primitive.positions.count
        if not primitive.influences.isEmpty()
        {
            let vertices = buildSkinVertices(primitive)
            gpu.skin = try device.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, vertices.buffer), vertices.count * #sizeof(SkinVertex)))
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

    // Reports whether primitive `primitive` is drawn deformed when its instance is.
    mtd const deforms(primitive: u32)->bool
    {
        let gpu = ref .primitives[primitive]
        return gpu.skin.isValid() or gpu.targetCount != 0
    }

    // Copies the joint matrices and morph weights of `world` for the frame, keeping those of the
    // previous frame.
    mtd uploadFrame(device: IDevice, world: *const RenderWorld) fail
    {
        let data = world.deformationData()
        swap(ref .frame, ref .previous)
        .previousElements = .frameElements
        .frameElements    = data.count
        try .frame.write(device, data)
    }

    // Returns the buffer table entry of the joint matrices and weights of the previous frame, or of
    // this frame's when the previous frame's do not have its layout.
    mtd const previousDescriptor()->u32
    {
        return .previousElements == .frameElements and .previous.descriptor.isValid() ? .previous.descriptor.index : .frame.descriptor.index
    }

    // Records the bindings of a deformed draw. Instanced draws read their ranges from the draw table.
    mtd const bind(commands: *CommandList, world: *const RenderWorld, slot: u32, primitive: u32, vertices: BufferHandle, instanced: bool)
    {
        let gpu = ref .primitives[primitive]

        // Without joints, the pipeline still reads joint inputs: it gets the plain vertices, and
        // ignores them.
        let skinned = gpu.skin.isValid()
        commands.setVertexBuffer(SkinSlot, skinned ? gpu.skin : vertices, cast(u32, skinned ? #sizeof(SkinVertex) : #sizeof(Vertex)))
        let targetCount = gpu.offsets.count ? gpu.targetCount : 0
        var uniforms: DeformUniforms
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

        uniforms.layout  = gpu.layout
        uniforms.buffers = [.frame.descriptor.index, gpu.offsets.descriptor.index, .previousDescriptor(), 0]
        commands.setUniforms(.binding, uniforms)
    }

    // Releases the GPU copy of the uploaded scene, keeping the frame array.
    mtd release(device: IDevice)
    {
        for ref gpu in .primitives
        {
            device.destroyBuffer(gpu.skin)
            gpu.offsets.release(device)
        }

        .primitives.clear()
    }

    // Releases everything.
    mtd destroy(device: IDevice)
    {
        .release(device)
        .frame.release(device)
        .previous.release(device)
    }
}

// Returns the four heaviest joints of every vertex of `primitive`, with weights renormalized when
// lighter ones were dropped.
func buildSkinVertices(primitive: *const Primitive)->Array!{SkinVertex}
{
    var result: #returntype
    result.resize(primitive.positions.count)
    for ref vertex, index in result
    {
        var joints:  [4] f32
        var weights: [4] f32
        for set in primitive.influences
        {
            let values         = set.weights[index]
            let given: [4] f32 = [values.x, values.y, values.z, values.w]
            for influence in 4 where given[influence] > 0
            {
                // Replace the lightest kept influence when this one is heavier.
                var lightest = 0
                for slot in 1 until 4 where weights[slot] < weights[lightest]
                {
                    lightest = slot
                }

                if given[influence] > weights[lightest]
                {
                    weights[lightest] = given[influence]
                    joints[lightest]  = set.joints[index * 4 + influence]
                }
            }
        }

        // Renormalize only when influences were dropped, so exact data stays exact.
        var total: f32
        var given: f32
        for slot in 4
        {
            total += weights[slot]
        }

        for set in primitive.influences
        {
            let values = set.weights[index]
            given += values.x + values.y + values.z + values.w
        }

        let scale = total > 0 and primitive.influences.count > 1 and total < given ? given / total : 1
        vertex.joints  = {joints[0], joints[1], joints[2], joints[3]}
        vertex.weights = {weights[0] * scale, weights[1] * scale, weights[2] * scale, weights[3] * scale}
    }

    return result
}
