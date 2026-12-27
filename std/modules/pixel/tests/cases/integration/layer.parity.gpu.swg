#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, RenderLayerWidth, RenderLayerHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let expected = renderLayerParityScene(reference).convertedTo(.RGB8)
    let actual   = renderLayerParityScene(gpu).convertedTo(.RGB8)
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.layer.cpu-vulkan", {maxChannelDelta: 4})
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(12, 8)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target, paintAlpha: true)
        painter.setColorMaskFull()
        painter.clear(Argb.Zero)
        painter.setColorMaskColor()
        painter.setBlendingMode(.Alpha)

        painter.startClippingRegion()
        painter.fillRect({1, 1, 3, 5}, Argb.White)
        painter.endClippingRegion()
        painter.fillRect({0, 0, 12, 8}, Color.fromArgb(100, Argb.Red))
        painter.resetClippingRegion()

        painter.startClippingRegion()
        painter.fillRect({6, 2, 5, 5}, Argb.White)
        painter.endClippingRegion()
        painter.setClippingRect({7, 0, 4, 8})
        painter.fillRect({0, 0, 12, 8}, Color.fromArgb(160, Argb.Blue))
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, 12, 8)
    }

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 12, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let expected = scene(reference)
    let actual   = scene(gpu)
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.layer.clips.cpu-vulkan", {maxChannelDelta: 1})
    Swag.require(actual.pixelColor(2, 2).a == 100)
    Swag.require(actual.pixelColor(6, 3).a == 0)
    Swag.require(actual.pixelColor(7, 3).a == 160)
    Swag.require(device.stats().validationMessages == 0)
}
