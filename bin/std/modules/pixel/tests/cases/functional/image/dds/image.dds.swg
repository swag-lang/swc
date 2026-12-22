#global private

using Swag, Core

func ddsAddU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, (value & 0xFF)))
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, ((value >> 16) & 0xFF)))
    result.addNative(cast(u8, ((value >> 24) & 0xFF)))
}

func ddsBc1Fixture(height: u32 = 4, hasAlpha = false)->ConcatBuffer
{
    var result: #returntype
    ddsAddU32(ref result, 0x20534444)
    ddsAddU32(ref result, 124)
    ddsAddU32(ref result, 0x00081007)
    ddsAddU32(ref result, height)
    ddsAddU32(ref result, 4)
    ddsAddU32(ref result, ((height + 3) / 4) * 8)
    ddsAddU32(ref result, 0)
    ddsAddU32(ref result, 0)
    for 11
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 32)
    ddsAddU32(ref result, hasAlpha ? 5_u32 : 4_u32)
    ddsAddU32(ref result, 0x31545844)
    for 5
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 0x1000)
    for 4
    {
        ddsAddU32(ref result, 0)
    }

    result.addNative(0x00_u8)
    result.addNative(0xF8_u8)
    result.addNative(0xE0_u8)
    result.addNative(0x07_u8)
    ddsAddU32(ref result, 0xE4E4E4E4)
    if height > 4
    {
        ddsAddU32(ref result, 0x0000001F)
        ddsAddU32(ref result, 0)
    }

    return result
}

func ddsCompressedFixture(fourCc: u32, blocks: [..] const u8, hasAlpha = true)->ConcatBuffer
{
    var result: #returntype
    ddsAddU32(ref result, 0x20534444)
    ddsAddU32(ref result, 124)
    ddsAddU32(ref result, 0x00081007)
    ddsAddU32(ref result, 4)
    ddsAddU32(ref result, 4)
    ddsAddU32(ref result, cast(u32, blocks.count))
    ddsAddU32(ref result, 0)
    ddsAddU32(ref result, 0)
    for 11
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 32)
    ddsAddU32(ref result, hasAlpha ? 5_u32 : 4_u32)
    ddsAddU32(ref result, fourCc)
    for 5
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 0x1000)
    for 4
    {
        ddsAddU32(ref result, 0)
    }

    result.addBytes(blocks)
    return result
}

func ddsDxgiBlockFixture(dxgiFormat: u32, blocks: [..] const u8, width: u32 = 4, height: u32 = 4)->ConcatBuffer
{
    var result: ConcatBuffer
    ddsAddU32(ref result, 0x20534444)
    ddsAddU32(ref result, 124)
    ddsAddU32(ref result, 0x00081007)
    ddsAddU32(ref result, height)
    ddsAddU32(ref result, width)
    ddsAddU32(ref result, cast(u32, blocks.count))
    ddsAddU32(ref result, 0)
    ddsAddU32(ref result, 0)
    for 11
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 32)
    ddsAddU32(ref result, 4)
    ddsAddU32(ref result, 0x30315844)     // DX10.
    for 5
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 0x1000)
    for 4
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, dxgiFormat)
    ddsAddU32(ref result, 3)     // D3D10_RESOURCE_DIMENSION_TEXTURE2D.
    ddsAddU32(ref result, 0)
    ddsAddU32(ref result, 1)
    ddsAddU32(ref result, 0)
    result.addBytes(blocks)
    return result
}

