using Swag, Core

// Regions cross strip boundaries, preserve file order in both endian variants and clamp partial blocks.
#test
{
    var rgb: [45] u8
    for ref value, index in rgb
    {
        deref value = cast(u8, index * 3)
    }

    for littleEndian in [true, false]
    {
        let bytes  = buildTiff(littleEndian, 3, 5, 3, 2, 1, 2, 8, rgb, null, false)
        var reader = expect ImageReader.decode("strips.tiff", bytes.toSlice())
        Swag.require(reader.canReadRegion(0))
        let full = expect reader.read(0)
        let crop = expect reader.readRegion(0, 1, 1, 2, 4)
        for y in crop.height
        {
            for x in crop.width
            {
                Swag.require(crop.pixelColor(x, y) == full.pixelColor(x + 1, y + 1))
            }
        }

        let reduced = expect reader.readRegion(0, 0, 0, 3, 5, 2)
        Swag.require(reduced.width == 2 and reduced.height == 3)
        for y in reduced.height
        {
            for x in reduced.width
            {
                Swag.require(reduced.pixelColor(x, y) == full.pixelColor(Math.min(2 * x + 1, 2), Math.min(2 * y + 1, 4)))
            }
        }

        let truncated = expect ImageReader.decode("strips.tiff", bytes.toSlice()[until bytes.count - 1])
        let early     = expect truncated.readRegion(0, 0, 0, 1, 1)
        Swag.require(early.pixelColor(0, 0) == full.pixelColor(0, 0))
        let missing = catch truncated.readRegion(0, 2, 4, 1, 1) orelse Image{}
        Swag.require(not missing.isValid())
    }

    let predicted = buildTiff(true, 3, 5, 3, 2, 1, 2, 8, rgb, null, false, predictor: 2)
    var fallback  = expect ImageReader.decode("predicted.tiff", predicted.toSlice())
    Swag.require(fallback.canReadRegion(0))
    let whole  = expect fallback.read(0)
    let window = expect fallback.readRegion(0, 1, 1, 2, 4)
    for y in window.height
    {
        for x in window.width
        {
            Swag.require(window.pixelColor(x, y) == whole.pixelColor(x + 1, y + 1))
        }
    }

    // One compressed strip has nothing to skip, so a region would cost a complete decode.
    let packed = packLiteralTiffLzw(rgb)
    let single = buildTiff(true, 3, 5, 3, 2, 5, 5, 8, packed.toSlice(), null, false)
    let strip  = expect ImageReader.decode("single.tiff", single.toSlice())
    Swag.require(not strip.canReadRegion(0))
}

// TIFF ICC profiles use Pixel's shared ICC metadata record and survive native reduced previews.
#test
{
    const IccProfile: [8] u8 = ['t', 'i', 'f', 'f', '-', 'i', 'c', 'c']
    const Pixels:     [3] u8 = [10, 20, 30]

    for littleEndian in [true, false]
    {
        let bytes = buildTiff(littleEndian, 1, 1, 3, 2, 1, 1, 8, Pixels, null, false, iccProfile: IccProfile)
        let image = expect decodeTiff(bytes.toSlice())
        Swag.require(image.metadata.count == 1)
        Swag.require(image.metadata[0].signature == 0 and image.metadata[0].isTag("ICC"))
        Swag.require(Slice.equals(image.metadata[0].toSlice(), IccProfile))

        let described = expect decodeTiff(bytes.toSlice(), {decodePixels: false})
        Swag.require(described.metadata.count == 1)
        Swag.require(Slice.equals(described.metadata[0].toSlice(), IccProfile))

        let ignored = expect decodeTiff(bytes.toSlice(), {decodeMetadata: false})
        Swag.require(ignored.metadata.count == 0)

        var reader  = expect ImageReader.decode("profile.tiff", bytes.toSlice())
        let preview = expect reader.readPreview(0, 1)
        Swag.require(preview.image.metadata.count == 1)
        Swag.require(Slice.equals(preview.image.metadata[0].toSlice(), IccProfile))

        Swag.require(tiffDecodeFails(bytes.toSlice()[until bytes.count - 1]))
    }

    let bytes = buildTiff(true, 1, 1, 3, 2, 1, 1, 8, Pixels, null, false, iccProfile: IccProfile)
    var limited: Image
    var error:   Swag.Error
    catch { limited = try decodeTiff(bytes.toSlice(), {maxRetainedBytes: 4}) } into error
    Swag.require(error.value() != null)
}

// Each row of a padded 16 × 16 tile is one PackBits run.
func buildTiledTiff(le, legacy: bool)->Array!{u8}
{
    const Entries   = 10_u32
    const Offsets   = 8_u32 + 2 + Entries * 12 + 4
    const Counts    = Offsets + 16
    const Pixels    = Counts + 16
    const TileBytes = 32_u32
    var file: ConcatBuffer
    tw16(ref file, le, le ? 0x4949_u16 : 0x4D4D_u16)
    tw16(ref file, le, 42)
    tw32(ref file, le, 8)
    tw16(ref file, le, cast(u16, Entries))
    entLong(ref file, le, 256, 18)
    entLong(ref file, le, 257, 17)
    entShort(ref file, le, 258, 8)
    entShort(ref file, le, 259, 32773)
    entShort(ref file, le, 262, 0)
    if legacy
    {
        entOffset(ref file, le, 273, 4, 4, Offsets)
    }

    entShort(ref file, le, 277, 1)
    if legacy
    {
        entOffset(ref file, le, 279, 4, 4, Counts)
    }

    entLong(ref file, le, 322, 16)
    entLong(ref file, le, 323, 16)
    if not legacy
    {
        entOffset(ref file, le, 324, 4, 4, Offsets)
        entOffset(ref file, le, 325, 4, 4, Counts)
    }

    tw32(ref file, le, 0)
    for index in 4_u32
    {
        tw32(ref file, le, Pixels + index * TileBytes)
    }

    for 4
    {
        tw32(ref file, le, TileBytes)
    }

    for sample in [10_u8, 40, 110, 250]
    {
        for 16
        {
            file.addNative(241_u8)
            file.addNative(sample)
        }
    }

    return file.toArray()
}

// Strip aliases in early tiled TIFFs retain the tile grid. Padded edge samples never leak into the image.
#test
{
    const ExpectedGray: [4] u8 = [245, 215, 145, 5]
    for littleEndian in [true, false]
    {
        for useLegacyTags in [false, true]
        {
            let bytes  = buildTiledTiff(littleEndian, useLegacyTags)
            var reader = expect ImageReader.decode("tiles.tif", bytes.toSlice())
            Swag.require(reader.canReadRegion(0))
            let image = expect reader.read(0)
            let crop  = expect reader.readRegion(0, 14, 13, 4, 4)
            assertImage(image, 18, 17, .BGR8)
            for y in image.height
            {
                for x in image.width
                {
                    let gray  = ExpectedGray[(y / 16) * 2 + x / 16]
                    let pixel = image.pixelColor(x, y)
                    Swag.require(pixel.r == gray and pixel.g == gray and pixel.b == gray)
                    if x >= 14 and y >= 13
                    {
                        Swag.require(crop.pixelColor(x - 14, y - 13) == pixel)
                    }
                }
            }

            Swag.require(tiffDecodeFails(bytes.toSlice()[until bytes.count - 1]))
        }
    }
}

// Low-level, endian-aware writers used to hand-build TIFF byte buffers.

func tw16(cb: *ConcatBuffer, le: bool, v: u16)
{
    if le
    {
        cb.addNative(cast(u8, (v & 0xFF)))
        cb.addNative(cast(u8, (v >> 8)))
    }
    else
    {
        cb.addNative(cast(u8, (v >> 8)))
        cb.addNative(cast(u8, (v & 0xFF)))
    }
}

