#global private

using Swag, Core

func exrAddU32(result: *ConcatBuffer, value: u32) => result.addLittleEndian(value)

func exrAddU64(result: *ConcatBuffer, value: u64) => result.addLittleEndian(value)

func exrAddText(result: *ConcatBuffer, value: string)
{
    result.addBytes(value)
    result.addNative(0_u8)
}

func exrAddAttribute(result: *ConcatBuffer, name, type: string, payload: [..] const u8)
{
    exrAddText(result, name)
    exrAddText(result, type)
    exrAddU32(result, cast(u32, payload.count))
    result.addBytes(payload)
}

func exrZipFixture(width: u32, packed: [..] const u8, extraName = "", rowsPerBlock = 1_u32, blocks = 1_u32, alternate: maybe [..] const u8 = null, compressionMode = 0_u8, height = 0_u32, pLinear = false, withDepth = false)->ConcatBuffer
{
    var channels: ConcatBuffer
    exrAddText(ref channels, "Y")
    exrAddU32(ref channels, 1)     // HALF channel.
    exrAddU32(ref channels, pLinear ? 1 : 0)
    exrAddU32(ref channels, 1)
    exrAddU32(ref channels, 1)
    if withDepth
    {
        exrAddText(ref channels, "Z")
        exrAddU32(ref channels, 2)     // FLOAT depth plane.
        exrAddU32(ref channels, 0)
        exrAddU32(ref channels, 1)
        exrAddU32(ref channels, 1)
    }

    channels.addNative(0_u8)

    let inferred = rowsPerBlock == 32 ? 4_u8 : (rowsPerBlock == 16 ? 3_u8 : 2_u8)
    var compression: [1] u8 = [compressionMode ? compressionMode : inferred]
    var dataWindow:  ConcatBuffer
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, width - 1)
    exrAddU32(ref dataWindow, (height ? height : blocks * rowsPerBlock) - 1)

    var header: ConcatBuffer
    exrAddAttribute(ref header, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref header, "compression", "compression", compression)
    exrAddAttribute(ref header, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    if extraName.count
    {
        exrAddAttribute(ref header, extraName, "string", "ignored")
    }

    header.addNative(0_u8)

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2)
    result.addBytes(unwrap header.toSlice())
    var chunkOffset = result.count() + cast(u64, blocks) * 8
    for block in blocks
    {
        let stream = (block & 1) and alternate ? alternate : packed
        exrAddU64(ref result, chunkOffset)
        chunkOffset += stream.count + 8
    }

    for block in blocks
    {
        let stream = (block & 1) and alternate ? alternate : packed
        exrAddU32(ref result, block * rowsPerBlock)
        exrAddU32(ref result, cast(u32, stream.count))
        result.addBytes(stream)
    }

    return result
}

struct ExrFixtureLevel
{
    width, height:  u32
    levelX, levelY: u32
}