func ddsMaskedRgbaFixture(pixelFlags: u32, alpha: u8)->ConcatBuffer
{
    var result: #returntype
    ddsAddU32(ref result, 0x20534444)
    ddsAddU32(ref result, 124)
    ddsAddU32(ref result, 0x0000100F)
    ddsAddU32(ref result, 1)     // Height.
    ddsAddU32(ref result, 1)     // Width.
    ddsAddU32(ref result, 4)     // Pitch.
    ddsAddU32(ref result, 0)     // Depth.
    ddsAddU32(ref result, 0)     // Mip count.
    for 11
    {
        ddsAddU32(ref result, 0)
    }

    ddsAddU32(ref result, 32)     // Pixel format size.
    ddsAddU32(ref result, pixelFlags)
    ddsAddU32(ref result, 0)      // FourCC.
    ddsAddU32(ref result, 32)     // Bits per pixel.
    ddsAddU32(ref result, 0x000000FF)
    ddsAddU32(ref result, 0x0000FF00)
    ddsAddU32(ref result, 0x00FF0000)
    ddsAddU32(ref result, 0xFF000000)
    ddsAddU32(ref result, 0x1000)     // Texture caps.
    for 4
    {
        ddsAddU32(ref result, 0)
    }

    result.addNative(10_u8)
    result.addNative(20_u8)
    result.addNative(30_u8)
    result.addNative(alpha)
    return result
}

func ddsRoundtrip(source: Image)->Image
{
    let encoded = expect source.encode("memory.dds")
    return expect Image.decode("roundtrip.dds", nnBytes(encoded.toSlice()))
}

// Numeric D3D9 FourCCs and their modern DX10 equivalents preserve the same samples.
#test
{
    const Formats = [PixelFormat.RGBA16, .GrayF16, .GrayAlphaF16, .RGBAF16, .GrayF32, .GrayAlphaF32, .RGBAF32]
    const Codes   = [36_u32, 111, 112, 113, 114, 115, 116]
    for index in Formats.count
    {
        let format = Formats[index]
        var source = Image.create(3, 2, format)
        for i in source.byteCount
        {
            source.pixels[i] = cast #wrap(u8, (i * 71 + index * 17))
        }

        let modern = expect source.encodeToBytes("dx10.dds")
        var legacy: Array!{u8}
        legacy.add(modern.toSlice()[until 128])
        cast([*] u32, legacy.storage() + 84)[0] = Codes[index]
        legacy.add(modern.toSlice()[148 to])
        let decoded = expect Image.decode("legacy.dds", legacy.toSlice())
        assertImage(decoded, 3, 2, format)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), source.pixels.toSlice()))

        var reader = expect ImageReader.decode("legacy.dds", legacy.toSlice())
        Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].pixelFormat == format)
        let frame = expect reader.read(0)
        Swag.require(Slice.equals(frame.pixels.toSlice(), source.pixels.toSlice()))
    }
}

// Compressed sources own their payload after the reader closes and decode to the same pixels.
#test
{
    const Blocks: [8] u8 = [0, 0xF8, 0xE0, 0x07, 0x00, 0x55, 0xAA, 0xFF]
    let bytes  = ddsCompressedFixture(0x31545844, Blocks, hasAlpha: false)
    var reader = expect ImageReader.decode("bc1-owned.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC1 and
                 source.width == 4 and
                 source.height == 4 and
                 source.data().count == Blocks.count and
                 not source.isSrgb and
                 not source.hasAlpha and
                 source.alphaMode == .Straight)

    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    for y in 4
    {
        Swag.require(decoded.pixelColor(0, y).a == 255)
    }

    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    var texture = expect source.upload(renderer)
    Swag.require(texture.isValid() and texture.width == 4 and texture.height == 4)
    let uploaded = renderer.readTexturePixels(texture, .RGBA8)
    Swag.require(Slice.equals(uploaded.toSlice(), decoded.pixels.toSlice()))
    renderer.removeTexture(ref texture)
    renderer.end()

    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))
}

// DXGI format 99 marks the BC7 payload as sRGB without changing its encoded samples.
#test
{
    const Name = "bc7-eight-modes.dds"
    var texture = expect File.readAllBytes(getTestFixturePath(Name))
    Swag.require(deref cast(*const u32, texture.storage() + 128) == 98)
    deref cast(*u32, texture.storage() + 128) = 99

    var reader = expect ImageReader.decode(Name, texture.toSlice())
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC7 and source.isSrgb)
    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
}

