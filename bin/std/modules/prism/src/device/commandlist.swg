#global public

using Core, Core.Math

// Kind of one recorded command.
#[Swag.NoDoc]
enum CommandKind
{
    BeginPass
    EndPass
    SetPipeline
    SetVertexBuffer
    SetIndexBuffer
    SetUniforms
    SetTexture
    Draw
    DrawIndexed
    BeginTexturePass
    GenerateMipmaps
}

// One recorded command; only the fields of its kind are meaningful.
#[Swag.NoDoc]
struct Command
{
    kind:        CommandKind
    target:      TargetHandle
    pipeline:    PipelineHandle
    buffer:      BufferHandle
    texture:     TextureHandle
    indexFormat: IndexFormat
    slot:        u32
    stride:      u32
    count:       u32
    first:       u32
    baseVertex:  s32
    offset:      u64
    dataOffset:  u64
    dataSize:    u64
    clearColor:  Vector4
    clearDepth:  f32
    sampler:     SamplerHandle
    level:       u32
    face:        u32
}

// Records GPU work for [[Prism.IDevice.submit]], independently of any backend.
//
// Draws happen between [[Prism.CommandList.beginPass]], or [[Prism.CommandList.beginTexturePass]],
// and [[Prism.CommandList.endPass]]. Uniform
// data is copied when recorded, so the source may change afterwards. A list can be submitted
// several times and recorded again after [[Prism.CommandList.clear]].
struct CommandList
{
    commands: Array!{Command}
    data:     Array!{u8}
}

impl CommandList
{
    // Byte alignment of each uniform block in `data`, the largest offset alignment drivers ask for.
    internal const UniformAlignment = 256_u64

    // Forgets every recorded command.
    mtd clear()
    {
        .commands.clear()
        .data.clear()
    }

    // Starts drawing into `target` after clearing its color and depth.
    mtd beginPass(target: TargetHandle, clearColor: Vector4, clearDepth: f32 = 1)
    {
        .commands.add(Command{kind: .BeginPass, target: target, clearColor: clearColor, clearDepth: clearDepth})
    }

    // Finishes the pass started by the last [[Prism.CommandList.beginPass]] or [[Prism.CommandList.beginTexturePass]].
    mtd endPass()
    {
        .commands.add(Command{kind: .EndPass})
    }

    // Selects the pipeline state of following draws.
    mtd setPipeline(pipeline: PipelineHandle)
    {
        .commands.add(Command{kind: .SetPipeline, pipeline: pipeline})
    }

    // Binds `buffer` to vertex buffer `slot`, with `stride` bytes between vertices.
    mtd setVertexBuffer(slot: u32, buffer: BufferHandle, stride: u32, offset: u64 = 0)
    {
        .commands.add(Command{kind: .SetVertexBuffer, slot: slot, buffer: buffer, stride: stride, offset: offset})
    }

    // Binds the index buffer of following indexed draws.
    mtd setIndexBuffer(buffer: BufferHandle, format: IndexFormat, offset: u64 = 0)
    {
        .commands.add(Command{kind: .SetIndexBuffer, buffer: buffer, indexFormat: format, offset: offset})
    }

    // Copies `value` into uniform block `binding` of following draws.
    //
    // `T` must follow the std140 layout of the shader block.
    mtd setUniforms!{T}(binding: u32, value: T)
    {
        let dataOffset = (.data.count + UniformAlignment - 1) & ~(UniformAlignment - 1)
        .data.resize(dataOffset + #sizeof(T))
        Memory.copy(.data.storage() + dataOffset, cast(*const u8, ref value), #sizeof(T))
        .commands.add(Command{kind: .SetUniforms, slot: binding, dataOffset: dataOffset, dataSize: #sizeof(T)})
    }

    // Binds `texture` to texture unit `unit` of following draws, read through `sampler`.
    //
    // The zero sampler reads the texture with its default state: trilinear filtering when it has
    // mip levels, repeat wrapping for a 2D texture and clamping for a cube.
    mtd setTexture(unit: u32, texture: TextureHandle, sampler: SamplerHandle = {})
    {
        .commands.add(Command{kind: .SetTexture, slot: unit, texture: texture, sampler: sampler})
    }

    // Draws `vertexCount` vertices as triangles, starting at vertex `first`.
    mtd draw(vertexCount: u32, first: u32 = 0)
    {
        .commands.add(Command{kind: .Draw, count: vertexCount, first: first})
    }

    // Draws `indexCount` indices as triangles, starting at index `first`.
    mtd drawIndexed(indexCount: u32, first: u32 = 0, baseVertex: s32 = 0)
    {
        .commands.add(Command{kind: .DrawIndexed, count: indexCount, first: first, baseVertex: baseVertex})
    }
}

impl CommandList
{
    // Starts drawing into one level of one face of a renderable texture, after clearing it.
    //
    // The pass has no depth image, and the viewport covers the whole level. Draws of the pass
    // must not sample the texture they draw into.
    mtd beginTexturePass(view: TextureView, clearColor: Vector4)
    {
        .commands.add(Command{kind: .BeginTexturePass, texture: view.texture, level: view.level, face: view.face, clearColor: clearColor})
    }

    // Rebuilds every mip level of `texture` below the first by downsampling the first.
    //
    // Recorded outside a pass, after the passes that draw the first level.
    mtd generateMipmaps(texture: TextureHandle)
    {
        .commands.add(Command{kind: .GenerateMipmaps, texture: texture})
    }
}
