#global public

using Core, Ogl

// Context side length of the private drawable: rendering goes to targets, never to it.
private const ContextSize = 16

// Vertex buffer slots a command list may bind.
private const MaxVertexSlots = 8_u32

// Emulation of the bindless model: the uniform block binding of the push constants, and the first
// texture unit and storage block binding of descriptor slots, past those pipelines bind by name.
private const PushConstantBlock   = "PrismPushConstants"
private const PushConstantBinding = 30_u32
private const SlotTextureUnit     = 16_u32
private const SlotStorageBinding  = 0_u32

// Descriptor slots of each kind a pipeline may declare: units 16 to 31 stay below the 48 combined
// units OpenGL 3.3 guarantees.
private const MaxDescriptorSlots = 16_u32

// Largest push constant block, the guarantee of Vulkan, so that what runs here runs everywhere.
private const MaxPushConstantBytes = 128_u32

// Entries of each emulated bindless table; the tables live on the CPU.
private const MaxTableEntries = 65536_u32

private struct OglBuffer
{
    name:   GLuint
    target: GLenum
    size:   u64
    memory: MemoryKind
    usage:  BufferUsage
    shadow: Array!{u8}     // CPU copy of upload and readback memory, which OpenGL 3.3 cannot keep mapped.
}

// One entry of an emulated bindless table; a zero id is a free entry.
private struct OglTableEntry
{
    id:     u32      // Texture, target, sampler or buffer named.
    target: bool     // Whether a texture entry names the color image of a target.
    offset: u64      // Start of a buffer range.
    size:   u64      // Bytes of a buffer range.
}

// Where a pipeline reads one descriptor index, and the binding it gets.
private struct OglSlot
{
    kind:          DescriptorKind
    offset:        u32
    samplerOffset: u32
    binding:       u32     // Texture unit or storage block binding.
}

// One submission of the single OpenGL timeline, and the fence it completes with.
private struct OglFence
{
    value: u64
    sync:  GLsync
}

private struct OglTarget
{
    framebuffer: GLuint     // Framebuffer drawn into, multisampled when `samples` exceeds one.
    color:       GLuint     // Color renderbuffer, unless a single-sample target draws into `texture`.
    depth:       GLuint
    resolve:     GLuint     // Single-sample framebuffer a multisampled color image resolves into.
    resolved:    GLuint     // Color renderbuffer of `resolve`, unless it holds `texture`.
    texture:     GLuint     // Single-sample color texture of a sampled target.
    width:       s32
    height:      s32
    samples:     s32
    desc:        TargetDesc     // Description, with the sample count chosen.
}

private struct OglPipeline
{
    program:         GLuint
    attributes:      Array!{VertexAttribute}
    cullMode:        CullMode
    frontFace:       FrontFace
    depthTest:       bool
    depthWrite:      bool
    depthCompare:    CompareOp
    colorWrite:      bool
    alphaToCoverage: bool
    blend:           BlendMode
    depthBias:       f32
    slopeBias:       f32
    compute:         bool
    slots:           Array!{OglSlot}
}

// One texture and the shape it was created with.
private struct OglTexture
{
    name:       GLuint
    target:     GLenum     // GL_TEXTURE_2D or GL_TEXTURE_CUBE_MAP.
    format:     TextureFormat
    width:      u32
    height:     u32
    levels:     u32
    renderable: bool
}

private struct OglVertexBinding
{
    buffer: GLuint
    stride: u32
    offset: u64
}

// Implements [[Prism.IDevice]] with OpenGL 3.3 in a private offscreen context, as the fallback of
// the explicit backends.
//
// [[Prism.OglDevice.open]] creates the context and makes it current on the calling thread. Use
// the device only on that thread, and close it there. The context draws nothing on screen:
// rendering goes to targets created with [[Prism.IDevice.createTarget]].
//
// OpenGL has one queue and tracks resource states itself: every queue runs on its single queue
// in submission order, barriers only order storage writes through `glMemoryBarrier`, and a
// ticket is a fence sync object. Bindless tables are emulated ([[Prism.BindlessModel.Emulated]]):
// the push constants live in the uniform block `PrismPushConstants` at binding 30, and the entries
// a draw indexes through its descriptor slots are bound before it, texture slots from unit 16 and
// buffer slots from storage binding 0. When the driver offers OpenGL 4.3, as Mesa and every
// desktop driver of the last decade do, the device adds compute pipelines, storage buffers and
// indirect draws and dispatches; it never needs more than 3.3 for the rest.
//
// The device has none of the features of the lighting of the explicit backends: storage
// textures, ray queries, 3D and array textures, sampled depth images and targets of several color
// images. Creating one fails, and so does submitting a command that needs one.
#[Swag.Opaque, Swag.NoCopy]
struct OglDevice
{
    renderer:      Pixel.RenderOgl
    context:       Pixel.RenderContext
    opened:        bool
    vertexArray:   GLuint
    uniforms:      GLuint
    maxSamples:    s32
    buffers:       Array!{OglBuffer}
    textures:      Array!{OglTexture}
    targets:       Array!{OglTarget}
    pipelines:     Array!{OglPipeline}
    samplers:      Array!{GLuint}
    texturePass:   GLuint     // Framebuffer of texture passes, attached to one view per pass.
    depthPass:     GLuint     // Framebuffer of depth passes, attached to one depth view per pass.
    maxAnisotropy: f32        // Largest anisotropy the driver filters, one without the extension.
    caps:          DeviceFeatures
    version:       s32                        // OpenGL version as major * 10 + minor.
    name:          String                     // Name reported in the features.
    tables:        [DescriptorTableCount] Array!{OglTableEntry}     // Emulated bindless tables, by descriptor kind; storage textures and acceleration structures stay empty.
    queryPools:    Array!{Array!{GLuint}}     // Query objects of each pool; an empty pool is free.
    fences:        Array!{OglFence}           // Submissions not known to be complete, oldest first.
    submitted:     u64                        // Value of the last submission.
    completed:     u64                        // Value of the last submission known to be complete.
}

impl OglDevice
{
    // Creates the offscreen OpenGL context and makes it current on the calling thread.
    //
    // Fails when the platform has no OpenGL 3.3 context to offer.
    func open()->*OglDevice fail
    {
        let result = Memory.new!{OglDevice}()
        defer #fail Memory.delete(result)

        result.renderer.setOffscreen()
        let gpu: Pixel.IRenderer = ref result.renderer
        result.context = try gpu.createContext(null, ContextSize, ContextSize)
        result.opened  = true
        gpu.setCurrentContext(result.context)
        glInitExtensions()

        // A core context draws nothing without a vertex array; one is enough for every pipeline.
        glGenVertexArrays(1, ref result.vertexArray)
        glBindVertexArray(result.vertexArray)
        glGenBuffers(1, ref result.uniforms)
        glGetIntegerv(GL_MAX_SAMPLES, ref result.maxSamples)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)

        // Cube maps filter across face edges, as Vulkan and Direct3D always do.
        glEnable(GL_TEXTURE_CUBE_MAP_SEAMLESS)
        glGenFramebuffers(1, ref result.texturePass)
        glGenFramebuffers(1, ref result.depthPass)
        result.maxAnisotropy = 1
        if hasExtension("GL_ARB_texture_filter_anisotropic") or hasExtension("GL_EXT_texture_filter_anisotropic")
        {
            glGetFloatv(GL_MAX_TEXTURE_MAX_ANISOTROPY, ref result.maxAnisotropy)
        }

        result.describe()
        return result
    }

    // Releases every resource, the context, and the device itself.
    func close(device: *OglDevice)
    {
        Memory.delete(device)
    }

    mtd opDrop()
    {
        if not .opened
        {
            return
        }

        let gpu: Pixel.IRenderer = ref .renderer
        gpu.setCurrentContext(.context)
        let device: IDevice = me
        for index in .buffers.count
        {
            device.destroyBuffer({cast(u32, index + 1)})
        }

        for index in .textures.count
        {
            device.destroyTexture({cast(u32, index + 1)})
        }

        for index in .targets.count
        {
            device.destroyTarget({cast(u32, index + 1)})
        }

        for index in .pipelines.count
        {
            device.destroyPipeline({cast(u32, index + 1)})
        }

        for index in .samplers.count
        {
            device.destroySampler({cast(u32, index + 1)})
        }

        for index in .queryPools.count
        {
            device.destroyQueryPool({cast(u32, index + 1)})
        }

        for fence in .fences
        {
            glDeleteSync(fence.sync)
        }

        glDeleteFramebuffers(1, ref .texturePass)
        glDeleteFramebuffers(1, ref .depthPass)
        glDeleteBuffers(1, ref .uniforms)
        glDeleteVertexArrays(1, ref .vertexArray)
        gpu.deleteContext(ref .context)
    }
}

