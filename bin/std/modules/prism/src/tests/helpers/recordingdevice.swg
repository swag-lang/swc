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
    Sampler
}

// A device that runs nothing: it hands out handles, checks every handle it is given, and keeps the
// commands of every submission, so the portable layer can be tested without a graphics driver.
struct RecordingDevice
{
    kinds:          Array!{RecordedKind}          // Kind of the resource named by each id, at index id - 1.
    commands:       Array!{Prism.Command}         // Commands of the last submission.
    uniforms:       Array!{u8}                    // Uniform data of the last submission.
    submissions:    Array!{RecordedSubmission}    // Every submitted command list, in order.
    cullModes:      Array!{Prism.CullMode}        // Cull mode of each created pipeline, in creation order.
    pipelines:      Array!{RecordedPipeline}      // Every created pipeline, in creation order.
    textures:       Array!{RecordedTexture}       // Every created texture, in creation order.
    contents:       Array!{Array!{u8}}            // Bytes of each buffer, at index id - 1.
    targetDescs:    Array!{Prism.TargetDesc}      // Description of each target, at index id - 1.
    samplers:       Array!{Prism.SamplerDesc}     // Every created sampler, in creation order.
    writes:         Array!{Prism.TextureView}     // Every texture view written, in order.
    targetsCreated: u32                           // Number of targets created.
    bufferQuota:    u32 = Swag.U32.Max            // Buffers created before creation starts to fail.
}

// One command list submitted to a [[RecordingDevice]].
struct RecordedSubmission
{
    commands: Array!{Prism.Command}     // Recorded commands.
    uniforms: Array!{u8}                // Uniform data the commands point into.
}

// One pipeline created by a [[RecordingDevice]].
struct RecordedPipeline
{
    id:         u32                 // Id of its handle.
    cullMode:   Prism.CullMode      // Faces it discards.
    frontFace:  Prism.FrontFace     // Winding of its front faces.
    depthTest:  bool                // Whether it tests depth.
    depthWrite: bool                // Whether it writes depth.
    blend:      Prism.BlendMode     // How it combines colors with the target.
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

    // Returns the last submission whose pass draws into a target of `format`.
    mtd const lastPassInto(format: Prism.TextureFormat)->RecordedSubmission
    {
        for submission in .submissions.reversed()
        {
            let first = submission.commands[0]
            if first.kind == .BeginPass and .targetDescs[first.target.id - 1].format == format
            {
                return submission
            }
        }

        Swag.require(false, "no pass draws into a target of this format")
        return {}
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

    // Returns the description of the texture named by `id`.
    mtd const texture(id: u32)->Prism.TextureDesc
    {
        for texture in .textures where texture.id == id
        {
            return texture.desc
        }

        Swag.require(false, "no texture has this id")
        return {}
    }

    // Requires `view` to name an existing level and face of a live texture, and returns its size.
    mtd const viewSize(view: Prism.TextureView)->(u32, u32)
    {
        Swag.require(.owns(view.texture.id, .Texture), "an unknown texture is viewed")
        let desc  = .texture(view.texture.id)
        let faces = desc.dimension == .Cube ? 6_u32 : 1_u32
        Swag.require(view.level < Math.max(desc.levels, 1) and view.face < faces, "a view names a missing level or face")
        return (Math.max(desc.width >> view.level, 1), Math.max(desc.height >> view.level, 1))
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

    mtd impl writeBuffer(buffer: Prism.BufferHandle, offset: u64, data: [..] const u8) fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "an unknown buffer is written")
        let content = ref .contents[buffer.id - 1]
        Swag.require(offset + data.count <= content.count, "a write passes the end of a buffer")
        Memory.copy(content.storage() + offset, data.buffer, data.count)
    }

    mtd impl createTexture(desc: Prism.TextureDesc, pixels: [..] const u8)->Prism.TextureHandle fail
    {
        let faces = desc.dimension == .Cube ? 6_u64 : 1_u64
        Swag.require(desc.dimension != .Cube or desc.width == desc.height, "a cube has faces that are not square")
        Swag.require(pixels.count == 0 or pixels.count == cast(u64, desc.width) * desc.height * desc.format.bytesPerTexel() * faces,
                     "texture pixels do not match the size")

        // Levels are recorded resolved, as the device allocates them.
        var full = 1_u32
        while (Math.max(desc.width, desc.height) >> full) != 0
        {
            full += 1
        }

        var resolved = desc
        resolved.levels = desc.levels ? Math.min(desc.levels, full) : (desc.mipmaps ? full : 1)
        let id = .add(.Texture)
        .textures.add(RecordedTexture{id, resolved})
        return {id}
    }

