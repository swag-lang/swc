#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func ktx2AddU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(value)
}

func ktx2AddU64(result: *ConcatBuffer, value: u64)
{
    result.addNative(value)
}

func ktx2BcFixture(vkFormat: u32, blocks: [..] const u8, premultiplied = false, compression: u32 = 0, width: u32 = 4, height: u32 = 4)->ConcatBuffer
{
    const DataOffset = 136_u64
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    ktx2AddU32(ref result, vkFormat)
    ktx2AddU32(ref result, 1)     // Type size.
    ktx2AddU32(ref result, width)
    ktx2AddU32(ref result, height)
    ktx2AddU32(ref result, 0)     // Depth.
    ktx2AddU32(ref result, 0)     // Layer count.
    ktx2AddU32(ref result, 1)     // Face count.
    ktx2AddU32(ref result, 1)     // Level count.
    ktx2AddU32(ref result, compression)
    ktx2AddU32(ref result, 104)     // Data format descriptor offset.
    ktx2AddU32(ref result, 28)      // Data format descriptor length.
    ktx2AddU32(ref result, 0)       // Key/value data offset.
    ktx2AddU32(ref result, 0)       // Key/value data length.
    ktx2AddU64(ref result, 0)       // Supercompression global data offset.
    ktx2AddU64(ref result, 0)       // Supercompression global data length.
    ktx2AddU64(ref result, DataOffset)
    ktx2AddU64(ref result, blocks.count)
    ktx2AddU64(ref result, blocks.count)

    // The decoder consumes the descriptor length and alpha-association flag.
    ktx2AddU32(ref result, 28)
    for 11
    {
        result.addNative(0_u8)
    }

    result.addNative(premultiplied ? 1_u8 : 0_u8)
    for 12
    {
        result.addNative(0_u8)
    }

    for 4
    {
        result.addNative(0_u8)
    }

    result.addBytes(blocks)
    return result
}

func ktx2Roundtrip(source: Image)->Image
{
    let encoded = expect source.encode("memory.ktx2")
    return expect Image.decode("roundtrip.ktx2", nnBytes(encoded.toSlice()))
}

#test
{
    const Formats: [18] PixelFormat = [.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16,
                                       .GrayF32, .GrayAlphaF32, .BGR8, .BGRA8, .RGB8, .RGBA8,
                                       .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32]
    for format in Formats
    {
        var source = Image.create(5, 3, format)
        for i in source.byteCount
        {
            source.pixels.storage()[i] = cast(u8, ((i * 37 + 11) & 0xFF))
        }

        let decoded = ktx2Roundtrip(source)
        assertImage(decoded, source.width, source.height, format)
        Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
    }
}

// Compressed KTX2 subresources preserve their block family, metadata and pixel orientation.
#test
{
    const Bc1: [8] u8  = [0, 0xF8, 0xE0, 0x07, 0x00, 0x55, 0xAA, 0xFF]
    const Bc2: [16] u8 = [0x10, 0x32, 0x54, 0x76, 0x98, 0xBA, 0xDC, 0xFE,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    const Bc3: [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    const VkFormats: [4] u32  = [131, 133, 135, 138]
    const Formats:   [4] CompressedTextureFormat = [.BC1, .BC1, .BC2, .BC3]
    const Alpha:     [4] bool = [false, true, true, true]
    const Srgb:      [4] bool = [false, false, false, true]
    for index in VkFormats.count
    {
        let premultiplied = index == 2
        var blocks: [..] const u8
        if index < 2
        {
            blocks = Bc1
        }
        else if index == 2
        {
            blocks = Bc2
        }
        else
        {
            blocks = Bc3
        }

        let fixture = ktx2BcFixture(VkFormats[index], blocks, premultiplied)
        var reader  = expect ImageReader.decode("compressed.ktx2", nnBytes(fixture.toSlice()))
        let source  = expect reader.readCompressedTexture(0)
        Swag.require(source.format == Formats[index] and
                     source.width == 4 and
                     source.height == 4 and
                     source.hasAlpha == Alpha[index] and
                     source.isSrgb == Srgb[index] and
                     source.data().count == blocks.count)
        Swag.require(source.alphaMode == (premultiplied ? .Premultiplied : .Straight))

        let decoded = expect source.decode()
        let regular = expect reader.read(0)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
        reader.close()
        let retained = expect source.decode()
        Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))
    }
}