// DXT1 alpha is retained only when the legacy DDS pixel format declares alpha pixels.
#test
{
    let bytes  = ddsBc1Fixture(hasAlpha: true)
    var reader = expect ImageReader.decode("bc1-alpha.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC1 and source.hasAlpha and source.alphaMode == .Straight)
}

// DDS exposes each supported DXT block family as an owned source.
#test
{
    const Bc2: [16] u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    const Bc3: [16] u8 = [255, 255, 0, 0, 0, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    const FourCc:  [2] u32    = [0x33545844, 0x35545844]
    const Formats: [2] CompressedTextureFormat = [.BC2, .BC3]
    const Blocks:  [2][16] u8 = [Bc2, Bc3]
    for index in FourCc.count
    {
        let bytes  = ddsCompressedFixture(FourCc[index], Blocks[index])
        var reader = expect ImageReader.decode("compressed.dds", nnBytes(bytes.toSlice()))
        let source = expect reader.readCompressedTexture(0)
        Swag.require(source.format == Formats[index] and
                     source.width == 4 and
                     source.height == 4 and
                     source.hasAlpha and
                     source.data().count == 16)
        let decoded = expect source.decode()
        let regular = expect reader.read(0)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    }
}

// Unsigned ATI1 BC4 remains a single-channel owned payload with an opaque grayscale fallback.
#test
{
    const Blocks: [8] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let bytes  = ddsCompressedFixture(0x31495441, Blocks, hasAlpha: false)
    var reader = expect ImageReader.decode("bc4.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC4 and
                 source.width == 4 and
                 source.height == 4 and
                 source.data().count == 8 and
                 not source.hasAlpha and
                 not source.isSrgb and
                 source.alphaMode == .Straight)
    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    for y in 4
    {
        for x in 4
        {
            let pixel = decoded.pixelColor(x, y)
            Swag.require(pixel.r == pixel.g and pixel.g == pixel.b and pixel.a == 255)
        }
    }

    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))

    let truncated = ddsCompressedFixture(0x31495441, Blocks[until Blocks.count - 1], hasAlpha: false)
    var badReader: #decltype(expect ImageReader.decode("bc4.dds", nnBytes(truncated.toSlice())))
    var openError: Swag.Error
    catch { badReader = try ImageReader.decode("bc4.dds", nnBytes(truncated.toSlice())) } into openError
    Swag.require(openError.value() != null)
}

// Unsigned ATI2 BC5 retains both channels and decodes to opaque RG pixels.
#test
{
    const Blocks: [16] u8 = [
        255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
        0, 255, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let bytes  = ddsCompressedFixture(0x32495441, Blocks, hasAlpha: false)
    var reader = expect ImageReader.decode("bc5.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC5 and
                 source.width == 4 and
                 source.height == 4 and
                 source.data().count == 16 and
                 not source.hasAlpha and
                 not source.isSrgb and
                 source.alphaMode == .Straight)

    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    var seesRed, seesGreen: bool
    for y in 4
    {
        for x in 4
        {
            let pixel = decoded.pixelColor(x, y)
            Swag.require(pixel.b == 0 and pixel.a == 255)
            seesRed   = seesRed or pixel.r > pixel.g
            seesGreen = seesGreen or pixel.g > pixel.r
        }
    }

    Swag.require(seesRed and seesGreen)

    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))

    let truncated = ddsCompressedFixture(0x32495441, Blocks[until Blocks.count - 1], hasAlpha: false)
    var badReader: #decltype(expect ImageReader.decode("bc5.dds", nnBytes(truncated.toSlice())))
    var openError: Swag.Error
    catch { badReader = try ImageReader.decode("bc5.dds", nnBytes(truncated.toSlice())) } into openError
    Swag.require(openError.value() != null)
}

