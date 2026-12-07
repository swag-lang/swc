#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core

private func paintClipStateTransitionScene(painter: *Painter)
{
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)

    painter.pushState()
    painter.setClippingRect({2, 2, 10, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.Red)
    painter.popState()
    painter.fillRect({0, 0, 1, 1}, Argb.Blue)

    painter.setClippingRect({16, 2, 12, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.Green)
    painter.pushState()
    painter.translateTransform(0.25, 0)
    painter.popState()
    painter.fillRect({17, 3, 2, 2}, Argb.Yellow)

    painter.setClippingRect({28, 16, 8, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.White)
    painter.pushState()
    painter.resetClippingRect()
    painter.popState()
    painter.fillRect({29, 17, 2, 2}, Argb.Cyan)

    painter.setClippingRect({36, 16, 8, 8})
    var layer: Layer
    layer.begin(painter, {width: 8, height: 8})
    painter.fillRect({0, 0, 8, 8}, Argb.Magenta)
    layer.end()
    var draw: LayerDrawInfo
    draw.dstRect = {36, 16, 8, 8}
    layer.draw(draw)
    painter.resetClippingRect()
}

#[Swag.TestTag("integration.renderer.opengl")]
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

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, Width, Height)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    var target = gpu.createRenderTarget(Width, Height)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)
    var oglPainter = Painter.create(gpu)
    oglPainter.begin()
    oglPainter.bindRenderTarget(ref target)
    paintClipStateTransitionScene(ref oglPainter)
    oglPainter.unbindRenderTarget()
    oglPainter.end()
    expect gpu.draw(ref oglPainter)
    let actual = gpu.readRenderTarget(ref target, 0, 0, Width, Height)
    gpu.unbindRenderTarget()
    gpu.end()

    Testing.assertImagesNear(ref expected, ref actual, "clip.state.ogl", {maxChannelDelta: 0})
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
}