// KTX2 exposes unsigned BC4 blocks as opaque single-channel grayscale textures.
#test
{
    const Blocks: [8] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let fixture = ktx2BcFixture(139, Blocks)
    var reader  = expect ImageReader.decode("bc4.ktx2", nnBytes(fixture.toSlice()))
    let source  = expect reader.readCompressedTexture(0)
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

    var badReader: #decltype(expect ImageReader.decode("bc4.ktx2", nnBytes(fixture.toSlice())))
    var openError: Swag.Error
    let bytes     = nnBytes(fixture.toSlice())
    let truncated = bytes[until bytes.count - 1]
    catch { badReader = try ImageReader.decode("bc4.ktx2", nnBytes(truncated)) } into openError
    Swag.require(openError.value() != null)
}

// KTX2 exposes unsigned BC5 with both unassociated channels and no alpha.
#test
{
    const Blocks: [16] u8 = [
        255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
        0, 255, 0x88, 0xC6, 0xFA, 0, 0, 0]
    let fixture = ktx2BcFixture(141, Blocks, premultiplied: true)
    var reader  = expect ImageReader.decode("bc5.ktx2", nnBytes(fixture.toSlice()))
    let source  = expect reader.readCompressedTexture(0)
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

    let bytes     = nnBytes(fixture.toSlice())
    let truncated = bytes[until bytes.count - 1]
    var badReader: #decltype(expect ImageReader.decode("bc5.ktx2", nnBytes(truncated)))
    var openError: Swag.Error
    catch { badReader = try ImageReader.decode("bc5.ktx2", nnBytes(truncated)) } into openError
    Swag.require(openError.value() != null)
}

// KTX2 extracts owned BC blocks from Zstandard and ZLIB supercompressed levels.
#test
{
    const Bc3: [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    let plainFixture = ktx2BcFixture(137, Bc3)
    var plainReader  = expect ImageReader.decode("plain.ktx2", nnBytes(plainFixture.toSlice()))
    let plainSource  = expect plainReader.readCompressedTexture(0)
    for scheme in [2_u8, 3]
    {
        var fixture = ktx2BcFixture(137, Bc3)
        fixture.makeLinear()
        var plain = unwrap fixture.toSlice()
        var compressed: Array!{u8}
        if scheme == 2
        {
            compressed = Compress.Zstd.compress(Bc3)
        }
        else
        {
            var zlib: Compress.ZLib
            compressed = expect zlib.compress(Bc3)
        }

        plain[44] = scheme
        deref cast(*u64, plain.buffer + 88) = compressed.count
        var encoded: ConcatBuffer
        encoded.addBytes(plain[until 136])
        encoded.addBytes(compressed.toSlice())

        var reader = expect ImageReader.decode("supercompressed.ktx2", nnBytes(encoded.toSlice()))
        let source = expect reader.readCompressedTexture(0)
        Swag.require(source.format == .BC3 and
                     source.data().count == Bc3.count and
                     Slice.equals(source.data(), plainSource.data()))
        let decoded = expect source.decode()
        let regular = expect reader.read(0)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
        reader.close()
        let retained = expect source.decode()
        Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))

        var oversized: Array!{u8}
        oversized.add(Bc3)
        oversized.add(0)
        var invalidCompressed: Array!{u8}
        if scheme == 2
        {
            invalidCompressed = Compress.Zstd.compress(oversized.toSlice())
        }
        else
        {
            var zlib: Compress.ZLib
            invalidCompressed = expect zlib.compress(oversized.toSlice())
        }

        var invalidFixture = ktx2BcFixture(137, Bc3)
        invalidFixture.makeLinear()
        var invalidHeader = unwrap invalidFixture.toSlice()
        invalidHeader[44] = scheme
        deref cast(*u64, invalidHeader.buffer + 88) = invalidCompressed.count
        var invalidBytes: ConcatBuffer
        invalidBytes.addBytes(invalidHeader[until 136])
        invalidBytes.addBytes(invalidCompressed.toSlice())
        var invalidReader = expect ImageReader.decode("oversized.ktx2", nnBytes(invalidBytes.toSlice()))
        var invalidSource: CompressedTextureSource
        var invalidError:  Swag.Error
        catch { invalidSource = try invalidReader.readCompressedTexture(0) } into invalidError
        Swag.require(invalidError.value() != null)
        invalidReader.close()
    }

    plainReader.close()
}