// DX10 DDS maps DXGI format 80 to the same unsigned BC4 payload contract.
#test
{
    const Blocks: [8] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let bytes  = ddsDxgiBlockFixture(80, Blocks)     // DXGI_FORMAT_BC4_UNORM.
    var reader = expect ImageReader.decode("bc4-dxgi.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC4 and source.data().count == 8 and not source.hasAlpha)
    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
}

// DX10 DDS maps DXGI format 83 to the same unsigned BC5 payload contract.
#test
{
    const Blocks: [16] u8 = [
        255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
        0, 255, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let bytes  = ddsDxgiBlockFixture(83, Blocks)     // DXGI_FORMAT_BC5_UNORM.
    var reader = expect ImageReader.decode("bc5-dxgi.dds", nnBytes(bytes.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC5 and source.data().count == 16 and not source.hasAlpha)
    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
}

// DX10 DDS preserves the linear and sRGB labels for BC1, BC2, and BC3.
#test
{
    const DxgiFormats: [6] u32  = [71, 72, 74, 75, 77, 78]
    const Formats:     [6] CompressedTextureFormat = [.BC1, .BC1, .BC2, .BC2, .BC3, .BC3]
    const Srgb:        [6] bool = [false, true, false, true, false, true]
    const Bc1:         [8] u8   = [0, 0xF8, 0xE0, 0x07, 0, 0x55, 0xAA, 0xFF]
    const Bc2:         [16] u8  = [0x10, 0x32, 0x54, 0x76, 0x98, 0xBA, 0xDC, 0xFE,
                                   0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    const Bc3: [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    for index in DxgiFormats.count
    {
        var blocks: [..] const u8
        if index < 2
        {
            blocks = Bc1
        }
        else if index < 4
        {
            blocks = Bc2
        }
        else
        {
            blocks = Bc3
        }

        let fixture = ddsDxgiBlockFixture(DxgiFormats[index], blocks)
        var reader  = expect ImageReader.decode("bc-srgb.dx10.dds", nnBytes(fixture.toSlice()))
        let source  = expect reader.readCompressedTexture(0)
        Swag.require(source.format == Formats[index] and
                     source.isSrgb == Srgb[index] and
                     source.hasAlpha and
                     source.data().count == blocks.count)
        let decoded = expect source.decode()
        let regular = expect reader.read(0)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
        reader.close()
    }
}

// BC3 packs interpolated alpha over a full block and clips the neighboring partial block.
#test
{
    const Blocks: [32] u8 = [
        255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0, 0, 0xF8, 0, 0xF8, 0, 0, 0, 0,
        0, 255, 6, 0x70, 0, 0, 0, 0, 0, 0xF8, 0, 0xF8, 0, 0, 0, 0]
    const ExpectedAlpha: [8] u8 = [255, 0, 218, 182, 145, 109, 72, 36]
    var image = Image.create(5, 2, .RGBA8)
    for topDown in [true, false]
    {
        expect TextureBlocks.decode(ref image, Blocks, .BC3, topDown)
        for alpha, index in ExpectedAlpha
        {
            let y     = cast(s32, (index / 4))
            let pixel = image.pixelColor(cast(s32, (index % 4)), topDown ? y : 1 - y)
            Swag.require(pixel.r == 255 and pixel.g == 0 and pixel.b == 0 and pixel.a == alpha)
        }

        Swag.require(image.pixelColor(4, topDown ? 0 : 1).a == 0)
        Swag.require(image.pixelColor(4, topDown ? 1 : 0).a == 255)
    }
}

// The alpha mask is meaningful only when DDPF_ALPHAPIXELS is declared.
#test
{
    for hasAlpha in 2
    {
        let pixelFlags = 0x40_u32 | (hasAlpha ? 0x1_u32 : 0_u32)
        let bytes      = ddsMaskedRgbaFixture(pixelFlags, 0)
        let image      = expect Image.decode("alpha-flag.dds", nnBytes(bytes.toSlice()))
        assertImage(image, 1, 1, .RGBA8)
        Swag.require(image.pixels[0] == 10 and image.pixels[1] == 20 and image.pixels[2] == 30)
        Swag.require(image.pixels[3] == (hasAlpha ? 0_u8 : 255_u8))
    }
}

#test
{
    var rgba = Image.create(2, 2, .RGBA8)
    for i in rgba.byteCount
    {
        rgba.pixels.storage()[i] = cast(u8, (i * 13))
    }

    let decoded = ddsRoundtrip(rgba)
    assertImage(decoded, 2, 2, .RGBA8)
    Swag.require(Memory.compare(rgba.pixels.storage(), decoded.pixels.storage(), rgba.byteCount) == 0)

    var grayAlpha = Image.create(3, 2, .GrayAlpha8)
    for i in grayAlpha.byteCount
    {
        grayAlpha.pixels.storage()[i] = cast(u8, (i * 17))
    }

    let decodedGray = ddsRoundtrip(grayAlpha)
    assertImage(decodedGray, 3, 2, .GrayAlpha8)
    Swag.require(Memory.compare(grayAlpha.pixels.storage(), decodedGray.pixels.storage(), grayAlpha.byteCount) == 0)
}

#test
{
    var deep    = Image.create(2, 2, .RGBA16)
    let samples = cast([*] u16, deep.pixels.storage())
    for i in 16
    {
        samples[i] = cast(u16, (i * 4001))
    }

    let decoded = ddsRoundtrip(deep)
    assertImage(decoded, 2, 2, .RGBA16)
    Swag.require(Memory.compare(deep.pixels.storage(), decoded.pixels.storage(), deep.byteCount) == 0)

    var hdr    = Image.create(2, 1, .RGBAF32)
    let values = cast([*] f32, hdr.pixels.storage())
    values[0] = -0.25
    values[1] = 0.5
    values[2] = 4.0
    values[3] = 1.0
    values[4] = 100.0
    values[5] = -2.0
    values[6] = 0.0
    values[7] = 0.75
    let decodedHdr = ddsRoundtrip(hdr)
    assertImage(decodedHdr, 2, 1, .RGBAF32)
    Swag.require(Memory.compare(hdr.pixels.storage(), decodedHdr.pixels.storage(), hdr.byteCount) == 0)

    for format in [PixelFormat.Gray16, PixelFormat.GrayAlpha16, PixelFormat.GrayF16,
                   PixelFormat.GrayAlphaF16, PixelFormat.GrayF32, PixelFormat.GrayAlphaF32]
    {
        var gray = Image.create(3, 2, format)
        for i in gray.byteCount
        {
            gray.pixels.storage()[i] = cast(u8, ((i * 31 + 9) & 0xFF))
        }

        let decodedGray = ddsRoundtrip(gray)
        assertImage(decodedGray, 3, 2, format)
        Swag.require(Memory.compare(gray.pixels.storage(), decodedGray.pixels.storage(), gray.byteCount) == 0)
    }
}

#test
{
    let bytes = ddsBc1Fixture()
    let image = expect Image.decode("block.dds", nnBytes(bytes.toSlice()))
    assertImage(image, 4, 4, .RGBA8)
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(1, 0) == Color.fromRgb(0, 255, 0))
    Swag.require(image.pixelColor(2, 0) == Color.fromRgb(170, 85, 0))
    Swag.require(image.pixelColor(3, 0) == Color.fromRgb(85, 170, 0))

    var options: DecodeOptions
    options.decodePixels = false
    let header = expect Image.decode("block.dds", nnBytes(bytes.toSlice()), options)
    Swag.require(header.width == 4 and
                 header.height == 4 and
                 header.pixelFormat == .RGBA8 and
                 not header.isValid())
}

// The final partial block row starts at its own position in the compressed level.
#test
{
    let bytes = ddsBc1Fixture(height: 5)
    let image = expect Image.decode("block-rows.dds", nnBytes(bytes.toSlice()))
    assertImage(image, 4, 5, .RGBA8)
    Swag.require(image.pixelColor(0, 3) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(0, 4) == Color.fromRgb(0, 0, 255))
}

#test
{
    const Invalid: [12] u8 = ['D', 'D', 'S', ' ', 0, 0, 0, 0, 0, 0, 0, 0]
    var errorOutcome: Swag.Error
    discard catch Image.decode("bad.dds", Invalid) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null)
}

// Padded BGR rows cover a vector group and an odd tail without reading
// row padding as pixels or borrowing the unused alpha mask.
#test
{
    const Width  = 9
    const Height = 2
    const Pitch  = 32
    const Header: [32] u32 = [
        0x20534444, 124, 0x100F, Height, Width, Pitch, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        32, 0x40, 0, 24, 0xFF0000, 0xFF00, 0xFF, 0,
        0x1000, 0, 0, 0, 0]
    var encoded: ConcatBuffer
    for field in Header
    {
        ddsAddU32(ref encoded, field)
    }

    for y in Height
    {
        for x in Width
        {
            encoded.addNative(cast(u8, x + 8))
            encoded.addNative(cast(u8, y + 20))
            encoded.addNative(cast(u8, x + y + 30))
        }

        for Pitch - 3 * Width
        {
            encoded.addNative(173_u8)
        }
    }

    let image = expect Image.decode("padded-bgr.dds", nnBytes(encoded.toSlice()))
    assertImage(image, Width, Height, .RGBA8)
    for y in Height
    {
        for x in Width
        {
            let pixel = image.pixelColor(cast(s32, x), cast(s32, y))
            Swag.require(pixel.r == x + y + 30 and pixel.g == y + 20 and pixel.b == x + 8 and pixel.a == 255)
        }
    }
}

// BC4 and BC5 expand a full block using both interpolation branches.
#test
{
    const Descending: [8] u8 = [255, 0, 218, 182, 145, 109, 72, 36]
    const Ascending:  [8] u8 = [0, 255, 51, 102, 153, 204, 0, 255]
    var selectors: u64
    for i in 16
    {
        selectors |= cast(u64, (i & 7)) << (16 + i * 3)
    }

    let words: [2] u64 = [selectors | 255, selectors | 0xFF00]
    let bytes = Swag.makeSlice(cast([*] const u8, ref words[0]), 16)
    var image = Image.create(4, 4, .RGBA8)
    for topDown in [true, false]
    {
        for format in [TextureBlocks.Format.BC4, TextureBlocks.Format.BC5]
        {
            expect TextureBlocks.decode(ref image, bytes, format, topDown)
            for i in 16
            {
                let y     = cast(s32, i / 4)
                let pixel = image.pixelColor(cast(s32, i % 4), topDown ? y : 3 - y)
                let index = i & 7
                Swag.require(pixel.r == Descending[index] and pixel.a == 255)
                if format == .BC4
                {
                    Swag.require(pixel.g == Descending[index] and pixel.b == Descending[index])
                }
                else
                {
                    Swag.require(pixel.g == Ascending[index] and pixel.b == 0)
                }
            }
        }
    }
}

// DDS expands wide RGB inputs into the DXGI RGBA layouts while writing each row.
#test
{
    const Width  = 5
    const Height = 3
    for format in [PixelFormat.RGB16, PixelFormat.RGBF16, PixelFormat.RGBF32]
    {
        var image = Image.create(Width, Height, format)
        for i in image.byteCount
        {
            image.pixels[i] = cast #wrap(u8, (i * 37 + 13))
        }

        var packed: PixelFormat
        switch format
        {
        case .RGB16:  packed = .RGBA16
        case .RGBF16: packed = .RGBAF16
        case .RGBF32: packed = .RGBAF32
        default:      unreachable
        }

        let expected = image.convertedTo(packed)
        let decoded  = ddsRoundtrip(image)
        assertImage(decoded, Width, Height, packed)
        Swag.require(Memory.compare(decoded.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)
    }
}

// Explicit BC2 alpha expands all sixteen nibbles in row order.
#test
{
    const Block: [16] u8 = [0x10, 0x32, 0x54, 0x76, 0x98, 0xBA, 0xDC, 0xFE, 0, 0xF8, 0, 0xF8, 0, 0, 0, 0]
    var image = Image.create(4, 4, .RGBA8)
    for topDown in [true, false]
    {
        expect TextureBlocks.decode(ref image, Block, .BC2, topDown)
        for i in 16
        {
            let y     = cast(s32, i / 4)
            let pixel = image.pixelColor(cast(s32, i % 4), topDown ? y : 3 - y)
            Swag.require(pixel.r == 255 and pixel.g == 0 and pixel.b == 0 and pixel.a == i * 17)
        }
    }
}

// Parallel block rows preserve orientation and clip the last column and row.
#test
{
    const Width   = 4097
    const Height  = 4097
    const Columns = (Width + 3) / 4
    const Rows    = (Height + 3) / 4
    var blocks: Array!{u64}
    blocks.resize(Columns * Rows)
    for row in Rows
    {
        let color = row & 1 ? 0x07E0_u64 : 0xF800_u64
        let word  = Core.BIG_ENDIAN ? Swag.byteSwap(color) : color
        for column in Columns
        {
            blocks[row * Columns + column] = word
        }
    }

    let packed = Swag.makeSlice(cast([*] const u8, blocks.storage()), blocks.count * 8)
    var image  = Image.create(Width, Height, .RGBA8)
    for topDown in [true, false]
    {
        expect TextureBlocks.decode(ref image, packed, .BC1, topDown)
        for y in Height
        {
            let color = (y / 4) & 1 ? Color.fromRgb(0, 255, 0) : Color.fromRgb(255, 0, 0)
            let first = cast(s32, (topDown ? y : Height - 1 - y))
            Swag.require(image.pixelColor(0, first) == color)
            Swag.require(image.pixelColor(Width - 1, first) == color)
        }
    }

    // Repeating one encoded block must still preserve each of its four rows.
    const Word = 0xFFAA5500_07E0F800_u64
    let repeated = Core.BIG_ENDIAN ? Swag.byteSwap(Word) : Word
    for i in blocks.count
    {
        blocks[i] = repeated
    }

    let colors = [Color.fromRgb(255, 0, 0), Color.fromRgb(0, 255, 0), Color.fromRgb(170, 85, 0), Color.fromRgb(85, 170, 0)]
    for topDown in [true, false]
    {
        expect TextureBlocks.decode(ref image, packed, .BC1, topDown)
        for y in Height
        {
            let first = cast(s32, (topDown ? y : Height - 1 - y))
            let color = colors[y & 3]
            Swag.require(image.pixelColor(0, first) == color)
            Swag.require(image.pixelColor(Width - 1, first) == color)
        }
    }
}

// All fourteen BC6H modes and the four reserved prefixes agree with bcdec v0.985.
// A partial last row and column exercise clipping before the RGBF16 copy.
#test
{
    const Prefixes: [18] u8 = [0, 1, 2, 6, 10, 14, 18, 22, 26, 30, 3, 7, 11, 15, 19, 23, 27, 31]
    var blocks: [Prefixes.count * 16] u8
    for block in Prefixes.count
    {
        let start = block * 16
        for byte in 16
        {
            blocks[start + byte] = cast #wrap(u8, byte * 73 + block * 41 + byte * block * 13 + 107)
        }

        blocks[start] = (blocks[start] & 224) | Prefixes[block]
    }

    for variant in 2_u32
    {
        let fixture = ddsDxgiBlockFixture(95 + variant, blocks, width: 71, height: 3)
        let bytes   = nnBytes(fixture.toSlice())
        let image   = expect Image.decode("hdr.dds", bytes)
        assertImage(image, 71, 3, .RGBF16)
        let checksum = variant == 0 ? 3524104421614687276_u64 : 16260002130478180061_u64
        Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == checksum)

        let probe = expect Image.decode("hdr.dds", bytes, {decodePixels: false})
        Swag.require(probe.pixelFormat == .RGBF16 and
                     probe.width == 71 and
                     probe.height == 3 and
                     probe.pixels.isEmpty())
        var problem: Swag.Error
        discard catch Image.decode("hdr.dds", bytes[until bytes.count - 1]) into problem
        Swag.require(problem.value() != null)
    }
}

// The eight BC7 modes agree with the reference on a two-row block texture.
#test
{
    const Name = "bc7-eight-modes.dds"
    let texture = expect File.readAllBytes(getTestFixturePath(Name))
    let result  = expect Image.decode(Name, texture.toSlice())
    assertImage(result, 16, 8, .RGBA8)
    Swag.require(Hash.Crc64.compute(result.pixels.toSlice()) == 17406574498934867642_u64)

    let probe = expect Image.decode(Name, texture.toSlice(), {decodePixels: false})
    Swag.require(probe.pixelFormat == .RGBA8 and
                 probe.width == 16 and
                 probe.height == 8 and
                 probe.pixels.isEmpty())
    var truncated: Swag.Error
    discard catch Image.decode(Name, texture.toSlice()[until texture.count - 1]) into truncated
    Swag.require(truncated.value() != null)
}

// BC7 payload extraction preserves the container blocks and decodes after the reader closes.
#test
{
    const Name = "bc7-eight-modes.dds"
    var reader = expect ImageReader.load(getTestFixturePath(Name))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC7 and
                 source.width == 16 and
                 source.height == 8 and
                 source.data().count == 128 and
                 source.hasAlpha and
                 not source.isSrgb)

    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    Swag.require(source.alphaMode == regular.alphaMode)

    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))
}

