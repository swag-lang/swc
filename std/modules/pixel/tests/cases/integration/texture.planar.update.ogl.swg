#global private

using Swag, Core, Pixel.Ogl

// A raw update replaces every plane of a planar texture, including rounded subsampled edges.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var unpackBuffer, boundTexture: GLuint
    glGenBuffers(1, ref unpackBuffer)
    glGenTextures(1, ref boundTexture)
    defer
    {
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glDeleteBuffers(1, ref unpackBuffer)
        glBindTexture(GL_TEXTURE_2D, 0)
        glDeleteTextures(1, ref boundTexture)
    }

    glBindTexture(GL_TEXTURE_2D, boundTexture)
    glBindBuffer(GL_PIXEL_UNPACK_BUFFER, unpackBuffer)
    glBufferData(GL_PIXEL_UNPACK_BUFFER, 4, null, GL_STREAM_DRAW)
    glPixelStorei(GL_UNPACK_ALIGNMENT, 8)
    glPixelStorei(GL_UNPACK_ROW_LENGTH, 32)
    glPixelStorei(GL_UNPACK_SKIP_ROWS, 1)
    glPixelStorei(GL_UNPACK_SKIP_PIXELS, 2)

    for format in [PixelFormat.Yuv420, .Yuv422, .Yuv444]
    {
        let chromaWidth = format.chromaWidth(3)
        let chromaSize  = cast(u64, chromaWidth * format.chromaHeight(3))
        var initial: Array!{u8}
        initial.resize(9 + chromaSize * 2)
        for i in 9_u64
        {
            initial[i] = 16
        }

        for i in 9_u64 until initial.count
        {
            initial[i] = 128
        }

        let planes = YuvPlanarView{
            luma: initial.storage(),
            chromaB: initial.storage() + 9,
            chromaR: initial.storage() + 9 + chromaSize,
            lumaStride: 3,
            chromaStride: cast(u64, chromaWidth),
            width: 3,
            height: 3,
            chromaShift: format == .Yuv444 ? 0 : 1,
            fullHeightChroma: format == .Yuv422}
        glActiveTexture(GL_TEXTURE0)
        glBindTexture(GL_TEXTURE_2D, boundTexture)
        var texture = gpu.addImage(ref planes)
        defer gpu.removeTexture(ref texture)

        var updated: Array!{u8}
        updated.resize(texture.byteCount())
        for i in 9_u64
        {
            updated[i] = 235
        }

        for i in 9_u64 until updated.count
        {
            updated[i] = 128
        }

        Swag.require(gpu.updateTexture(texture, updated.storage()))

        var textureBinding, unpackBinding, alignment, rowLength, skipRows, skipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref textureBinding)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref unpackBinding)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref skipPixels)
        Swag.require(textureBinding == cast(GLint, boundTexture) and
                     unpackBinding == cast(GLint, unpackBuffer) and
                     alignment == 8 and
                     rowLength == 32 and
                     skipRows == 1 and
                     skipPixels == 2)

        for i in 9_u64
        {
            initial[i] = 235
        }

        for i in 9_u64 until initial.count
        {
            initial[i] = 128
        }

        Swag.require(gpu.updateTexture(texture, ref planes))
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref textureBinding)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref unpackBinding)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref skipPixels)
        Swag.require(textureBinding == cast(GLint, boundTexture) and
                     unpackBinding == cast(GLint, unpackBuffer) and
                     alignment == 8 and
                     rowLength == 32 and
                     skipRows == 1 and
                     skipPixels == 2)

        var target = gpu.createRenderTarget(3, 3)
        defer gpu.deleteRenderTarget(ref target)
        var painter = Painter.create(gpu)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Argb.Black)
        painter.setBlendingMode(.Copy)
        painter.drawTexture({0, 0, 3, 3}, texture)
        painter.unbindRenderTarget()
        painter.end()
        expect gpu.draw(ref painter)

        let image = gpu.readRenderTarget(ref target, 0, 0, 3, 3)
        for y in 3_s32
        {
            for x in 3_s32
            {
                Swag.require(image.pixelColor(x, y).r >= 250)
            }
        }
    }

    gpu.end()
}

// Planar texture readback converts all three planes for each supported chroma layout.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    for format in [PixelFormat.Yuv420, .Yuv422, .Yuv444]
    {
        let chromaWidth = format.chromaWidth(3)
        let chromaSize  = cast(u64, chromaWidth * format.chromaHeight(3))
        var pixels: Array!{u8}
        pixels.resize(9 + chromaSize * 2)
        for i in 9_u64
        {
            pixels[i] = cast(u8, 54 + i * 17)
        }

        for i in 9_u64 until 9 + chromaSize
        {
            pixels[i] = cast(u8, 72 + (i - 9) * 19)
        }

        for i in 9 + chromaSize until pixels.count
        {
            pixels[i] = cast(u8, 184 - (i - 9 - chromaSize) * 13)
        }

        let planes = YuvPlanarView{
            luma: pixels.storage(),
            chromaB: pixels.storage() + 9,
            chromaR: pixels.storage() + 9 + chromaSize,
            lumaStride: 3,
            chromaStride: cast(u64, chromaWidth),
            width: 3,
            height: 3,
            chromaShift: format == .Yuv444 ? 0 : 1,
            fullHeightChroma: format == .Yuv422}
        var texture = gpu.addImage(ref planes)
        var expectedImage: Image
        planes.convertToRgb(ref expectedImage)
        let expected = expectedImage.pixels
        let actual   = gpu.readTexturePixels(texture, .RGB8)
        Swag.require(actual.count == expected.count)
        for index in expected.count
        {
            let delta = cast(s32, actual[index]) - cast(s32, expected[index])
            Swag.require(Math.abs(delta) <= 1)
        }

        gpu.removeTexture(ref texture)
    }

    gpu.end()
}

// A planar texture with an opacity shows what is under it, and an update can add or remove the opacity.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 32, 32)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    assertPlanarOpacity(gpu)
    gpu.end()
}

// High dynamic range planes become the sRGB texture that the processor computes.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 32, 32)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    assertHdrPlanarConversion(gpu)
    gpu.end()
}
