#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

const TwoStopGradientWidth  = 192
const TwoStopGradientHeight = 96

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func renderScene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(TwoStopGradientWidth, TwoStopGradientHeight)
        defer renderer.deleteRenderTarget(ref target)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.clear(Color.fromArgb(255_u8, 24, 28, 36))

        var linear = Brush.createLinearGradient(-8, 0, 72, 0, Argb.OrangeRed, Argb.DodgerBlue)
        linear.gradientStops[0].offset = 0.25
        linear.gradientStops[1].offset = 0.75
        painter.fillRect({0, 0, 64, 32}, linear)

        let radial = Brush.createRadialGradient(96, 16, 24, Argb.Gold, Argb.DarkViolet)
        painter.fillCircle(96, 16, 24, radial)

        var oval = Brush.createRadialGradient(36, 61, 29, Argb.Yellow, Argb.DarkBlue)
        oval.radialTransform = {0.8, 0.21, -0.37, 1.32}
        painter.fillRect({0, 40, 72, 50}, oval)

        let sweep = Brush.createSweepGradient(160, 48, Argb.LimeGreen, Argb.Crimson, .Mirror)
        painter.fillCircle(160, 48, 36, sweep)

        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, TwoStopGradientWidth, TwoStopGradientHeight)
    }

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    let expected = renderScene(reference)

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, TwoStopGradientWidth, TwoStopGradientHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let actual = renderScene(gpu)
    gpu.end()
    Testing.assertImagesNear(ref expected, ref actual, "gradient.twostop.gpu", {maxChannelDelta: 3})
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func maskedScene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(11, 7)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.clear(Argb.Black)
        painter.startClippingRegion()
        painter.fillRect({2, 1, 7, 5}, Argb.White)
        painter.setClippingRegionMode(.Clear)
        painter.fillRect({4, 2, 2, 2}, Argb.White)
        painter.endClippingRegion()
        var brush = Brush.createLinearGradient(0, 0, 11, 0, Argb.OrangeRed, Argb.DodgerBlue)
        brush.addGradientStop(0.5, Argb.LimeGreen)
        painter.fillRect({0, 0, 11, 7}, brush)
        painter.resetClippingRegion()
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, 11, 7)
    }

    var cpu: RenderCpu
    let expected = maskedScene(ref cpu)

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 11, 7)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    let actual = maskedScene(gpu)

    Testing.assertImagesNear(ref expected, ref actual, "gradient.masked.gpu", {maxChannelDelta: 2})
    Swag.require(actual.pixelColor(4, 2) == Color.fromArgb(Argb.Black))
    Swag.require(actual.pixelColor(1, 3) == Color.fromArgb(Argb.Black))
    Swag.require(actual.pixelColor(6, 3) != Color.fromArgb(Argb.Black))
    Swag.require(device.stats().validationMessages == 0)
}
