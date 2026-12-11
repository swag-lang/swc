#global if #command == Swag.CompilerCommand.Test
#global internal

using Core

// What a handle of a [[RecordingDevice]] names; `Free` once the resource is destroyed.
enum RecordedKind
{
    Free
    Buffer
    Texture
    Target
    Pipeline
}

// A device that runs nothing: it hands out handles, checks every handle it is given, and keeps the
// commands of the last submission, so the portable layer can be tested without a graphics driver.
struct RecordingDevice
{
    kinds:       Array!{RecordedKind}        // Kind of the resource named by each id, at index id - 1.
    commands:    Array!{Prism.Command}       // Commands of the last submission.
    uniforms:    Array!{u8}                  // Uniform data of the last submission.
    cullModes:   Array!{Prism.CullMode}      // Cull mode of each created pipeline, in creation order.
    pipelines:   Array!{RecordedPipeline}    // Every created pipeline, in creation order.
    textures:    Array!{RecordedTexture}     // Every created texture, in creation order.
    contents:    Array!{Array!{u8}}          // Bytes of each buffer, at index id - 1.
    submissions: u32                         // Number of submitted command lists.
    bufferQuota: u32 = Swag.U32.Max          // Buffers created before creation starts to fail.
}

// One pipeline created by a [[RecordingDevice]].
struct RecordedPipeline
{
    id:        u32                 // Id of its handle.
    cullMode:  Prism.CullMode      // Faces it discards.
    frontFace: Prism.FrontFace     // Winding of its front faces.
}

// One texture created by a [[RecordingDevice]].
struct RecordedTexture
{
    id:   u32                   // Id of its handle.
    desc: Prism.TextureDesc     // Description it was created with.
}

impl RecordingDevice
{
    // Returns the id of a new resource of `kind`.
    mtd add(kind: RecordedKind)->u32
    {
        .kinds.add(kind)
        return cast(u32, .kinds.count)
    }
    // Returns the pipeline named by `id`.
    mtd const pipeline(id: u32)->RecordedPipeline
    {
        for pipeline in .pipelines where pipeline.id == id
        {
            return pipeline
        }

        Swag.require(false, "no pipeline has this id")
        return {}
    }

    // Reports whether `id` names a live resource of `kind`.
    mtd const owns(id: u32, kind: RecordedKind)->bool => id != 0 and id <= .kinds.count and .kinds[id - 1] == kind

    // Forgets the live resource `id` of `kind`. As the device contract allows, the invalid id
    // zero is ignored.
    mtd remove(id: u32, kind: RecordedKind)
    {
        if id == 0
        {
            return
        }

        Swag.require(.owns(id, kind), "a resource the device does not own is destroyed")
        .kinds[id - 1] = .Free
    }

    // Returns the number of resources created and not destroyed.
    mtd const liveCount()->u64
    {
        var result = 0_u64
        for kind in .kinds where kind != .Free
        {
            result += 1
        }

        return result
    }
}

impl Prism.IDevice for RecordingDevice
{
    mtd impl createBuffer(_: Prism.BufferUsage, data: [..] const u8)->Prism.BufferHandle fail
    {
        Swag.require(data.count > 0, "an empty buffer is created")
        if .bufferQuota == 0
        {
            fail Swag.SystemError{"the recording device is out of buffers"}
        }

        .bufferQuota -= 1
        let id = .add(.Buffer)
        .contents.resize(id)
        .contents[id - 1].add(data)
        return {id}
    }

    mtd impl destroyBuffer(buffer: Prism.BufferHandle)
    {
        .remove(buffer.id, .Buffer)
    }

    mtd impl createTexture(desc: Prism.TextureDesc, pixels: [..] const u8)->Prism.TextureHandle fail
    {
        Swag.require(pixels.count == cast(u64, desc.width) * desc.height * 4, "texture pixels do not match the size")
        let id = .add(.Texture)
        .textures.add(RecordedTexture{id, desc})
        return {id}
    }

    mtd impl destroyTexture(texture: Prism.TextureHandle)
    {
        .remove(texture.id, .Texture)
    }

    mtd impl createTarget(desc: Prism.TargetDesc)->Prism.TargetHandle fail
    {
        Swag.require(desc.width > 0 and desc.height > 0, "an empty target is created")
        return {.add(.Target)}
    }

    mtd impl destroyTarget(target: Prism.TargetHandle)
    {
        .remove(target.id, .Target)
    }

    mtd impl createPipeline(desc: Prism.PipelineDesc)->Prism.PipelineHandle fail
    {
        Swag.require(desc.shaders.glslVertex.count > 0 and desc.shaders.glslFragment.count > 0, "a pipeline has no shader")
        .cullModes.add(desc.cullMode)
        let id = .add(.Pipeline)
        .pipelines.add({id, desc.cullMode, desc.frontFace})
        return {id}
    }


    mtd impl destroyPipeline(pipeline: Prism.PipelineHandle)
    {
        .remove(pipeline.id, .Pipeline)
    }

    mtd impl submit(list: *const Prism.CommandList) fail
    {
        .commands.clear()
        .uniforms.clear()
        .uniforms.add(list.data.toSlice())
        for command in list.commands
        {
            switch command.kind
            {
            case .BeginPass:
                Swag.require(.owns(command.target.id, .Target), "a pass names an unknown target")
            case .SetPipeline:
                Swag.require(.owns(command.pipeline.id, .Pipeline), "an unknown pipeline is bound")
            case .SetVertexBuffer, .SetIndexBuffer:
                Swag.require(.owns(command.buffer.id, .Buffer), "an unknown buffer is bound")
            case .SetTexture:
                Swag.require(.owns(command.texture.id, .Texture), "an unknown texture is bound")
            default:
                Swag.require(command.kind != .BeginPass)
            }

            .commands.add(command)
        }

        .submissions += 1
    }

    mtd impl readTarget(target: Prism.TargetHandle)->Pixel.Image fail
    {
        Swag.require(.owns(target.id, .Target), "an unknown target is read")
        var result: #returntype
        return result
    }
}
