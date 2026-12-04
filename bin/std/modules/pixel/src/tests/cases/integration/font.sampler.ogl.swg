#global if #command == Swag.CompilerCommand.Test

using Core, Ogl

// Draw a scaled font run so nearest/linear filter differences remain visible in the pixels.
private func renderFontSamplerScene(renderer: IRenderer, font: *Font, mode: FontRenderMode, target: *RenderTarget)->{image: Image, sampler: GLuint}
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
    painter.resetTransform()
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(&painter)

    glActiveTexture(GL_TEXTURE1)
    var sampler: GLint
    glGetIntegerv(GL_SAMPLER_BINDING, &sampler)
    Swag.require(sampler != 0, "font drawing must leave its unit-1 sampler selected")
    var wrap, mag, min: GLint
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_WRAP_S, &wrap)
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_MAG_FILTER, &mag)
    glGetSamplerParameteriv(cast(GLuint, sampler), GL_TEXTURE_MIN_FILTER, &min)
    Swag.require(wrap == GL_CLAMP_TO_EDGE)
    if mode == .Msdf
    {
        Swag.require(mag == GL_LINEAR and min == GL_LINEAR_MIPMAP_LINEAR)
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
    let gpu: IRenderer = &renderer
    var first = expect gpu.createContext(null, 64, 32)
    defer gpu.deleteContext(&first)
    gpu.setCurrentContext(first)
    gpu.init()

    let face        = expect TypeFace.load(getTestDataPath("segoeui.ttf"))
    let bitmapFont  = gpu.fontCache().createFont(face, 20, .Bitmap)
    let msdfFont    = gpu.fontCache().createFont(face, 20, .Msdf)
    var firstTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(&firstTarget)
    let bitmapBaseline = renderFontSamplerScene(gpu, bitmapFont, .Bitmap, &firstTarget)
    let msdfBaseline   = renderFontSamplerScene(gpu, msdfFont, .Msdf, &firstTarget)

    // A caller may change unit 1 between submissions. Each font mode must override that state
    // while drawing; the text sampler remains selected until a later font draw changes it.
    var externalSampler: GLuint
    glGenSamplers(1, &externalSampler)
    glSamplerParameteri(externalSampler, GL_TEXTURE_WRAP_S, cast(GLint, GL_REPEAT))
    glSamplerParameteri(externalSampler, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_LINEAR))
    glSamplerParameteri(externalSampler, GL_TEXTURE_MIN_FILTER, cast(GLint, GL_NEAREST))
    glBindSampler(1, externalSampler)
    let bitmapExternal = renderFontSamplerScene(gpu, bitmapFont, .Bitmap, &firstTarget)
    Swag.require(bitmapExternal.sampler == bitmapBaseline.sampler)
    Swag.require(Slice.equals(bitmapBaseline.image.pixels.toSlice(), bitmapExternal.image.pixels.toSlice()))

    glBindSampler(1, externalSampler)
    let msdfExternal = renderFontSamplerScene(gpu, msdfFont, .Msdf, &firstTarget)
    Swag.require(msdfExternal.sampler == msdfBaseline.sampler)
    Swag.require(Slice.equals(msdfBaseline.image.pixels.toSlice(), msdfExternal.image.pixels.toSlice()))

    var second = expect gpu.createContext(null, 64, 32, &first)
    defer gpu.deleteContext(&second)
    gpu.setCurrentContext(second)
    var secondTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(&secondTarget)
    glBindSampler(1, externalSampler)
    let msdfSecond = renderFontSamplerScene(gpu, msdfFont, .Msdf, &secondTarget)
    Swag.require(msdfSecond.sampler == msdfBaseline.sampler)
    Swag.require(Slice.equals(msdfBaseline.image.pixels.toSlice(), msdfSecond.image.pixels.toSlice()))
    gpu.setCurrentContext(first)
    glDeleteSamplers(1, &externalSampler)
}
