using Core, Ogl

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
        painter.setShader()
    }

    painter.drawString(2, 2, "Clipped run", font, Argb.White)
    painter.popClippingRect()
    painter.resetTransform()
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
}

private func renderFontSamplerScene(renderer: IRenderer, font: *Font, mode: FontRenderMode, target: *RenderTarget, splitRuns = false)->{image: Image, sampler: GLuint}
{
    drawFontSamplerScene(renderer, font, target, splitRuns)

    glActiveTexture(GL_TEXTURE1)
    var sampler: GLint
    glGetIntegerv(GL_SAMPLER_BINDING, ref sampler)
    Swag.require(sampler != 0, "font drawing must leave its unit-1 sampler selected")
    var wrap, mag, min: GLint
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_WRAP_S, ref wrap)
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_MAG_FILTER, ref mag)
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_MIN_FILTER, ref min)
    Swag.require(wrap == GL_CLAMP_TO_EDGE)
    if mode == .Msdf
    {
        Swag.require(mag == GL_LINEAR and min == GL_LINEAR)
        var boundTexture, level0Width, level1Width: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref boundTexture)
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, ref level0Width)
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 1, GL_TEXTURE_WIDTH, ref level1Width)
        Swag.require(boundTexture != 0 and level0Width > 0 and level1Width == 0,
                     "MSDF atlas must be complete from its base level")
    }
    else
    {
        Swag.require(mag == GL_NEAREST and min == GL_NEAREST)
    }

    return {image: renderer.readRenderTarget(target, 0, 0, 64, 32), sampler: cast(GLuint, sampler)}
}

// Unit-1 font samplers are recreated with the renderer and rebound after switching shared contexts.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var first = expect gpu.createContext(null, 64, 32)
    defer gpu.deleteContext(ref first)
    gpu.setCurrentContext(first)
    gpu.init()

    let face        = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let bitmapFont  = gpu.fontCache().createFont(face, 20, .Bitmap)
    let msdfFont    = gpu.fontCache().createFont(face, 20, .Msdf)
    var firstTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(ref firstTarget)
    let bitmapBaseline = renderFontSamplerScene(gpu, bitmapFont, .Bitmap, ref firstTarget)
    let msdfBaseline   = renderFontSamplerScene(gpu, msdfFont, .Msdf, ref firstTarget)

    // Both font programs can stay active across a transform and scissor change.
    let bitmapSplit = renderFontSamplerScene(gpu, bitmapFont, .Bitmap, ref firstTarget, splitRuns: true)
    let msdfSplit   = renderFontSamplerScene(gpu, msdfFont, .Msdf, ref firstTarget, splitRuns: true)
    Swag.require(Slice.equals(bitmapBaseline.image.pixels.toSlice(), bitmapSplit.image.pixels.toSlice()))
    Swag.require(Slice.equals(msdfBaseline.image.pixels.toSlice(), msdfSplit.image.pixels.toSlice()))

    // A caller may change unit 1 between submissions. Each font mode must override that state
    // while drawing; the text sampler remains selected until a later font draw changes it.
    var externalSampler: GLuint
    glGenSamplers(1, ref externalSampler)
    glSamplerParameteri(externalSampler, GL_TEXTURE_WRAP_S, cast(GLint, GL_REPEAT))
    glSamplerParameteri(externalSampler, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_LINEAR))
    glSamplerParameteri(externalSampler, GL_TEXTURE_MIN_FILTER, cast(GLint, GL_NEAREST))
    glBindSampler(1, externalSampler)
    let bitmapExternal = renderFontSamplerScene(gpu, bitmapFont, .Bitmap, ref firstTarget)
    Swag.require(bitmapExternal.sampler == bitmapBaseline.sampler)
    Swag.require(Slice.equals(bitmapBaseline.image.pixels.toSlice(), bitmapExternal.image.pixels.toSlice()))

    glBindSampler(1, externalSampler)
    let msdfExternal = renderFontSamplerScene(gpu, msdfFont, .Msdf, ref firstTarget)
    Swag.require(msdfExternal.sampler == msdfBaseline.sampler)
    Swag.require(Slice.equals(msdfBaseline.image.pixels.toSlice(), msdfExternal.image.pixels.toSlice()))

    var second = expect gpu.createContext(null, 64, 32, ref first)
    defer gpu.deleteContext(ref second)
    gpu.setCurrentContext(second)
    var secondTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(ref secondTarget)
    glBindSampler(1, externalSampler)
    let msdfSecond = renderFontSamplerScene(gpu, msdfFont, .Msdf, ref secondTarget)
    Swag.require(msdfSecond.sampler == msdfBaseline.sampler)
    Swag.require(Slice.equals(msdfBaseline.image.pixels.toSlice(), msdfSecond.image.pixels.toSlice()))
    gpu.setCurrentContext(first)
    glDeleteSamplers(1, ref externalSampler)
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

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 1280, 800)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let scale = 576.0_f32 / 612
    let face  = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font  = gpu.fontCache().createFont(face, 12, .Bitmap)
    let drawn = Font.resolveDrawFont(font, 12 * scale)

    // Seed adjacent atlas cells with ink. Only the parenthesis is submitted to the GPU.
    discard drawn.getGlyphDesc('0')
    discard drawn.getGlyphDesc('(')
    discard drawn.getGlyphDesc('D')
    discard drawn.cache.getGlyphDescByIndex(drawn.glyphIndex('('), 2)
    discard drawn.getGlyphDesc('M')

    var target = gpu.createRenderTarget(1280, 800)
    defer gpu.deleteRenderTarget(ref target)
    let aligned  = Math.Transform2{scale, 0, 0, scale, 615, 606}
    let shifted  = Math.Transform2{scale, 0, 0, scale, 615.5001, 605.5001}
    let expected = renderScaledBitmapGlyph(gpu, ref target, font, aligned, (shifted.tx - aligned.tx) / scale)
    let actual   = renderScaledBitmapGlyph(gpu, ref target, font, shifted, 0)
    Swag.require(expected.isValid() and actual.isValid())
    Swag.require(Slice.equals(expected.pixels.toSlice(), actual.pixels.toSlice()))
}
