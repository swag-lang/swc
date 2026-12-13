#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Core, Ogl

// Returns a DDS file of one level holding `blocks`: legacy under `fourCc` with alpha pixels, or
// DX10 when `dxgi` is set.
func topDownBlocksDds(fourCc: u32, width, height: u32, blocks: [..] const u8, dxgi: u32 = 0)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x00081007
    header[3]  = height
    header[4]  = width
    header[5]  = cast(u32, blocks.count)
    header[19] = 32
    header[20] = 5
    header[21] = dxgi ? 0x30315844 : fourCc
    header[27] = 0x1000

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    if dxgi
    {
        let dx10: [5] u32 = [dxgi, 3, 0, 1, 0]
        result.add(Swag.makeSlice(cast([*] const u8, dx10.buffer), 20))
    }

    result.add(blocks)
    return result
}

// Draws `texture` over a `width` by `height` target, texel for pixel, and reads it back.
func drawTopDownTexture(renderer: IRenderer, texture: Texture, width, height: s32)->Image fail
{
    var target = renderer.createRenderTarget(width, height)
    if not target.colorBuffer.isValid()
    {
        fail RenderResourceError{"could not allocate the top-down texture test target"}
    }

    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.clear(Argb.Zero)
    painter.drawTexture({0, 0, cast(f32, width), cast(f32, height)}, {0, 0, cast(f32, width), cast(f32, height)}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, width, height)
}

// Draws the decoded blocks with the CPU renderer, the reference for the OpenGL texture.
func drawDecodedBlocks(source: *const CompressedTextureSource)->Image fail
{
    var decoded = try source.decode()
    var cpu:         RenderCpu
    let cpuRenderer: IRenderer = ref cpu
    cpuRenderer.init()
    var texture = cpuRenderer.addImage(#move decoded)
    defer cpuRenderer.removeTexture(ref texture)
    return try drawTopDownTexture(cpuRenderer, texture, source.width, source.height)
}

// Top-down blocks that cannot turn go up as they are: BC6H always, BC1 with a partial last row of
// blocks. The texture draws and reads back as the decoded image does, bottom row first, and a
// BC6H texture reads as RGB half floats.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    defer gpu.end()

    var major, minor: GLint
    glGetIntegerv(GL_MAJOR_VERSION, ref major)
    glGetIntegerv(GL_MINOR_VERSION, ref minor)
    let s3tc = ogl.hasExtension("GL_EXT_texture_compression_s3tc")
    let bptc = ogl.hasExtension("GL_ARB_texture_compression_bptc") or major > 4 or (major == 4 and minor >= 2)
    let compressedRenderer: ICompressedTextureRenderer = ref ogl

    // Four BC6H blocks that differ, so a row order error changes the picture.
    const Block: [16] u8 = [0x03, 0xD0, 0x9B, 0x66, 0x31, 0xFC, 0xC7, 0x92,
                            0x5D, 0x28, 0xF3, 0xBE, 0x89, 0x54, 0x1F, 0xEA]
    for variant in 2_u32
    {
        var blocks: Array!{u8}
        for block in 4
        {
            blocks.add(Block)
            blocks[block * 16 + 2] = cast #wrap(u8, Block[2] + block * 53)
            blocks[block * 16 + 9] = cast #wrap(u8, Block[9] + block * 29)
        }

        let file   = topDownBlocksDds(0, 8, 8, blocks.toSlice(), dxgi: 95 + variant)
        var reader = expect ImageReader.decode("hdr.dds", file.toSlice())
        var source = expect reader.readCompressedTexture(0)
        reader.close()
        Swag.require(source.isTopDown())

        var direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
        Swag.require(direct.isValid() == bptc, "BC6H upload capability did not match the backend format support")
        if not direct.isValid()
        {
            continue
        }

        let decoded = expect source.decode()
        let pixels  = gpu.readTexturePixels(direct, .RGBF16)
        Swag.require(direct.pixelFormat == .RGBF16 and Slice.equals(pixels.toSlice(), decoded.pixels.toSlice()), "BC6H texture did not read back as its decoded image")

        let expected = expect drawDecodedBlocks(ref source)
        let actual   = expect drawTopDownTexture(gpu, direct, 8, 8)
        gpu.removeTexture(ref direct)
        Testing.assertRenderersAgree(ref expected, ref actual, "compressed.texture.bc6h.top-down.cpu-ogl")
    }

    // Solid red, green, blue and white BC1 blocks decode exactly on every driver.
    var blocks: Array!{u8}
    for color in [0xF800_u16, 0x07E0, 0x001F, 0xFFFF]
    {
        blocks.add([cast(u8, color & 0xFF), cast(u8, color >> 8), 0, 0, 0, 0, 0, 0])
    }

    let file   = topDownBlocksDds(0x31545844, 8, 6, blocks.toSlice())
    var reader = expect ImageReader.decode("partial.dds", file.toSlice())
    var source = expect reader.readCompressedTexture(0)
    reader.close()
    Swag.require(source.isTopDown() and source.hasAlpha)

    var direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
    Swag.require(direct.isValid() == s3tc, "BC1 upload capability did not match the backend format support")
    if direct.isValid()
    {
        let decoded = expect source.decode()
        let pixels  = gpu.readTexturePixels(direct, .RGBA8)
        Swag.require(Slice.equals(pixels.toSlice(), decoded.pixels.toSlice()), "top-down BC1 texture did not read back as its decoded image")

        let expected = expect drawDecodedBlocks(ref source)
        let actual   = expect drawTopDownTexture(gpu, direct, 8, 6)
        gpu.removeTexture(ref direct)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()), "top-down BC1 texture did not draw as its decoded image")
    }
}