func tw32(cb: *ConcatBuffer, le: bool, v: u32)
{
    if le
    {
        cb.addNative(cast(u8, (v & 0xFF)))
        cb.addNative(cast(u8, ((v >> 8) & 0xFF)))
        cb.addNative(cast(u8, ((v >> 16) & 0xFF)))
        cb.addNative(cast(u8, ((v >> 24) & 0xFF)))
    }
    else
    {
        cb.addNative(cast(u8, ((v >> 24) & 0xFF)))
        cb.addNative(cast(u8, ((v >> 16) & 0xFF)))
        cb.addNative(cast(u8, ((v >> 8) & 0xFF)))
        cb.addNative(cast(u8, (v & 0xFF)))
    }
}

// Single inline SHORT value (left-justified in the 4-byte field).
func entShort(cb: *ConcatBuffer, le: bool, tag, value: u16, type: u16 = 3, count: u32 = 1)
{
    tw16(cb, le, tag)
    tw16(cb, le, type)
    tw32(cb, le, count)
    tw16(cb, le, value)
    tw16(cb, le, 0)
}

// Single inline LONG value.
func entLong(cb: *ConcatBuffer, le: bool, tag: u16, value: u32)
{
    tw16(cb, le, tag)
    tw16(cb, le, 4)
    tw32(cb, le, 1)
    tw32(cb, le, value)
}

// Entry whose values live at an external offset.
func entOffset(cb: *ConcatBuffer, le: bool, tag, type: u16, count, offset: u32)
{
    tw16(cb, le, tag)
    tw16(cb, le, type)
    tw32(cb, le, count)
    tw32(cb, le, offset)
}

struct TestTiffLzwWriter
{
    bytes:       Array!{u8}
    pending:     u64
    pendingBits: u32
}

impl TestTiffLzwWriter
{
    mtd write(code, width: u32)
    {
        .pending     = (.pending << width) | code
        .pendingBits += width
        while .pendingBits >= 8
        {
            .pendingBits -= 8
            .bytes.add(cast(u8, (.pending >> .pendingBits)))
            .pending &= (1_u64 << .pendingBits) - 1
        }
    }

    mtd finish()
    {
        if .pendingBits
        {
            .bytes.add(cast(u8, (.pending << (8 - .pendingBits))))
        }
    }
}

// Emit only literal LZW codes. This deliberately independent fixture writer
// exercises TIFF's early 9-to-12-bit transitions without sharing the encoder.
func packLiteralTiffLzw(data: [..] const u8)->Array!{u8}
{
    var writer: TestTiffLzwWriter
    writer.bytes       = {}
    writer.pending     = 0
    writer.pendingBits = 0
    var width    = 9_u32
    var nextCode = 258_u32
    writer.write(256, width)

    for i in data.count
    {
        writer.write(data.buffer[i], width)
        if i
        {
            nextCode += 1
            if width < 12 and nextCode == (1_u32 << width) - 1
            {
                width += 1
            }
        }
    }

    writer.write(257, width)
    writer.finish()
    return #move writer.bytes
}

// Builds a single-IFD TIFF from top-down rows or a stream of precompressed strips.
func buildTiff(le: bool, width, height, spp, photo, compression, rowsPerStrip, bps: u32, pixelData: [..] const u8, palette: maybe [..] const u16, extraSamples: bool, predictor: u32 = 1, extraSampleType: u32 = 2, extraSamplesType: u16 = 3, extraSamplesCount: u32 = 1, includeBitsPerSample: bool = true, bitsPerSampleCount: u32 = 0, orientation: u32 = 1, stripByteCounts: [..] const u32 = [], iccProfile: [..] const u8 = [])->Array!{u8}
{
    var cb: ConcatBuffer

    let bytesPerSample = bps / 8
    let rowBytes       = width * spp * bytesPerSample
    let pixCount       = cast(u32, pixelData.count)
    let palCount       = cast(u32, palette.count)
    let hasPalette     = palCount > 0

    // Strip lengths
    var stripLens: Array!{u32}
    if compression == 1
    {
        var rows = height
        while rows > 0
        {
            let r = rows < rowsPerStrip ? rows : rowsPerStrip
            stripLens.add(r * rowBytes)
            rows -= r
        }
    }
    else if stripByteCounts.count
    {
        stripLens.add(stripByteCounts)
    }
    else
    {
        stripLens.add(pixCount)
    }

    let numStrips = cast(u32, stripLens.count)

    var numEntries = includeBitsPerSample ? 9_u32 : 8_u32
    if hasPalette
    {
        numEntries += 1
    }

    if extraSamples
    {
        numEntries += 1
    }

    if predictor != 1
    {
        numEntries += 1
    }

    if orientation != 1
    {
        numEntries += 1
    }

    if iccProfile.count
    {
        numEntries += 1
    }

    let ifdSize = 2 + numEntries * 12 + 4
    var cursor  = 8 + ifdSize

    let stripArraysExternal = numStrips > 1
    let stripOffArrayOffset = cursor
    if stripArraysExternal
    {
        cursor += numStrips * 4
    }

    let stripCntArrayOffset = cursor
    if stripArraysExternal
    {
        cursor += numStrips * 4
    }

    // Two SHORT values fit in the IFD's four-byte value field; only larger
    // arrays need the external offset form.
    let bpsExternal = spp > 2 and includeBitsPerSample
    let bpsOffset   = cursor
    if bpsExternal
    {
        cursor += spp * 2
    }

    let colorMapOffset = cursor
    if hasPalette
    {
        cursor += palCount * 2
    }

    let dataStart = cursor

    var stripOffs: Array!{u32}
    var acc = dataStart
    for i in numStrips
    {
        stripOffs.add(acc)
        acc += stripLens[i]
    }

    let iccProfileOffset = acc

    // Header
    tw16(ref cb, le, le ? 0x4949_u16 : 0x4D4D_u16)
    tw16(ref cb, le, 42)
    tw32(ref cb, le, 8)

    // IFD
    tw16(ref cb, le, cast(u16, numEntries))
    entLong(ref cb, le, 256, width)
    entLong(ref cb, le, 257, height)
    if includeBitsPerSample
    {
        if bpsExternal
        {
            entOffset(ref cb, le, 258, 3, bitsPerSampleCount ? bitsPerSampleCount : spp, bpsOffset)
        }
        else if spp == 2
        {
            tw16(ref cb, le, 258)
            tw16(ref cb, le, 3)
            tw32(ref cb, le, bitsPerSampleCount ? bitsPerSampleCount : spp)
            tw16(ref cb, le, cast(u16, bps))
            tw16(ref cb, le, cast(u16, bps))
        }
        else
        {
            entShort(ref cb, le, 258, cast(u16, bps))
        }
    }

    entShort(ref cb, le, 259, cast(u16, compression))
    entShort(ref cb, le, 262, cast(u16, photo))
    if stripArraysExternal
    {
        entOffset(ref cb, le, 273, 4, numStrips, stripOffArrayOffset)
    }
    else
    {
        entLong(ref cb, le, 273, stripOffs[0])
    }

    if orientation != 1
    {
        entShort(ref cb, le, 274, cast(u16, orientation))
    }

    entShort(ref cb, le, 277, cast(u16, spp))
    entLong(ref cb, le, 278, rowsPerStrip)
    if stripArraysExternal
    {
        entOffset(ref cb, le, 279, 4, numStrips, stripCntArrayOffset)
    }
    else
    {
        entLong(ref cb, le, 279, stripLens[0])
    }

    if predictor != 1
    {
        entShort(ref cb, le, 317, cast(u16, predictor))
    }

    if hasPalette
    {
        entOffset(ref cb, le, 320, 3, palCount, colorMapOffset)
    }

    if extraSamples
    {
        entShort(ref cb, le, 338, cast(u16, extraSampleType), extraSamplesType, extraSamplesCount)
    }

    if iccProfile.count
    {
        entOffset(ref cb, le, 34675, 7, cast(u32, iccProfile.count), iccProfileOffset)
    }

    tw32(ref cb, le, 0)

    // External arrays
    if stripArraysExternal
    {
        for i in numStrips
        {
            tw32(ref cb, le, stripOffs[i])
        }

        for i in numStrips
        {
            tw32(ref cb, le, stripLens[i])
        }
    }

    if bpsExternal
    {
        for spp
        {
            tw16(ref cb, le, cast(u16, bps))
        }
    }

    if hasPalette
    {
        let pal = unwrap palette
        for i in palCount
        {
            tw16(ref cb, le, pal[i])
        }
    }

    // Pixel data
    cb.addBytes(pixelData)
    cb.addBytes(iccProfile)
    return cb.toArray()
}

