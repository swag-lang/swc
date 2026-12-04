#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Ogl

// Repeated one-rectangle streams exercise the vertex layout across submission boundaries.
func renderSmallSubmissions(renderer: IRenderer)->Image
{
    var target = renderer.createRenderTarget(64, 64)
    defer renderer.deleteRenderTarget(&target)

    var clear = Painter.create(renderer)
    clear.begin()
    clear.bindRenderTarget(&target)
    clear.setColorMaskFull()
    clear.setBlendingMode(.Copy)
    clear.clear(Argb.Black)
    clear.unbindRenderTarget()
    clear.end()
    expect renderer.draw(&clear)

    for row in 8
    {
        for column in 8
        {
            let color = Color.fromArgb(255_u8,
                                       cast(u8, column * 31),
                                       cast(u8, row * 31),
                                       cast(u8, (row + column) * 15))
            var painter = Painter.create(renderer)
            painter.begin()
            painter.bindRenderTarget(&target)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            painter.fillRect({cast(f32, column * 8), cast(f32, row * 8), 8, 8}, color)
            painter.unbindRenderTarget()
            painter.end()
            expect renderer.draw(&painter)
        }
    }

    return renderer.readRenderTarget(&target, 0, 0, 64, 64)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = &ogl
    var context        = expect gpu.createContext(null, 64, 64)
    defer gpu.deleteContext(&context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpuRenderer: RenderCpu
    let cpu:         IRenderer = &cpuRenderer
    cpu.init()

    let expected = renderSmallSubmissions(cpu)
    let actual   = renderSmallSubmissions(gpu)
    Testing.assertImagesNear(&expected, &actual, "vertex.attributes.ogl", {maxChannelDelta: 0})
}