private impl OglDevice
{
    // Reads the version of the context and fills the features it offers.
    mtd describe()
    {
        var major, minor: GLint
        glGetIntegerv(GL_MAJOR_VERSION, ref major)
        glGetIntegerv(GL_MINOR_VERSION, ref minor)
        .version = major * 10 + minor

        let renderer = glGetString(GL_RENDERER)
        .name = Format.toString("OpenGL %.% (%)", major, minor, renderer ? cast(string, cast(const cstring, renderer)) : "unknown")

        // Each table starts with its null entry.
        for ref table in .tables
        {
            table.clear()
            table.add(OglTableEntry{})
        }

        let modern = .version >= 43
        var storageBindings: GLint
        if modern
        {
            glGetIntegerv(GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS, ref storageBindings)
        }

        with ref .caps
        {
            .name                 = me.name
            .shaderLanguage       = .Glsl
            .bindless             = .Emulated
            .compute              = modern
            .storageBuffers       = modern
            .indirect             = modern
            .timestamps           = true
            .maxPushConstantBytes = MaxPushConstantBytes
            .maxBindlessTextures  = MaxTableEntries
            .maxBindlessSamplers  = MaxTableEntries
            .maxBindlessBuffers   = modern ? MaxTableEntries : 0
            .maxDescriptorSlots   = MaxDescriptorSlots
            .maxColorImages       = 1
        }

        if modern
        {
            .caps.maxDescriptorSlots = Math.min(MaxDescriptorSlots, cast(u32, storageBindings))
        }
    }

    // Returns a free slot of `table`, growing it, and the handle id naming that slot.
    func allocate!{T}(table: *Array!{T}, isFree: func(*const T)->bool)->u32
    {
        for index in table.count where isFree(ref (deref table)[index])
        {
            return cast(u32, index + 1)
        }

        table.resize(table.count + 1)
        return cast(u32, table.count)
    }

    mtd buffer(handle: BufferHandle)->*OglBuffer fail
    {
        if not handle.id or handle.id > .buffers.count or not .buffers[handle.id - 1].name
        {
            fail Errors.BadParameterError{"the command list names a buffer this device does not own"}
        }

        return ref .buffers[handle.id - 1]
    }

    mtd target(handle: TargetHandle)->*OglTarget fail
    {
        if not handle.id or handle.id > .targets.count or not .targets[handle.id - 1].framebuffer
        {
            fail Errors.BadParameterError{"the command list names a target this device does not own"}
        }

        return ref .targets[handle.id - 1]
    }

    mtd pipeline(handle: PipelineHandle)->*OglPipeline fail
    {
        if not handle.id or handle.id > .pipelines.count or not .pipelines[handle.id - 1].program
        {
            fail Errors.BadParameterError{"the command list names a pipeline this device does not own"}
        }

        return ref .pipelines[handle.id - 1]
    }

    mtd texture(handle: TextureHandle)->*OglTexture fail
    {
        if not handle.id or handle.id > .textures.count or not .textures[handle.id - 1].name
        {
            fail Errors.BadParameterError{"the command list names a texture this device does not own"}
        }

        return ref .textures[handle.id - 1]
    }

    mtd sampler(handle: SamplerHandle)->GLuint fail
    {
        if handle.id > .samplers.count or (handle.id and not .samplers[handle.id - 1])
        {
            fail Errors.BadParameterError{"the command list names a sampler this device does not own"}
        }

        return handle.id ? .samplers[handle.id - 1] : 0
    }

    // Returns the texture of `view` once its level and face are checked, and the size of that level.
    mtd textureView(view: TextureView)->(*OglTexture, s32, s32) fail
    {
        let texture = try .texture(view.texture)
        let faces   = texture.target == GL_TEXTURE_CUBE_MAP ? 6_u32 : 1_u32
        if view.level >= texture.levels or view.face >= faces or view.layer != 0
        {
            fail Errors.BadParameterError{"the texture view names a level or a face the texture does not have"}
        }

        let width  = cast(s32, Math.max(texture.width >> view.level, 1))
        let height = cast(s32, Math.max(texture.height >> view.level, 1))
        return (texture, width, height)
    }

    // Returns the target that uploads, reads or draws face `face` of `texture`.
    func faceTarget(texture: *const OglTexture, face: u32)->GLenum
    {
        return texture.target == GL_TEXTURE_CUBE_MAP ? GL_TEXTURE_CUBE_MAP_POSITIVE_X + face : GL_TEXTURE_2D
    }

    // Returns the internal format, the pixel format and the pixel type of `format`.
    func textureFormat(format: TextureFormat)->(GLenum, GLenum, GLenum)
    {
        switch format
        {
        case .Rgba8:        return (GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE)
        case .Rgba8Srgb:    return (GL_SRGB8_ALPHA8, GL_RGBA, GL_UNSIGNED_BYTE)
        case .Rgba16Float:  return (GL_RGBA16F, GL_RGBA, GL_HALF_FLOAT)
        case .Rgba32Float:  return (GL_RGBA32F, GL_RGBA, GL_FLOAT)
        case .Rg16Float:    return (GL_RG16F, GL_RG, GL_HALF_FLOAT)
        case .Depth32Float: return (GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT, GL_FLOAT)
        case .R8:           return (GL_R8, GL_RED, GL_UNSIGNED_BYTE)
        case .R16Float:     return (GL_R16F, GL_RED, GL_HALF_FLOAT)
        case .R32Float:     return (GL_R32F, GL_RED, GL_FLOAT)
        case .Rg32Float:    return (GL_RG32F, GL_RG, GL_FLOAT)
        case .R32Uint:      return (GL_R32UI, GL_RED_INTEGER, GL_UNSIGNED_INT)
        case .Rg11B10Float: return (GL_R11F_G11F_B10F, GL_RGB, GL_UNSIGNED_INT_10F_11F_11F_REV)
        case .Rgb10A2:      return (GL_RGB10_A2, GL_RGBA, GL_UNSIGNED_INT_2_10_10_10_REV)
        }
    }

    func addressMode(mode: AddressMode)->GLint
    {
        switch mode
        {
        case .Repeat:         return cast(GLint, GL_REPEAT)
        case .MirroredRepeat: return cast(GLint, GL_MIRRORED_REPEAT)
        case .ClampToEdge:    return cast(GLint, GL_CLAMP_TO_EDGE)
        }
    }

    func compareOp(op: CompareOp)->GLenum
    {
        switch op
        {
        case .Less:      return GL_LESS
        case .LessEqual: return GL_LEQUAL
        case .Equal:     return GL_EQUAL
        case .Greater:   return GL_GREATER
        case .Always:    return GL_ALWAYS
        }
    }

    func minFilter(filter: FilterMode, mipFilter: MipFilterMode)->GLint
    {
        let linear = filter == .Linear
        switch mipFilter
        {
        case .None:    return cast(GLint, linear ? GL_LINEAR : GL_NEAREST)
        case .Nearest: return cast(GLint, linear ? GL_LINEAR_MIPMAP_NEAREST : GL_NEAREST_MIPMAP_NEAREST)
        case .Linear:  return cast(GLint, linear ? GL_LINEAR_MIPMAP_LINEAR : GL_NEAREST_MIPMAP_LINEAR)
        }
    }

    func hasExtension(name: string)->bool
    {
        var count: GLint
        glGetIntegerv(GL_NUM_EXTENSIONS, ref count)
        for index in count
        {
            let value = glGetStringi(GL_EXTENSIONS, cast(GLuint, index))
            if value and cast(string, cast(const cstring, value)) == name
            {
                return true
            }
        }

        return false
    }