func exrTiledFixture(width, height, tileWidth, tileHeight: u32, samples: [..] const u16, xMin = 0_s32, yMin = 0_s32, mode = 0_u8, tableOffset: maybe *u64 = null, lowerLevels: [..] const ExrFixtureLevel = [], display: maybe *const Exr.Window = null)->ConcatBuffer
{
    var channels: ConcatBuffer
    exrAddText(ref channels, "Y")
    exrAddU32(ref channels, 1)     // HALF channel.
    exrAddU32(ref channels, 0)
    exrAddU32(ref channels, 1)
    exrAddU32(ref channels, 1)
    channels.addNative(0_u8)

    var compression: [1] u8 = [0]
    var dataWindow:  ConcatBuffer
    exrAddU32(ref dataWindow, cast #bit(u32, xMin))
    exrAddU32(ref dataWindow, cast #bit(u32, yMin))
    exrAddU32(ref dataWindow, cast #bit(u32, xMin + cast(s32, width) - 1))
    exrAddU32(ref dataWindow, cast #bit(u32, yMin + cast(s32, height) - 1))

    var tileDescription: ConcatBuffer
    exrAddU32(ref tileDescription, tileWidth)
    exrAddU32(ref tileDescription, tileHeight)
    tileDescription.addNative(mode)

    var header: ConcatBuffer
    exrAddAttribute(ref header, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref header, "compression", "compression", compression)
    exrAddAttribute(ref header, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    if display
    {
        var window: ConcatBuffer
        for coordinate in [display.xMin, display.yMin, display.xMax, display.yMax]
        {
            exrAddU32(ref window, cast #bit(u32, coordinate))
        }

        exrAddAttribute(ref header, "displayWindow", "box2i", unwrap window.toSlice())
    }

    exrAddAttribute(ref header, "tiles", "tiledesc", unwrap tileDescription.toSlice())
    header.addNative(0_u8)

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2 | 0x200)     // Tiled version flag.
    result.addBytes(unwrap header.toSlice())
    if let table = tableOffset
    {
        deref table = result.count()
    }

    var levels: Array!{ExrFixtureLevel}
    levels.add({width, height, 0, 0})
    levels.add(lowerLevels)
    var offsets: Array!{u64}
    var chunks:  ConcatBuffer
    for level in levels
    {
        let tilesX = (level.width + tileWidth - 1) / tileWidth
        let tilesY = (level.height + tileHeight - 1) / tileHeight
        for tileY in tilesY
        {
            for tileX in tilesX
            {
                let tileW = Math.min(tileWidth, level.width - tileX * tileWidth)
                let tileH = Math.min(tileHeight, level.height - tileY * tileHeight)
                offsets.add(chunks.count())
                exrAddU32(ref chunks, tileX)
                exrAddU32(ref chunks, tileY)
                exrAddU32(ref chunks, level.levelX)
                exrAddU32(ref chunks, level.levelY)
                exrAddU32(ref chunks, tileW * tileH * 2)
                for row in tileH
                {
                    let sourceY = level.height - tileY * tileHeight - row - 1
                    for column in tileW
                    {
                        let sourceX = tileX * tileWidth + column
                        let sample  = level.levelX or level.levelY ? 0_u16 : samples[sourceY * width + sourceX]
                        chunks.addNative(sample)
                    }
                }
            }
        }
    }

    let chunksStart = result.count() + offsets.count * 8
    for offset in offsets
    {
        exrAddU64(ref result, chunksStart + offset)
    }

    chunks.makeLinear()
    result.addBytes(unwrap chunks.toSlice())
    return result
}

func exrTiledRgbHalfFixture(width, height, tileWidth, tileHeight: u32, samples: [..] const u16, xMin = 0_s32, yMin = 0_s32)->ConcatBuffer
{
    let tilesX = (width + tileWidth - 1) / tileWidth
    let tilesY = (height + tileHeight - 1) / tileHeight
    let count  = tilesX * tilesY

    var channels: ConcatBuffer
    for name in ["B", "G", "R"]
    {
        exrAddText(ref channels, name)
        exrAddU32(ref channels, 1)     // HALF channel.
        exrAddU32(ref channels, 0)
        exrAddU32(ref channels, 1)
        exrAddU32(ref channels, 1)
    }

    channels.addNative(0_u8)

    var compression: [1] u8 = [0]
    var dataWindow:  ConcatBuffer
    exrAddU32(ref dataWindow, cast #bit(u32, xMin))
    exrAddU32(ref dataWindow, cast #bit(u32, yMin))
    exrAddU32(ref dataWindow, cast #bit(u32, xMin + cast(s32, width) - 1))
    exrAddU32(ref dataWindow, cast #bit(u32, yMin + cast(s32, height) - 1))

    var tileDescription: ConcatBuffer
    exrAddU32(ref tileDescription, tileWidth)
    exrAddU32(ref tileDescription, tileHeight)
    tileDescription.addNative(0_u8)

    var header: ConcatBuffer
    exrAddAttribute(ref header, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref header, "compression", "compression", compression)
    exrAddAttribute(ref header, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    exrAddAttribute(ref header, "tiles", "tiledesc", unwrap tileDescription.toSlice())
    header.addNative(0_u8)

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2 | 0x200)
    result.addBytes(unwrap header.toSlice())
    var chunkOffset = result.count() + cast(u64, count) * 8
    for tileY in tilesY
    {
        for tileX in tilesX
        {
            let tileW = Math.min(tileWidth, width - tileX * tileWidth)
            let tileH = Math.min(tileHeight, height - tileY * tileHeight)
            exrAddU64(ref result, chunkOffset)
            chunkOffset += 20 + cast(u64, tileW) * tileH * 6
        }
    }

    for tileY in tilesY
    {
        for tileX in tilesX
        {
            let tileW = Math.min(tileWidth, width - tileX * tileWidth)
            let tileH = Math.min(tileHeight, height - tileY * tileHeight)
            var chunk: ConcatBuffer
            for component in [2_u32, 1, 0]     // B, G, R channel planes.
            {
                for row in tileH
                {
                    let sourceY = height - tileY * tileHeight - row - 1
                    for column in tileW
                    {
                        let sourceX = tileX * tileWidth + column
                        chunk.addNative(samples[(sourceY * width + sourceX) * 3 + component])
                    }
                }
            }

            exrAddU32(ref result, tileX)
            exrAddU32(ref result, tileY)
            exrAddU32(ref result, 0)
            exrAddU32(ref result, 0)
            exrAddU32(ref result, cast(u32, chunk.count()))
            result.addBytes(unwrap chunk.toSlice())
        }
    }

    return result
}

func exrMixedRgbYFixture()->ConcatBuffer
{
    var channels: ConcatBuffer
    for name in ["B", "G", "R", "Y"]
    {
        exrAddText(ref channels, name)
        exrAddU32(ref channels, 1)     // HALF channel.
        exrAddU32(ref channels, 0)
        exrAddU32(ref channels, 1)
        exrAddU32(ref channels, 1)
    }

    channels.addNative(0_u8)

    var compression: [1] u8 = [0]     // No compression.
    var dataWindow:  ConcatBuffer
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, 0)

    var header: ConcatBuffer
    exrAddAttribute(ref header, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref header, "compression", "compression", compression)
    exrAddAttribute(ref header, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    header.addNative(0_u8)

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2)
    result.addBytes(unwrap header.toSlice())
    return result
}

func exrUnalignedFloatFixture(names: [..] const string, width = 1_u32)->ConcatBuffer
{
    var channels: ConcatBuffer
    var samples:  ConcatBuffer
    for name in names
    {
        exrAddText(ref channels, name)
        exrAddU32(ref channels, name == "A" or name == "B" ? 1 : 2)
        exrAddU32(ref channels, 0)
        exrAddU32(ref channels, 1)
        exrAddU32(ref channels, 1)

        for _ in width
        {
            switch name
            {
            case "A":
                samples.addNative(0x3800_u16)     // Half 0.5.

            case "B":
                samples.addNative(0x0001_u16)     // Smallest half subnormal.

            case "G":
                exrAddU32(ref samples, 0x80000000)     // Float -0.0.

            case "R", "Y":
                exrAddU32(ref samples, 0x3F800000)     // Float 1.0.
            }
        }
    }

    channels.addNative(0_u8)

    var compression: [1] u8 = [0]     // No compression.
    var dataWindow:  ConcatBuffer
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, 0)
    exrAddU32(ref dataWindow, width - 1)
    exrAddU32(ref dataWindow, 0)

    var header: ConcatBuffer
    exrAddAttribute(ref header, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref header, "compression", "compression", compression)
    exrAddAttribute(ref header, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    header.addNative(0_u8)

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2)
    result.addBytes(unwrap header.toSlice())
    let tableEnd    = result.count() + 8
    let chunkOffset = tableEnd + (tableEnd & 1 ? 0 : 1)
    exrAddU64(ref result, chunkOffset)
    while result.count() < chunkOffset
    {
        result.addNative(0_u8)
    }

    exrAddU32(ref result, 0)     // First scanline.
    exrAddU32(ref result, cast(u32, samples.count()))
    result.addBytes(unwrap samples.toSlice())
    return result
}

// PXR24 restarts prediction for every row and channel, including a stored FLOAT depth plane.
#test
{
    const Packed: [48] u8 = [0x78, 0x9C, 0xB3, 0x61, 0xA9, 0x71, 0xB1, 0x01, 0x62, 0x06, 0x28, 0xB0,
                             0x6F, 0xA8, 0x3F, 0x08, 0xC2, 0x0D, 0x0D, 0x0C, 0x0C, 0x20, 0x0C, 0x07,
                             0x7B, 0x5A, 0xFE, 0x1C, 0x01, 0x62, 0x38, 0xDF, 0xBE, 0xB1, 0xFE, 0x00,
                             0x10, 0x33, 0x40, 0x94, 0xC1, 0x55, 0x02, 0x00, 0x01, 0x37, 0x11, 0xF9]
    const Gray: [16] u16 = [0x3C00, 0x4000, 0xBC00, 0, 0x3C00, 0x4000, 0xBC00, 0,
                            0, 0xBC00, 0x4000, 0x3C00, 0, 0xBC00, 0x4000, 0x3C00]
    const Depth: [16] u32 = [0x3F80_0000, 0xC000_0000, 0x3F00_0000, 0, 0x3F80_0000, 0xC000_0000, 0x3F00_0000, 0,
                             0, 0x3F00_0000, 0xC000_0000, 0x3F80_0000, 0, 0x3F00_0000, 0xC000_0000, 0x3F80_0000]
    const Channels: [2] Exr.Channel = [{name: "Y", pixelType: 1}, {name: "Z", pixelType: 2}]
    var scratch: Exr.ScanlineScratch
    var planes:  Array!{Exr.ChunkPlane}
    Swag.require(Exr.layoutPlanes(Channels, 8, 0, 2, true, ref planes) == 96)
    expect Exr.decodePxr24(Packed, 96, 0, 2, planes.toSlice(), ref scratch.unpacked, ref scratch.reordered)
    let fixture = exrZipFixture(8, Packed, rowsPerBlock: 16, compressionMode: Exr.Pxr24Compression, height: 2, withDepth: true)
    let image   = expect Image.decode("pxr24-depth.exr", nnBytes(fixture.toSlice()))
    assertImage(image, 8, 2, .GrayF16)
    for row in 2_u64
    {
        let scanline = scratch.reordered.storage() + row * 48
        Swag.require(Memory.compare(ref Gray[row * 8], scanline, 16) == 0)
        Swag.require(Memory.compare(ref Depth[row * 8], scanline + 16, 32) == 0)
        Swag.require(Memory.compare(ref Gray[(1 - row) * 8], image.pixels.storage() + row * 16, 16) == 0)
    }
}

// B44A combines a differential block and constant blocks at the right and bottom image edges.
#test
{
    const Packed: [23] u8 = [0xBC, 0x00, 0x02, 0x18, 0x61, 0x8A, 0x28, 0xA2, 0x8A, 0x28, 0xA2, 0x8A, 0x28, 0xA2,
                             0x43, 0xFF, 0xFC, 0xC0, 0x00, 0xFC, 0xB8, 0x00, 0xFC]
    const Expected: [25] u16 = [0x4000, 0x4000, 0x4000, 0x4000, 0x3800,
                                0x3C03, 0x3C05, 0x3C07, 0x3C09, 0xBC00,
                                0x3C02, 0x3C04, 0x3C06, 0x3C08, 0xBC00,
                                0x3C01, 0x3C03, 0x3C05, 0x3C07, 0xBC00,
                                0x3C00, 0x3C02, 0x3C04, 0x3C06, 0xBC00]
    let fixture = exrZipFixture(5, Packed, rowsPerBlock: 32, compressionMode: Exr.B44ACompression, height: 5)
    let image   = expect Image.decode("b44a.exr", nnBytes(fixture.toSlice()))
    assertImage(image, 5, 5, .GrayF16)
    Swag.require(Memory.compare(ref Expected[0], image.pixels.storage(), Expected.count * 2) == 0)

    let truncated = exrZipFixture(5, Packed[until 22], rowsPerBlock: 32, compressionMode: Exr.B44ACompression, height: 5)
    requireError(try Image.decode("truncated-b44a.exr", nnBytes(truncated.toSlice())), Errors.InvalidFormatError)
    let perceptual = exrZipFixture(5, Packed, rowsPerBlock: 32, compressionMode: Exr.B44ACompression, height: 5, pLinear: true)

    // A perceptually linear channel stores exponentials, and negative codes have no logarithm.
    const Logarithms: [25] u16 = [0x458C, 0x458C, 0x458C, 0x458C, 0xC58C,
                                  0x25FE, 0x28FD, 0x2AFA, 0x2C7B, 0x0000,
                                  0x23FE, 0x27FC, 0x29FC, 0x2BF8, 0x0000,
                                  0x1FFF, 0x25FE, 0x28FD, 0x2AFA, 0x0000,
                                  0x0000, 0x23FE, 0x27FC, 0x29FC, 0x0000]
    let linear = expect Image.decode("perceptual-b44a.exr", nnBytes(perceptual.toSlice()))
    assertImage(linear, 5, 5, .GrayF16)
    Swag.require(Memory.compare(ref Logarithms[0], linear.pixels.storage(), Logarithms.count * 2) == 0)
}

// libOpenEXR wrote these DWA images and decoded each one into a lossless ZIP image. The transform
// works in single precision, so a sample may land on the neighboring perceptual half value.
#test
{
    const Names: [4] string = ["exr-dwaa-scanlines", "exr-dwaa-luminance", "exr-dwab-tiles", "exr-dwab-mixed"]
    for name in Names
    {
        let image     = expect Image.load(getTestFixturePath(Format.toString("%.exr", name)))
        let reference = expect Image.load(getTestFixturePath(Format.toString("%-reference.exr", name)))
        Swag.require(image.pixelFormat == reference.pixelFormat)
        Swag.require(image.width == reference.width and image.height == reference.height)
        for y in image.height
        {
            for x in image.width
            {
                let offset   = cast(u64, y) * cast(u64, image.rowStride) + cast(u64, x) * image.bytesPerPixel
                let actual   = readPixelValue(image.pixels.toSlice()[offset to], image.pixelFormat)
                let expected = readPixelValue(reference.pixels.toSlice()[offset to], image.pixelFormat)
                for pair in [[actual.r, expected.r], [actual.g, expected.g], [actual.b, expected.b]]
                {
                    Swag.require(Math.abs(pair[0] - pair[1]) <= Math.abs(pair[1]) * 0.01 + 0.0001)
                }

                Swag.require(actual.a == expected.a)
            }
        }
    }
}

// Error: a DWA chunk checks its header, channel rules and coefficient counts against the image.
#test
{
    let original = expect File.readAllBytes(getTestFixturePath("exr-dwaa-luminance.exr"))
    let scanline = 8 * ((41_u64 + 31) / 32)

    // The first chunk follows the header and the offset table. Its DWA header follows eight more bytes.
    var chunk: u64
    for offset in original.count - 16
    {
        if Math.readLittleEndian!{u64}(original.storage() + offset) == offset + scanline
        {
            chunk = offset + scanline + 8
            break
        }
    }

    Swag.require(chunk != 0)
    for field in [0_u64, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    {
        var bytes = original
        bytes[chunk + field * 8 + 5] = 1
        var outcome: Swag.Error
        discard catch Image.decode("invalid-dwa.exr", bytes.toSlice()) into outcome
        Swag.require(outcome.value() is (field ? Errors.InvalidFormatError : Errors.UnsupportedFormatError))
    }
}

// B44 stores full float planes verbatim while half channels reconstruct into interleaved scanlines.
#test
{
    const Packed:   [19] u8  = [0, 0, 0x80, 0x3F, 0, 0, 0, 0x40, 0, 0, 0x40, 0x40, 0, 0, 0x80, 0x40, 0xBC, 0, 0xFC]
    const Expected: [12] u16 = [0, 0x3F80, 0, 0x4000, 0x3C00, 0x3C00,
                                0, 0x4040, 0, 0x4080, 0x3C00, 0x3C00]
    const Channels: [2] Exr.Channel = [{name: "G", pixelType: 2}, {name: "R", pixelType: 1}]
    var output: Array!{u8}
    var planes: Array!{Exr.ChunkPlane}
    Swag.require(Exr.layoutPlanes(Channels, 2, 0, 2, true, ref planes) == 24)
    expect Exr.decodeB44(Packed, 24, planes.toSlice(), Channels, [], ref output)
    Swag.require(Memory.compare(ref Expected[0], output.storage(), Expected.count * 2) == 0)
}

// Each encoded row includes a float plane for a different view between two default color planes.
func exrMultiviewFixture(viewNames: maybe [..] const u8, samples: [..] const u16)->ConcatBuffer
{
    var channels: ConcatBuffer
    for name in ["B", "G", "Left.R", "R"]
    {
        exrAddText(ref channels, name)
        exrAddU32(ref channels, name == "Left.R" ? 2 : 1)
        exrAddU32(ref channels, 0)
        exrAddU32(ref channels, 1)
        exrAddU32(ref channels, 1)
    }

    channels.addNative(0_u8)
    const Compression: [1] u8 = [3]     // ZIP can store a block verbatim when it cannot compress it.
    var dataWindow: ConcatBuffer
    for coordinate in [0_u32, 0, 1, 1]
    {
        exrAddU32(ref dataWindow, coordinate)
    }

    var result: ConcatBuffer
    exrAddU32(ref result, Exr.Magic)
    exrAddU32(ref result, 2)
    exrAddAttribute(ref result, "channels", "chlist", unwrap channels.toSlice())
    exrAddAttribute(ref result, "compression", "compression", Compression)
    exrAddAttribute(ref result, "dataWindow", "box2i", unwrap dataWindow.toSlice())
    if let names = viewNames
    {
        exrAddAttribute(ref result, "multiView", "stringvector", names)
    }

    result.addNative(0_u8)
    exrAddU64(ref result, result.count() + 8)
    exrAddU32(ref result, 0)
    exrAddU32(ref result, 40)     // Two rows of 20 bytes.

    for row in 2_u32
    {
        let first = (1 - row) * 6
        for component in [2_u32, 1, 0]
        {
            if not component
            {
                exrAddU32(ref result, 0x3F80_0000)
                exrAddU32(ref result, 0x4000_0000)
            }

            result.addNative(samples[first + component])
            result.addNative(samples[first + component + 3])
        }
    }

    return result
}

// The default view keeps its half-float RGB even when the file stores another view's float samples.
#test
{
    const Samples: [12] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500, 0x4600,
                               0x4700, 0x4800, 0x4900, 0x4A00, 0x4B00, 0x4C00]
    var views: ConcatBuffer
    exrAddU32(ref views, 5)
    views.addBytes("Right")
    exrAddU32(ref views, 4)
    views.addBytes("Left")
    let viewBytes = nnBytes(views.toSlice())
    let bytes     = exrMultiviewFixture(viewBytes, Samples)
    let image     = expect Image.decode("stereo.exr", nnBytes(bytes.toSlice()))
    assertImage(image, 2, 2, .RGBF16)
    Swag.require(Memory.compare(ref Samples[0], image.pixels.storage(), Samples.count * 2) == 0)

    // The other view is one more image, whether or not the header declares its name.
    for declared in [true, false]
    {
        let stereo = exrMultiviewFixture(declared ? viewBytes : null, Samples)
        let reader = expect ImageReader.decode("views.exr", nnBytes(stereo.toSlice()))
        Swag.require(reader.info.frames.count == 2 and reader.info.representativeIndex == 0)
        Swag.require(reader.info.frames[0].kind == .Still and reader.info.frames[0].pixelFormat == .RGBF16)
        Swag.require(reader.info.frames[1].kind == .Layer and reader.info.frames[1].name == "Left.R")
        Swag.require(reader.info.frames[1].pixelFormat == .GrayF32)
    }
}

// Single-level tiled EXR assembles full and incomplete edge tiles at their exact data-window coordinates.
#test
{
    const Expected: [15] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500,
                                0x4600, 0x4700, 0x4800, 0x4900, 0x4A00,
                                0x4B00, 0x4C00, 0x4D00, 0x4E00, 0x4F00]
    let bytes = exrTiledFixture(5, 3, 3, 2, Expected, xMin: -5, yMin: 7)
    let image = expect Image.decode("tiled.exr", nnBytes(bytes.toSlice()))
    assertImage(image, 5, 3, .GrayF16)
    Swag.require(Memory.compare(ref Expected[0], image.pixels.storage(), Expected.count * 2) == 0)
}

// RGB channel planes and edge-tile source strides use tile width, not the full image width.
#test
{
    const Expected: [30] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500, 0x4600,
                                0x4700, 0x4800, 0x4900, 0x4A00, 0x4B00, 0x4C00,
                                0x4D00, 0x4E00, 0x4F00, 0x5000, 0x5100, 0x5200,
                                0x5300, 0x5400, 0x5500, 0x5600, 0x5700, 0x5800,
                                0x5900, 0x5A00, 0x5B00, 0x5C00, 0x5D00, 0x5E00]
    let bytes = exrTiledRgbHalfFixture(5, 2, 3, 1, Expected, xMin: 13, yMin: -4)
    let image = expect Image.decode("tiled-rgb.exr", nnBytes(bytes.toSlice()))
    assertImage(image, 5, 2, .RGBF16)
    Swag.require(Memory.compare(ref Expected[0], image.pixels.storage(), Expected.count * 2) == 0)
}

// Display projection crops samples outside the canvas and pads missing rows and columns.
#test
{
    const Samples:   [4] u16 = [0x3C00, 0x4000, 0x4200, 0x4400]
    const Projected: [9] u16 = [0, 0, 0, 0, 0, 0, 0, 0x3C00, 0x4000]
    let display = Exr.Window{0, 0, 2, 2}
    let fixture = exrTiledFixture(2, 2, 2, 1, Samples, xMin: 1, yMin: -1, display: ref display)
    let bytes   = nnBytes(fixture.toSlice())
    let raw     = expect Image.decode("offset.exr", bytes, {maxPixels: 4})
    assertImage(raw, 2, 2, .GrayF16)
    Swag.require(Memory.compare(ref Samples[0], raw.pixels.storage(), Samples.count * 2) == 0)

    var reader    = expect ImageReader.decode("offset.exr", bytes, {useExrDisplayWindow: true})
    let frame     = ref reader.info.frames[0]
    let projected = expect reader.read(0)
    Swag.require(frame.x == 0 and frame.y == 0 and frame.width == 3 and frame.height == 3)
    assertImage(projected, 3, 3, .GrayF16)
    Swag.require(Memory.compare(ref Projected[0], projected.pixels.storage(), Projected.count * 2) == 0)
    var windows: Exr.Windows
    for image in [raw, projected]
    {
        Swag.require(Exr.readWindows(image.metadata.toSlice(), ref windows))
        Swag.require(windows.data.xMin == 1 and
                     windows.data.yMin == -1 and
                     windows.data.xMax == 2 and
                     windows.data.yMax == 0)
        Swag.require(windows.display.xMin == 0 and
                     windows.display.yMin == 0 and
                     windows.display.xMax == 2 and
                     windows.display.yMax == 2)
    }

    let geometry = expect Image.decode("offset.exr", bytes, {useExrDisplayWindow: true, decodePixels: false, decodeMetadata: false})
    Swag.require(geometry.width == 3 and
                 geometry.height == 3 and
                 geometry.pixels.isEmpty() and
                 geometry.metadata.isEmpty())
    requireError(try Image.decode("offset.exr", bytes, {useExrDisplayWindow: true, maxPixels: 4}), Errors.UnsupportedFormatError)
}

// A display window with the same dimensions can have a different origin and no overlapping data.
#test
{
    const Samples: [4] u16 = [0x3C00, 0x4000, 0x4200, 0x4400]
    let display = Exr.Window{-2, -2, -1, -1}
    let fixture = exrTiledFixture(2, 2, 2, 1, Samples, display: ref display)
    let image   = expect Image.decode("disjoint.exr", nnBytes(fixture.toSlice()), {useExrDisplayWindow: true})
    assertImage(image, 2, 2, .GrayF16)
    for byte in image.pixels
    {
        Swag.require(byte == 0)
    }
}

// Both multiresolution layouts decode the level-zero tiles and account for every lower-level offset.
#test
{
    const Samples: [15] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500,
                               0x4600, 0x4700, 0x4800, 0x4900, 0x4A00,
                               0x4B00, 0x4C00, 0x4D00, 0x4E00, 0x4F00]
    const MipDown: [2] ExrFixtureLevel  = [{2, 1, 1, 1}, {1, 1, 2, 2}]
    const MipUp:   [3] ExrFixtureLevel  = [{3, 2, 1, 1}, {2, 1, 2, 2}, {1, 1, 3, 3}]
    const RipUp:   [11] ExrFixtureLevel = [{3, 3, 1, 0}, {2, 3, 2, 0}, {1, 3, 3, 0},
                                           {5, 2, 0, 1}, {3, 2, 1, 1}, {2, 2, 2, 1}, {1, 2, 3, 1},
                                           {5, 1, 0, 2}, {3, 1, 1, 2}, {2, 1, 2, 2}, {1, 1, 3, 2}]
    for mode, index in [0x01_u8, 0x11, 0x12]
    {
        let levels:      [..] const ExrFixtureLevel = index == 0 ? MipDown : (index == 1 ? MipUp : RipUp)
        var tableOffset: u64
        let fixture = exrTiledFixture(5, 3, 3, 2, Samples, mode: mode, tableOffset: ref tableOffset, lowerLevels: levels)
        let bytes   = nnBytes(fixture.toSlice())
        let image   = expect Image.decode("multilevel.exr", bytes)
        assertImage(image, 5, 3, .GrayF16)
        Swag.require(Memory.compare(ref Samples[0], image.pixels.storage(), Samples.count * 2) == 0)

        // The first chunk starts just past this part's full offset table.
        let chunksStart = Math.readLittleEndian!{u64}(bytes.buffer + tableOffset)
        var nextHeader  = 8_u64
        var part        = expect Exr.Part.parse(bytes, ref nextHeader, false, true, {})
        Swag.require(expect part.readChunkTable(bytes.count, nextHeader) == chunksStart)
        requireError(try part.readChunkTable(chunksStart - 1, nextHeader), Errors.InvalidFormatError)
    }
}

// Zeros left in an offset table by an interrupted writer are replaced by the positions of the chunks.
#test
{
    const Samples: [15] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500,
                               0x4600, 0x4700, 0x4800, 0x4900, 0x4A00,
                               0x4B00, 0x4C00, 0x4D00, 0x4E00, 0x4F00]
    const MipUp: [3] ExrFixtureLevel = [{3, 2, 1, 1}, {2, 1, 2, 2}, {1, 1, 3, 3}]
    var tableOffset: u64
    var tiled = exrTiledFixture(5, 3, 3, 2, Samples, mode: 0x11, tableOffset: ref tableOffset, lowerLevels: MipUp).moveToArray()
    let start = Math.readLittleEndian!{u64}(tiled.storage() + tableOffset)
    Memory.clear(tiled.storage() + tableOffset, start - tableOffset)
    let image = expect Image.decode("zero-table.exr", tiled.toSlice())
    assertImage(image, 5, 3, .GrayF16)
    Swag.require(Memory.compare(ref Samples[0], image.pixels.storage(), Samples.count * 2) == 0)

    // A missing chunk leaves a hole that decoding still refuses.
    tiled.resize(start + 8)
    requireError(try Image.decode("zero-table.exr", tiled.toSlice()), Errors.InvalidFormatError)

    // The first entry of a scanline table points right after the table.
    var source = Image.create(2, 40, .RGBF16)
    source.fill(Color.fromRgb(255, 0, 0))
    var encoded = (expect source.encode("table.exr")).moveToArray()
    let intact  = expect Image.decode("table.exr", encoded.toSlice())
    var table   = 0_u64
    for offset in 8 until encoded.count - 8
    {
        let first = Math.readLittleEndian!{u64}(encoded.storage() + offset)
        if first > offset and
           first - offset <= 40 * 8 and
           (first - offset) % 8 == 0 and
           Math.readLittleEndian!{u32}(encoded.storage() + first) == 0
        {
            table = offset
            break
        }
    }

    Swag.require(table != 0)
    Memory.clear(encoded.storage() + table, Math.readLittleEndian!{u64}(encoded.storage() + table) - table)
    let rebuilt = expect Image.decode("table.exr", encoded.toSlice())
    Swag.require(Memory.compare(intact.pixels.storage(), rebuilt.pixels.storage(), intact.byteCount) == 0)
}

// Invalid mode and rounding values are rejected independently of the tile payload.
#test
{
    const Samples: [1] u16 = [0x3C00]
    for mode in [0x03_u8, 0x20]
    {
        let bytes = exrTiledFixture(1, 1, 1, 1, Samples, mode: mode)
        requireError(try Image.decode("invalid-tiledesc.exr", nnBytes(bytes.toSlice())), Errors.InvalidFormatError)
    }
}

// Tiled tables reject duplicate coordinates and coordinates outside the declared grid.
#test
{
    const Samples: [15] u16 = [0x3C00, 0x4000, 0x4200, 0x4400, 0x4500,
                               0x4600, 0x4700, 0x4800, 0x4900, 0x4A00,
                               0x4B00, 0x4C00, 0x4D00, 0x4E00, 0x4F00]
    var tableOffset: u64
    var duplicate = exrTiledFixture(5, 3, 3, 2, Samples, tableOffset: ref tableOffset).moveToArray()
    let second    = Math.readLittleEndian!{u64}(duplicate.storage() + tableOffset + 8)
    let secondHdr = cast([*] u32, duplicate.storage() + second)
    secondHdr[0] = 0
    secondHdr[1] = 0
    requireError(try Image.decode("duplicate-tile.exr", duplicate.toSlice()), Errors.InvalidFormatError)

    var outside = exrTiledFixture(5, 3, 3, 2, Samples, tableOffset: ref tableOffset).moveToArray()
    let first   = Math.readLittleEndian!{u64}(outside.storage() + tableOffset)
    cast([*] u32, outside.storage() + first)[0] = 2
    requireError(try Image.decode("outside-tile.exr", outside.toSlice()), Errors.InvalidFormatError)
}

// A non-null but truncated source buffer is invalid for EXR encoding.
#test
{
    var source = Image.create(1, 1, .RGB8)
    source.pixels.count = 0

    requireError(try source.encodeToBytes("truncated.exr"), Errors.InvalidFormatError)
}

// Error: duplicate EXR channel names are invalid.
#test
{
    var source  = Image.create(1, 1, .RGBAF16)
    var encoded = expect source.encode("duplicate-channel.exr")
    encoded.makeLinear()
    var bytes  = unwrap encoded.toSlice()
    var offset = 8_u64 + 9 + 7 + 4
    var found  = false
    while bytes[offset]
    {
        if bytes[offset] == 'A' and bytes[offset + 1] == 0
        {
            bytes[offset] = 'R'
            found         = true
            break
        }

        while bytes[offset]
        {
            offset += 1
        }

        offset += 1 + 16
    }

    Swag.require(found)

    requireError(try Image.decode("duplicate-channel.exr", bytes))
}

#test
{
    const Values:   [10] u16 = [0x0001, 0x3C00, 0x4000, 0x8000, 0xC000, 0x7BFF, 0x7C00, 0x7CF1, 0xFE03, 0xFC00]
    const Expected: [10] u16 = [0x0001, 0x3C00, 0x4000, 0x8000, 0xC000, 0x7BFF, 0x7C00, 0x7E00, 0xFE00, 0xFC00]

    // Exercise complete vectors, scalar tails, and rows that start at unaligned addresses.
    for format in [PixelFormat.RGBF16, PixelFormat.RGBAF16]
    {
        for width in [1, 7, 8, 9, 15, 16, 17]
        {
            var source  = Image.create(width, 2, format)
            let samples = cast([*] u16, source.pixels.storage())
            for i in source.byteCount / 2
            {
                samples[i] = Values[i % Values.count]
            }

            let encoded = expect source.encode("memory.exr")
            let decoded = expect Image.decode("memory.exr", nnBytes(encoded.toSlice()))
            assertImage(decoded, width, 2, format)

            // Preserve finite samples, signed zero, infinity, and each NaN's sign.
            let decodedSamples = cast([*] const u16, decoded.pixels.storage())
            for i in source.byteCount / 2
            {
                Swag.require(decodedSamples[i] == Expected[i % Expected.count])
            }
        }
    }
}

#test
{
    for format in [PixelFormat.GrayF16, PixelFormat.GrayAlphaF16, PixelFormat.GrayF32, PixelFormat.GrayAlphaF32]
    {
        var source = Image.create(3, 2, format)
        if format.bitDepth() == 16
        {
            let samples = cast([*] u16, source.pixels.storage())
            const Values: [6] u16 = [0x0000, 0x3400, 0x3800, 0x3C00, 0x4000, 0xC000]
            for i in source.byteCount / 2
            {
                samples[i] = Values[i % Values.count]
            }
        }
        else
        {
            let samples = cast([*] f32, source.pixels.storage())
            const Values: [6] f32 = [-2.0, -0.25, 0.0, 0.5, 1.0, 8.0]
            for i in source.byteCount / 4
            {
                samples[i] = Values[i % Values.count]
            }
        }

        let encoded = expect source.encode("gray.exr")
        let decoded = expect Image.decode("gray.exr", nnBytes(encoded.toSlice()))
        assertImage(decoded, 3, 2, format)
        Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
    }
}

// HALF luminance and opacity retain the scalar conversion's special-value representation.
#test
{
    const Values:   [10] u16 = [0x0001, 0x3C00, 0x8000, 0xC000, 0x7BFF, 0x7C00, 0x7CF1, 0xFE03, 0xFC00, 0x8001]
    const Expected: [10] u16 = [0x0001, 0x3C00, 0x8000, 0xC000, 0x7BFF, 0x7C00, 0x7E00, 0xFE00, 0xFC00, 0x8001]
    for format in [PixelFormat.GrayF16, PixelFormat.GrayAlphaF16]
    {
        var source  = Image.create(9, 3, format)
        let samples = cast([*] u16, source.pixels.storage())
        for index in source.byteCount / 2
        {
            samples[index] = Values[index % Values.count]
        }

        let encoded = expect source.encode("gray-half.exr")
        let decoded = expect Image.decode("gray-half.exr", nnBytes(encoded.toSlice()))
        assertImage(decoded, 9, 3, format)
        let restored = cast([*] const u16, decoded.pixels.storage())
        for index in decoded.byteCount / 2
        {
            Swag.require(restored[index] == Expected[index % Expected.count])
        }
    }
}

#test
{
    const Values: [10] u32 = [0x0000_0001, 0x3F00_0000, 0x8000_0000, 0x4000_0000, 0xC000_0000,
                              0x7F7F_FFFF, 0x7F80_0000, 0x7FA0_0130, 0xFFC0_2203, 0xFF80_0000]
    for format in [PixelFormat.GrayF32, PixelFormat.GrayAlphaF32, PixelFormat.RGBF32, PixelFormat.RGBAF32]
    {
        for width in [3, 4, 5, 9]
        {
            var source  = Image.create(width, 2, format)
            let samples = cast([*] u32, source.pixels.storage())
            for i in source.byteCount / 4
            {
                samples[i] = Values[i % Values.count]
            }

            let encoded = expect source.encode("float.exr")
            let decoded = expect Image.decode("float.exr", nnBytes(encoded.toSlice()))
            assertImage(decoded, width, 2, format)
            Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
        }
    }
}

#test
{
    var source = Image.create(2, 1, .RGBA8)
    let bytes  = source.pixels.storage()
    bytes[0] = 17
    bytes[1] = 34
    bytes[2] = 51
    bytes[3] = 68
    bytes[4] = 85
    bytes[5] = 102
    bytes[6] = 119
    bytes[7] = 136
    let encoded = expect source.encode("integer.exr")
    let decoded = expect Image.decode("integer.exr", nnBytes(encoded.toSlice()))
    assertImage(decoded, 2, 1, .RGBAF16)
    Swag.require(decoded.pixelColor(0, 0).argb == source.pixelColor(0, 0).argb)
    Swag.require(decoded.pixelColor(1, 0).argb == source.pixelColor(1, 0).argb)

    var options: DecodeOptions
    options.decodePixels = false
    let header = expect Image.decode("integer.exr", nnBytes(encoded.toSlice()), options)
    Swag.require(header.width == 2 and
                 header.height == 1 and
                 header.pixelFormat == .RGBAF16 and
                 not header.isValid())
}

// ZIP byte prediction and even/odd shuffling are exactly reversible before Deflate is involved.
#test
{
    var original: [257] u8
    for i in original.count
    {
        original[i] = cast(u8, ((i * 73 + 19) & 0xFF))
    }

    var packed: [257] u8
    var even = 0_u64
    var odd  = (original.count + 1) / 2
    for i in original.count
    {
        if i & 1
        {
            packed[odd] = original[i]
            odd         += 1
        }
        else
        {
            packed[even] = original[i]
            even         += 1
        }
    }

    var previous = packed[0]
    for i in rangeTo(1_u64, packed.count - 1)
    {
        let current = packed[i]
        packed[i] = cast(u8, ((cast(s32, current) - previous + 128) & 0xFF))
        previous  = current
    }

    var restored: Array!{u8}
    Exr.undoZipPredictor(packed, ref restored)
    Swag.require(restored.count == original.count)
    Swag.require(Memory.compare(original.buffer, restored.storage(), original.count) == 0)
}

// OpenEXR 3.1 produced two compressed ZIP chunks (16 and 3 rows) and three raw ZIPS rows.
#test
{
    let fixtures = [{name: "exr-zip-scanlines.exr", width: 17, height: 19},
                    {name: "exr-zips-stored.exr", width: 1, height: 3}]
    const Red: [3] u16 = [0x0000, 0x3400, 0x3C00]
    for fixture in fixtures
    {
        let decoded = expect Image.load(getTestFixturePath(fixture.name))
        assertImage(decoded, fixture.width, fixture.height, .RGBAF16)
        let samples = cast([*] const u16, decoded.pixels.storage())
        for y in decoded.height
        {
            for x in decoded.width
            {
                let index = ((decoded.height - y - 1) * decoded.width + x) * 4
                Swag.require(samples[index] == Red[x % Red.count])
                Swag.require(samples[index + 1] == (y & 1 ? 0xC000 : 0x4000))
                Swag.require(samples[index + 2] == (x & 1 ? 0x3800 : 0x3E00))
                Swag.require(samples[index + 3] == 0x3C00)
            }
        }
    }
}

// OpenEXR 3.5.5 wrote these synthetic PIZ images with odd dimensions and partial final blocks.
#test
{
    let image = expect Image.load(getTestFixturePath("exr-piz-half.exr"))
    assertImage(image, 17, 33, .GrayAlphaF16)
    let samples = cast([*] const u16, image.pixels.storage())
    for y in image.height
    {
        for x in image.width
        {
            let index = ((image.height - y - 1) * image.width + x) * 2
            Swag.require(halfToFloat(samples[index]) == cast(f32, x / 2 + y / 3))
            let opacity = y & 1 ? cast(f32, x % 3) * 0.5 : 1
            Swag.require(halfToFloat(samples[index + 1]) == opacity)
        }
    }
}

#test
{
    let image = expect Image.load(getTestFixturePath("exr-piz-mixed.exr"))
    assertImage(image, 31, 35, .GrayAlphaF32)
    let samples = cast([*] const u32, image.pixels.storage())
    for y in image.height
    {
        for x in image.width
        {
            let index = ((image.height - y - 1) * image.width + x) * 2
            Swag.require(samples[index] == 0x3F000123 + cast(u32, x * 257 + (y & 3) * 65536))
            Swag.require(cast #bit(f32, samples[index + 1]) == cast(f32, x & 3) / 4)
        }
    }
}

// This synthetic image exercises a 14-bit code and a 58-bit code that spans two refills.
#test
{
    let image = expect Image.load(getTestFixturePath("exr-piz-long-code.exr"))
    assertImage(image, 58, 1, .GrayF16)
    let samples = cast([*] const u16, image.pixels.storage())
    for x in image.width
    {
        Swag.require(samples[x] == (x == 7 ? 57 : (x == 8 ? 13 : 0)))
    }
}

#test
{
    // The packed Huffman table leaves only two bits for its second six-bit length.
    var packed: ConcatBuffer
    packed.addBytes([0xFF_u8, 0x1F, 0, 0])     // Empty range bitmap.
    exrAddU32(ref packed, 22)     // Huffman block size.
    exrAddU32(ref packed, 0)      // First symbol.
    exrAddU32(ref packed, 1)      // Repeat symbol.
    exrAddU32(ref packed, 1)      // Table byte count.
    exrAddU32(ref packed, 8)      // Payload bit count.
    exrAddU32(ref packed, 0)      // Reserved.
    packed.addBytes([4_u8, 0])
    let bytes = exrZipFixture(1, nnBytes(packed.toSlice()), rowsPerBlock: 32)
    requireError(try Image.decode("truncated-piz.exr", nnBytes(bytes.toSlice())), Errors.InvalidFormatError)
}

#test
{
    // The compressed HALF 1.0 row has short packets throughout, including its tail.
    const Encoded: [24] u8 = [0xFF, 0, 2, 128, 6, 128, 10, 128, 15, 128, 89, 128,
                              0xFF, 188, 94, 128, 15, 128, 4, 128, 2, 128, 7, 128]
    var stored: [256] u8
    for x in 128
    {
        stored[x * 2 + 1] = 0x40
    }

    let input = exrZipFixture(128, Encoded, blocks: 2, alternate: stored, compressionMode: Exr.RleCompression)
    let image = expect Image.decode("rle.exr", nnBytes(input.toSlice()))
    assertImage(image, 128, 2, .GrayF16)
    let samples = cast([*] const u16, image.pixels.storage())
    for x in 128
    {
        Swag.require(samples[x] == 0x4000)
        Swag.require(samples[x + 128] == 0x3C00)
    }
}

#test
{
    // One packet has too few literal bytes, the other repeats past the decoded row.
    for packed in [[0xFE_u8, 1], [0x7F_u8, 0]]
    {
        let input = exrZipFixture(4, packed, compressionMode: Exr.RleCompression)
        requireError(try Image.decode("invalid-rle.exr", nnBytes(input.toSlice())), Errors.InvalidFormatError)
    }
}

#test
{
    const First:  [2] u8 = [0, 0x3C]
    const Second: [2] u8 = [0, 0x40]
    const Blocks         = 4_u32
    var input = exrZipFixture(1, First, blocks: Blocks, alternate: Second)
    var bytes = input.moveToArray()

    // Four eight-byte offsets followed by four ten-byte raw scanline chunks.
    let offsets = cast([*] u64, bytes.storage() + bytes.count - Blocks * 18)
    let next    = offsets[2]
    offsets[2] = offsets[3]
    offsets[3] = next

    let image = expect Image.decode("reordered-offsets.exr", bytes.toSlice())
    assertImage(image, 1, cast(s32, Blocks), .GrayF16)
    let samples = cast([*] const u16, image.pixels.storage())
    for x in Blocks
    {
        Swag.require(samples[x] == (x & 1 ? 0x3C00 : 0x4000))
    }

    offsets[3] = offsets[1]
    requireError(try Image.decode("duplicate-offset.exr", bytes.toSlice()), Errors.InvalidFormatError)
}

#test
{
    const Invalid: [8] u8 = [0, 1, 2, 3, 4, 5, 6, 7]
    requireError(try Image.decode("bad.exr", Invalid))
}

#test
{
    const InvalidZlib: [7] u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    let bytes = exrZipFixture(4, InvalidZlib)
    requireError(try Image.decode("invalid.zip.exr", nnBytes(bytes.toSlice())))
}

// ZIP inflation stops at the scanline size declared by the data window.
#test
{
    var oversized: [64] u8
    var zlib:      Compress.ZLib
    let packed = expect zlib.compress(oversized)
    Swag.require(packed.count < 32)
    let bytes = exrZipFixture(16, packed.toSlice())
    requireError(try Image.decode("oversized-zips.exr", nnBytes(bytes.toSlice())), Errors.UnsupportedFormatError)
}

// Header names may contain up to 255 bytes before their terminator.
#test
{
    var name: [256] u8
    for index in name.count
    {
        name[index] = 'x'
    }

    const RawHalf: [2] u8 = [0, 0x3C]
    let largestName = cast(string, name[0 until 255])
    let accepted    = exrZipFixture(1, RawHalf, extraName: largestName)
    let decoded     = expect Image.decode("long-header.exr", nnBytes(accepted.toSlice()))
    assertImage(decoded, 1, 1, .GrayF16)

    let oversizedName = cast(string, name[0 until name.count])
    let rejected      = exrZipFixture(1, RawHalf, extraName: oversizedName)
    requireError(try Image.decode("oversized-header.exr", nnBytes(rejected.toSlice())), Errors.InvalidFormatError)
}

// A ZIP or ZIPS image large enough to use the worker pool preserves its scanlines and error order.
#test
{
    const Width  = 1024_u32
    const Height = 512_u32
    for rowsPerBlock in [0_u32, 1_u32, 16_u32]
    {
        let smallZips  = not rowsPerBlock
        let rows       = smallZips ? 1_u32 : rowsPerBlock
        let blocks     = Height / rows
        let planeBytes = cast(u64, Width * rows)
        var deltas: Array!{u8}
        deltas.resize(planeBytes * 2)
        var state    = 0x436C_A9D5_u32
        let distinct = planeBytes * (smallZips ? 1 : 3) / 4
        for index in distinct
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            let value = cast(u16, state >> 18)
            deltas[index] = cast(u8, value & 255)
            deltas[planeBytes + index] = cast(u8, value >> 8)
        }

        // An exact repeated suffix keeps the shortest row below its stored size.
        for index in distinct until planeBytes
        {
            deltas[index] = deltas[index - distinct]
            deltas[planeBytes + index] = deltas[planeBytes + index - distinct]
        }

        var previous = deltas[0]
        for index in rangeTo(1_u64, deltas.count - 1)
        {
            let current = deltas[index]
            deltas[index] = cast(u8, (cast(s32, current) - previous + 128) & 255)
            previous      = current
        }

        var zlib: Compress.ZLib
        let packed = expect zlib.compress(deltas.toSlice())
        Swag.require(packed.count < deltas.count)
        let compressedSize = packed.count * blocks
        if smallZips
        {
            Swag.require(compressedSize >= 192 * 1024 and compressedSize < 512 * 1024)
        }
        else
        {
            Swag.require(compressedSize >= 512 * 1024)
        }

        var single = exrZipFixture(Width, packed.toSlice(), rowsPerBlock: rows)
        single.makeLinear()
        let reference = expect Image.decode("single-zip-block.exr", nnBytes(single.toSlice()))
        var many      = exrZipFixture(Width, packed.toSlice(), rowsPerBlock: rows, blocks: blocks)
        many.makeLinear()
        var bytes   = unwrap many.toSlice()
        let decoded = expect Image.decode("parallel-zip-blocks.exr", bytes)
        assertImage(decoded, cast(s32, Width), cast(s32, rows * blocks), .GrayF16)
        for block in blocks
        {
            let target = decoded.pixels.storage() + cast(u64, block) * reference.byteCount
            Swag.require(Memory.compare(target, reference.pixels.storage(), reference.byteCount) == 0)
        }

        // A bad first payload precedes a duplicate last chunk in the offset table.
        let firstChunk = bytes.count - cast(u64, blocks) * (packed.count + 8)
        let table      = firstChunk - cast(u64, blocks) * 8
        Memory.copy(bytes.buffer + firstChunk - 8, bytes.buffer + table, 8)
        bytes[firstChunk + 8] = 0xFF
        var errorOutcome: Swag.Error
        discard catch Image.decode("invalid-parallel-zip-blocks.exr", bytes) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is Errors.InvalidFormatError)
        let detail = assume cast(*const Errors.InvalidFormatError, error)
        Swag.require(detail.message == "invalid compression method")
    }
}

// RGB channels make the default image, and a luminance channel beside them stays separate.
#test
{
    let bytes  = exrMixedRgbYFixture()
    var offset = 8_u64
    let part   = expect Exr.Part.parse(nnBytes(bytes.toSlice()), ref offset, false, false, {})
    Swag.require(part.groups.count == 2)
    Swag.require(part.groups[0].kind == .Color and
                 part.groups[0].name.count == 0 and
                 part.groups[0].pixelFormat == .RGBF16)
    Swag.require(part.groups[1].kind == .Gray and
                 part.groups[1].name == "Y" and
                 part.groups[1].pixelFormat == .GrayF16)
}

// EXR chunk samples may be unaligned; FLOAT reads must remain safe and little-endian.
#test
{
    let bytes   = exrUnalignedFloatFixture(["Y"])
    let decoded = expect Image.decode("unaligned-float.exr", nnBytes(bytes.toSlice()))
    Swag.require(decoded.pixelFormat == .GrayF32)
    Swag.require(deref cast(*const f32, decoded.pixels.storage()) == 1.0)
}

#test
{
    for width in [1_u32, 4, 5, 9]
    {
        let bytes   = exrUnalignedFloatFixture(["A", "B", "G", "R"], width)
        let decoded = expect Image.decode("unaligned-mixed.exr", nnBytes(bytes.toSlice()))
        assertImage(decoded, cast(s32, width), 1, .RGBAF32)
        let samples = cast([*] const u32, decoded.pixels.storage())
        for pixel in width
        {
            Swag.require(samples[pixel * 4] == 0x3F800000)
            Swag.require(samples[pixel * 4 + 1] == 0x80000000)
            Swag.require(samples[pixel * 4 + 2] == 0x33800000)
            Swag.require(samples[pixel * 4 + 3] == 0x3F000000)
        }
    }
}

#test
{
    var source: [4] u16
    for block in 16384_u64
    {
        for lane in 4_u64
        {
            source[lane] = cast(u16, block * 4 + lane)
        }

        let wide = cast #bit(Math.Simd.U32x4, Exr.widenHalfSamples(Slice.asBytes(source)))
        for lane in 4_u64
        {
            Swag.require(wide[lane] == cast #bit(u32, halfToFloat(source[lane])))
        }
    }
}

// The EXR decoder checks both geometry limits when reading its data window.
#test
{
    const Packed: [4] u8 = [0, 0x3C, 0, 0x40]
    let input = exrZipFixture(2, Packed)
    let bytes = nnBytes(input.toSlice())
    var options: DecodeOptions
    options.maxPixels       = 2
    options.maxDecodedBytes = 4
    let image = expect Image.decode("bounded.exr", bytes, options)
    assertImage(image, 2, 1, .GrayF16)

    options.maxPixels = 1
    requireError(try Image.decode("pixel-limit.exr", bytes, options), Errors.UnsupportedFormatError)

    options.maxPixels       = 2
    options.maxDecodedBytes = 3
    requireError(try Image.decode("byte-limit.exr", bytes, options), Errors.UnsupportedFormatError)
}

// Identical compressed scanlines still populate each output row independently.
#test
{
    const Width = 64_u32
    var predicted: [Width * 2] u8
    for index in rangeTo(1_u64, predicted.count - 1)
    {
        predicted[index] = 128
    }

    predicted[Width] = 128 + 0x3C
    var codec: Compress.ZLib
    let packed = expect codec.compress(predicted)
    Swag.require(packed.count < predicted.count / 4)
    let input = exrZipFixture(Width, packed.toSlice(), blocks: 3)
    let image = expect Image.decode("repeated-zips.exr", nnBytes(input.toSlice()))
    assertImage(image, cast(s32, Width), 3, .GrayF16)
    let pixels = cast([*] const u16, image.pixels.storage())
    for sample in 3 * Width
    {
        Swag.require(pixels[sample] == 0x3C00)
    }
}

// Bytes are stored as light, and read back as the same bytes.
#test
{
    for format in [PixelFormat.Gray8, PixelFormat.GrayAlpha8, PixelFormat.RGB8, PixelFormat.BGR8, PixelFormat.RGBA8, PixelFormat.BGRA8]
    {
        var input    = Image.create(257, 3, format)
        let samples  = input.pixels.storage()
        let channels = cast(u64, format.channels())
        for pixel in 257_u64 * 3
        {
            for channel in channels
            {
                samples[pixel * channels + channel] = cast(u8, (pixel + channel * 59) & 255)
            }
        }

        let encoded = expect input.encodeToBytes("byte.exr")
        let decoded = expect Image.decode("byte.exr", encoded.toSlice())
        let output  = decoded.convertedTo(format)
        Swag.require(decoded.colorEncoding == .Linear)
        Swag.require(Memory.compare(output.pixels.storage(), input.pixels.storage(), input.byteCount) == 0)
    }
}

// 16-bit samples become light in single precision before they are rounded to half floats.
#test
{
    for format in [PixelFormat.Gray16, PixelFormat.GrayAlpha16, PixelFormat.RGB16, PixelFormat.RGBA16]
    {
        for width in [257_u64, 7] where width == 257 or format.isGrayscale()
        {
            let samplesPerRow = Math.min(width, 256_u64)
            let height        = (65536 + samplesPerRow - 1) / samplesPerRow
            var input         = Image.create(cast(s32, width), cast(s32, height), format)
            let samples       = cast([*] u16, input.pixels.storage())
            let channels      = cast(u64, format.channels())
            for row in height
            {
                for column in width
                {
                    // Cover all words, including all-scalar rows and midpoint values in vector tails.
                    let value = column < samplesPerRow ? row * samplesPerRow + column : (row & 1 ? 65199 : 65487)
                    let pixel = row * width + column
                    for channel in channels
                    {
                        samples[pixel * channels + channel] = cast(u16, (value + channel * 3179) & 65535)
                    }
                }
            }

            var fullFormat, halfFormat: PixelFormat
            if format.isGrayscale()
            {
                fullFormat = format.hasAlpha() ? .GrayAlphaF32 : .GrayF32
                halfFormat = format.hasAlpha() ? .GrayAlphaF16 : .GrayF16
            }
            else
            {
                fullFormat = format.hasAlpha() ? .RGBAF32 : .RGBF32
                halfFormat = format.hasAlpha() ? .RGBAF16 : .RGBF16
            }

            var light = input.convertedTo(fullFormat)
            light.convertColorEncoding(.Linear)
            let converted = light.convertedTo(halfFormat)
            let expected  = expect converted.encodeToBytes("half.exr")
            let output    = expect input.encodeToBytes("integer.exr")
            Swag.require(output.count == expected.count)
            Swag.require(Memory.compare(output.storage(), expected.storage(), output.count) == 0)
        }
    }
}

// Wide images write the same scanline offsets and pixels across parallel row ranges.
#test
{
    const Width  = 4097
    const Height = 2049
    var source = Image.create(Width, Height, .RGBAF16)
    let pixels = cast([*] u64, source.pixels.storage())
    for row in Height
    {
        let scanline = pixels + cast(u64, row) * Width
        let red      = 0x3000_u64 + cast(u64, row)
        let blue     = 0x3800_u64 - cast(u64, row)
        let value    = 0x3C00_0000_3400_0000_u64 | (blue << 32) | red
        for column in Width
        {
            scanline[column] = value
        }
    }

    let encoded = expect source.encodeToBytes("wide.exr")
    let decoded = expect Image.decode("wide.exr", encoded.toSlice())
    assertImage(decoded, Width, Height, .RGBAF16)
    Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
}

// ZIP chunk reuse handles two alternating packed blocks without mixing their scanlines.
#test
{
    const Width = 129_u32
    const Rows  = 6_u32
    var predictor: [2 * Width] u8
    for i in 1 until predictor.count
    {
        predictor[i] = 128
    }

    var zlib: Compress.ZLib
    predictor[Width] = 128 + 0x3C
    let first = expect zlib.compress(predictor)
    predictor[Width] = 128 + 0x40
    let second = expect zlib.compress(predictor)
    Swag.require(first.count < predictor.count / 4)
    Swag.require(second.count < predictor.count / 4)
    let input  = exrZipFixture(Width, first.toSlice(), blocks: Rows, alternate: second.toSlice())
    let output = expect Image.decode("alternating.exr", nnBytes(input.toSlice()))
    assertImage(output, cast(s32, Width), cast(s32, Rows), .GrayF16)
    let pixels = cast([*] const u16, output.pixels.storage())
    for row in Rows
    {
        let expected = (Rows - row - 1) & 1 ? 0x4000_u16 : 0x3C00_u16
        for x in Width
        {
            Swag.require(pixels[cast(u64, row) * Width + x] == expected)
        }
    }
}

// Equal-size ZIPS streams may share a checksum and still describe different scanlines.
#test
{
    const Width = 4096_u32

    // Zlib header and a nonfinal stored block header for 4096 literal bytes.
    const ZlibStored: [7] u8 = [0x78, 0x9C, 0, 0, 0x10, 0xFF, 0xEF]

    // A final Deflate block of 4096 repetitions of 128, followed by the Adler-32.
    const Deflate: [20] u8 = [
        0xED, 0xC1, 0x01, 0x0D, 0x00, 0x00, 0x00, 0xC2, 0xA0, 0xEA,
        0x8F, 0x6E, 0x0F, 0x07, 0x14, 0x00, 0x00, 0x00, 0xF0, 0x6E]
    const Checksum: [4] u8 = [0x20, 0x69, 0x00, 0x71]

    var packed: [2] Array!{u8}
    for ref block, index in packed
    {
        var prefix: [Width] u8
        for i in 1 until prefix.count
        {
            prefix[i] = 128
        }

        let changed = 45 + index
        prefix[changed]     = 129
        prefix[changed + 1] = 126
        prefix[changed + 2] = 129
        block.add(ZlibStored)
        block.add(prefix)
        block.add(Deflate)
        block.add(Checksum)
        Swag.require(block.count > Width and block.count < 2 * Width)
    }

    let input  = exrZipFixture(Width, packed[0].toSlice(), blocks: 4, alternate: packed[1].toSlice())
    let bytes  = input.toArray()
    let output = expect Image.decode("zip-trailer.exr", bytes.toSlice())
    assertImage(output, cast(s32, Width), 4, .GrayF16)
    let samples = cast([*] const u16, output.pixels.storage())
    for row in 4_u64
    {
        Swag.require(samples[row * Width + 45] == (row & 1))
    }
}

// Workers decode the ZIP tiles of a large image into disjoint rectangles.
#test
{
    const Width    = 256_u32
    const Rows     = 16_u32
    const Tiles    = 160_u32
    const Payloads = 4_u32
    var zlib:       Compress.ZLib
    var packed:     [Payloads] Array!{u8}
    var references: [Payloads] Image
    var state = 0x1234_u32
    for index in cast(u64, Payloads)
    {
        // Any bytes are valid predictor output. Seven random bits per byte leave room to compress.
        var predictor: [2 * Width * Rows] u8
        for ref byte in predictor
        {
            state      = cast #wrap(u32, cast(u64, state) * 1664525 + 1013904223)
            deref byte = cast(u8, state >> 25)
        }

        packed[index] = expect zlib.compress(predictor)
        Swag.require(packed[index].count < predictor.count)
        let single = exrZipFixture(Width, packed[index].toSlice(), rowsPerBlock: Rows).toArray()
        references[index] = expect Image.decode("tile.exr", single.toSlice())
    }

    // The offset table of the uncompressed fixture ends where its first tile begins.
    const Height = Rows * Tiles / 2
    var blank:       Array!{u16}
    var tableOffset: u64
    blank.resize(cast(u64, 2 * Width * Height))
    let layout = exrTiledFixture(2 * Width, Height, Width, Rows, blank.toSlice(), tableOffset: ref tableOffset)
    var bytes  = layout.toArray()
    bytes.resize(tableOffset)
    const Marker = "compression"
    for index in tableOffset - Marker.count
    {
        if Memory.compare(bytes.storage() + index, Marker.buffer, Marker.count) == 0
        {
            bytes[index + 28] = 3     // ZIP follows the attribute's name, type and size.
            break
        }
    }

    var file: ConcatBuffer
    file.addBytes(bytes.toSlice())
    var position = tableOffset + cast(u64, Tiles) * 8
    for tile in Tiles
    {
        exrAddU64(ref file, position)
        position += 20 + packed[tile * 5 / 3 % Payloads].count
    }

    for tile in Tiles
    {
        let payload = packed[tile * 5 / 3 % Payloads].toSlice()
        for value in [tile % 2, tile / 2, 0, 0, cast(u32, payload.count)]
        {
            exrAddU32(ref file, value)
        }

        file.addBytes(payload)
    }

    var encoded = file.toArray()
    Swag.require(encoded.count >= Exr.ParallelZipBytes)
    let image  = expect Image.decode("tiles.exr", encoded.toSlice())
    let reader = expect Exr.ChannelReader.decode(encoded.toSlice())
    const Luminance: [1] string = ["Y"]
    let samples = expect reader.read(0, Luminance)
    assertImage(image, 2 * cast(s32, Width), cast(s32, Height), .GrayF16)
    const TileRowBytes = cast(u64, 2 * Width)
    for tile in Tiles
    {
        let reference = references[tile * 5 / 3 % Payloads].pixels.storage()
        for row in cast(u64, Rows)
        {
            // Images start with the bottom row, channel samples with the top row.
            let expected = reference + (Rows - 1 - row) * TileRowBytes
            let y        = cast(u64, tile / 2 * Rows) + row
            let left     = cast(u64, tile % 2) * TileRowBytes
            Swag.require(Memory.compare(image.pixels.storage() + (Height - 1 - y) * 2 * TileRowBytes + left, expected, TileRowBytes) == 0)

            // The channel reader keeps the NaN payloads that images replace.
            let halves = samples[0].halves()
            for x in cast(u64, Width)
            {
                let stored = halves[(y * 2 * TileRowBytes + left) / 2 + x]
                Swag.require(Exr.canonicalHalf(stored) == (cast([*] const u16, expected))[x])
            }
        }
    }

    // A damaged stream fails whichever worker meets it.
    encoded[encoded.count - 100] ^= 0x55
    requireError(try Image.decode("damaged.exr", encoded.toSlice()))
    let damaged = expect Exr.ChannelReader.decode(encoded.toSlice())
    requireError(try damaged.read(0, Luminance))
}
