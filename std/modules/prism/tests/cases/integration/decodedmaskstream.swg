#global private

using Core

const DecodedMaskFetch = #run testStage("fetchPixel", """
    struct FetchPush
    {
        texture: u32
        level:   s32
    }

    #[Swag.Shader.Fragment]
    func fetchPixel(push: FetchPush)->F32x4 => fetchTexel(push.texture, cast(S32x2, Swag.Shader.fragmentPosition().xy), push.level)
    """)

func fetchMaskTexels(gpu: IDevice, pipeline: PipelineHandle, texture, output: TextureHandle, level: u32)->Pixel.Image
{
    let entry = expect gpu.createTextureDescriptor(texture)
    defer gpu.destroyDescriptor(entry)
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.setPushConstants([entry.index, level])
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    return expect Prism.readTexture(gpu, {output})
}

// Interactive replacement preserves every sampled alpha value of the standalone
// streamed upload, including after a pending scene is replaced.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, DecodedMaskFetch, name: "test.DecodedMaskFetch"}, pushConstantBytes: 8, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 32, height: 16, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var executor: Swag.Executor
    executor.start("Decoded mask test")
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    expect renderer.upload(ref scene)
    Threading.waitUntil("the standalone mask is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle and renderer.isStreamingSettled()
    })
    let standalone = fetchMaskTexels(gpu, pipeline, renderer.colorTextures[0], output, 2)

    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null
    expect renderer.upload(ref scene)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    // Replace the scene while the first cook may still be queued or executing.
    expect renderer.upload(ref scene)
    scene.images.clear()
    Threading.waitUntil("the replacement mask is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle and renderer.isStreamingSettled()
    })

    let streamed = fetchMaskTexels(gpu, pipeline, renderer.colorTextures[0], output, 2)
    Swag.require(streamed.pixels.toSlice() == standalone.pixels.toSlice())
    Swag.require(device.stats().stateMismatches == 0)
}