    // Fails with the driver's log when `shader` did not compile.
    func compileShader(kind: GLenum, source: string, stage: string)->GLuint fail
    {
        if not source.count
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the pipeline has no GLSL % stage", stage))}
        }

        let shader = glCreateShader(kind)
        defer #fail glDeleteShader(shader)
        var pointer = cast(maybe *const GLchar, source.buffer)
        var length  = cast(GLint, source.count)
        glShaderSource(shader, 1, ref pointer, ref length)
        glCompileShader(shader)

        var status: GLint
        glGetShaderiv(shader, GL_COMPILE_STATUS, ref status)
        if status
        {
            return shader
        }

        var logLength: GLint
        glGetShaderiv(shader, GL_INFO_LOG_LENGTH, ref logLength)
        var log: String
        log.reserve(cast(u64, logLength) + 1)
        var written: GLsizei
        glGetShaderInfoLog(shader, logLength, ref written, log.buffer)
        log.length = cast(u64, written)
        fail Swag.SystemError{Errors.mkString(Format.toString("cannot compile the GLSL % stage: %", stage, log))}
    }

    // Fails with the driver's log when `program` did not link.
    func checkLinked(program: GLuint) fail
    {
        var status: GLint
        glGetProgramiv(program, GL_LINK_STATUS, ref status)
        if status
        {
            return
        }

        var logLength: GLint
        glGetProgramiv(program, GL_INFO_LOG_LENGTH, ref logLength)
        var log: String
        log.reserve(cast(u64, logLength) + 1)
        var written: GLsizei
        glGetProgramInfoLog(program, logLength, ref written, log.buffer)
        log.length = cast(u64, written)
        fail Swag.SystemError{Errors.mkString(Format.toString("cannot link the GLSL program: %", log))}
    }

    mtd queryPool(handle: QueryPoolHandle)->*Array!{GLuint} fail
    {
        if not handle.id or handle.id > .queryPools.count or .queryPools[handle.id - 1].isEmpty()
        {
            fail Errors.BadParameterError{"the command list names a query pool this device does not own"}
        }

        return ref .queryPools[handle.id - 1]
    }

    // Returns the live entry of an emulated table that `descriptor` names.
    mtd entry(descriptor: Descriptor)->*OglTableEntry fail
    {
        let table = ref .tables[cast(u32, descriptor.kind)]
        if not descriptor.index or descriptor.index >= table.count or not table[descriptor.index].id
        {
            fail Errors.BadParameterError{"a descriptor names an entry its table does not hold"}
        }

        return ref table[descriptor.index]
    }

    // Writes an entry into the table of `kind` and returns its descriptor.
    mtd addEntry(kind: DescriptorKind, entry: OglTableEntry)->Descriptor fail
    {
        let table = ref .tables[cast(u32, kind)]
        for index in 1 until table.count where not table[index].id
        {
            table[index] = entry
            return {kind, cast(u32, index)}
        }

        if table.count >= MaxTableEntries
        {
            fail Swag.SystemError{"the bindless table is full"}
        }

        table.add(entry)
        return {kind, cast(u32, table.count - 1)}
    }

    // Gives the descriptor slots of `program` their units and bindings, and records them.
    func bindSlots(program: GLuint, slots: [..] const DescriptorSlot, pushConstantBytes: u32, result: *Array!{OglSlot}) fail
    {
        if pushConstantBytes > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
        }

        let blockName = String.from(PushConstantBlock)
        let pushBlock = glGetUniformBlockIndex(program, blockName.buffer)
        if pushBlock != GL_INVALID_INDEX
        {
            glUniformBlockBinding(program, pushBlock, PushConstantBinding)
        }

        var textures, buffers: u32
        for slot in slots
        {
            let terminated = String.from(slot.name)
            if slot.offset + 4 > pushConstantBytes or (slot.samplerOffset != Swag.U32.Max and slot.samplerOffset + 4 > pushConstantBytes)
            {
                fail Errors.BadParameterError{"a descriptor slot reads past the push constants of the pipeline"}
            }

            switch slot.kind
            {
            case .Texture:
                if textures >= MaxDescriptorSlots
                {
                    fail Errors.BadParameterError{"the pipeline declares more texture slots than the device binds"}
                }

                let unit = SlotTextureUnit + textures
                glUniform1i(glGetUniformLocation(program, terminated.buffer), cast(GLint, unit))
                result.add(OglSlot{.Texture, slot.offset, slot.samplerOffset, unit})
                textures += 1

            case .Buffer:
                if buffers >= MaxDescriptorSlots
                {
                    fail Errors.BadParameterError{"the pipeline declares more buffer slots than the device binds"}
                }

                let binding = SlotStorageBinding + buffers
                let index   = glGetProgramResourceIndex(program, GL_SHADER_STORAGE_BLOCK, terminated.buffer)
                if index != GL_INVALID_INDEX
                {
                    glShaderStorageBlockBinding(program, index, binding)
                }

                result.add(OglSlot{.Buffer, slot.offset, Swag.U32.Max, binding})
                buffers += 1

            case .Sampler:
                fail Errors.BadParameterError{"a descriptor slot indexes the sampler table; samplers go with a texture slot"}

            case .StorageTexture:
                fail Swag.SystemError{"the OpenGL device has no storage textures"}

            case .AccelerationStructure:
                fail Swag.SystemError{"the OpenGL device has no ray queries"}
            }
        }
    }

    // Binds the table entries the slots of `pipeline` index, read from the push constants at
    // `push` in `data`.
    mtd applySlots(pipeline: *const OglPipeline, data: [..] const u8, push: u64, pushSize: u64) fail
    {
        func index(data: [..] const u8, push, pushSize: u64, offset: u32)->u32
        {
            if offset + 4 > pushSize
            {
                return 0
            }

            var result: u32
            Memory.copy(ref result, data.buffer + push + offset, 4)
            return result
        }

        for slot in pipeline.slots
        {
            let value = index(data, push, pushSize, slot.offset)
            switch slot.kind
            {
            case .Texture:
                glActiveTexture(GL_TEXTURE0 + slot.binding)
                if not value
                {
                    glBindTexture(GL_TEXTURE_2D, 0)
                    glBindSampler(slot.binding, 0)
                    continue
                }

                let entry = try .entry({.Texture, value})
                if entry.target
                {
                    let target = try .target({entry.id})
                    glBindTexture(GL_TEXTURE_2D, target.texture)
                }
                else
                {
                    let texture = try .texture({entry.id})
                    glBindTexture(texture.target, texture.name)
                }

                var sampler: GLuint
                if slot.samplerOffset != Swag.U32.Max
                {
                    let samplerIndex = index(data, push, pushSize, slot.samplerOffset)
                    if samplerIndex
                    {
                        sampler = try .sampler({(try .entry({.Sampler, samplerIndex})).id})
                    }
                }

                glBindSampler(slot.binding, sampler)

            case .Buffer:
                if not value
                {
                    glBindBufferBase(GL_SHADER_STORAGE_BUFFER, slot.binding, 0)
                    continue
                }

                let entry  = try .entry({.Buffer, value})
                let buffer = try .buffer({entry.id})
                let size   = entry.size ? entry.size : buffer.size - entry.offset
                glBindBufferRange(GL_SHADER_STORAGE_BUFFER, slot.binding, buffer.name, cast(GLintptr, entry.offset), cast(GLsizeiptr, size))

            default:
                break
            }
        }
    }

    // Returns the memory barrier bits that make storage writes visible to the accesses of `state`.
    func barrierBits(state: ResourceState)->GLbitfield
    {
        switch state
        {
        case .VertexInput:
            return GL_VERTEX_ATTRIB_ARRAY_BARRIER_BIT | GL_ELEMENT_ARRAY_BARRIER_BIT

        case .UniformRead:
            return GL_UNIFORM_BARRIER_BIT

        case .IndirectArgument:
            return GL_COMMAND_BARRIER_BIT

        case .ShaderRead:
            return GL_TEXTURE_FETCH_BARRIER_BIT |
                   GL_SHADER_STORAGE_BARRIER_BIT |
                   GL_SHADER_IMAGE_ACCESS_BARRIER_BIT

        case .ShaderWrite:
            return GL_SHADER_STORAGE_BARRIER_BIT | GL_SHADER_IMAGE_ACCESS_BARRIER_BIT

        case .ColorTarget, .DepthWrite, .DepthRead:
            return GL_FRAMEBUFFER_BARRIER_BIT

        case .CopySource, .CopyDest:
            return GL_BUFFER_UPDATE_BARRIER_BIT | GL_PIXEL_BUFFER_BARRIER_BIT | GL_TEXTURE_UPDATE_BARRIER_BIT

        case .AnyRead, .Undefined, .AccelerationInput, .AccelerationWrite, .AccelerationRead:
            return GL_ALL_BARRIER_BITS
        }
    }

    // Forgets the fences of submissions that are complete, oldest first, without waiting.
    mtd retire()
    {
        var done = 0_u64
        for fence in .fences
        {
            let status = glClientWaitSync(fence.sync, 0, 0)
            if status != GL_ALREADY_SIGNALED and status != GL_CONDITION_SATISFIED
            {
                break
            }

            glDeleteSync(fence.sync)
            .completed = fence.value
            done       += 1
        }

        .fences.removeAtOrdered(0, done)
    }

    // Runs the commands of one list, in order.
    mtd run(commands: *const CommandList) fail
    {
        // Every uniform block of the list goes to the GPU at once, then draws bind their range.
        glBindBuffer(GL_UNIFORM_BUFFER, .uniforms)
        glBufferData(GL_UNIFORM_BUFFER, cast(GLsizeiptr, commands.data.count), commands.data.buffer, GL_STREAM_DRAW)

        var bindings:   [MaxVertexSlots] OglVertexBinding
        var pipeline:   maybe *OglPipeline
        var pass:       maybe *OglTarget
        var enabled:    u32
        var indexWidth: u64    = 2
        var indexType:  GLenum = GL_UNSIGNED_SHORT
        var indexBase:  u64
        var pushOffset: u64     // Push constants of following draws and dispatches in `data`.
        var pushSize:   u64

        for command in commands.commands
        {
            switch command.kind
            {
            case .BeginPass:
                let target = try .target(command.target)
                pass = target
                glBindFramebuffer(GL_FRAMEBUFFER, target.framebuffer)
                glViewport(0, 0, target.width, target.height)
                if not command.keep
                {
                    glDepthMask(GL_TRUE)
                    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
                    glClearColor(command.clearColor.x, command.clearColor.y, command.clearColor.z, command.clearColor.w)
                    glClearDepth(command.clearDepth)
                    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT)
                }

            case .EndPass:

                // A sampled multisampled image is resolved once, for every pass that reads it.
                if pass and pass.texture and pass.resolve
                {
                    glBindFramebuffer(GL_READ_FRAMEBUFFER, pass.framebuffer)
                    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, pass.resolve)
                    glBlitFramebuffer(0, 0, pass.width, pass.height, 0, 0, pass.width, pass.height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
                }

                pass = null
                glDisable(GL_SCISSOR_TEST)
                glBindFramebuffer(GL_FRAMEBUFFER, 0)

            case .SetPipeline:
                pipeline = try .pipeline(command.pipeline)
                glUseProgram(pipeline.program)
                if pipeline.depthTest
                {
                    glEnable(GL_DEPTH_TEST)
                }
                else
                {
                    glDisable(GL_DEPTH_TEST)
                }

                if pipeline.cullMode == .Back
                {
                    glEnable(GL_CULL_FACE)
                }
                else
                {
                    glDisable(GL_CULL_FACE)
                }

                glFrontFace(pipeline.frontFace == .Clockwise ? GL_CW : GL_CCW)
                glDepthMask(pipeline.depthWrite ? GL_TRUE : GL_FALSE)
                glDepthFunc(compareOp(pipeline.depthCompare))
                let colorMask: GLboolean = pipeline.colorWrite ? GL_TRUE : GL_FALSE
                glColorMask(colorMask, colorMask, colorMask, colorMask)
                if pipeline.alphaToCoverage
                {
                    glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE)
                }
                else
                {
                    glDisable(GL_SAMPLE_ALPHA_TO_COVERAGE)
                }

                if pipeline.blend == .Alpha
                {
                    glEnable(GL_BLEND)
                    glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
                }
                else
                {
                    glDisable(GL_BLEND)
                }

                if pipeline.depthBias != 0 or pipeline.slopeBias != 0
                {
                    glEnable(GL_POLYGON_OFFSET_FILL)
                    glPolygonOffset(pipeline.slopeBias, pipeline.depthBias)
                }
                else
                {
                    glDisable(GL_POLYGON_OFFSET_FILL)
                }

            case .SetVertexBuffer:
                if command.slot >= MaxVertexSlots
                {
                    fail Errors.BadParameterError{"vertex buffer slots must be below 8"}
                }

                bindings[command.slot] = {buffer: (try .buffer(command.buffer)).name, stride: command.stride, offset: command.offset}

            case .SetIndexBuffer:
                glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, (try .buffer(command.buffer)).name)
                indexWidth = command.indexFormat == .U16 ? 2 : 4
                indexType  = command.indexFormat == .U16 ? GL_UNSIGNED_SHORT : GL_UNSIGNED_INT
                indexBase  = command.offset

            case .SetUniforms:
                glBindBufferRange(GL_UNIFORM_BUFFER, command.slot, .uniforms, cast(GLintptr, command.dataOffset), cast(GLsizeiptr, command.dataSize))

            case .SetTexture:
                let texture = try .texture(command.texture)
                glActiveTexture(GL_TEXTURE0 + command.slot)
                glBindTexture(texture.target, texture.name)
                glBindSampler(command.slot, try .sampler(command.sampler))

            case .SetTargetTexture:
                let target = try .target(command.target)
                if not target.texture
                {
                    fail Errors.BadParameterError{"the command list samples a target that was not created sampled"}
                }

                glActiveTexture(GL_TEXTURE0 + command.slot)
                glBindTexture(GL_TEXTURE_2D, target.texture)
                glBindSampler(command.slot, 0)

            case .Draw:
                try .prepareDraw(pipeline, bindings, ref enabled, commands, pushOffset, pushSize)
                glDrawArrays(GL_TRIANGLES, cast(GLint, command.first), cast(GLsizei, command.count))

            case .DrawIndexed:
                try .prepareDraw(pipeline, bindings, ref enabled, commands, pushOffset, pushSize)
                let offset = indexBase + command.first * indexWidth
                glDrawElementsBaseVertex(GL_TRIANGLES, cast(GLsizei, command.count), indexType, cast(maybe *const void, offset), command.baseVertex)

            case .DrawIndirect, .DrawIndexedIndirect:
                if not .caps.indirect
                {
                    fail Swag.SystemError{"the OpenGL context has no indirect draws: they need OpenGL 4.3"}
                }

                try .prepareDraw(pipeline, bindings, ref enabled, commands, pushOffset, pushSize)
                glBindBuffer(GL_DRAW_INDIRECT_BUFFER, (try .buffer(command.buffer)).name)
                let arguments = cast(maybe *const void, command.offset)
                if command.kind == .DrawIndirect
                {
                    glMultiDrawArraysIndirect(GL_TRIANGLES, arguments, cast(GLsizei, command.count), cast(GLsizei, command.stride))
                }
                else
                {
                    // Indirect arguments count their first index from the start of the index buffer.
                    if indexBase
                    {
                        fail Errors.BadParameterError{"an indexed indirect draw binds its index buffer at an offset"}
                    }

                    glMultiDrawElementsIndirect(GL_TRIANGLES, indexType, arguments, cast(GLsizei, command.count), cast(GLsizei, command.stride))
                }

                glBindBuffer(GL_DRAW_INDIRECT_BUFFER, 0)

            case .Dispatch, .DispatchIndirect:
                if not pipeline or not pipeline.compute
                {
                    fail Errors.BadParameterError{"a dispatch has no compute pipeline"}
                }

                try .applySlots(pipeline, commands.data.toSlice(), pushOffset, pushSize)
                if command.kind == .Dispatch
                {
                    glDispatchCompute(command.groups[0], command.groups[1], command.groups[2])
                }
                else
                {
                    glBindBuffer(GL_DISPATCH_INDIRECT_BUFFER, (try .buffer(command.buffer)).name)
                    glDispatchComputeIndirect(cast(GLintptr, command.offset))
                    glBindBuffer(GL_DISPATCH_INDIRECT_BUFFER, 0)
                }

            case .SetPushConstants:
                pushOffset = command.dataOffset
                pushSize   = command.dataSize
                glBindBufferRange(GL_UNIFORM_BUFFER, PushConstantBinding, .uniforms, cast(GLintptr, command.dataOffset), cast(GLsizeiptr, command.dataSize))

            case .Barrier:

                // OpenGL orders every access but those of shaders to storage, which only a memory
                // barrier makes visible; layouts and queues do not exist.
                var bits: GLbitfield
                for barrier in commands.barriersOf(command)
                {
                    if barrier.resource == .AccelerationStructure
                    {
                        fail Swag.SystemError{"the OpenGL device has no acceleration structures"}
                    }

                    if barrier.before == .ShaderWrite
                    {
                        bits |= barrierBits(barrier.after)
                    }
                }

                if bits and .caps.storageBuffers
                {
                    glMemoryBarrier(bits)
                }

            case .CopyBuffer:
                glBindBuffer(GL_COPY_READ_BUFFER, (try .buffer(command.buffer)).name)
                glBindBuffer(GL_COPY_WRITE_BUFFER, (try .buffer(command.destination)).name)
                glCopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, cast(GLintptr, command.offset), cast(GLintptr, command.dataOffset), cast(GLsizeiptr, command.size))
                glBindBuffer(GL_COPY_READ_BUFFER, 0)
                glBindBuffer(GL_COPY_WRITE_BUFFER, 0)

            case .CopyBufferToTexture:
                let source = try .buffer(command.buffer)
                let (texture, width, height) = try .textureView({command.texture, command.level, command.face, command.layer})
                let bytes  = cast(u64, width) * cast(u64, height) * texture.format.bytesPerTexel()
                if command.offset + bytes > source.size
                {
                    fail Errors.BadParameterError{"a copy to a texture reads past its buffer"}
                }

                let (_, pixelFormat, pixelType) = textureFormat(texture.format)
                glBindBuffer(GL_PIXEL_UNPACK_BUFFER, source.name)
                glBindTexture(texture.target, texture.name)
                glTexSubImage2D(faceTarget(texture, command.face), cast(GLint, command.level), 0, 0, width, height, pixelFormat, pixelType, cast(maybe *const void, command.offset))
                glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)

            case .WriteTimestamp:
                let queries = try .queryPool(command.pool)
                if command.first >= queries.count
                {
                    fail Errors.BadParameterError{"a timestamp is written past its query pool"}
                }

                glQueryCounter(queries[command.first], GL_TIMESTAMP)

            case .ResetQueries:
                discard try .queryPool(command.pool)

            case .BuildAccelerationStructure:
                fail Swag.SystemError{"the OpenGL device has no acceleration structures"}

            case .BeginTexturePass:
                if command.count > 1
                {
                    fail Swag.SystemError{"the OpenGL device draws into one color image per pass"}
                }

                let (texture, width, height) = try .textureView({command.texture, command.level, command.face, command.layer})
                if not texture.renderable
                {
                    fail Errors.BadParameterError{"a texture pass draws into a texture that is not renderable"}
                }

                glBindFramebuffer(GL_FRAMEBUFFER, .texturePass)
                glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, faceTarget(texture, command.face), texture.name, cast(GLint, command.level))
                if glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE
                {
                    glBindFramebuffer(GL_FRAMEBUFFER, 0)
                    fail Swag.SystemError{"the OpenGL driver cannot render to this texture format"}
                }

                glViewport(0, 0, width, height)
                glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
                glClearColor(command.clearColor.x, command.clearColor.y, command.clearColor.z, command.clearColor.w)
                glClear(GL_COLOR_BUFFER_BIT)

            case .GenerateMipmaps:
                let texture = try .texture(command.texture)
                glBindTexture(texture.target, texture.name)
                glGenerateMipmap(texture.target)

            case .BeginDepthPass:
                let (texture, width, height) = try .textureView({command.texture, command.level, command.face})
                if not texture.renderable or texture.format != .Depth32Float
                {
                    fail Errors.BadParameterError{"a depth pass draws into a texture that is not a renderable depth texture"}
                }

                let region = command.region
                let right  = region.width ? region.x + region.width : cast(u32, width)
                let top    = region.height ? region.y + region.height : cast(u32, height)
                if right > cast(u32, width) or top > cast(u32, height)
                {
                    fail Errors.BadParameterError{"a depth pass region passes the edge of its level"}
                }

                glBindFramebuffer(GL_FRAMEBUFFER, .depthPass)
                glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, faceTarget(texture, command.face), texture.name, cast(GLint, command.level))
                glDrawBuffer(GL_NONE)
                glReadBuffer(GL_NONE)
                if glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE
                {
                    glBindFramebuffer(GL_FRAMEBUFFER, 0)
                    fail Swag.SystemError{"the OpenGL driver cannot render to this depth texture"}
                }

                // Rows of a level go up from the first one, so the region maps directly.
                let x = cast(GLint, region.x)
                let y = cast(GLint, region.y)
                let w = cast(GLsizei, right - region.x)
                let h = cast(GLsizei, top - region.y)
                glViewport(x, y, w, h)
                glScissor(x, y, w, h)
                glEnable(GL_SCISSOR_TEST)
                glDepthMask(GL_TRUE)
                glClearDepth(command.clearDepth)
                glClear(GL_DEPTH_BUFFER_BIT)
            }
        }
    }

    // Binds what a draw of `pipeline` reads: its vertex buffers and its descriptor slots.
    mtd prepareDraw(pipeline: maybe *OglPipeline, bindings: [..] const OglVertexBinding, enabled: *u32, commands: *const CommandList, pushOffset, pushSize: u64) fail
    {
        if not pipeline or pipeline.compute
        {
            fail Errors.BadParameterError{"a draw has no graphics pipeline"}
        }

        applyAttributes(pipeline, bindings, enabled)
        try .applySlots(pipeline, commands.data.toSlice(), pushOffset, pushSize)
    }

    // Binds the vertex buffers of `bindings` to the attributes of `pipeline`.
    func applyAttributes(pipeline: *const OglPipeline, bindings: [..] const OglVertexBinding, enabled: *u32)
    {
        var wanted: u32
        for attribute in pipeline.attributes
        {
            let binding = bindings[attribute.slot]
            var components: GLint
            switch attribute.format
            {
            case .Float2: components = 2
            case .Float3: components = 3
            case .Float4: components = 4
            }

            glBindBuffer(GL_ARRAY_BUFFER, binding.buffer)
            glEnableVertexAttribArray(attribute.location)
            glVertexAttribPointer(attribute.location, components, GL_FLOAT, GL_FALSE, cast(GLsizei, binding.stride), cast(maybe *const void, binding.offset + attribute.offset))
            wanted |= 1_u32 << attribute.location
        }

        for location in 32 where (deref enabled & ~wanted) & (1_u32 << location)
        {
            glDisableVertexAttribArray(cast(GLuint, location))
        }

        deref enabled = wanted
    }
}

