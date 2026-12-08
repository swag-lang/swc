#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Ogl

// A mask being written must not also be available to the fragment shader as a texture.
// A uniform branch that skips sampling does not make an OpenGL feedback loop defined.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var window = expect Env.createWindow({identifier: "pixel-clip-feedback-test", title: "Pixel clipping test", width: 96, height: 64})
    expect window.showOffScreen()
    var renderer: RenderOgl
    let gpu:      IRenderer = ref renderer
    var context = expect gpu.createContext(window.nativeRenderHandle(), 96, 64)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var target = gpu.createRenderTarget(96, 64)
    defer gpu.deleteRenderTarget(ref target)
    var layer = gpu.createRenderTarget(96, 64)
    defer gpu.deleteRenderTarget(ref layer)
    gpu.bindRenderTarget(ref target)
    defer gpu.unbindRenderTarget()
    var painter = Painter.create(gpu)

    // Inspect both allocation and reuse, before finishing the region rebinds the color target.
    for 2
    {
        painter.begin()
        painter.startClippingRegion()
        painter.fillRect({8, 8, 32, 24}, Argb.White)
        painter.end()
        expect gpu.draw(ref painter)

        var attachment, sampled: GLint
        glGetFramebufferAttachmentParameteriv(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME, ref attachment)
        glActiveTexture(GL_TEXTURE5)
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref sampled)
        glActiveTexture(GL_TEXTURE0)
        Swag.require(attachment != 0 and attachment != sampled,
                     "the clipping mask is both a render target and a shader input")

        painter.begin()
        painter.endClippingRegion()
        painter.resetClippingRegion()
        painter.end()
        expect gpu.draw(ref painter)
    }

    // The completed mask becomes readable again and still clips ordinary drawing.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({8, 8, 32, 24}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let result = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(result.pixelColor(16, 16) == Color.fromArgb(Argb.Red))
    Swag.require(result.pixelColor(64, 48) == Color.fromArgb(Argb.Black))

    // The mask must forget old coverage even where the new region's scissor cannot reach.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({0, 0, 16, 16}, Argb.White)
    painter.endClippingRegion()
    painter.resetClippingRegion()
    painter.pushClippingSurfaceRect({64, 32, 24, 24})
    painter.startClippingRegion()
    painter.clear(Argb.White)
    painter.endClippingRegion()
    painter.popClippingRect()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let replaced = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(replaced.pixelColor(8, 8) == Color.fromArgb(Argb.Black))
    Swag.require(replaced.pixelColor(72, 40) == Color.fromArgb(Argb.Red))

    // A layer's own region must not replace or overwrite the region that clips the layer.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({0, 0, 32, 64}, Argb.White)
    painter.endClippingRegion()
    painter.bindRenderTarget(ref layer)
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({48, 0, 32, 64}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.unbindRenderTarget()
    painter.drawTexture({0, 0, 96, 64}, layer.colorBuffer)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let nested = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(nested.pixelColor(16, 32) == Color.fromArgb(Argb.Black))
    let outsideParentRegion = nested.pixelColor(64, 32)
    Swag.require(outsideParentRegion == Color.fromArgb(Argb.Black),
                 Format.toString("layer escaped the parent clip with pixel %", outsideParentRegion.argb))
    Swag.require(glGetError() == GL_NO_ERROR)
}
