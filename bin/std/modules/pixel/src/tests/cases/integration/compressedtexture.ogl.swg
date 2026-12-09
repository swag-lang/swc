#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Core, Ogl

func addCompressedDdsU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, value & 0xFF))
    result.addNative(cast(u8, (value >> 8) & 0xFF))
    result.addNative(cast(u8, (value >> 16) & 0xFF))
    result.addNative(cast(u8, value >> 24))
}

func compressedDdsFixture(format: CompressedTextureFormat)->ConcatBuffer
{
    let blockBytes = format == .BC1 or format == .BC4 ? 8_u32 : 16_u32
    var result: ConcatBuffer
    addCompressedDdsU32(ref result, 0x20534444) // DDS signature.
    addCompressedDdsU32(ref result, 124)        // Header size.
    addCompressedDdsU32(ref result, 0x00081007) // Required flags and linear-size flag.
    addCompressedDdsU32(ref result, 4)           // Height.
    addCompressedDdsU32(ref result, 4)           // Width.
    addCompressedDdsU32(ref result, blockBytes)
    addCompressedDdsU32(ref result, 0)
    addCompressedDdsU32(ref result, 0)
    for 11
    {
        addCompressedDdsU32(ref result, 0)
    }

    addCompressedDdsU32(ref result, 32) // Pixel-format size.
    addCompressedDdsU32(ref result, format == .BC1 ? 5 : 4) // FourCC and BC1 alpha pixels.
    switch #complete format
    {
    case .BC1: addCompressedDdsU32(ref result, 0x31545844) // DXT1.
    case .BC2: addCompressedDdsU32(ref result, 0x33545844) // DXT3.
    case .BC3: addCompressedDdsU32(ref result, 0x35545844) // DXT5.
    case .BC4: addCompressedDdsU32(ref result, 0x31495441) // ATI1.
    case .BC5: addCompressedDdsU32(ref result, 0x32495441) // ATI2.
    case .BC7: unreachable // BC7 needs a dedicated DX10 block fixture.
    }
    for 5
    {
        addCompressedDdsU32(ref result, 0)
    }

    addCompressedDdsU32(ref result, 0x1000) // Texture caps.
    for 4
    {
        addCompressedDdsU32(ref result, 0)
    }

    if format == .BC4
    {
        // A BC4 red-channel gradient must use the decoded-image upload fallback.
        result.addBytes([255_u8, 0, 0x88, 0xC6, 0xFA, 0, 0, 0])
    }
    else if format == .BC5
    {
        // Distinct red and green gradients check both unsigned channels through the fallback.
        result.addBytes([255_u8, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0_u8, 255, 0x88, 0xC6, 0xFA, 0, 0, 0])
    }
    else
    {
        if format == .BC2
        {
            result.addBytes([0x00_u8, 0x00, 0x55, 0x55, 0xAA, 0xAA, 0xFF, 0xFF])
        }
        else if format == .BC3
        {
            result.addBytes([255_u8, 0]) // Alpha endpoints.
            var alphaIndices = 0_u64
            for y in 4
            {
                for x in 4
                {
                    alphaIndices |= cast(u64, y) << (cast(u64, (y * 4 + x) * 3))
                }
            }

            for byte in 6
            {
                result.addNative(cast(u8, alphaIndices >> (byte * 8)))
            }
        }

        // Red and green endpoints with distinct color-index rows make orientation errors visible.
        result.addBytes([0x00_u8, 0xF8, 0xE0, 0x07, 0x00, 0x55, 0xAA, 0xFF])
    }
    return result
}

func renderCompressedTexture(renderer: IRenderer, texture: Texture)->Image fail
{
    var target = renderer.createRenderTarget(4, 4)
    if not target.colorBuffer.isValid()
    {
        fail RenderResourceError{"could not allocate the compressed-texture test target"}
    }
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.clear(Argb.Zero)
    painter.drawTexture({0, 0, 4, 4}, {0, 0, 4, 4}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, 4, 4)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, 4, 4)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    defer gpu.end()

    let s3tc = ogl.hasExtension("GL_EXT_texture_compression_s3tc")
    let compressedRenderer: ICompressedTextureRenderer = ref ogl
    for format in [CompressedTextureFormat.BC1, .BC2, .BC3, .BC4, .BC5]
    {
        let encoded = compressedDdsFixture(format)
        var reader = expect ImageReader.decode("compressed.dds", nnBytes(encoded.toSlice()))
        var source = expect reader.readCompressedTexture(0)
        reader.close()

        // A direct upload is accepted exactly when the backend exposes S3TC. The same source
        // must still upload through the decoded-image fallback when the extension is absent.
        var direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
        Swag.require(direct.isValid() == (s3tc and format != .BC4 and format != .BC5), "BC texture upload capability did not match the backend format support")
        if direct.isValid()
        {
            gpu.removeTexture(ref direct)
        }

        var expectedImage = expect source.decode()
        var cpu: RenderCpu
        let cpuRenderer: IRenderer = ref cpu
        cpuRenderer.init()
        var cpuTexture = cpuRenderer.addImage(#move expectedImage)
        let expected   = expect renderCompressedTexture(cpuRenderer, cpuTexture)
        cpuRenderer.removeTexture(ref cpuTexture)

        var texture = expect source.upload(gpu)
        Swag.require(texture.isValid())
        let actual = expect renderCompressedTexture(gpu, texture)
        gpu.removeTexture(ref texture)
        // BC endpoint interpolation and framebuffer conversion can round by a few channel levels
        // across hardware; the shared parity check allows that without accepting changed texel rows.
        Testing.assertRenderersAgree(ref expected, ref actual, "compressed.texture.cpu-ogl")
    }

    var bc7Reader = expect ImageReader.load(getTestDataPath("bc7-srgb-clipped.ktx2"))
    var bc7Source = expect bc7Reader.readCompressedTexture(0)
    bc7Reader.close()
    var bc7Direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref bc7Source))
    Swag.require(not bc7Direct.isValid(), "BC7 must use the decoded-image upload fallback")
    var bc7Texture = expect bc7Source.upload(gpu)
    Swag.require(bc7Texture.width == 13 and bc7Texture.height == 7)
    gpu.removeTexture(ref bc7Texture)
}