func decodeTiff(bytes: [..] const u8, opt: DecodeOptions = {})->Image fail
{
    var dec: Tiff.Decoder
    let itf: IImageDecoder = ref dec
    return try itf.decode(bytes, opt)
}

func tiffDecodeFails(bytes: [..] const u8)->bool
{
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try decodeTiff(bytes) } into errorOutcome
    return errorOutcome.value() != null
}

// The decoder and encoder registries recognise .tif and .tiff files.
#test
{
    Swag.require(Image.canLoad("in.tif"))
    Swag.require(Image.canLoad("in.tiff"))
    Swag.require(Image.canSave("out.tif"))
    Swag.require(Image.canSave("out.tiff"))
}

// Decode a little-endian 2x1 uncompressed RGB image.
#test
{
    var pix: ConcatBuffer
    pix.addNative(10_u8)
    pix.addNative(20_u8)
    pix.addNative(30_u8)
    pix.addNative(40_u8)
    pix.addNative(50_u8)
    pix.addNative(60_u8)

    let buf = buildTiff(true, 2, 1, 3, 2, 1, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.width == 2)
    Swag.require(img.height == 1)
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 10_u8)
    Swag.require(img.pixels.buffer[1] == 20_u8)
    Swag.require(img.pixels.buffer[2] == 30_u8)
    Swag.require(img.pixels.buffer[3] == 40_u8)
    Swag.require(img.pixels.buffer[4] == 50_u8)
    Swag.require(img.pixels.buffer[5] == 60_u8)
}

// Decode a big-endian (MM) image and confirm it matches the little-endian path.
#test
{
    var pix: ConcatBuffer
    pix.addNative(11_u8)
    pix.addNative(22_u8)
    pix.addNative(33_u8)
    pix.addNative(44_u8)
    pix.addNative(55_u8)
    pix.addNative(66_u8)

    let buf = buildTiff(false, 2, 1, 3, 2, 1, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 11_u8)
    Swag.require(img.pixels.buffer[3] == 44_u8)
    Swag.require(img.pixels.buffer[5] == 66_u8)
}

// TIFF Orientation=2 stores the image mirrored left-to-right; decoding returns upright pixels.
#test
{
    const PixelData: [6] u8 = [10, 20, 30, 40, 50, 60]
    let buf = buildTiff(true, 2, 1, 3, 2, 1, 1, 8, PixelData, null, false, orientation: 2)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixelFormat == .RGB8)
    let left  = img.pixelColor(0, 0)
    let right = img.pixelColor(1, 0)
    Swag.require(left.r == 40 and left.g == 50 and left.b == 60)
    Swag.require(right.r == 10 and right.g == 20 and right.b == 30)
}

// Decode an 8-bit grayscale (BlackIsZero) image into replicated BGR8 channels.
#test
{
    var pix: ConcatBuffer
    pix.addNative(5_u8)
    pix.addNative(10_u8)
    pix.addNative(15_u8)

    let buf = buildTiff(true, 3, 1, 1, 1, 1, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixelFormat == .BGR8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 5_u8)
    Swag.require(img.pixels.buffer[1] == 5_u8)
    Swag.require(img.pixels.buffer[2] == 5_u8)
    Swag.require(img.pixels.buffer[3] == 10_u8)
    Swag.require(img.pixels.buffer[6] == 15_u8)
}

// Decode WhiteIsZero grayscale: sample values are inverted.
#test
{
    var pix: ConcatBuffer
    pix.addNative(5_u8)
    pix.addNative(250_u8)

    let buf = buildTiff(true, 2, 1, 1, 0, 1, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 250_u8)
    Swag.require(img.pixels.buffer[3] == 5_u8)
}

// Decode a palette (color-mapped) image via its 16-bit color map.
#test
{
    var pal: Array!{u16}
    pal.add(10 << 8)
    pal.add(40 << 8)     // red
    pal.add(20 << 8)
    pal.add(50 << 8)     // green
    pal.add(30 << 8)
    pal.add(60 << 8)     // blue

    var pix: ConcatBuffer
    pix.addNative(0_u8)
    pix.addNative(1_u8)

    let buf = buildTiff(true, 2, 1, 1, 3, 1, 1, 8, nnBytes(pix.toSlice()), pal.toSlice(), false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 10_u8)
    Swag.require(img.pixels.buffer[1] == 20_u8)
    Swag.require(img.pixels.buffer[2] == 30_u8)
    Swag.require(img.pixels.buffer[3] == 40_u8)
    Swag.require(img.pixels.buffer[4] == 50_u8)
    Swag.require(img.pixels.buffer[5] == 60_u8)
}

// Reconstruct a predicted short palette across a packed block and its tail.
#test
{
    const Width = 21
    const Palette: [6] u16 = [10 << 8, 40 << 8, 20 << 8, 50 << 8, 30 << 8, 60 << 8]
    var samples: [Width] u8
    for x in 1 until Width
    {
        samples[x] = (x & 1) ? 1 : 255
    }

    let valid = buildTiff(false, Width, 1, 1, 3, 1, 1, 8, samples, Palette, false, 2)
    let image = expect decodeTiff(nnBytes(valid.toSlice()))
    for x in Width
    {
        let color = image.pixelColor(cast(s32, x), 0)
        Swag.require(color == ((x & 1) ? Color.fromRgb(40, 50, 60) : Color.fromRgb(10, 20, 30)))
    }

    samples[Width - 1] = 2
    let invalid = buildTiff(false, Width, 1, 1, 3, 1, 1, 8, samples, Palette, false, 2)
    var discarded: Image
    var outcome:   Swag.Error
    catch { discarded = try decodeTiff(nnBytes(invalid.toSlice())) } into outcome
    Swag.require(outcome.value() != null)
}

// Literal-heavy LZW crosses an early width transition and ends with an odd output size.
#test
{
    const Width = 523
    var bytes: [Width] u8
    var random = 0xA123_78B9_u32
    for i in Width
    {
        random   ^= random << 13
        random   ^= random >> 17
        random   ^= random << 5
        bytes[i] = cast(u8, (random & 255))
    }

    var compressed: Array!{u8}
    Tiff.packLzw(ref compressed, ref bytes[0], Width)
    Swag.require(compressed.count > Width + Width / 8)
    let fixture = buildTiff(false, Width, 1, 1, 1, 5, 1, 8, compressed.toSlice(), null, false)
    let image   = expect decodeTiff(nnBytes(fixture.toSlice()))
    for i in Width
    {
        Swag.require(image.pixelColor(cast(s32, i), 0) == Color.fromRgb(bytes[i], bytes[i], bytes[i]))
    }
}