impl IDevice for OglDevice
{
    mtd impl features()->DeviceFeatures => .caps

    mtd impl createBuffer(usage: BufferUsage, data: [..] const u8)->BufferHandle fail
    {
        let id     = allocate(ref .buffers, func(b: *const OglBuffer)->bool => b.name == 0)
        let buffer = ref .buffers[id - 1]
        buffer.target = usage.has(.Index) ? GL_ELEMENT_ARRAY_BUFFER : GL_ARRAY_BUFFER
        buffer.size   = data.count
        buffer.usage  = usage
        buffer.memory = .Device
        glGenBuffers(1, ref buffer.name)
        glBindBuffer(buffer.target, buffer.name)
        glBufferData(buffer.target, cast(GLsizeiptr, data.count), data.buffer, GL_STATIC_DRAW)
        return {id}
    }

    mtd impl createBuffer(desc: BufferDesc, data: [..] const u8)->BufferHandle fail
    {
        if not desc.size or data.count > desc.size
        {
            fail Errors.BadParameterError{"a buffer has no size, or less than its initial data"}
        }

        if desc.usage.has(.Storage) and not .caps.storageBuffers
        {
            fail Swag.SystemError{"the OpenGL context has no storage buffers: they need OpenGL 4.3"}
        }

        if desc.usage.has(.Indirect) and not .caps.indirect
        {
            fail Swag.SystemError{"the OpenGL context has no indirect commands: they need OpenGL 4.3"}
        }

        // Every buffer is created through the copy target, which no vertex array state follows.
        let id     = allocate(ref .buffers, func(b: *const OglBuffer)->bool => b.name == 0)
        let buffer = ref .buffers[id - 1]
        buffer.target = desc.usage.has(.Index) ? GL_ELEMENT_ARRAY_BUFFER : GL_ARRAY_BUFFER
        buffer.size   = desc.size
        buffer.usage  = desc.usage
        buffer.memory = desc.memory
        var hint = GL_STATIC_DRAW
        switch desc.memory
        {
        case .Device:   hint = desc.usage.has(.Storage) ? GL_DYNAMIC_DRAW : GL_STATIC_DRAW
        case .Upload:   hint = GL_STREAM_DRAW
        case .Readback: hint = GL_STREAM_READ
        }

        glGenBuffers(1, ref buffer.name)
        glBindBuffer(GL_COPY_WRITE_BUFFER, buffer.name)
        glBufferData(GL_COPY_WRITE_BUFFER, cast(GLsizeiptr, desc.size), null, hint)
        if data.count
        {
            glBufferSubData(GL_COPY_WRITE_BUFFER, 0, cast(GLsizeiptr, data.count), data.buffer)
        }

        if desc.memory != .Device
        {
            buffer.shadow.resize(desc.size)
            if data.count
            {
                Memory.copy(buffer.shadow.storage(), data.buffer, data.count)
            }
        }

        glBindBuffer(GL_COPY_WRITE_BUFFER, 0)
        return {id}
    }

