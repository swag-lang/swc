#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

const GradientUploadTestWidth  = 192
const GradientUploadTestHeight = 64

func renderGradientUploadScene(renderer: IRenderer)->Image
{
    var target = renderer.createRenderTarget(GradientUploadTestWidth, GradientUploadTestHeight)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)

    var repeated = Brush.createLinearGradient({0, 0}, {64, 0}, Color.fromArgb(Argb.Red), Color.fromArgb(Argb.Blue))
    for index in 12
    {
        repeated.addGradientStop(cast(f32, (index + 1)) / 13.0,
                                 Color.fromRgb(cast(u8, (24 + index * 17)), cast(u8, (220 - index * 11)), cast(u8, (35 + index * 13))))
    }

    // Same 14-stop table, with different geometry and spread; only uniforms should change.
    painter.fillRect({0, 0, 64, 32}, repeated)
    repeated.gradientStart  = Math.Vector2{96, -16}
    repeated.gradientEnd    = Math.Vector2{96, 16}
    repeated.gradientSpread = .Repeat
    painter.fillRect({64, 0, 64, 32}, repeated)

    // Same count but a changed color must replace the cached stop table.
    repeated.gradientStart          = Math.Vector2{196, 0}
    repeated.gradientEnd            = Math.Vector2{128, 32}
    repeated.gradientSpread         = .Mirror
    repeated.gradientStops[6].color = Color.fromArgb(Argb.Yellow)
    painter.fillRect({128, 0, 64, 32}, repeated)

    // Grow the table beyond its initial capacity, reuse it across changed geometry, then change it again.
    var expanded = Brush.createLinearGradient({0, 32}, {64, 32}, Color.fromArgb(Argb.Black), Color.fromArgb(Argb.White))
    for index in 30
    {
        expanded.addGradientStop(cast(f32, (index + 1)) / 31.0,
                                 Color.fromRgb(cast(u8, (20 + index * 7)), cast(u8, (235 - index * 5)), cast(u8, (15 + index * 6))))
    }

    painter.fillRect({0, 32, 64, 32}, expanded)
    expanded.gradientStart  = Math.Vector2{96, 16}
    expanded.gradientEnd    = Math.Vector2{96, 80}
    expanded.gradientSpread = .Mirror
    painter.fillRect({64, 32, 64, 32}, expanded)
    expanded.gradientStops[16].color = Color.fromArgb(Argb.Magenta)
    painter.fillRect({128, 32, 64, 32}, expanded)

    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, GradientUploadTestWidth, GradientUploadTestHeight)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, GradientUploadTestWidth, GradientUploadTestHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let expected = renderGradientUploadScene(reference)
    let actual   = renderGradientUploadScene(gpu)
    Testing.assertRenderersAgree(ref expected, ref actual, "gradient.upload.ogl", {maxChannelDelta: 3})
}