// Supercompressed KTX2 extraction selects the indexed array layer from the inflated level.
#test
{
    const Blocks: [32] u8 = [
        255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0, 0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0,
        0, 255, 0x88, 0xC6, 0xFA, 0, 0, 0, 0xE0, 0x07, 0x00, 0xF8, 0, 0, 0, 0]
    var plainFixture = ktx2BcFixture(137, Blocks)
    plainFixture.makeLinear()
    var plainBytes = unwrap plainFixture.toSlice()
    deref cast(*u32, plainBytes.buffer + 32) = 2
    var plainReader = expect ImageReader.decode("array.ktx2", nnBytes(plainBytes))
    let expected    = expect plainReader.readCompressedTexture(1)

    var fixture = ktx2BcFixture(137, Blocks)
    fixture.makeLinear()
    var header = unwrap fixture.toSlice()
    deref cast(*u32, header.buffer + 32) = 2
    let compressed = Compress.Zstd.compress(Blocks)
    header[44] = 2
    deref cast(*u64, header.buffer + 88) = compressed.count
    var encoded: ConcatBuffer
    encoded.addBytes(header[until 136])
    encoded.addBytes(compressed.toSlice())

    var reader = expect ImageReader.decode("array-supercompressed.ktx2", nnBytes(encoded.toSlice()))
    Swag.require(reader.info.frames.count == 2)
    let source = expect reader.readCompressedTexture(1)
    Swag.require(source.format == .BC3 and
                 source.layer == 1 and
                 source.data().count == 16 and
                 Slice.equals(source.data(), expected.data()))
    let decoded = expect source.decode()
    let regular = expect reader.read(1)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))
    plainReader.close()
}