    mtd impl writeTexture(view: Prism.TextureView, pixels: [..] const u8) fail
    {
        let (width, height) = .viewSize(view)
        Swag.require(pixels.count == cast(u64, width) * height * .texture(view.texture.id).format.bytesPerTexel(), "written pixels do not match the level")
        .writes.add(view)
    }

    mtd impl readTexture(view: Prism.TextureView)->Pixel.Image fail
    {
        let (width, height) = .viewSize(view)
        return Pixel.Image.create(cast(s32, width), cast(s32, height), .RGBAF32)
    }

    mtd impl createSampler(desc: Prism.SamplerDesc)->Prism.SamplerHandle fail
    {
        Swag.require(desc.maxAnisotropy >= 1, "a sampler has an anisotropy below one")
        .samplers.add(desc)
        return {.add(.Sampler)}
    }

    mtd impl destroySampler(sampler: Prism.SamplerHandle)
    {
        .remove(sampler.id, .Sampler)
    }

    mtd impl destroyTexture(texture: Prism.TextureHandle)
    {
        .remove(texture.id, .Texture)
    }

    mtd impl createTarget(desc: Prism.TargetDesc)->Prism.TargetHandle fail
    {
        Swag.require(desc.width > 0 and desc.height > 0, "an empty target is created")
        let id = .add(.Target)
        .targetDescs.resize(id)
        .targetDescs[id - 1] = desc
        .targetsCreated += 1
        return {id}
    }

    mtd impl targetDesc(target: Prism.TargetHandle)->Prism.TargetDesc fail
    {
        if not .owns(target.id, .Target)
        {
            fail Swag.SystemError{"the recording device does not own this target"}
        }

        return .targetDescs[target.id - 1]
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
        .pipelines.add({id, desc.cullMode, desc.frontFace, desc.depthTest, desc.depthWrite, desc.blend})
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
        var pass: Prism.TargetHandle
        for command in list.commands
        {
            switch command.kind
            {
            case .BeginPass:
                Swag.require(.owns(command.target.id, .Target), "a pass names an unknown target")
                pass = command.target
            case .SetTargetTexture:
                Swag.require(.owns(command.target.id, .Target), "an unknown target is sampled")
                Swag.require(.targetDescs[command.target.id - 1].sampled, "a target that is not sampled is read")
                Swag.require(command.target.id != pass.id, "a pass reads the target it draws into")
            case .SetPipeline:
                Swag.require(.owns(command.pipeline.id, .Pipeline), "an unknown pipeline is bound")
            case .SetVertexBuffer, .SetIndexBuffer, .SetBuffer:
                Swag.require(.owns(command.buffer.id, .Buffer), "an unknown buffer is bound")
            case .SetTexture:
                Swag.require(.owns(command.texture.id, .Texture), "an unknown texture is bound")
                Swag.require(command.sampler.id == 0 or .owns(command.sampler.id, .Sampler), "an unknown sampler is bound")
            case .BeginTexturePass:
                discard .viewSize({command.texture, command.level, command.face})
                Swag.require(.texture(command.texture.id).renderable, "a pass draws into a texture that is not renderable")
            case .BeginDepthPass:
                discard .viewSize({command.texture, command.level, command.face})
                Swag.require(.texture(command.texture.id).renderable, "a depth pass draws into a texture that is not renderable")
                Swag.require(.texture(command.texture.id).format == .Depth32Float, "a depth pass draws into a color texture")
            case .GenerateMipmaps:
                Swag.require(.owns(command.texture.id, .Texture), "the mips of an unknown texture are built")
            default:
                Swag.require(command.kind != .BeginPass)
            }

            .commands.add(command)
        }

        .submissions.add(RecordedSubmission{commands: .commands, uniforms: .uniforms})
    }

    mtd impl readTarget(target: Prism.TargetHandle)->Pixel.Image fail
    {
        Swag.require(.owns(target.id, .Target), "an unknown target is read")
        var result: #returntype
        return result
    }
}
