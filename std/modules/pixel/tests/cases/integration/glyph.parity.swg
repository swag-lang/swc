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
    var context        = expect gpu.createContext(null, RenderTextWidth, RenderTextHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let expected = renderTextParityScene(reference).convertedTo(.RGB8)
    let actual   = renderTextParityScene(gpu).convertedTo(.RGB8)
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.text.cpu-vulkan", {maxChannelDelta: 4})
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func renderScene(renderer: IRenderer)->Image
    {
        let bitmap = makeRenderParityFont(renderer, 20, .Bitmap)
        let msdf   = makeRenderParityFont(renderer, 32, .Msdf)
        var target = renderer.createRenderTarget(144, 82)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)

        for line in ["A", "Atlas"]
        {
            painter.begin()
            painter.bindRenderTarget(ref target)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            painter.clear(Argb.White)
            painter.setColorMaskColor()
            painter.setBlendingMode(.Alpha)
            painter.drawString(2, 4, line, bitmap, Color.fromArgb(Argb.MidnightBlue), .Underline)
            painter.drawString(2, 29, line, msdf, Color.fromArgb(Argb.Crimson), .DoubleUnderline)
            painter.unbindRenderTarget()
            painter.end()
            expect renderer.draw(ref painter)
        }

        return renderer.readRenderTarget(ref target, 0, 0, 144, 82).convertedTo(.RGB8)
    }

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 144, 82)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let expected = renderScene(reference)
    let actual   = renderScene(gpu)
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.text.atlas-update.cpu-vulkan", {maxChannelDelta: 4})
    Swag.require(device.stats().validationMessages == 0)
}
