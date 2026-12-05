#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core

const MultiStopGradientWidth  = 192
const MultiStopGradientHeight = 96

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    func renderScene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(MultiStopGradientWidth, MultiStopGradientHeight)
        defer renderer.deleteRenderTarget(&target)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(&target)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.clear(Color.fromArgb(255_u8, 24, 28, 36))

        var linear = Brush.createLinearGradient(-8, 0, 72, 0, Argb.OrangeRed, Argb.DodgerBlue, .Repeat)
        linear.addGradientStop(0.18, Color.fromArgb(Argb.Gold))
        linear.addGradientStop(0.52, Color.fromArgb(Argb.LimeGreen))
        linear.addGradientStop(0.82, Color.fromArgb(Argb.Crimson))
        painter.fillRect({0, 0, 64, 32}, linear)

        var threeStop = Brush.createLinearGradient(64, 32, 128, 32, Argb.CornflowerBlue, Argb.Goldenrod, .Clamp)
        threeStop.addGradientStop(0.5, Color.fromArgb(Argb.HotPink))
        painter.fillRect({64, 32, 64, 32}, threeStop)

        var radial = Brush.createRadialGradient(96, 16, 24, Argb.Gold, Argb.DarkViolet, .Mirror)
        radial.addGradientStop(0.4, Color.fromArgb(Argb.LimeGreen))
        radial.addGradientStop(0.4, Color.fromArgb(Argb.Crimson))
        radial.addGradientStop(0.62, Color.fromArgb(Argb.CornflowerBlue))
        radial.addGradientStop(0.78, Color.fromArgb(Argb.HotPink))
        radial.addGradientStop(0.91, Color.fromArgb(Argb.SpringGreen))
        radial.addGradientStop(0.97, Color.fromArgb(Argb.Goldenrod))
        painter.fillCircle(96, 16, 24, radial)

        var fourStop = Brush.createRadialGradient(160, 64, 28, Argb.DarkViolet, Argb.Gold, .Repeat)
        fourStop.addGradientStop(0.35, Color.fromArgb(Argb.Crimson))
        fourStop.addGradientStop(0.7, Color.fromArgb(Argb.LimeGreen))
        painter.fillCircle(160, 64, 28, fourStop)

        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(&painter)
        return renderer.readRenderTarget(&target, 0, 0, MultiStopGradientWidth, MultiStopGradientHeight)
    }

    var cpu:       RenderCpu
    let reference: IRenderer = &cpu
    reference.init()
    let expected = renderScene(reference)

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = &ogl
    var context        = expect gpu.createContext(null, MultiStopGradientWidth, MultiStopGradientHeight)
    defer gpu.deleteContext(&context)
    gpu.setCurrentContext(context)
    gpu.init()

    let actual = renderScene(gpu)
    gpu.end()
    Testing.assertImagesNear(&expected, &actual, "gradient.multistop.ogl", {maxChannelDelta: 3})
}
