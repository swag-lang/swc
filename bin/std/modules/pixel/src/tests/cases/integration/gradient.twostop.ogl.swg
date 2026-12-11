#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core

const TwoStopGradientWidth  = 192
const TwoStopGradientHeight = 96

#[Swag.TestTag("integration.renderer.opengl")]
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

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, TwoStopGradientWidth, TwoStopGradientHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let actual = renderScene(gpu)
    gpu.end()
    Testing.assertImagesNear(ref expected, ref actual, "gradient.twostop.ogl", {maxChannelDelta: 3})
}
