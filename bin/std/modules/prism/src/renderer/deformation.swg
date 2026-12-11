#global internal

using Core, Core.Math

// An array of four-float elements that a vertex shader reads by index.
//
// This is the one place that decides how such an array reaches the GPU. Under OpenGL 3.3 it is
// an RGBA32F texture of [[Prism.RenderWorld.DeformationRow]] texels per row, read with
// `texelFetch`; a backend with storage buffers will bind the same elements as a buffer, which a
// compute pass can also fill, without a change to the code that fills or indexes the array.
struct ElementArray
{
    texture: TextureHandle
    rows:    u32
}

impl ElementArray
{
    // Copies `elements`, a whole number of rows, to the GPU, creating or resizing the storage.
    mtd write(device: IDevice, elements: [..] const Vector4) fail
    {
        let row  = cast(u64, RenderWorld.DeformationRow)
        let rows = cast(u32, elements.count / row)
        Swag.assert(elements.count == rows * row, "elements fill whole rows")
        if not rows
        {
            return
        }

        let bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        if rows != .rows
        {
            .release(device)
            .texture = try device.createTexture({width: RenderWorld.DeformationRow, height: rows, format: .Rgba32Float, mipmaps: false}, bytes)
            .rows    = rows
            return
        }

        try device.writeTexture({.texture, 0, 0}, bytes)
    }

    // Releases the storage.
    mtd release(device: IDevice)
    {
        device.destroyTexture(.texture)
        .texture = {}
        .rows    = 0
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
    range:  [4] s32     // First joint element, joint count, first weight element, morph target count.
    layout: [4] s32     // Vertex count, elements per vertex and target, normal and tangent element or -1.
}

// GPU copy of the deformation data of one primitive.
struct GpuDeformation
{
    skin:        BufferHandle     // `SkinVertex` per vertex, or none.
    offsets:     ElementArray     // Morph offsets, target by target, vertex by vertex.
    targetCount: s32
    layout:      [4] s32          // As `DeformUniforms.layout`.
}

// What the renderer keeps to draw skinned and morphed primitives: the per-primitive data of the
// uploaded scene, and the frame's joint matrices and morph weights.
//
// GPU skinning reads four joints per vertex. A vertex with more influences keeps its four
// heaviest ones, renormalized; no sample of the benchmark ladder needs more.
struct DeformationResources
{
    primitives: Array!{GpuDeformation}     // Indexed like `Renderer.primitives`.
    frame:      ElementArray               // Every instance's joint matrices and weights.
    unit:       u32                        // Texture unit of the frame's array; the offsets use the next one.
    binding:    u32                        // Uniform block binding of `DeformUniforms`.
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
    // vertex inputs, blocks and samplers it extends; `storage` must outlive the returned
    // description. The vertex shader is the plain one with `VertexSource` inserted.
    mtd preparePipeline(desc: PipelineDesc, storage: *DeformedPipelineDesc)->PipelineDesc
    {
        storage.attributes.add(desc.attributes)
        storage.attributes.add(VertexAttribute{location: 8, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.joints))})
        storage.attributes.add(VertexAttribute{location: 9, format: .Float4, slot: SkinSlot, offset: cast(u32, #offsetof(SkinVertex.weights))})
        storage.uniformBlocks.add(desc.uniformBlocks)
        storage.samplers.add(desc.samplers)
        .binding = cast(u32, storage.uniformBlocks.count)
        .unit    = cast(u32, storage.samplers.count)
        storage.uniformBlocks.add("Deform")
        storage.samplers.add("deformation")
        storage.samplers.add("morphOffsets")

        var result = desc
        result.attributes         = storage.attributes.toSlice()
        result.uniformBlocks      = storage.uniformBlocks.toSlice()
        result.samplers           = storage.samplers.toSlice()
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

    // Copies the joint matrices and morph weights of `world` for the frame.
    mtd uploadFrame(device: IDevice, world: *const RenderWorld) fail
    {
        try .frame.write(device, world.deformationData())
    }

    // Records the bindings of a deformed draw of primitive `primitive` by instance `slot` of
    // `world`, whose plain vertex buffer is `vertices`.
    mtd const bind(commands: *CommandList, world: *const RenderWorld, slot: u32, primitive: u32, vertices: BufferHandle)
    {
        let gpu   = ref .primitives[primitive]
        let range = world.deformationOf(slot)

        // Without joints, the pipeline still reads joint inputs: it gets the plain vertices, and
        // ignores them.
        let skinned = gpu.skin.isValid()
        commands.setVertexBuffer(SkinSlot, skinned ? gpu.skin : vertices, cast(u32, skinned ? #sizeof(SkinVertex) : #sizeof(Vertex)))
        commands.setTexture(.unit, .frame.texture)
        commands.setTexture(.unit + 1, gpu.offsets.rows ? gpu.offsets.texture : .frame.texture)

        var uniforms: DeformUniforms
        uniforms.range  = [cast(s32, range.joints), skinned ? cast(s32, world.jointCounts[slot]) : 0, cast(s32, range.weights), gpu.offsets.rows ? Math.min(gpu.targetCount, cast(s32, world.weightCounts[slot])) : 0]
        uniforms.layout = gpu.layout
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
            let values = set.weights[index]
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