// Decode an RGBA image (extra alpha sample) into RGBA8.
#test
{
    var pix: ConcatBuffer
    pix.addNative(1_u8)
    pix.addNative(2_u8)
    pix.addNative(3_u8)
    pix.addNative(4_u8)

    let buf = buildTiff(true, 1, 1, 4, 2, 1, 1, 8, nnBytes(pix.toSlice()), null, true)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixelFormat == .RGBA8)
    Swag.require(img.alphaMode == .Straight)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 1_u8)
    Swag.require(img.pixels.buffer[1] == 2_u8)
    Swag.require(img.pixels.buffer[2] == 3_u8)
    Swag.require(img.pixels.buffer[3] == 4_u8)
}

// TIFF associated alpha is retained as premultiplied pixel storage.
#test
{
    var pix: ConcatBuffer
    pix.addNative(64_u8)
    pix.addNative(32_u8)
    pix.addNative(16_u8)
    pix.addNative(128_u8)

    let buf = buildTiff(true, 1, 1, 4, 2, 1, 1, 8, nnBytes(pix.toSlice()), null, true, extraSampleType: 1)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    const Expected: [4] u8 = [64, 32, 16, 128]
    Swag.require(img.pixelFormat == .RGBA8 and img.alphaMode == .Premultiplied)
    Swag.require(Memory.compare(img.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Grayscale-alpha strips expand gray to RGB and preserve straight or associated alpha.
#test
{
    const PixelData: [4] u8 = [32, 128, 20, 64]
    for photo in [0_u32, 1]
    {
        for association in [1_u32, 2]
        {
            let bytes = buildTiff(true, 2, 1, 2, photo, 1, 1, 8, PixelData, null, true, extraSampleType: association)
            let image = expect decodeTiff(nnBytes(bytes.toSlice()))
            Swag.require(image.pixelFormat == .RGBA8 and
                         image.alphaMode == (association == 1 ? .Premultiplied : .Straight))
            let firstGray  = photo == 0 ? 223_u8 : 32_u8
            let secondGray = photo == 0 ? 235_u8 : 20_u8
            let pixels     = image.pixels.storage()
            Swag.require(pixels[0] == firstGray and
                         pixels[1] == firstGray and
                         pixels[2] == firstGray and
                         pixels[3] == 128)
            Swag.require(pixels[4] == secondGray and
                         pixels[5] == secondGray and
                         pixels[6] == secondGray and
                         pixels[7] == 64)
        }
    }
}

// Horizontal prediction carries grayscale and alpha deltas independently across pixels.
#test
{
    const Predicted: [4] u8 = [10, 100, 10, 80]
    let bytes = buildTiff(true, 2, 1, 2, 1, 1, 1, 8, Predicted, null, true, predictor: 2, extraSampleType: 2)
    let image = expect decodeTiff(nnBytes(bytes.toSlice()))
    Swag.require(image.pixelFormat == .RGBA8 and image.alphaMode == .Straight)
    Swag.require(image.pixelColor(0, 0).r == 10 and image.pixelColor(0, 0).a == 100)
    Swag.require(image.pixelColor(1, 0).r == 20 and image.pixelColor(1, 0).a == 180)
}

// Reject ExtraSamples values and entry layouts outside the supported TIFF alpha contract.
#test
{
    const PixelData: [4] u8 = [64, 32, 16, 128]
    let badAssociation = buildTiff(true, 1, 1, 4, 2, 1, 1, 8, PixelData, null, true, extraSampleType: 3)
    let badType        = buildTiff(true, 1, 1, 4, 2, 1, 1, 8, PixelData, null, true, extraSamplesType: 4)
    let badCount       = buildTiff(true, 1, 1, 4, 2, 1, 1, 8, PixelData, null, true, extraSamplesCount: 2)
    Swag.require(tiffDecodeFails(nnBytes(badAssociation.toSlice())))
    Swag.require(tiffDecodeFails(nnBytes(badType.toSlice())))
    Swag.require(tiffDecodeFails(nnBytes(badCount.toSlice())))
}

// RGB sample layouts require the RGB photometric interpretation.
#test
{
    const PixelData: [3] u8 = [10, 20, 30]
    for photometric in [5_u32, 6_u32]
    {
        let unsupported = buildTiff(true, 1, 1, 3, photometric, 1, 1, 8, PixelData, null, false)
        Swag.require(tiffDecodeFails(nnBytes(unsupported.toSlice())))
    }

    let missingSampleBits = buildTiff(true, 1, 1, 3, 2, 1, 1, 8, PixelData, null, false, bitsPerSampleCount: 1)
    Swag.require(tiffDecodeFails(nnBytes(missingSampleBits.toSlice())))

    let valid = buildTiff(true, 1, 1, 3, 2, 1, 1, 8, PixelData, null, false)
    let image = expect decodeTiff(nnBytes(valid.toSlice()))
    const Expected: [3] u8 = [10, 20, 30]
    Swag.require(image.pixelFormat == .RGB8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// An absent BitsPerSample field means one bit per sample.
#test
{
    const PixelData: [1] u8 = [0x80]
    let omitted = buildTiff(true, 1, 1, 1, 0, 1, 1, 8, PixelData, null, false, includeBitsPerSample: false)
    let bilevel = expect decodeTiff(nnBytes(omitted.toSlice()))
    Swag.require(bilevel.pixelFormat == .BGR8 and bilevel.pixels.storage()[0] == 0_u8)

    let explicit = buildTiff(true, 1, 1, 1, 0, 1, 1, 8, PixelData, null, false)
    let image    = expect decodeTiff(nnBytes(explicit.toSlice()))
    Swag.require(image.pixelFormat == .BGR8)
    Swag.require(image.pixels.storage()[0] == 127_u8)
}

// Decode a PackBits-compressed RGB image (literal run).
#test
{
    var pix: ConcatBuffer
    pix.addNative(11_u8)     // literal header: 12 bytes follow
    pix.addNative(10_u8)
    pix.addNative(20_u8)
    pix.addNative(30_u8)
    pix.addNative(40_u8)
    pix.addNative(50_u8)
    pix.addNative(60_u8)
    pix.addNative(70_u8)
    pix.addNative(80_u8)
    pix.addNative(90_u8)
    pix.addNative(100_u8)
    pix.addNative(110_u8)
    pix.addNative(120_u8)

    let buf = buildTiff(true, 4, 1, 3, 2, 32773, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 10_u8)
    Swag.require(img.pixels.buffer[5] == 60_u8)
    Swag.require(img.pixels.buffer[9] == 100_u8)
    Swag.require(img.pixels.buffer[11] == 120_u8)
}

// Decode a PackBits repeat run.
#test
{
    var pix: ConcatBuffer
    pix.addNative(0xFE_u8)     // signed -2: repeat next byte 3 times
    pix.addNative(0xAB_u8)

    let buf = buildTiff(true, 1, 1, 3, 2, 32773, 1, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 0xAB_u8)
    Swag.require(img.pixels.buffer[1] == 0xAB_u8)
    Swag.require(img.pixels.buffer[2] == 0xAB_u8)
}

// Literal and repeated PackBits packets can cross output row boundaries.
#test
{
    const Packed: [7] u8 = [3, 1, 2, 3, 4, 252, 5]
    let buffer = buildTiff(true, 1, 3, 3, 2, 32773, 3, 8, Packed, null, false)
    let image  = expect decodeTiff(nnBytes(buffer.toSlice()))
    for color, row in [0xFF010203_u32, 0xFF040505, 0xFF050505]
    {
        Swag.require(image.pixelColor(0, cast(s32, row)).argb == color)
    }
}

// Contiguous PackBits writes stay inside the decoded strip, including small runs at the tail.
#test
{
    const Encoded:  [11] u8 = [128, 254, 30, 254, 44, 254, 5, 254, 12, 0, 255]
    const Expected: [17] u8 = [204, 204, 30, 30, 30, 44, 44, 44, 5, 5, 5, 12, 12, 12, 255, 204, 204]
    var pixels: [Expected.count] u8
    Memory.set(pixels.buffer, 204, pixels.count)
    expect Tiff.unpackBits(pixels.buffer + 2, 13, Encoded.buffer, Encoded.buffer + Encoded.count)
    Swag.require(Memory.compare(pixels.buffer, Expected.buffer, pixels.count) == 0)
}

// Decode a multi-strip image and verify the top-down to bottom-up flip.
#test
{
    var pix: ConcatBuffer
    pix.addNative(10_u8)
    pix.addNative(10_u8)
    pix.addNative(10_u8)     // file row 0 (top)
    pix.addNative(20_u8)
    pix.addNative(20_u8)
    pix.addNative(20_u8)     // file row 1
    pix.addNative(30_u8)
    pix.addNative(30_u8)
    pix.addNative(30_u8)     // file row 2
    pix.addNative(40_u8)
    pix.addNative(40_u8)
    pix.addNative(40_u8)     // file row 3 (bottom)

    let buf = buildTiff(true, 1, 4, 3, 2, 1, 2, 8, nnBytes(pix.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.width == 1)
    Swag.require(img.height == 4)

    // Internal buffer is bottom-up: row 0 holds the file's bottom row.
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 40_u8)
    Swag.require(img.pixels.buffer[3] == 30_u8)
    Swag.require(img.pixels.buffer[6] == 20_u8)
    Swag.require(img.pixels.buffer[9] == 10_u8)
}

// Large independent LZW strips preserve their output rows and report a bad final strip.
#test
{
    const Width        = 523
    const Height       = 1345
    const RowsPerStrip = 338
    var samples:    Array!{u8}
    var encoded:    Array!{u8}
    var stripSizes: Array!{u32}
    for strip in 4
    {
        let rows = Math.min(RowsPerStrip, Height - strip * RowsPerStrip)
        samples.resize(cast(u64, Width * rows * 3))
        Memory.set(samples.storage(), cast(u8, (39 + strip * 43)), samples.count)
        let coded = packLiteralTiffLzw(nnBytes(samples.toSlice()))
        encoded.add(coded.toSlice())
        stripSizes.add(cast(u32, coded.count))
    }

    let bytes     = buildTiff(true, Width, Height, 3, 2, 5, RowsPerStrip, 8, nnBytes(encoded.toSlice()), null, false, stripByteCounts: stripSizes.toSlice())
    let input     = nnBytes(bytes.toSlice())
    let truncated = nnBytes(bytes.toSlice()[0 until bytes.count - 1])

    func verifyStrips(input, truncated: [..] const u8) fail
    {
        let image = try decodeTiff(input)
        Swag.require(image.width == Width and image.height == Height)
        for row in Height
        {
            let gray  = cast(u8, (39 + (row / RowsPerStrip) * 43))
            let left  = image.pixelColor(0, cast(s32, row))
            let right = image.pixelColor(Width - 1, cast(s32, row))
            Swag.require(left == right and left.r == gray and left.g == gray and left.b == gray)
        }

        Swag.require(tiffDecodeFails(truncated))
    }

    if Swag.jit() or Swag.workerCount() <= 1
    {
        expect verifyStrips(input, truncated)
        return
    }

    // Waiting on an event keeps the caller from taking over the queued task.
    var finished = Sync.Event.create()
    let caller   = Env.Process.currentThreadId()
    var group: Swag.TaskGroup
    group.spawn(func|input, truncated, ref finished, caller|() fail
    {
        defer finished.signal()
        Swag.require(Env.Process.currentThreadId() != caller)
        try verifyStrips(input, truncated)
    })

    let completed = expect finished.waitFor(Time.Duration.fromSeconds(10))
    Swag.require(completed)
    expect group.join()
}

// Load a FileSamples-derived multi-strip LZW image through the public extension path.
#test
{
    let path = getTestFixturePath("filesamples-sample-multistrip-lzw.tif")
    Swag.require(Image.canLoad(path))
    let image = expect Image.load(path)
    Swag.require(image.width == 320 and image.height == 300 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 12_727_689_610_835_356_241_u64)
}

// The dictionary restarts at each LZW strip and the predictor restarts at each row.
#test
{
    var encoded = packLiteralTiffLzw([10_u8, 1, 1, 20, 2, 2])
    let tail    = packLiteralTiffLzw([30_u8, 3, 3])
    let sizes   = [cast(u32, encoded.count), cast(u32, tail.count)]
    encoded.add(tail.toSlice())

    let buffer = buildTiff(true, 3, 3, 1, 1, 5, 2, 8, nnBytes(encoded.toSlice()), null, false, predictor: 2, stripByteCounts: sizes)
    let image  = expect decodeTiff(nnBytes(buffer.toSlice()))
    Swag.require(image.width == 3 and image.height == 3 and image.pixelFormat == .BGR8)
    for value, index in [10_u8, 11, 12, 20, 22, 24, 30, 33, 36]
    {
        Swag.require(image.pixelColor(cast(s32, index % 3), cast(s32, index / 3)).r == value)
    }
}

// A grayscale predictor carries across vector blocks and restarts for each row.
#test
{
    const Width  = 33
    const Height = 3
    for predicted in [false, true]
    {
        var encoded: Array!{u8}
        for y in Height
        {
            var previous: u8
            for x in Width
            {
                let sample = cast(u8, (x * 101 + y * 137) & 255)
                encoded.add(predicted ? sample - #wrap previous : sample)
                previous = sample
            }
        }

        for photo in [0_u32, 1]
        {
            let buffer = buildTiff(true, Width, Height, 1, photo, 1, 2, 8, nnBytes(encoded.toSlice()), null, false, predictor: predicted ? 2 : 1)
            let image  = expect decodeTiff(nnBytes(buffer.toSlice()))
            for y in Height
            {
                for x in Width
                {
                    let sample   = cast(u8, (x * 101 + y * 137) & 255)
                    let expected = photo == 0 ? 255 - sample : sample
                    let pixel    = image.pixelColor(cast(s32, x), cast(s32, y))
                    Swag.require(pixel.r == expected and pixel.g == expected and pixel.b == expected)
                }
            }
        }
    }
}

// Decode metadata only: dimensions are populated but pixels are not allocated.
#test
{
    var pix: ConcatBuffer
    pix.addNative(0_u8)
    pix.addNative(0_u8)
    pix.addNative(0_u8)

    let buf = buildTiff(true, 1, 1, 3, 2, 1, 1, 8, nnBytes(pix.toSlice()), null, false)

    var opt: DecodeOptions
    opt.decodePixels = false
    let img = expect decodeTiff(nnBytes(buf.toSlice()), opt)
    Swag.require(img.width == 1)
    Swag.require(img.height == 1)
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(not img.isValid())
}

// Metadata-only decodes report upright dimensions for orientations that rotate the image.
#test
{
    const PixelData: [6] u8 = [10, 20, 30, 40, 50, 60]
    let buf = buildTiff(true, 2, 1, 3, 2, 1, 1, 8, PixelData, null, false, orientation: 6)

    var options: DecodeOptions
    options.decodePixels = false
    let image = expect decodeTiff(nnBytes(buf.toSlice()), options)
    Swag.require(image.width == 1 and image.height == 2)
    Swag.require(not image.isValid())
}

#test
{
    const PixelData: [1] u8 = [0]
    let buf = buildTiff(true, 600_000_000, 1, 4, 2, 1, 1, 8, PixelData, null, false)

    var options: DecodeOptions
    options.maxPixels       = 0
    options.maxDecodedBytes = 0
    options.decodePixels    = false

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try decodeTiff(nnBytes(buf.toSlice()), options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Error: bad byte-order signature.
#test
{
    var cb: ConcatBuffer
    cb.addNative(0x58_u8)
    cb.addNative(0x58_u8)
    cb.addNative(0_u8)
    cb.addNative(0_u8)
    cb.addNative(8_u32)

    var err11Outcome: Swag.Error
    var img: #decltype(expect decodeTiff(nnBytes(cb.toSlice())))
    catch { img = try decodeTiff(nnBytes(cb.toSlice())) } into err11Outcome
    let err11 = err11Outcome.value()
    Swag.require(err11 != null)
}

// Decode a hand-built MSB-first LZW stream.
#test
{
    var raw: Array!{u8}
    raw.add(10)
    raw.add(20)
    raw.add(30)
    raw.add(40)
    raw.add(50)
    raw.add(60)
    let packed = packLiteralTiffLzw(nnBytes(raw.toSlice()))

    let buf = buildTiff(true, 2, 1, 3, 2, 5, 1, 8, nnBytes(packed.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 10_u8)
    Swag.require(img.pixels.buffer[1] == 20_u8)
    Swag.require(img.pixels.buffer[2] == 30_u8)
    Swag.require(img.pixels.buffer[3] == 40_u8)
    Swag.require(img.pixels.buffer[4] == 50_u8)
    Swag.require(img.pixels.buffer[5] == 60_u8)
}

#test
{
    var writer: TestTiffLzwWriter
    writer.bytes       = {}
    writer.pending     = 0
    writer.pendingBits = 0
    writer.write(256, 9)
    writer.write(65, 9)
    writer.finish()

    let buf = buildTiff(true, 1, 1, 1, 1, 5, 1, 8, nnBytes(writer.bytes.toSlice()), null, false)
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try decodeTiff(nnBytes(buf.toSlice())) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var writer: TestTiffLzwWriter
    writer.bytes       = {}
    writer.pending     = 0
    writer.pendingBits = 0
    writer.write(256, 9)
    writer.write(65, 9)
    writer.write(66, 9)
    writer.write(257, 9)
    writer.finish()

    let buf = buildTiff(true, 1, 1, 1, 1, 5, 1, 8, nnBytes(writer.bytes.toSlice()), null, false)
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try decodeTiff(nnBytes(buf.toSlice())) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Decode horizontal differencing (Predictor=2) after LZW expansion.
#test
{
    var predicted: Array!{u8}
    predicted.add(10)
    predicted.add(20)
    predicted.add(30)
    predicted.add(5)
    predicted.add(5)
    predicted.add(5)
    let packed = packLiteralTiffLzw(nnBytes(predicted.toSlice()))

    let buf = buildTiff(true, 2, 1, 3, 2, 5, 1, 8, nnBytes(packed.toSlice()), null, false, 2)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 10_u8)
    Swag.require(img.pixels.buffer[1] == 20_u8)
    Swag.require(img.pixels.buffer[2] == 30_u8)
    Swag.require(img.pixels.buffer[3] == 15_u8)
    Swag.require(img.pixels.buffer[4] == 25_u8)
    Swag.require(img.pixels.buffer[5] == 35_u8)
}

// Decode the LZW KwKwK case, where a code refers to the dictionary entry that
// is being defined by that same code.
#test
{
    var writer: TestTiffLzwWriter
    writer.bytes       = {}
    writer.pending     = 0
    writer.pendingBits = 0
    writer.write(256, 9)
    writer.write(65, 9)
    writer.write(258, 9)
    writer.write(259, 9)
    writer.write(257, 9)
    writer.finish()

    let buf = buildTiff(true, 6, 1, 1, 1, 5, 1, 8, nnBytes(writer.bytes.toSlice()), null, false)
    let img = expect decodeTiff(nnBytes(buf.toSlice()))
    for i in img.pixels.count
    {
        Swag.require(img.pixels.storage()[i] == 65_u8)
    }
}

// Chained words preserve their order, and a clear restarts the dictionary.
#test
{
    var writer: TestTiffLzwWriter
    writer.bytes       = {}
    writer.pending     = 0
    writer.pendingBits = 0
    for code in [256_u32, 65, 66, 258, 67, 260, 256, 68, 258, 257]
    {
        writer.write(code, 9)
    }

    writer.finish()

    let packed = nnBytes(writer.bytes.toSlice())
    let buffer = buildTiff(true, 11, 1, 1, 1, 5, 1, 8, packed, null, false)
    let image  = expect decodeTiff(nnBytes(buffer.toSlice()))
    for sample, index in [65_u8, 66, 65, 66, 67, 65, 66, 67, 68, 68, 68]
    {
        Swag.require(image.pixelColor(cast(s32, index), 0).r == sample)
    }

    let tooShort = buildTiff(true, 10, 1, 1, 1, 5, 1, 8, packed, null, false)
    Swag.require(tiffDecodeFails(nnBytes(tooShort.toSlice())))
}

// A short phrase can use a full initialized word inside the strip. The same
// optimization must stop before an exact-length tail and its sentinels.
#test
{
    var writer: TestTiffLzwWriter
    for code in [256_u32, 65, 66, 67, 68, 258, 259, 257]
    {
        writer.write(code, 9)
    }

    writer.finish()

    const Expected: [8] u8 = [65, 66, 67, 68, 65, 66, 66, 67]
    var bytes: [10] u8
    bytes[0], bytes[9] = 0xA5
    var dictionary: Array!{u64}
    let dst = cast([*] u8, ref bytes[1])
    expect Tiff.unpackLzw(dst, Expected.count, writer.bytes.storage(), cast(u32, writer.bytes.count), ref dictionary)
    Swag.require(bytes[0] == 0xA5 and bytes[9] == 0xA5)
    for value, index in Expected
    {
        Swag.require(dst[index] == value)
    }
}

// Medium LZW phrases preserve the guard bytes at both ends of the strip.
#test
{
    var writer: TestTiffLzwWriter
    writer.write(256, 9)
    writer.write(65, 9)
    for code in 258 until 274
    {
        writer.write(cast(u32, code), 9)
    }

    for 7
    {
        writer.write(272, 9)
    }

    writer.write(268, 9)
    writer.write(257, 9)
    writer.finish()

    const Expected = 17 * 18 / 2 + 7 * 16 + 12
    Swag.require(writer.bytes.count <= Expected / 2)
    var bytes: [Expected + 2] u8
    bytes[0], bytes[Expected + 1] = 0xA5
    var dictionary: Array!{u64}
    let destination = bytes.buffer + 1
    expect Tiff.unpackLzw(destination, Expected, writer.bytes.storage(), cast(u32, writer.bytes.count), ref dictionary)
    Swag.require(bytes[0] == 0xA5 and bytes[Expected + 1] == 0xA5)
    for i in Expected
    {
        Swag.require(destination[i] == 65)
    }
}

// LZW preserves the packed stream across dictionary clears and appends after existing bytes.
#test
{
    const Count = 96 * 1024 + 37
    var bytes: Array!{u8}
    bytes.resize(Count)
    let data   = bytes.storage()
    var random = 0xCA67_B123_u32
    for i in Count
    {
        random  ^= random << 13
        random  ^= random >> 17
        random  ^= random << 5
        data[i] = cast(u8, (random & 255))
    }

    var encoded: Array!{u8}
    encoded.add(37_u8)
    Tiff.packLzw(ref encoded, data, Count)
    Swag.require(encoded[0] == 37 and encoded.count == 134649 + 1)
    let payload = Swag.makeSlice(encoded.storage() + 1, encoded.count - 1)
    Swag.require(Hash.Crc64.compute(payload) == 0x2F3C01CE9052ADE0_u64)
}

// Exercise cached literals, short words, and references to longer output ranges.
#test
{
    var writer:   TestTiffLzwWriter
    var expected: Array!{u8}
    for epoch in 32
    {
        writer.write(256, 9)
        for code in [65_u32, 258, 259, 260, 261, 262, 261, 66, 67, 265, 266, 267, 268, 269, 270, 271, 272, 273]
        {
            writer.write(code, 9)
        }

        for 26
        {
            expected.add(65)
        }

        for sample in "BCBCCBBCCCBBBCCCCBBBBCCCCCBBBBBCCCCC"
        {
            expected.add(cast(u8, sample))
        }

        for index in 100
        {
            let sample = cast(u8, ((index * 73 + epoch * 13) & 255))
            writer.write(cast(u32, sample), 9)
            expected.add(sample)
        }
    }

    writer.write(267, 9)
    writer.write(257, 9)
    writer.finish()
    expected.add(66)
    expected.add(67)
    expected.add(67)

    let size = cast(u32, writer.bytes.count)
    Swag.require(expected.count >= 4096)
    Swag.require(size >= expected.count - expected.count / 4 and size <= expected.count + expected.count / 8)
    var output: Array!{u8}
    output.resize(expected.count + 2)
    output[0], output[expected.count + 1] = 0xA5
    var dictionary: Array!{u64}
    let destination = output.storage() + 1
    expect Tiff.unpackLzw(destination, expected.count, writer.bytes.storage(), size, ref dictionary)
    Swag.require(output[0] == 0xA5 and output[expected.count + 1] == 0xA5)
    for sample, index in expected
    {
        Swag.require(destination[index] == sample)
    }

    var truncated: Swag.Error
    catch { try Tiff.unpackLzw(destination, expected.count, writer.bytes.storage(), size - 1, ref dictionary) } into truncated
    Swag.require(truncated.value() != null)
}

// Exercise independent literal streams across every TIFF LZW code-width edge.
#test
{
    var raw: Array!{u8}
    for index in 4096
    {
        raw.add(cast(u8, ((index * 73 + 19) & 0xFF)))
    }

    let packed = packLiteralTiffLzw(nnBytes(raw.toSlice()))

    let buf    = buildTiff(true, 64, 64, 1, 1, 5, 64, 8, nnBytes(packed.toSlice()), null, false)
    let img    = expect decodeTiff(nnBytes(buf.toSlice()))
    let pixels = img.pixels.storage()
    for y in 64
    {
        for x in 64
        {
            let expected = raw[cast(u64, (63 - y)) * 64 + x]
            let offset   = cast(u64, (y * 64 + x)) * 3
            Swag.require(pixels[offset] == expected)
            Swag.require(pixels[offset + 1] == expected)
            Swag.require(pixels[offset + 2] == expected)
        }
    }
}

// Error: samples beyond the colors and one alpha channel need an ExtraSamples field.
#test
{
    var pix: ConcatBuffer
    pix.addNative(0_u8)
    pix.addNative(0_u8)
    pix.addNative(0_u8)
    pix.addNative(0_u8)
    pix.addNative(0_u8)

    let buf = buildTiff(true, 1, 1, 5, 1, 1, 1, 8, nnBytes(pix.toSlice()), null, false)
    var err13Outcome: Swag.Error
    var img: #decltype(expect decodeTiff(nnBytes(buf.toSlice())))
    catch { img = try decodeTiff(nnBytes(buf.toSlice())) } into err13Outcome
    let err13 = err13Outcome.value()
    Swag.require(err13 != null)
}

// Error: unsupported bit depth (40-bit).
#test
{
    const PixelData: [5] u8 = [0, 0, 0, 0, 0]
    let bytes = buildTiff(true, 1, 1, 1, 1, 1, 1, 40, PixelData, null, false)
    Swag.require(tiffDecodeFails(bytes.toSlice()))
}

// Encoder writes a little-endian header.
#test
{
    var src = Image.create(2, 2, .RGB8)
    src.clear()

    let cb = expect src.encode("memory.tiff")
    cb.makeLinear()
    let bytes = nnBytes(cb.toSlice())
    Swag.require(bytes.buffer[0] == 0x49_u8)
    Swag.require(bytes.buffer[1] == 0x49_u8)
    Swag.require(bytes.buffer[2] == 42_u8)
    Swag.require(bytes.buffer[3] == 0_u8)
}

// Encode an RGB8 image and round-trip it through the decoder unchanged.
#test
{
    var src = Image.create(2, 2, .RGB8)
    src.clear()
    let srcBuf = src.pixels.storage()
    srcBuf[0] = 11_u8     // bottom-left R
    srcBuf[1] = 22_u8
    srcBuf[2] = 33_u8
    srcBuf[9] = 99_u8     // top-right R (last pixel)

    let cb  = expect src.encode("memory.tiff")
    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.width == 2)
    Swag.require(img.height == 2)
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 11_u8)
    Swag.require(img.pixels.buffer[1] == 22_u8)
    Swag.require(img.pixels.buffer[2] == 33_u8)
    Swag.require(img.pixels.buffer[9] == 99_u8)
}

// Encode 8-bit grayscale using TIFF's single-sample BlackIsZero representation.
#test
{
    var src    = Image.create(3, 1, .Gray8)
    let pixels = src.pixels.storage()
    pixels[0] = 17_u8
    pixels[1] = 91_u8
    pixels[2] = 233_u8

    let cb  = expect src.encode("memory.tiff")
    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.pixelFormat == .BGR8)
    let decoded = unwrap img.pixels.buffer
    Swag.require(decoded[0] == 17_u8 and decoded[1] == 17_u8 and decoded[2] == 17_u8)
    Swag.require(decoded[3] == 91_u8 and decoded[4] == 91_u8 and decoded[5] == 91_u8)
    Swag.require(decoded[6] == 233_u8 and decoded[7] == 233_u8 and decoded[8] == 233_u8)
}

// A truncated public pixel array is rejected before TIFF row conversion.
#test
{
    var src = Image.create(1, 1, .RGB8)
    src.pixels.count = 0
    var errorOutcome: Swag.Error
    catch { discard try src.encodeToBytes("truncated.tiff") } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Encode an RGBA8 image: alpha survives the round-trip.
#test
{
    var src    = Image.create(1, 1, .RGBA8)
    let srcBuf = src.pixels.storage()
    srcBuf[0] = 1_u8
    srcBuf[1] = 2_u8
    srcBuf[2] = 3_u8
    srcBuf[3] = 200_u8

    let cb  = expect src.encode("memory.tiff")
    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.pixelFormat == .RGBA8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 1_u8)
    Swag.require(img.pixels.buffer[1] == 2_u8)
    Swag.require(img.pixels.buffer[2] == 3_u8)
    Swag.require(img.pixels.buffer[3] == 200_u8)
}

// Encode a BGR8 image: channels are swapped to RGB on disk and decode as RGB8.
#test
{
    var src    = Image.create(1, 1, .BGR8)
    let srcBuf = src.pixels.storage()
    srcBuf[0] = 10_u8     // B
    srcBuf[1] = 20_u8     // G
    srcBuf[2] = 30_u8     // R

    let cb  = expect src.encode("memory.tiff")
    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 30_u8)
    Swag.require(img.pixels.buffer[1] == 20_u8)
    Swag.require(img.pixels.buffer[2] == 10_u8)
}

// Full registry round-trip through Image.save / Image.load on a temp file.
#test
{
    let path = makeTempTiffPath()
    defer discard catch File.delete(path.toString())
    var src = Image.create(3, 2, .RGB8)
    src.clear()
    let srcBuf = src.pixels.storage()
    srcBuf[0] = 123_u8
    srcBuf[1] = 45_u8
    srcBuf[2] = 67_u8

    expect src.save(path.toString())
    let img = expect Image.load(path.toString())
    Swag.require(img.width == 3)
    Swag.require(img.height == 2)
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 123_u8)
    Swag.require(img.pixels.buffer[1] == 45_u8)
    Swag.require(img.pixels.buffer[2] == 67_u8)
}

// Encode PackBits-compressed RGBA rows and round-trip them exactly. Repeated
// pixels make the compressed stream smaller than the uncompressed TIFF.
#test
{
    var src    = Image.create(32, 3, .RGBA8)
    let srcBuf = src.pixels.storage()
    for y in src.height
    {
        for x in src.width
        {
            let offset = cast(u64, (y * src.width + x)) * 4
            srcBuf[offset]     = cast(u8, (10 + y))
            srcBuf[offset + 1] = cast(u8, (10 + y))
            srcBuf[offset + 2] = cast(u8, (10 + y))
            srcBuf[offset + 3] = cast(u8, (10 + y))
        }
    }

    let uncompressed = expect src.encode("memory.tiff")
    var options: Tiff.EncodeOptions
    options.compression = .PackBits

    let packed = expect src.encode("memory.tiff", options)
    Swag.require((packed.toSlice()).count < (uncompressed.toSlice()).count)

    let img = expect decodeTiff(nnBytes(packed.toSlice()))
    Swag.require(img.pixelFormat == .RGBA8)
    Swag.require(img.width == src.width)
    Swag.require(img.height == src.height)
    Swag.require(Memory.compare(src.pixels.storage(), img.pixels.storage(), src.pixels.count) == 0)
}

// PackBits also preserves BGR input after conversion to TIFF's RGB component order.
#test
{
    var src    = Image.create(5, 1, .BGR8)
    let srcBuf = src.pixels.storage()
    for x in src.width
    {
        let offset = cast(u64, x) * 3
        srcBuf[offset]     = 3_u8
        srcBuf[offset + 1] = 2_u8
        srcBuf[offset + 2] = 1_u8
    }

    var options: Tiff.EncodeOptions
    options.compression = .PackBits

    let cb  = expect src.encode("memory.tiff", options)
    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(img.pixels.buffer != null)
    Swag.require(img.pixels.buffer[0] == 1_u8)
    Swag.require(img.pixels.buffer[1] == 2_u8)
    Swag.require(img.pixels.buffer[2] == 3_u8)
}

// LZW encoding uses horizontal differencing and survives dictionary growth,
// including a full-table clear, without changing RGBA pixels.
#test
{
    var src    = Image.create(128, 40, .RGBA8)
    let srcBuf = src.pixels.storage()
    var state  = 0x12345678_u32
    for i in src.pixels.count
    {
        state     *= #wrap 1664525
        state     += #wrap 1013904223
        srcBuf[i] = cast(u8, (state >> 24))
    }

    var options: Tiff.EncodeOptions
    options.compression = .Lzw

    let cb = expect src.encode("memory.tiff", options)
    cb.makeLinear()

    let img = expect decodeTiff(nnBytes(cb.toSlice()))
    Swag.require(img.pixelFormat == .RGBA8)
    Swag.require(img.width == src.width)
    Swag.require(img.height == src.height)
    Swag.require(Memory.compare(src.pixels.storage(), img.pixels.storage(), src.pixels.count) == 0)
}

// Preserve BGR(A) order and odd row tails in every encoder mode.
#test
{
    const Width  = 89
    const Height = 5
    for format in [PixelFormat.BGR8, PixelFormat.BGRA8]
    {
        var source = Image.create(Width, Height, format)
        let pixels = source.pixels.storage()
        for index in source.byteCount
        {
            let rowOffset = index % cast(u64, source.rowStride)
            pixels[index] = rowOffset >= 123 and rowOffset < 260 ? 47 : cast(u8, ((index * 67 + index / 17) & 255))
        }

        for compression in [Tiff.Compression.None, .PackBits, .Lzw]
        {
            let options = Tiff.EncodeOptions{compression}
            var encoded = expect source.encode("memory.tiff", options)
            encoded.makeLinear()
            let decoded = expect decodeTiff(nnBytes(encoded.toSlice()))
            Swag.require(decoded.width == Width and decoded.height == Height)
            Swag.require(decoded.pixelFormat == (format == .BGR8 ? .RGB8 : .RGBA8))
            for y in Height
            {
                for x in Width
                {
                    Swag.require(decoded.pixelColor(cast(s32, x), cast(s32, y)) == source.pixelColor(cast(s32, x), cast(s32, y)))
                }
            }
        }
    }
}

// Index an increasing directory chain and reject a cycle back to its first page.
#test
{
    const Pixels: [1] u8 = [17]
    let single = buildTiff(true, 1, 1, 1, 1, 1, 1, 8, Pixels, null, false)
    let first  = Tiff.rd32(single.storage() + 4, true)
    let size   = 6_u64 + cast(u64, Tiff.rd16(single.storage() + first, true)) * 12
    let entry  = Swag.makeSlice(single.storage() + first, size)
    var pages: Array!{u8}
    pages.add(single.toSlice())
    var link = cast(u64, first) + size - 4
    for 16
    {
        let offset = pages.count
        pages.add(entry)
        deref cast(*u32, (pages.storage() + link)) = cast(u32, offset)
        link = offset + size - 4
    }

    var reader = expect ImageReader.decode("memory.tiff", nnBytes(pages.toSlice()))
    Swag.require(reader.info.frames.count == 17)
    let last = expect reader.read(16)
    Swag.require(last.pixelColor(0, 0) == Color.fromRgb(17, 17, 17))

    deref cast(*u32, (pages.storage() + link)) = first
    var invalid: ImageReader
    var outcome: Swag.Error
    catch { invalid = try ImageReader.decode("memory.tiff", nnBytes(pages.toSlice())) } into outcome
    Swag.require(outcome.value() != null)
}

// Unordered fields keep the first value of a duplicate tag.
#test
{
    const Pixels: [1] u8 = [17]
    var fixture = buildTiff(false, 1, 1, 1, 1, 1, 1, 8, Pixels, null, false)
    let start   = cast(u32, fixture.count)
    let first   = fixture.storage() + Tiff.rd32(fixture.storage() + 4, false)
    let entries = Tiff.rd16(first, false)
    var directory: ConcatBuffer
    tw16(ref directory, false, cast(u16, entries + 1))
    for i in entries
    {
        let entry = first + 2 + (entries - i - 1) * 12
        directory.addBytes(Swag.makeSlice(entry, 12))
    }

    entLong(ref directory, false, 256, 0)
    tw32(ref directory, false, 0)
    directory.makeLinear()
    fixture.add(directory.toSlice())
    deref cast(*u32, (fixture.storage() + 4)) = Math.byteSwap(start)

    let image = expect decodeTiff(nnBytes(fixture.toSlice()))
    Swag.require(image.width == 1 and image.height == 1 and image.pixelColor(0, 0).r == 17)
}

// A scalar tag still validates the entire declared field before using its first value.
#test
{
    const Pixels: [1] u8 = [17]
    const Values: [8] u8 = [1, 0, 0, 0, 255, 255, 255, 255]
    var fixture = buildTiff(true, 1, 1, 1, 1, 1, 1, 8, Pixels, null, false)
    let payload = cast(u32, fixture.count)
    fixture.add(Values)
    let bytes = fixture.storage()
    let width = bytes + Tiff.rd32(bytes + 4, true) + 2
    deref cast(*u32, (width + 4)) = 2
    deref cast(*u32, (width + 8)) = payload

    let image = expect decodeTiff(nnBytes(fixture.toSlice()))
    Swag.require(image.width == 1 and image.pixelColor(0, 0).r == 17)
    Swag.require(tiffDecodeFails(nnBytes(fixture.toSlice()[0 until fixture.count - 1])))
}
