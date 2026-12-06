#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Ogl

// A realized offscreen drawable exercises the real shaders; CPU goldens cannot catch a GPU sampler
// crossing the edge of a source rectangle into its brightly colored atlas neighbors.
func renderSamplingScene(renderer: IRenderer, scale: f32)->Image
{
    var source = Image.create(8, 8, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel  = source.pixels.storage() + cast(u64, ((source.height - y - 1) * source.rowStride + x * 4))
            let border = x == 0 or y == 0 or x == 7 or y == 7
            pixel[0] = border ? 255_u8 : cast(u8, (x * 28))
            pixel[1] = border ? 0_u8 : cast(u8, (y * 28))
            pixel[2] = border ? 255_u8 : cast(u8, ((x + y) * 14))
            pixel[3] = cast(u8, (64 + x * 20))
        }
    }

    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)
    var target = renderer.createRenderTarget(192, 160)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.setContentScale(scale)
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setInterpolationMode(.Linear)

    // Magnification, minification, fractional source edges, and a one-texel-wide strip.
    painter.drawTexture({4, 4, 31, 23}, {1, 1, 6, 6}, texture)
    painter.drawTexture({40, 4, 3, 4}, {1, 1, 6, 6}, texture)
    painter.drawTexture({48, 4, 27, 23}, {2, 1, 1, 6}, texture)
    painter.drawTexture({4, 32, 31, 23}, {1.25, 1.25, 5.5, 5.5}, texture)

    // Alternate filtering without placing nearest samples on a texel boundary at any test scale.
    painter.setInterpolationMode(.Pixel)
    painter.drawTexture({84, 32, 32, 24}, {1, 1, 6, 6}, texture)
    painter.setInterpolationMode(.Linear)
    painter.drawTexture({120, 32, 31, 23}, {1, 1, 6, 6}, texture)

    // Texture state must not leak into a subsequent solid fill, including transparent RGB.
    painter.fillRect({40, 32, 35, 23}, Color.fromArgb(0_u8, 80_u8, 120_u8, 160_u8))
    painter.setBlendingMode(.Alpha)
    painter.fillRect({4, 60, 31, 16}, Color.fromArgb(128_u8, 120_u8, 80_u8, 40_u8))
    painter.drawTexture({40, 60, 35, 16}, {1, 1, 6, 6}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, 192, 160)
}

// Reconstructs 4:2:0 chroma across a sharp color edge on an eight-pixel video frame.
func renderPlanarSamplingScene(renderer: IRenderer, scale: f32)->Image
{
    const Width       = 8_u64
    const Height      = 8_u64
    const ChromaWidth = 4_u64
    const PlaneSize   = ChromaWidth * 4

    var storage: Array!{u8}
    storage.resize(Width * Height + PlaneSize * 2)
    let luma    = storage.storage()
    let chromaB = luma + Width * Height
    let chromaR = chromaB + PlaneSize
    for pixel in Width * Height
    {
        luma[pixel] = 126_u8
    }

    for y in 4_u64
    {
        for x in ChromaWidth
        {
            chromaB[y * ChromaWidth + x] = x < 2 ? 88_u8 : 184_u8
            chromaR[y * ChromaWidth + x] = y < 2 ? 96_u8 : 168_u8
        }
    }

    let picture = YuvPlanarView{
        luma: luma,
        chromaB: chromaB,
        chromaR: chromaR,
        lumaStride: Width,
        chromaStride: ChromaWidth,
        width: cast(s32, Width),
        height: cast(s32, Height),
        matrix: .Bt709}
    var texture = renderer.addImage(ref picture)
    defer renderer.removeTexture(ref texture)
    var target = renderer.createRenderTarget(16, 16)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.drawTexture({0, 0, cast(f32, Width) * scale, cast(f32, Height) * scale}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, 16, 16)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, 192, 160)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    for scale in [1.0_f32, 1.25, 1.5, 2.0]
    {
        let expected = renderSamplingScene(reference, scale)

        // Simulate caller-owned GL work between submissions. The renderer must discard its
        // sampler mirror at the submission boundary and bind the requested state again.
        glActiveTexture(GL_TEXTURE0)
        glBindSampler(0, 0)
        let actual = renderSamplingScene(gpu, scale)
        var boundSampler: GLint
        glGetIntegerv(GL_SAMPLER_BINDING, ref boundSampler)
        Swag.require(boundSampler != 0, "renderer did not restore its unit-0 sampler")

        // Interpolation and alpha blending round on both backends. The existing four-fetch
        // shader differs by up to three channel levels; no outlier pixels are allowed.
        Testing.assertImagesNear(ref expected, ref actual, "sampling.ogl", {maxChannelDelta: 3})
    }

    for scale in [1.0_f32, 2.0]
    {
        let planarExpected = renderPlanarSamplingScene(reference, scale)
        let planarActual   = renderPlanarSamplingScene(gpu, scale)
        Testing.assertImagesNear(ref planarExpected, ref planarActual, "sampling.ogl.planar", {maxChannelDelta: 3})
    }
}
