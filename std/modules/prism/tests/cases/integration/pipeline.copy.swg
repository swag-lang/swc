#global private

using Core, Core.Math, Gpu.Vulkan

// The HDR copy writes a single-sampled texture without depth. Its pipeline states that layout
// so Vulkan has no attachment variant to create on the frame that first draws the copy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var desc = Renderer.copyDesc()
    // Keep the real copy's raster state and attachments while using a fragment without texture
    // bindings, so the test isolates creation of its attachment variant.
    desc.shaders = {CoverScreenSwag, PaintSwag, name: "test.copyAttachments"}
    let pipeline = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(pipeline)
    let target = expect gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(target)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(target, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({target}, {})
    commands.setPipeline(pipeline)
    commands.setPushConstants(Vector4{0, 1, 0, 1})
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(target, .ColorTarget, .ShaderRead))
    let before = device.stats().variantMisses
    expect gpu.wait(expect submitList(gpu, ref commands))
    Swag.require(device.stats().variantMisses == before, "the HDR copy specializes its pipeline at first draw")
    let image = expect Prism.readTexture(gpu, {target})
    requireTexel(image, 2, 2, {0, 1, 0, 1}, 0.001)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