    mtd impl destroyBuffer(buffer: BufferHandle)
    {
        let owned = catch .buffer(buffer) { return; }
        glDeleteBuffers(1, ref owned.name)
        deref owned = {}
    }

    mtd impl mapBuffer(buffer: BufferHandle)->[..] u8 fail
    {
        let owned = try .buffer(buffer)
        if owned.memory == .Device
        {
            fail Errors.BadParameterError{"a buffer of device memory cannot be mapped"}
        }

        return owned.shadow.toSlice()
    }

    mtd impl flushBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.memory != .Upload or offset + size > owned.size
        {
            fail Errors.BadParameterError{"the flushed range is not in a buffer of upload memory"}
        }

        // OpenGL 3.3 keeps no buffer mapped: the written range of the CPU copy is uploaded now.
        glBindBuffer(GL_COPY_WRITE_BUFFER, owned.name)
        glBufferSubData(GL_COPY_WRITE_BUFFER, cast(GLintptr, offset), cast(GLsizeiptr, size), owned.shadow.buffer + offset)
        glBindBuffer(GL_COPY_WRITE_BUFFER, 0)
    }

    mtd impl invalidateBuffer(buffer: BufferHandle, offset, size: u64) fail
    {
        let owned = try .buffer(buffer)
        if owned.memory != .Readback or offset + size > owned.size
        {
            fail Errors.BadParameterError{"the invalidated range is not in a buffer of readback memory"}
        }

        glBindBuffer(GL_COPY_READ_BUFFER, owned.name)
        glGetBufferSubData(GL_COPY_READ_BUFFER, cast(GLintptr, offset), cast(GLsizeiptr, size), owned.shadow.buffer + offset)
        glBindBuffer(GL_COPY_READ_BUFFER, 0)
    }

    mtd impl bufferAddress(buffer: BufferHandle)->u64
    {
        discard buffer
        return 0
    }

    mtd impl createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail
    {
        if desc.dimension == .Texture3D or desc.dimension == .Array2D
        {
            fail Swag.SystemError{"the OpenGL device has no 3D or array textures"}
        }

        if desc.storage
        {
            fail Swag.SystemError{"the OpenGL device has no storage textures"}
        }

        let cube  = desc.dimension == .Cube
        let faces = cube ? 6_u32 : 1_u32
        if not desc.width or not desc.height or (cube and desc.width != desc.height)
        {
            fail Errors.BadParameterError{"texture dimensions must be positive, and equal for a cube"}
        }

        let faceBytes = cast(u64, desc.width) * desc.height * desc.format.bytesPerTexel()
        if pixels.count and pixels.count != faceBytes * faces
        {
            fail Errors.BadParameterError{"texture pixels do not match the texture size"}
        }

        // The full chain ends at one texel along the larger side.
        var fullChain = 1_u32
        while (Math.max(desc.width, desc.height) >> fullChain) != 0
        {
            fullChain += 1
        }

        var levels       = desc.levels ? Math.min(desc.levels, fullChain) : (desc.mipmaps ? fullChain : 1)
        let id           = allocate(ref .textures, func(t: *const OglTexture)->bool => t.name == 0)
        with let texture = ref .textures[id - 1]
        {
            .target     = cube ? GL_TEXTURE_CUBE_MAP : GL_TEXTURE_2D
            .format     = desc.format
            .width      = desc.width
            .height     = desc.height
            .levels     = levels
            .renderable = desc.renderable
            glGenTextures(1, ref .name)
            glBindTexture(.target, .name)
        }

        // Every level is allocated, so that a partial chain is complete and a level can be drawn.
        let (internalFormat, pixelFormat, pixelType) = textureFormat(desc.format)
        for level in levels
        {
            let width  = cast(GLsizei, Math.max(desc.width >> level, 1))
            let height = cast(GLsizei, Math.max(desc.height >> level, 1))
            for face in faces
            {
                let data = level == 0 and pixels.count ? pixels.buffer + face * faceBytes : null
                glTexImage2D(faceTarget(texture, face), cast(GLint, level), cast(GLint, internalFormat), width, height, 0, pixelFormat, pixelType, data)
            }
        }

        let wrap = cast(GLint, cube ? GL_CLAMP_TO_EDGE : GL_REPEAT)
        glTexParameteri(texture.target, GL_TEXTURE_BASE_LEVEL, 0)
        glTexParameteri(texture.target, GL_TEXTURE_MAX_LEVEL, cast(GLint, levels - 1))
        glTexParameteri(texture.target, GL_TEXTURE_WRAP_S, wrap)
        glTexParameteri(texture.target, GL_TEXTURE_WRAP_T, wrap)
        glTexParameteri(texture.target, GL_TEXTURE_WRAP_R, wrap)
        glTexParameteri(texture.target, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_LINEAR))
        glTexParameteri(texture.target, GL_TEXTURE_MIN_FILTER, minFilter(.Linear, levels > 1 ? .Linear : .None))
        if desc.mipmaps and pixels.count and levels > 1 and desc.format != .Depth32Float
        {
            glGenerateMipmap(texture.target)
        }

        return {id}
    }

    mtd impl destroyTexture(texture: TextureHandle)
    {
        let owned = catch .texture(texture) { return; }
        glDeleteTextures(1, ref owned.name)
        deref owned = {}
    }

    mtd impl writeTexture(view: TextureView, pixels: [..] const u8) fail
    {
        let (texture, width, height) = try .textureView(view)
        if pixels.count != cast(u64, width) * cast(u64, height) * texture.format.bytesPerTexel()
        {
            fail Errors.BadParameterError{"texture pixels do not match the size of the level"}
        }

        let (_, pixelFormat, pixelType) = textureFormat(texture.format)
        glBindTexture(texture.target, texture.name)
        glTexSubImage2D(faceTarget(texture, view.face), cast(GLint, view.level), 0, 0, width, height, pixelFormat, pixelType, pixels.buffer)
    }

    mtd impl readTexture(view: TextureView)->Pixel.Image fail
    {
        let (texture, width, height) = try .textureView(view)

        // OpenGL returns the first row first; Pixel.Image stores the bottom row first.
        var result = Pixel.Image.create(width, height, .RGBAF32)
        glBindTexture(texture.target, texture.name)
        if texture.format == .R32Uint
        {
            // Integer texels cannot convert to floats on the way out; red takes their value.
            var values: Array!{u32}
            values.resize(cast(u64, width) * cast(u64, height))
            glGetTexImage(faceTarget(texture, view.face), cast(GLint, view.level), GL_RED_INTEGER, GL_UNSIGNED_INT, values.storage())
            let texels = cast([*] f32, result.pixels.storage())
            for value, index in values
            {
                texels[index * 4]     = cast(f32, value)
                texels[index * 4 + 3] = 1
            }
        }
        else if texture.format == .Depth32Float
        {
            // Depth goes to red, as for the other formats without green, blue and alpha.
            var depths: Array!{f32}
            depths.resize(cast(u64, width) * cast(u64, height))
            glGetTexImage(faceTarget(texture, view.face), cast(GLint, view.level), GL_DEPTH_COMPONENT, GL_FLOAT, depths.storage())
            let texels = cast([*] f32, result.pixels.storage())
            for depth, index in depths
            {
                texels[index * 4]     = depth
                texels[index * 4 + 3] = 1
            }
        }
        else
        {
            glGetTexImage(faceTarget(texture, view.face), cast(GLint, view.level), GL_RGBA, GL_FLOAT, result.pixels.storage())
        }

        result.flip()
        return result
    }

    mtd impl createSampler(desc: SamplerDesc)->SamplerHandle fail
    {
        let id   = allocate(ref .samplers, func(s: *const GLuint)->bool => deref s == 0)
        let name = ref .samplers[id - 1]
        glGenSamplers(1, name)
        glSamplerParameteri(deref name, GL_TEXTURE_WRAP_S, addressMode(desc.addressU))
        glSamplerParameteri(deref name, GL_TEXTURE_WRAP_T, addressMode(desc.addressV))
        glSamplerParameteri(deref name, GL_TEXTURE_WRAP_R, addressMode(desc.addressW))
        glSamplerParameteri(deref name, GL_TEXTURE_MAG_FILTER, cast(GLint, desc.magFilter == .Linear ? GL_LINEAR : GL_NEAREST))
        glSamplerParameteri(deref name, GL_TEXTURE_MIN_FILTER, minFilter(desc.minFilter, desc.mipFilter))
        if .maxAnisotropy > 1
        {
            glSamplerParameterf(deref name, GL_TEXTURE_MAX_ANISOTROPY, Math.clamp(desc.maxAnisotropy, 1, .maxAnisotropy))
        }

        if desc.compare
        {
            glSamplerParameteri(deref name, GL_TEXTURE_COMPARE_MODE, cast(GLint, GL_COMPARE_REF_TO_TEXTURE))
            glSamplerParameteri(deref name, GL_TEXTURE_COMPARE_FUNC, cast(GLint, GL_LEQUAL))
        }

        return {id}
    }

    mtd impl destroySampler(sampler: SamplerHandle)
    {
        if not sampler.id
        {
            return
        }

        let name = catch .sampler(sampler) { return; }
        glDeleteSamplers(1, ref name)
        .samplers[sampler.id - 1] = 0
    }

    mtd impl createTarget(desc: TargetDesc)->TargetHandle fail
    {
        if not desc.width or not desc.height
        {
            fail Errors.BadParameterError{"target dimensions must be positive"}
        }

        if desc.colorCount != 1 or desc.sampledDepth
        {
            fail Swag.SystemError{"the OpenGL device has targets of one color image, and no sampled depth"}
        }

        let id     = allocate(ref .targets, func(t: *const OglTarget)->bool => t.framebuffer == 0)
        let target = ref .targets[id - 1]
        target.width        = cast(s32, desc.width)
        target.height       = cast(s32, desc.height)
        target.samples      = Math.clamp(cast(s32, desc.samples), 1, Math.max(.maxSamples, 1))
        target.desc         = desc
        target.desc.samples = cast(u32, target.samples)
        let (colorFormat, _, _) = textureFormat(desc.format)

        func attach(attachment: GLenum, format: GLenum, samples, width, height: s32)->GLuint
        {
            var renderbuffer: GLuint
            glGenRenderbuffers(1, ref renderbuffer)
            glBindRenderbuffer(GL_RENDERBUFFER, renderbuffer)
            if samples > 1
            {
                glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, format, width, height)
            }
            else
            {
                glRenderbufferStorage(GL_RENDERBUFFER, format, width, height)
            }

            glFramebufferRenderbuffer(GL_FRAMEBUFFER, attachment, GL_RENDERBUFFER, renderbuffer)
            return renderbuffer
        }

        // A sampled color image is a texture read without mips, texel for texel or filtered.
        func attachTexture(format: GLenum, width, height: s32)->GLuint
        {
            var texture: GLuint
            glGenTextures(1, ref texture)
            glBindTexture(GL_TEXTURE_2D, texture)
            glTexImage2D(GL_TEXTURE_2D, 0, cast(GLint, format), width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, null)
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, cast(GLint, GL_CLAMP_TO_EDGE))
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, cast(GLint, GL_CLAMP_TO_EDGE))
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_LINEAR))
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, cast(GLint, GL_LINEAR))
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0)
            return texture
        }

        glGenFramebuffers(1, ref target.framebuffer)
        glBindFramebuffer(GL_FRAMEBUFFER, target.framebuffer)
        if desc.sampled and target.samples == 1
        {
            target.texture = attachTexture(colorFormat, target.width, target.height)
        }
        else
        {
            target.color = attach(GL_COLOR_ATTACHMENT0, colorFormat, target.samples, target.width, target.height)
        }

        target.depth = attach(GL_DEPTH_ATTACHMENT, GL_DEPTH_COMPONENT24, target.samples, target.width, target.height)
        var complete = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE
        if target.samples > 1
        {
            glGenFramebuffers(1, ref target.resolve)
            glBindFramebuffer(GL_FRAMEBUFFER, target.resolve)
            if desc.sampled
            {
                target.texture = attachTexture(colorFormat, target.width, target.height)
            }
            else
            {
                target.resolved = attach(GL_COLOR_ATTACHMENT0, colorFormat, 1, target.width, target.height)
            }

            complete = complete and glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE
        }

        glBindFramebuffer(GL_FRAMEBUFFER, 0)
        if not complete
        {
            let device: IDevice = me
            device.destroyTarget({id})
            fail Swag.SystemError{"the OpenGL driver cannot render to a target of this color format with depth"}
        }

        return {id}
    }

    mtd impl destroyTarget(target: TargetHandle)
    {
        let owned = catch .target(target) { return; }
        glDeleteFramebuffers(1, ref owned.framebuffer)
        glDeleteRenderbuffers(1, ref owned.color)
        glDeleteRenderbuffers(1, ref owned.depth)
        if owned.resolve
        {
            glDeleteFramebuffers(1, ref owned.resolve)
            glDeleteRenderbuffers(1, ref owned.resolved)
        }

        if owned.texture
        {
            glDeleteTextures(1, ref owned.texture)
        }

        deref owned = {}
    }

    mtd impl targetDesc(target: TargetHandle)->TargetDesc fail
    {
        return (try .target(target)).desc
    }

    mtd impl createPipeline(desc: PipelineDesc)->PipelineHandle fail
    {
        let vertex = try compileShader(GL_VERTEX_SHADER, desc.shaders.glslVertex, "vertex")
        defer glDeleteShader(vertex)
        let fragment = try compileShader(GL_FRAGMENT_SHADER, desc.shaders.glslFragment, "fragment")
        defer glDeleteShader(fragment)

        let program = glCreateProgram()
        defer #fail glDeleteProgram(program)
        glAttachShader(program, vertex)
        glAttachShader(program, fragment)
        glLinkProgram(program)
        glDetachShader(program, vertex)
        glDetachShader(program, fragment)
        try checkLinked(program)

        // Blocks and samplers are bound once, by position in the description.
        glUseProgram(program)
        for name, binding in desc.uniformBlocks
        {
            let terminated = String.from(name)
            let index      = glGetUniformBlockIndex(program, terminated.buffer)
            if index != GL_INVALID_INDEX
            {
                glUniformBlockBinding(program, index, cast(GLuint, binding))
            }
        }

        for name, unit in desc.samplers
        {
            let terminated = String.from(name)
            glUniform1i(glGetUniformLocation(program, terminated.buffer), cast(GLint, unit))
        }

        for attribute in desc.attributes where attribute.location >= 32
        {
            fail Errors.BadParameterError{"vertex attribute locations must be below 32"}
        }

        var slots: Array!{OglSlot}
        try bindSlots(program, desc.descriptorSlots, desc.pushConstantBytes, ref slots)

        let id = allocate(ref .pipelines, func(p: *const OglPipeline)->bool => p.program == 0)
        with let pipeline = ref .pipelines[id - 1]
        {
            .program         = program
            .cullMode        = desc.cullMode
            .frontFace       = desc.frontFace
            .depthTest       = desc.depthTest
            .depthWrite      = desc.depthWrite
            .depthCompare    = desc.depthCompare
            .colorWrite      = desc.colorWrite
            .alphaToCoverage = desc.alphaToCoverage
            .blend           = desc.blend
            .depthBias       = desc.depthBias
            .slopeBias       = desc.slopeBias
            .compute         = false
            .slots           = #move slots
            .attributes.clear()
            .attributes.add(desc.attributes)
        }

        return {id}
    }

    mtd impl createComputePipeline(desc: ComputePipelineDesc)->PipelineHandle fail
    {
        if not .caps.compute
        {
            fail Swag.SystemError{"the OpenGL context has no compute pipelines: they need OpenGL 4.3"}
        }

        let shader = try compileShader(GL_COMPUTE_SHADER, desc.shaders.glslCompute, "compute")
        defer glDeleteShader(shader)
        let program = glCreateProgram()
        defer #fail glDeleteProgram(program)
        glAttachShader(program, shader)
        glLinkProgram(program)
        glDetachShader(program, shader)
        try checkLinked(program)

        glUseProgram(program)
        var slots: Array!{OglSlot}
        try bindSlots(program, desc.descriptorSlots, desc.pushConstantBytes, ref slots)

        let id = allocate(ref .pipelines, func(p: *const OglPipeline)->bool => p.program == 0)
        with let pipeline = ref .pipelines[id - 1]
        {
            .program = program
            .compute = true
            .slots   = #move slots
            .attributes.clear()
        }

        return {id}
    }

    mtd impl createTextureDescriptor(texture: TextureHandle)->Descriptor fail
    {
        discard try .texture(texture)
        return try .addEntry(.Texture, {id: texture.id})
    }

    mtd impl createTargetDescriptor(target: TargetHandle)->Descriptor fail
    {
        if not (try .target(target)).texture
        {
            fail Errors.BadParameterError{"a descriptor names a target that was not created sampled"}
        }

        return try .addEntry(.Texture, {id: target.id, target: true})
    }

    mtd impl createTargetColorDescriptor(target: TargetHandle, color: u32)->Descriptor fail
    {
        if color != 0
        {
            fail Errors.BadParameterError{"the target has no such color image"}
        }

        return try .createTargetDescriptor(target)
    }

    mtd impl createTargetDepthDescriptor(_: TargetHandle)->Descriptor fail
    {
        fail Swag.SystemError{"the OpenGL device has no sampled depth images"}
    }

    mtd impl createStorageTextureDescriptor(_: TextureHandle, _: u32)->Descriptor fail
    {
        fail Swag.SystemError{"the OpenGL device has no storage textures"}
    }

    mtd impl createAccelerationStructureDescriptor(_: AccelerationStructureHandle)->Descriptor fail
    {
        fail Swag.SystemError{"the OpenGL device has no acceleration structures"}
    }

    mtd impl createAccelerationStructure(_: AccelerationStructureDesc)->AccelerationStructureHandle fail
    {
        fail Swag.SystemError{"the OpenGL device has no acceleration structures"}
    }

    mtd impl destroyAccelerationStructure(_: AccelerationStructureHandle) {}

    mtd impl accelerationStructureAddress(_: AccelerationStructureHandle)->u64 => 0

    mtd impl createSamplerDescriptor(sampler: SamplerHandle)->Descriptor fail
    {
        if not sampler.isValid()
        {
            fail Errors.BadParameterError{"a sampler descriptor names no sampler"}
        }

        discard try .sampler(sampler)
        return try .addEntry(.Sampler, {id: sampler.id})
    }

    mtd impl createBufferDescriptor(buffer: BufferHandle, offset, size: u64)->Descriptor fail
    {
        if not .caps.storageBuffers
        {
            fail Swag.SystemError{"the OpenGL context has no storage buffers: they need OpenGL 4.3"}
        }

        let owned = try .buffer(buffer)
        if offset + size > owned.size or offset >= owned.size
        {
            fail Errors.BadParameterError{"a buffer descriptor reaches past its buffer"}
        }

        return try .addEntry(.Buffer, {id: buffer.id, offset: offset, size: size})
    }

    mtd impl destroyDescriptor(descriptor: Descriptor)
    {
        let entry = catch .entry(descriptor) { return; }
        deref entry = {}
    }

    mtd impl createQueryPool(count: u32)->QueryPoolHandle fail
    {
        if not count
        {
            fail Errors.BadParameterError{"a query pool holds at least one query"}
        }

        let id      = allocate(ref .queryPools, func(p: *const Array!{GLuint})->bool => p.isEmpty())
        let queries = ref .queryPools[id - 1]
        queries.resize(count)
        glGenQueries(cast(GLsizei, count), queries.buffer)
        return {id}
    }

    mtd impl destroyQueryPool(pool: QueryPoolHandle)
    {
        let queries = catch .queryPool(pool) { return; }
        glDeleteQueries(cast(GLsizei, queries.count), queries.buffer)
        queries.clear()
    }

    mtd impl readTimestamps(pool: QueryPoolHandle, first: u32, results: [..] u64) fail
    {
        let queries = try .queryPool(pool)
        if first + results.count > queries.count
        {
            fail Errors.BadParameterError{"the timestamps read leave the query pool"}
        }

        // OpenGL timestamps are nanoseconds already; reading one waits for it.
        for ref result, index in results
        {
            glGetQueryObjectui64v(queries[first + index], GL_QUERY_RESULT, result)
        }
    }

    mtd impl destroyPipeline(pipeline: PipelineHandle)
    {
        let owned = catch .pipeline(pipeline) { return; }
        glDeleteProgram(owned.program)
        deref owned = {}
    }

    mtd impl submit(commands: *const CommandList) fail
    {
        try .run(commands)
    }

    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
    {
        // Every queue is the one OpenGL queue, so waits are met by submission order.
        for list in desc.lists
        {
            try .run(list)
        }

        .submitted += 1
        .fences.add(OglFence{.submitted, glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)})
        glFlush()
        .retire()
        return {desc.queue, .submitted}
    }

    mtd impl isComplete(ticket: SubmitTicket)->bool
    {
        if ticket.value > .completed
        {
            .retire()
        }

        return ticket.value <= .completed
    }

    mtd impl wait(ticket: SubmitTicket) fail
    {
        while ticket.value > .completed
        {
            let fence  = .fences[0]
            let status = glClientWaitSync(fence.sync, GL_SYNC_FLUSH_COMMANDS_BIT, GL_TIMEOUT_IGNORED)
            if status == GL_WAIT_FAILED
            {
                fail Swag.SystemError{"the OpenGL driver failed to wait for a submission"}
            }

            glDeleteSync(fence.sync)
            .completed = fence.value
            .fences.removeAtOrdered(0)
        }
    }

    mtd impl readTarget(target: TargetHandle)->Pixel.Image fail
    {
        let owned  = try .target(target)
        var source = owned.framebuffer
        if owned.resolve
        {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, owned.framebuffer)
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, owned.resolve)
            glBlitFramebuffer(0, 0, owned.width, owned.height, 0, 0, owned.width, owned.height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
            source = owned.resolve
        }

        // OpenGL returns the bottom row first, which is the Pixel.Image row order.
        var result = Pixel.Image.create(owned.width, owned.height, .RGBA8)
        glBindFramebuffer(GL_READ_FRAMEBUFFER, source)
        glReadPixels(0, 0, owned.width, owned.height, GL_RGBA, GL_UNSIGNED_BYTE, result.pixels.storage())
        glBindFramebuffer(GL_FRAMEBUFFER, 0)
        return result
    }
}
