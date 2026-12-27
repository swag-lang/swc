#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// Invisible drawables share resources and survive deletion of the first context.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    Swag.require(not gpu.needsNativeWindow())
    var first  = expect gpu.createContext(null, 64, 48)
    var second = expect gpu.createContext(null, 32, 24, ref first)
    gpu.setCurrentContext(first)
    gpu.init()
    var target = gpu.createRenderTarget(32, 24)
    for context in [first, second]
    {
        gpu.begin(context)
        var painter = Painter.create(gpu)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Argb.Red)
        painter.unbindRenderTarget()
        painter.end()
        expect gpu.draw(ref painter)
        let pixels = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
        Swag.require(pixels.pixelColor(17, 13).argb == Argb.Red)
        gpu.end()
    }

    // A zero-sized drawable skips drawing, but a successful no-op submission must still return
    // queued transient targets to the pool before the painter discards its command stream.
    var zeroSized = first
    zeroSized.width = 0
    let transient = gpu.acquireRenderTarget(8, 8)
    gpu.begin(zeroSized)
    var releasePainter = Painter.create(gpu)
    releasePainter.begin()
    releasePainter.releaseRenderTarget(transient)
    releasePainter.end()
    expect gpu.draw(ref releasePainter)
    let reused = gpu.acquireRenderTarget(8, 8)
    Swag.require(reused == transient)
    gpu.releaseRenderTarget(reused)
    gpu.end()

    gpu.deleteContext(ref first)
    gpu.begin(second)
    let retained = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
    Swag.require(retained.pixelColor(17, 13).argb == Argb.Red)
    gpu.deleteRenderTarget(ref target)
    gpu.end()
    gpu.deleteContext(ref second)
    Swag.require(device.stats().validationMessages == 0)
}