// Decodes a texture large enough to use workers and compares it with slices that decode on one thread.
func checkTextureWorkers(dxgiFormat, blockBytes, width, height: u32)
{
    const RowsPerSlice = 8_u32
    let columns  = (width + 3) / 4
    let rows     = (height + 3) / 4
    let rowBytes = cast(u64, columns) * blockBytes
    var blocks: Array!{u8}
    blocks.resize(rowBytes * rows)
    var seed = 0x2545F491_u32
    for ref value in blocks
    {
        seed        ^= seed << 13
        seed        ^= seed >> 17
        seed        ^= seed << 5
        deref value = cast(u8, seed >> 24)
    }

    let fixture = ddsDxgiBlockFixture(dxgiFormat, blocks.toSlice(), width, height).toArray()
    let whole   = expect Image.decode("workers.dds", fixture.toSlice())
    let stride  = cast(u64, whole.rowStride)
    var row: u32
    while row < rows
    {
        let count = Math.min(RowsPerSlice, rows - row)
        let lines = Math.min(count * 4, height - row * 4)
        let part  = blocks.toSlice()[row * rowBytes until (row + count) * rowBytes]
        let piece = ddsDxgiBlockFixture(dxgiFormat, part, width, lines).toArray()
        let image = expect Image.decode("slice.dds", piece.toSlice())
        let base  = cast(u64, height - row * 4 - lines) * stride
        Swag.require(image.pixelFormat == whole.pixelFormat)
        Swag.require(Slice.equals(image.pixels.toSlice(), whole.pixels.toSlice()[base until base + lines * stride]))
        row += count
    }
}

// The sizes cross the worker thresholds and end inside a block.
#test
{
    const Bc1 = 71_u32
    const Bc7 = 98_u32
    checkTextureWorkers(Bc7, 16, 1026, 259)
    checkTextureWorkers(Bc1, 8, 1026, 1031)
}
