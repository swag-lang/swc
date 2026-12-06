#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Deleting the first drawable keeps the renderer's context and offscreen objects alive.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var firstWindow         = expect Env.createWindow({identifier: "pixel-shared-first", title: "First Pixel drawable", width: 32, height: 32})
    var secondWindow        = expect Env.createWindow({identifier: "pixel-shared-second", title: "Second Pixel drawable", width: 32, height: 32})
    var backend:  RenderOgl
    let renderer: IRenderer = ref backend
    var first               = expect renderer.createContext(firstWindow.nativeRenderHandle(), 32, 32)
    defer renderer.deleteContext(ref first)
    renderer.setCurrentContext(first)
    renderer.init()
    var second = expect renderer.createContext(secondWindow.nativeRenderHandle(), 32, 32, ref first)
    defer renderer.deleteContext(ref second)
    renderer.setCurrentContext(first)
    var target = renderer.createRenderTarget(16, 16)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Red)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    renderer.setCurrentContext(second)
    renderer.deleteContext(ref first)
    expect firstWindow.close()
    let actual   = renderer.readRenderTarget(ref target, 0, 0, 16, 16)
    var expected = Image.create(16, 16, .BGRA8)
    expected.fill(Color.fromArgb(Argb.Red))
    Testing.assertImagesNear(ref expected, ref actual, "context.linux.shared")
}