// KTX2 bounds supercompressed block extraction by the declared decoded level size.
#test
{
    const Bc3: [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    var fixture = ktx2BcFixture(137, Bc3)
    fixture.makeLinear()
    var header     = unwrap fixture.toSlice()
    let compressed = Compress.Zstd.compress(Bc3)
    header[44] = 2
    deref cast(*u64, header.buffer + 88) = compressed.count
    var encoded: ConcatBuffer
    encoded.addBytes(header[until 136])
    encoded.addBytes(compressed.toSlice())

    var options: DecodeOptions
    options.maxDecodedBytes = Bc3.count - 1
    var limited: #decltype(expect ImageReader.decode("limited.ktx2", nnBytes(encoded.toSlice()), options))
    var failure: Swag.Error
    catch { limited = try ImageReader.decode("limited.ktx2", nnBytes(encoded.toSlice()), options) } into failure
    Swag.require(failure.value() != null)
}

// Compressed extraction rejects non-BC KTX2 before inflating its level.
#test
{
    const Bc3: [16] u8 = [255, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                          0, 0xF8, 0xE0, 0x07, 0, 0, 0, 0]
    var fixture = ktx2BcFixture(137, Bc3)
    fixture.makeLinear()
    var header = unwrap fixture.toSlice()
    deref cast(*u32, header.buffer + 12) = 37     // Uncompressed RGBA8.
    header[44] = 2
    deref cast(*u64, header.buffer + 88) = 1
    deref cast(*u64, header.buffer + 96) = 64
    var encoded: ConcatBuffer
    encoded.addBytes(header[until 136])
    encoded.addNative(0_u8)     // Not a valid Zstandard frame.

    var reader = expect ImageReader.decode("non-bc-compressed.ktx2", nnBytes(encoded.toSlice()))
    var source:  CompressedTextureSource
    var failure: Swag.Error
    catch { source = try reader.readCompressedTexture(0) } into failure
    Swag.require(failure.value() is UnsupportedFormatError)
    reader.close()
}

// KTX2 decompresses a level under its validated decoded byte count before copying pixels.
#test
{
    var source = Image.create(32, 32, .RGBA8)
    source.fill(Color.fromArgb(123, 17, 34, 51))
    var encoded = expect source.encode("plain.ktx2")
    encoded.makeLinear()
    var plain      = unwrap encoded.toSlice()
    let dataOffset = deref cast(*const u64, (plain.buffer + 80))
    let rawLength  = deref cast(*const u64, (plain.buffer + 96))
    let level      = plain[dataOffset until dataOffset + rawLength]
    var oversized: Array!{u8}
    oversized.add(level)
    oversized.add(0)

    for scheme in [2_u8, 3]
    {
        var zlib: Compress.ZLib
        for invalid in [false, true]
        {
            let input      = invalid ? oversized.toSlice() : level
            let compressed = scheme == 2 ? Compress.Zstd.compress(input) : expect zlib.compress(input)

            plain[44] = scheme
            deref cast(*u64, (plain.buffer + 88)) = compressed.count
            var rebuilt: ConcatBuffer
            rebuilt.addBytes(plain[until dataOffset])
            rebuilt.addBytes(compressed.toSlice())

            if invalid
            {
                var failure: Swag.Error
                discard catch Image.decode("compressed.ktx2", nnBytes(rebuilt.toSlice())) into failure
                Swag.require(failure.value() != null)
            }
            else
            {
                let decoded = expect Image.decode("compressed.ktx2", nnBytes(rebuilt.toSlice()))
                assertImage(decoded, 32, 32, .RGBA8)
                Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
            }
        }
    }
}

#test
{
    var source = Image.create(3, 2, .RGB16)
    source.clear()
    var encoded = expect source.encode("probe.ktx2")
    var options: DecodeOptions
    options.decodePixels = false
    let header = expect Image.decode("probe.ktx2", nnBytes(encoded.toSlice()), options)
    Swag.require(header.width == 3 and
                 header.height == 2 and
                 header.pixelFormat == .RGB16 and
                 not header.isValid())

    encoded.makeLinear()
    var bytes = unwrap encoded.toSlice()
    deref cast(*u32, bytes.buffer + 20) = 400_000_000

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("oversized.ktx2", bytes) } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    options.maxPixels       = 0
    options.maxDecodedBytes = 0
    errorOutcome            = {}
    catch { image = try Image.decode("oversized.ktx2", bytes, options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    const Invalid: [12] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    errorOutcome = {}
    discard catch Image.decode("bad.ktx2", Invalid) into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Error: KTXorientation needs one direction for each texture dimension.
#test
{
    var source  = Image.create(1, 1, .RGBA8)
    var encoded = expect source.encode("short-orientation.ktx2")
    encoded.makeLinear()
    var bytes     = unwrap encoded.toSlice()
    let kvdOffset = cast(u32, bytes.count)
    deref cast(*u32, bytes.buffer + 56) = kvdOffset
    deref cast(*u32, bytes.buffer + 60) = 20

    var fixture: ConcatBuffer
    fixture.addBytes(bytes)
    fixture.addNative(16_u32)     // key plus NUL and one value byte
    fixture.addBytes("KTXorientation")
    fixture.addNative(0_u8)
    fixture.addNative('r')

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("short-orientation.ktx2", nnBytes(fixture.toSlice())) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Decode Khronos RGBA8 packed textures with both vertical orientations.
#test
{
    const Names: [2] string = ["ktx2-rgba-packed-unorm.ktx2", "ktx2-rgba-packed-srgb.ktx2"]
    const Crcs:  [2] u64    = [11740699541499367249_u64, 6821568150130671602_u64]
    for name, index in Names
    {
        let path  = getTestFixturePath(name)
        let image = expect Image.load(path)
        assertImage(image, 3, 5, .RGBA8)
        Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == Crcs[index])

        var reader = expect ImageReader.load(path)
        let frame  = expect reader.read(0)
        Swag.require(Slice.equals(image.pixels.toSlice(), frame.pixels.toSlice()))
    }
}

// Accept older orientation strings without a NUL, and reject a non-NUL suffix.
#test
{
    const Name = "ktx2-rgba-packed-srgb.ktx2"
    var fixture  = expect File.readAllBytes(getTestFixturePath(Name))
    let metadata = deref cast(*const u32, fixture.storage() + 56)
    let entry    = cast(*u32, fixture.storage() + metadata)
    let suffix   = metadata + 4 + deref entry - 1
    fixture[suffix] = 'x'
    var failure: Swag.Error
    discard catch Image.decode(Name, fixture.toSlice()) into failure
    Swag.require(failure.value() != null)

    // The original padding still keeps the next metadata entry aligned.
    deref entry -= 1
    let image = expect Image.decode(Name, fixture.toSlice())
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 6821568150130671602_u64)
}

// The two KTX2 BC6H formats decode to opaque RGB half samples without changing signed magnitudes.
#test
{
    const Block: [16] u8 = [0x03, 0xD0, 0x9B, 0x66, 0x31, 0xFC, 0xC7, 0x92,
                            0x5D, 0x28, 0xF3, 0xBE, 0x89, 0x54, 0x1F, 0xEA]
    for variant in 2_u32
    {
        let fixture = ktx2BcFixture(143 + variant, Block, premultiplied: true, width: 3, height: 2)
        var reader  = expect ImageReader.decode("hdr.ktx2", nnBytes(fixture.toSlice()))
        let image   = expect reader.read(0)
        assertImage(image, 3, 2, .RGBF16)
        Swag.require(image.alphaMode == .Straight)
        let checksum = variant == 0 ? 1807017390709737559_u64 : 4281836507071679184_u64
        Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == checksum)
    }
}

// BC7 sRGB retains its stored values and clips both edges of its last block row.
#test
{
    let path   = getTestFixturePath("bc7-srgb-clipped.ktx2")
    let result = expect Image.load(path)
    assertImage(result, 13, 7, .RGBA8)
    Swag.require(Hash.Crc64.compute(result.pixels.toSlice()) == 1839993950864328395_u64)

    var reader = expect ImageReader.load(path)
    let frame  = expect reader.read(0)
    Swag.require(Slice.equals(result.pixels.toSlice(), frame.pixels.toSlice()))
}

// BC7 sRGB blocks remain owned and preserve their clipped edge pixels through CPU decode.
#test
{
    let path   = getTestFixturePath("bc7-srgb-clipped.ktx2")
    var reader = expect ImageReader.load(path)
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC7 and
                 source.width == 13 and
                 source.height == 7 and
                 source.data().count == 128 and
                 source.hasAlpha and
                 source.isSrgb)

    let decoded = expect source.decode()
    let regular = expect reader.read(0)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), regular.pixels.toSlice()))
    Swag.require(source.alphaMode == regular.alphaMode)

    reader.close()
    let retained = expect source.decode()
    Swag.require(Slice.equals(decoded.pixels.toSlice(), retained.pixels.toSlice()))
}

// Four-byte rows reverse in complete vectors with a separate odd-height tail.
#test
{
    for format in [PixelFormat.RGBA8, PixelFormat.GrayAlpha16]
    {
        var source = Image.create(1, 259, format)
        for index in source.pixels.count
        {
            source.pixels[index] = cast #wrap(u8, index * 37 + index / 11)
        }

        let decoded = ktx2Roundtrip(source)
        assertImage(decoded, source.width, source.height, format)
        Swag.require(Slice.equals(source.pixels.toSlice(), decoded.pixels.toSlice()))
    }
}
