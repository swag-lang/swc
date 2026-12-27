#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 48
    const Height = 32
    var cpu: RenderCpu
    cpu.begin(Width, Height)
    let reference: IRenderer = ref cpu
    var cpuPainter = Painter.create(reference)
    cpuPainter.begin()
    paintClipStateTransitionScene(ref cpuPainter)
    cpuPainter.end()
    expect reference.draw(ref cpuPainter)
    reference.end()
    let expected = cpu.surfaceImage()

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
    var context        = expect gpu.createContext(null, Width, Height)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    var target = gpu.createRenderTarget(Width, Height)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)
    var gpuPainter = Painter.create(gpu)
    gpuPainter.begin()
    gpuPainter.bindRenderTarget(ref target)
    paintClipStateTransitionScene(ref gpuPainter)
    gpuPainter.unbindRenderTarget()
    gpuPainter.end()
    expect gpu.draw(ref gpuPainter)
    let actual = gpu.readRenderTarget(ref target, 0, 0, Width, Height)
    gpu.unbindRenderTarget()
    gpu.end()

    Testing.assertImagesNear(ref expected, ref actual, "clip.state.vulkan", {maxChannelDelta: 0})
    Swag.require(actual.pixelColor(0, 0) == Color.fromArgb(Argb.Blue))
    Swag.require(actual.pixelColor(2, 2) == Color.fromArgb(Argb.Red))
    Swag.require(actual.pixelColor(16, 2) == Color.fromArgb(Argb.Green))
    Swag.require(actual.pixelColor(17, 3) == Color.fromArgb(Argb.Yellow))
    Swag.require(actual.pixelColor(28, 16) == Color.fromArgb(Argb.White))
    Swag.require(actual.pixelColor(29, 17) == Color.fromArgb(Argb.Cyan))
    Swag.require(actual.pixelColor(35, 16) == Color.fromArgb(Argb.White))
    Swag.require(actual.pixelColor(36, 16) == Color.fromArgb(Argb.Magenta))
    Swag.require(actual.pixelColor(43, 23) == Color.fromArgb(Argb.Magenta))
    Swag.require(actual.pixelColor(44, 16) == Color.fromArgb(Argb.Black))
    Swag.require(device.stats().validationMessages == 0)
}
