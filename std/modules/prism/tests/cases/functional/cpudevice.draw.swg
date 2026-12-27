#global private

using Core, Core.Math

// Returns the bytes of a u32 array.
func bytesOfWords(values: [..] const u32)->[..] const u8 => Swag.makeSlice(cast([*] const u8, values.buffer), cast(u64, values.count) * 4)

const DrawSource = """

    struct SolidCorner
    {
        position: F32x2
        color:    F32x3
    }

    struct SolidPoint
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4
        color:    F32x3
    }

    #[Swag.Shader(.Vertex)]
    func placeSolid(#[Swag.StageInput] corner: SolidCorner)->SolidPoint => {[corner.position.x, corner.position.y, 0, 1], corner.color}

    #[Swag.Shader(.Fragment)]
    func paintSolid(#[Swag.StageInput] point: SolidPoint)->F32x4 => withAlpha(point.color, 1)

    struct TexturedCorner
    {
        position: F32x3
        place:    F32x2
    }

    struct TexturedPoint
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4
        place:    F32x2
    }

    #[Swag.Shader(.Vertex)]
    func placeTextured(#[Swag.StageInput] corner: TexturedCorner)->TexturedPoint => {withAlpha(corner.position, 1), corner.place}

    struct TexturedPush
    {
        texture: u32
        sampler: u32
    }

    #[Swag.Shader(.Fragment)]
    func paintTextured(#[Swag.StageInput] point: TexturedPoint, push: TexturedPush)->F32x4
    {
        return Swag.Gpu.sample(textureAt(push.texture), samplerAt(push.sampler), point.place)
    }

    struct WordsPush
    {
        words: u32
        count: u32
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(4)]
    func writeWords(push: WordsPush)
    {
        let at = Swag.Gpu.globalInvocationId().x
        writableAt!{u32}(push.words)[at] = at * 3 + 1
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(4)]
    func writeRemainder(push: WordsPush)
    {
        writableAt!{u32}(push.words)[Swag.Gpu.globalInvocationId().x % push.count] = 1
    }

    """

// Returns the RGBA bytes of pixel (`x`, `y`) of an image, `y` counted from the bottom row.
func pixelAt(image: *const Pixel.Image, x, y: u32)->[4] u8
{
    let at = (cast(u64, y) * cast(u64, image.width) + x) * 4
    return [image.pixels[at], image.pixels[at + 1], image.pixels[at + 2], image.pixels[at + 3]]
}

// A colored triangle covers half of a target, a flat color exactly.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let attributes: [2] VertexAttribute = [VertexAttribute{0, .Float2, 0, 0}, VertexAttribute{1, .Float3, 0, 8}]
    let desc = PipelineDesc{shaders: {#run testStage("placeSolid", DrawSource), #run testStage("paintSolid", DrawSource), name: "test.solid"}, attributes: attributes,
                            cullMode: .None, depthTest: false}
    let pipeline = expect gpu.createPipeline(desc)

    // The lower left half of the target, in clip space, in one flat color.
    let vertices: [15] f32 = [-1, -1, 1, 0.5, 0, 1, -1, 1, 0.5, 0, -1, 1, 1, 0.5, 0]
    let buffer = expect gpu.createBuffer(BufferDesc{size: 60, usage: .Vertex}, bytesOf(vertices))
    let target = expect gpu.createTarget(TargetDesc{width: 8, height: 8})

    var list: CommandList
    list.beginPass(target, {0, 0, 1, 1})
    list.setPipeline(pipeline)
    list.setVertexBuffer(0, buffer, 20)
    list.draw(3)
    list.endPass()
    discard expect submitList(gpu, ref list)

    let image   = expect Prism.readTarget(gpu, target)
    var covered = 0
    for y in 8
    {
        for x in 8
        {
            let pixel = pixelAt(image, x, y)
            if pixel[0] == 255 and pixel[1] == 128 and pixel[2] == 0
            {
                covered += 1
            }
            else
            {
                Swag.require(pixel[0] == 0 and pixel[1] == 0 and pixel[2] == 255)
            }
        }
    }

    // The diagonal pixels are covered when their centers are inside: 8 * 7 / 2 + 4.
    Swag.require(covered == 28 or covered == 32 or covered == 36)
    gpu.destroyTarget(target)
    gpu.destroyBuffer(buffer)
    gpu.destroyPipeline(pipeline)
}

struct QuadPush
{
    texture: u32
    sampler: u32
}

