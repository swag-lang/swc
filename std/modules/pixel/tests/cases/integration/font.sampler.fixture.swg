using Core

// Draw a scaled font run so nearest/linear filter differences remain visible in the pixels.
internal func drawFontSamplerScene(renderer: IRenderer, font: *Font, target: *RenderTarget, splitRuns = false)
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setBlendingMode(.Alpha)
    painter.scaleTransform(0.35)
    painter.drawString(8, 8, "Atlas sampler", font, Argb.White)
    painter.pushClippingSurfaceRect({7, 14, 42, 12})
    painter.setTransform(Math.Transform2{0.35, 0, 0, 0.35, 7, 14})
    if splitRuns
    {
        painter.setDefaultShader()
    }

    painter.drawString(2, 2, "Clipped run", font, Argb.White)
    painter.popClippingRect()
    painter.resetTransform()
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
}

// Draw the same device-space pen once through a local offset, once through the surface
// translation. The latter must not sample past the glyph cell at a half-pixel origin.
internal func renderScaledBitmapGlyph(renderer: IRenderer, target: *RenderTarget, font: *Font, transform: Math.Transform2, left: f32)->Image
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.White)
    painter.setBlendingMode(.Alpha)
    painter.setTransform(transform)
    painter.drawString(left, -font.ascent, "(", font, Argb.Black)
    painter.resetTransform()
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(target, 609, 596, 16, 16)
}
