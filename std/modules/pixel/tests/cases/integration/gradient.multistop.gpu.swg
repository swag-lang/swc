#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

const MultiStopGradientWidth  = 192
const MultiStopGradientHeight = 96

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func renderScene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(MultiStopGradientWidth, MultiStopGradientHeight)
        defer renderer.deleteRenderTarget(ref target)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.clear(Color.fromArgb(255_u8, 24, 28, 36))

        var fiveStop = Brush.createLinearGradient(0, 0, 64, 0, Argb.OrangeRed, Argb.DodgerBlue, .Repeat)
        fiveStop.addGradientStop(0.18, Color.fromArgb(Argb.Gold))
        fiveStop.addGradientStop(0.52, Color.fromArgb(Argb.LimeGreen))
        fiveStop.addGradientStop(0.82, Color.fromArgb(Argb.Crimson))
        painter.fillRect({0, 0, 64, 32}, fiveStop)

        var eightStop = Brush.createLinearGradient(64, 0, 128, 0, Argb.Gold, Argb.DarkViolet, .Mirror)
        eightStop.addGradientStop(0.12, Color.fromArgb(Argb.LimeGreen))
        eightStop.addGradientStop(0.28, Color.fromArgb(Argb.Crimson))
        eightStop.addGradientStop(0.4, Color.fromArgb(Argb.CornflowerBlue))
        eightStop.addGradientStop(0.4, Color.fromArgb(Argb.HotPink))
        eightStop.addGradientStop(0.62, Color.fromArgb(Argb.SpringGreen))
        eightStop.addGradientStop(0.82, Color.fromArgb(Argb.Goldenrod))
        painter.fillRect({64, 0, 64, 32}, eightStop)

        var threeStop = Brush.createLinearGradient(128, 0, 192, 0, Argb.CornflowerBlue, Argb.Goldenrod, .Clamp)
        threeStop.addGradientStop(0.5, Color.fromArgb(Argb.HotPink))
        painter.fillRect({128, 0, 64, 32}, threeStop)

        var fourStop = Brush.createLinearGradient(0, 32, 64, 32, Argb.DarkViolet, Argb.Gold, .Repeat)
        fourStop.addGradientStop(0.35, Color.fromArgb(Argb.Crimson))
        fourStop.addGradientStop(0.7, Color.fromArgb(Argb.LimeGreen))
        painter.fillRect({0, 32, 64, 32}, fourStop)

        var nineStop = Brush.createLinearGradient(64, 32, 128, 32, Argb.DarkViolet, Argb.Gold, .Repeat)
        nineStop.addGradientStop(0.15, Color.fromArgb(Argb.Crimson))
        nineStop.addGradientStop(0.3, Color.fromArgb(Argb.LimeGreen))
        nineStop.addGradientStop(0.45, Color.fromArgb(Argb.CornflowerBlue))
        nineStop.addGradientStop(0.45, Color.fromArgb(Argb.HotPink))
        nineStop.addGradientStop(0.65, Color.fromArgb(Argb.SpringGreen))
        nineStop.addGradientStop(0.8, Color.fromArgb(Argb.Goldenrod))
        nineStop.addGradientStop(0.93, Color.fromArgb(Argb.SlateBlue))
        painter.fillRect({64, 32, 64, 32}, nineStop)

        var twelveStop = Brush.createLinearGradient(128, 32, 192, 32, Argb.OrangeRed, Argb.DodgerBlue, .Clamp)
        twelveStop.addGradientStop(0.1, Color.fromArgb(Argb.Gold))
        twelveStop.addGradientStop(0.2, Color.fromArgb(Argb.LimeGreen))
        twelveStop.addGradientStop(0.3, Color.fromArgb(Argb.Crimson))
        twelveStop.addGradientStop(0.4, Color.fromArgb(Argb.CornflowerBlue))
        twelveStop.addGradientStop(0.4, Color.fromArgb(Argb.HotPink))
        twelveStop.addGradientStop(0.55, Color.fromArgb(Argb.SpringGreen))
        twelveStop.addGradientStop(0.65, Color.fromArgb(Argb.Goldenrod))
        twelveStop.addGradientStop(0.75, Color.fromArgb(Argb.SlateBlue))
        twelveStop.addGradientStop(0.85, Color.fromArgb(Argb.Tomato))
        twelveStop.addGradientStop(0.95, Color.fromArgb(Argb.Teal))
        painter.fillRect({128, 32, 64, 32}, twelveStop)

        var sixteenStop = Brush.createLinearGradient(0, 64, 64, 64, Argb.OrangeRed, Argb.DodgerBlue, .Mirror)
        sixteenStop.addGradientStop(0.08, Color.fromArgb(Argb.Gold))
        sixteenStop.addGradientStop(0.16, Color.fromArgb(Argb.LimeGreen))
        sixteenStop.addGradientStop(0.24, Color.fromArgb(Argb.Crimson))
        sixteenStop.addGradientStop(0.32, Color.fromArgb(Argb.CornflowerBlue))
        sixteenStop.addGradientStop(0.4, Color.fromArgb(Argb.HotPink))
        sixteenStop.addGradientStop(0.4, Color.fromArgb(Argb.SpringGreen))
        sixteenStop.addGradientStop(0.52, Color.fromArgb(Argb.Goldenrod))
        sixteenStop.addGradientStop(0.6, Color.fromArgb(Argb.SlateBlue))
        sixteenStop.addGradientStop(0.68, Color.fromArgb(Argb.Tomato))
        sixteenStop.addGradientStop(0.76, Color.fromArgb(Argb.Teal))
        sixteenStop.addGradientStop(0.84, Color.fromArgb(Argb.Chocolate))
        sixteenStop.addGradientStop(0.9, Color.fromArgb(Argb.Olive))
        sixteenStop.addGradientStop(0.95, Color.fromArgb(Argb.Indigo))
        sixteenStop.addGradientStop(1.0, Color.fromArgb(Argb.MediumVioletRed))
        painter.fillRect({0, 64, 64, 32}, sixteenStop)

        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, MultiStopGradientWidth, MultiStopGradientHeight)
    }

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    let expected = renderScene(reference)

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
    var context        = expect gpu.createContext(null, MultiStopGradientWidth, MultiStopGradientHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let actual = renderScene(gpu)
    gpu.end()
    Testing.assertImagesNear(ref expected, ref actual, "gradient.multistop.ogl", {maxChannelDelta: 3})
    Swag.require(device.stats().validationMessages == 0)
}
