#global private

using Core

// Shows the images of a canvas with OpenGL, without passing by the processor where the drivers share images.
#[Swag.TestTag("integration.renderer.vulkan.sharing")]
#test
{
    var window = expect Env.createWindow({identifier: "gui-canvas-test", title: "GUI canvas test", width: 64, height: 48})
    expect window.showOffScreen()
    var renderer: Pixel.RenderOgl
    let gpu:      Pixel.IRenderer = ref renderer
    var context = expect gpu.createContext(window.nativeRenderHandle(), 64, 48)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var shown = gpu.createRenderTarget(64, 48)
    defer gpu.deleteRenderTarget(ref shown)

    var canvas: Canvas.WindowContext
    expect canvas.open({validation: Env.variable("SWAG_PRISM_VALIDATION") == "1"})
    defer canvas.close()
    Swag.require(canvas.vulkan != null)
    let view   = ref canvas
    let target = ref shown
    expect drawCanvasImages(ref canvas, gpu, func|gpu, target|(texture: Pixel.Texture, _: u32)
    {
        // The painter shows the same image twice, as when a window repaints.
        for 2
        {
            var painter = Pixel.Painter.create(gpu)
            painter.begin()
            painter.bindRenderTarget(target)
            painter.setColorMaskFull()
            painter.clear(Pixel.Argb.Black)
            painter.drawTexture(0, 0, 64, 48, texture)
            painter.unbindRenderTarget()
            painter.end()
            expect gpu.draw(ref painter)
            requireCanvasCorners(gpu.readRenderTarget(target, 0, 0, 64, 48))
        }
    })

    if view.isCopied
    {
        Console.println("the images of the canvas are copied: Vulkan and OpenGL do not share them")
        Swag.require(Env.variable("SWAG_TEST_REQUIRE_GPU_SHARING") != "1")
    }
}