// A near textured quad hides a far one drawn after it, the depth test decides, and texels are exact.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let attributes: [2] VertexAttribute = [VertexAttribute{0, .Float3, 0, 0}, VertexAttribute{1, .Float2, 0, 12}]
    let desc = PipelineDesc{shaders: {#run testStage("placeTextured", DrawSource), #run testStage("paintTextured", DrawSource), name: "test.textured"}, attributes: attributes,
                            cullMode: .None, pushConstantBytes: 8}
    let pipeline = expect gpu.createPipeline(desc)

    // A two by two texture: red, green on the bottom row of the image, blue, white above.
    let texels: [16] u8 = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
    let texture         = expect gpu.createTexture(TextureDesc{width: 2, height: 2, format: .Rgba8}, texels)
    let sampler         = expect gpu.createSampler(SamplerDesc{magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
    let textureIndex    = (expect gpu.createTextureDescriptor(texture)).index
    let samplerIndex    = (expect gpu.createSamplerDescriptor(sampler)).index

    // The near quad covers the left half at depth -0.5, the far one the whole target at 0.5, with
    // coordinates that read the texel at the lower right.
    let vertices: [60] f32 = [
        -1, -1, -0.5, 0, 0, 0, -1, -0.5, 1, 0, 0, 1, -0.5, 1, 1,
        -1, -1, -0.5, 0, 0, 0, 1, -0.5, 1, 1, -1, 1, -0.5, 0, 1,
        -1, -1, 0.5, 1, 1, 1, -1, 0.5, 1, 1, 1, 1, 0.5, 1, 1,
        -1, -1, 0.5, 1, 1, 1, 1, 0.5, 1, 1, -1, 1, 0.5, 1, 1]
    let buffer = expect gpu.createBuffer(BufferDesc{size: 240, usage: .Vertex}, bytesOf(vertices))
    let target = expect gpu.createTarget(TargetDesc{width: 8, height: 8})

    var list: CommandList
    list.beginPass(target, {0, 0, 0, 1})
    list.setPipeline(pipeline)
    list.setVertexBuffer(0, buffer, 20)
    list.setPushConstants(QuadPush{textureIndex, samplerIndex})
    list.draw(12)
    list.endPass()
    discard expect submitList(gpu, ref list)

    let image    = expect Prism.readTarget(gpu, target)
    var distinct = 0
    var left:  [4] u8
    var right: [4] u8
    for y in 8
    {
        left  = pixelAt(image, 1, y)
        right = pixelAt(image, 6, y)
        Swag.require(right[0] == 255 and right[1] == 255 and right[2] == 255)
        if left[0] != right[0] or left[1] != right[1] or left[2] != right[2]
        {
            distinct += 1
        }
    }

    Swag.require(distinct == 8)
    gpu.destroyTarget(target)
}

// A compute dispatch writes a storage buffer through the bindless table.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let pipeline = expect gpu.createComputePipeline(ComputePipelineDesc{shaders: {compute: #run testStage("writeWords", DrawSource), name: "test.writeWords"}, pushConstantBytes: 8})
    let buffer   = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage, memory: .Upload}, [])
    let index    = (expect gpu.createBufferDescriptor(buffer, 0, 0)).index

    var list: CommandList
    list.setPipeline(pipeline)
    list.setPushConstants([index, 0_u32])
    list.dispatch(2)
    discard expect submitList(gpu, ref list)

    let mapped = expect gpu.mapBuffer(buffer)
    for i in 8
    {
        let value = deref cast(*const u32, mapped.buffer + i * 4)
        Swag.require(value == cast(u32, i) * 3 + 1)
    }

    Swag.require(deref cast(*const u32, mapped.buffer + 32) == 0)
}

// A submission fails when a shader that it ran did something undefined, with the pipeline, the
// operation and the invocation, and the next submission starts again.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let pipeline = expect gpu.createComputePipeline(ComputePipelineDesc{shaders: {compute: #run testStage("writeRemainder", DrawSource), name: "test.writeRemainder"}, pushConstantBytes: 8})
    let buffer   = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage, memory: .Upload}, [])
    let index    = (expect gpu.createBufferDescriptor(buffer, 0, 0)).index

    func submitCount(gpu: IDevice, pipeline: PipelineHandle, slot, count: u32)->String
    {
        var list: CommandList
        list.setPipeline(pipeline)
        list.setPushConstants([slot, count])
        list.dispatch(1)
        var outcome: Swag.Error
        discard catch submitList(gpu, ref list) into outcome
        let err = outcome.value()
        return err ? String.from(Errors.message(err)) : String{}
    }

    let message = submitCount(gpu, pipeline, index, 0)
    Swag.require(message.contains("test.writeRemainder"))
    Swag.require(message.contains("OpUMod"))
    Swag.require(message.contains("divides by zero"))
    Swag.require(message.contains("invocation 0, 0, 0"))
    Swag.require(submitCount(gpu, pipeline, index, 4).isEmpty())
}
