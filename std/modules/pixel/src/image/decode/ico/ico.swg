//! Format: Windows icon/cursor (ICO/CUR) decoder component.
//! Supported: Multi-entry containers with PNG images or uncompressed 1-, 4-, 8-, 24-, and 32-bit DIB images and AND masks.
//! Not supported: Compressed DIB entries and DIB bit depths outside the supported set.
//! Role: This file owns container directory parsing and embedded-image decoding.
//
#global #[Swag.StrictSafety]
#global namespace Ico

using Core, Core.Errors

// ICONDIR (6 bytes)
#[Swag.Pack(1)]
struct IconDir
{
    reserved: u16
    type:     u16
    count:    u16
}

// ICONDIRENTRY (16 bytes)
#[Swag.Pack(1)]
struct IconDirEntry
{
    width:       u8
    height:      u8
    colorCount:  u8
    reserved:    u8
    planes:      u16
    bitCount:    u16
    bytesInRes:  u32
    imageOffset: u32
}

// BITMAPINFOHEADER (40 bytes) embedded in an icon entry
#[Swag.Pack(1)]
struct DibHeader
{
    size:          u32
    width:         s32
    height:        s32
    planes:        u16
    bitCount:      u16
    compression:   u32
    sizeImage:     u32
    xPelsPerMeter: s32
    yPelsPerMeter: s32
    clrUsed:       u32
    clrImportant:  u32
}

// Decodes Windows icon containers and selects their embedded BMP or PNG image.
internal struct Decoder
{
    bytes:      maybe [..] const u8
    entryCount: u32
}

// Width/height of 0 in a directory entry means 256
func dimFromByte(value: u8)->s32 => value == 0 ? 256 : cast(s32, value)

func checkEntryDimensions(entry: IconDirEntry, width, height: s32) fail
{
    if width != dimFromByte(entry.width) or height != dimFromByte(entry.height)
    {
        fail InvalidFormatError{"icon entry dimensions do not match its directory"}
    }
}

func isPngSignature(p: [..] const u8)->bool
{
    if p.count < 8
    {
        return false
    }

    return p[0] == 0x89 and
           p[1] == 0x50 and
           p[2] == 0x4E and
           p[3] == 0x47 and
           p[4] == 0x0D and
           p[5] == 0x0A and
           p[6] == 0x1A and
           p[7] == 0x0A
}

func rowStride32(widthBits: u64)->u64
    where never writes => ((widthBits + 31) / 32) * 4

func maskBit(andRow: [..] const u8, x: s32)->u32 => cast(u32, ((andRow[x / 8] >> cast(u32, (7 - (x & 7)))) & 1))

private const DibAlpha  = 0xFF000000_u32
private const DibColors = 0x00FFFFFF_u32
private const AndFirst  = cast(Math.Simd.U32x4, [128_u32, 64, 32, 16])
private const AndLast   = cast(Math.Simd.U32x4, [8_u32, 4, 2, 1])
private const BgrToBgra = cast(Math.Simd.U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])

#[Swag.Inline]
func loadDibColors!{BIT_COUNT: u16}(source: [..] const u8, offset: u64)->Math.Simd.U32x4
{
    #static if BIT_COUNT == 32
    {
        return Slice.loadAt!{Math.Simd.U32x4}(source, offset)
    }
    else
    {
        return cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, offset), BgrToBgra))
    }
}

func decodeTrueColorDib!{BIT_COUNT: u16, MASKED: bool}(result: *Image, xorData, andData: [..] const u8, xorStride, andStride: u64)
{
    const Step = BIT_COUNT / 8

    // A 24-bit row needs two more pixels for the second 16-byte load.
    const MinimumWidth = BIT_COUNT == 24 ? 10 : 8
    let alpha  = Math.Simd.splat(DibAlpha)
    let zero   = Math.Simd.splat(0_u32)
    let output = result.pixels.toSlice()
    let width  = result.width
    for y in result.height
    {
        let source = xorData[cast(u64, y) * xorStride to]
        let mask   = MASKED ? andData[cast(u64, y) * andStride to] : andData
        let target = output[cast(u64, y) * cast(u64, width) * 4 until cast(u64, y + 1) * cast(u64, width) * 4]
        var x      = 0
        while width - x >= MinimumWidth
        {
            let bits       = Math.Simd.splat(MASKED ? cast(u32, mask[x / 8]) : 0_u32)
            let firstAlpha = ((bits & AndFirst) == zero) & alpha
            let lastAlpha  = ((bits & AndLast) == zero) & alpha
            Slice.storeAt(target, x * 4, loadDibColors!{BIT_COUNT}(source, x * Step) | firstAlpha)
            Slice.storeAt(target, x * 4 + 16, loadDibColors!{BIT_COUNT}(source, (x + 4) * Step) | lastAlpha)
            x += 8
        }

        for i in x until width
        {
            let pixel  = source[i * Step until i * Step + 3]
            let colors = cast(u32, pixel[0]) | (cast(u32, pixel[1]) << 8) | (cast(u32, pixel[2]) << 16)
            Slice.storeAt(target, i * 4, colors | (MASKED and maskBit(mask, i) ? 0_u32 : DibAlpha))
        }
    }
}

#[Swag.Inline]
func loadDibIndices!{BIT_COUNT: u16}(source: [..] const u8, offset: u64)->Math.Simd.U16x8
{
    #static if BIT_COUNT == 4
    {
        let nibble = Math.Simd.splat(15_u8)
        let pairs  = cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u32}(source, offset)))
        let upper  = cast #bit(Math.Simd.U8x16, (cast #bit(Math.Simd.U16x8, pairs) >> 4)) & nibble
        return Math.Simd.widenLow(Math.Simd.interleaveLow(upper, pairs & nibble))
    }
    else
    {
        let bytes = cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u64}(source, offset)))
        return Math.Simd.widenLow(bytes)
    }
}

func decodeIndexedDib!{BIT_COUNT: u16, CHECK_INDEX: bool}(result: *Image, palette: [..] const u32, xorData, andData: [..] const u8, xorStride, andStride: u64, hasAndMask: bool, paletteCount: u32) fail
{
    let colors     = Math.Simd.splat(DibColors)
    let alpha      = Math.Simd.splat(DibAlpha)
    let zero       = Math.Simd.splat(0_u32)
    let words      = palette
    let first      = Math.Simd.splat(BIT_COUNT == 1 ? words[0] & DibColors : 0_u32)
    let difference = Math.Simd.splat(BIT_COUNT == 1 ? (words[0] ^ words[1]) & DibColors : 0_u32)
    let limit      = Math.Simd.splat(CHECK_INDEX ? cast(u16, paletteCount) : 0_u16)
    let width      = result.width
    let output     = result.pixels.toSlice()
    for y in result.height
    {
        let source = xorData[cast(u64, y) * xorStride to]
        let mask   = hasAndMask ? andData[cast(u64, y) * andStride to] : andData
        let target = output[cast(u64, y) * cast(u64, width) * 4 until cast(u64, y + 1) * cast(u64, width) * 4]
        var x      = 0
        while width - x >= 8
        {
            let bits       = Math.Simd.splat(hasAndMask ? cast(u32, mask[x / 8]) : 0_u32)
            let firstAlpha = ((bits & AndFirst) == zero) & alpha
            let lastAlpha  = ((bits & AndLast) == zero) & alpha
            #static if BIT_COUNT == 1
            {
                let indexes     = Math.Simd.splat(cast(u32, source[x / 8]))
                let firstColors = first ^ (difference & ((indexes & AndFirst) != zero))
                let lastColors  = first ^ (difference & ((indexes & AndLast) != zero))
                Slice.storeAt(target, x * 4, firstColors | firstAlpha)
                Slice.storeAt(target, x * 4 + 16, lastColors | lastAlpha)
            }
            else
            {
                let indexes = loadDibIndices!{BIT_COUNT}(source, x * BIT_COUNT / 8)
                #static if CHECK_INDEX
                {
                    if Math.Simd.anyTrue(indexes >= limit)
                    {
                        fail InvalidFormatError{"invalid palette index"}
                    }
                }

                let firstColors = Slice.gather(words, Math.Simd.widenLow(indexes)) & colors
                let lastColors  = Slice.gather(words, Math.Simd.widenHigh(indexes)) & colors
                Slice.storeAt(target, x * 4, firstColors | firstAlpha)
                Slice.storeAt(target, x * 4 + 16, lastColors | lastAlpha)
            }

            x += 8
        }

        for i in x until width
        {
            let index = PackedPixel.indexAt(source, BIT_COUNT, i)
            if CHECK_INDEX and index >= paletteCount
            {
                fail InvalidFormatError{"invalid palette index"}
            }

            Slice.storeAt(target, i * 4, (words[index] & DibColors) | (hasAndMask and maskBit(mask, i) ? 0_u32 : DibAlpha))
        }
    }
}

// Decode the embedded BITMAPINFOHEADER icon image into a BGRA8 result.
func decodeDib(result: *Image, dib: DibHeader, src: [..] const u8) fail
{
    if dib.bitCount != 1 and
       dib.bitCount != 4 and
       dib.bitCount != 8 and
       dib.bitCount != 24 and
       dib.bitCount != 32
    {
        fail UnsupportedFormatError{"unsupported icon bit count"}
    }

    if dib.compression != 0
    {
        fail UnsupportedFormatError{"unsupported icon compression"}
    }

    let width  = result.width
    let height = result.height

    // Palette (for indexed images): one BGRA quad per entry
    var paletteCount = dib.clrUsed
    if not paletteCount and dib.bitCount <= 8
    {
        paletteCount = 1_u32 << cast(u32, dib.bitCount)
    }

    let paletteBytes = cast(u64, paletteCount) * 4
    try checkBytes(src, paletteBytes)

    let xorStride = rowStride32(cast(u64, width) * dib.bitCount)
    let andStride = rowStride32(cast(u64, width))
    let xorData   = src[paletteBytes to]
    try checkBytes(xorData, xorStride * cast(u64, height))
    let andData = xorData[xorStride * cast(u64, height) to]

    // The AND mask is optional for 32-bit images that carry their own alpha
    let hasAndMask = andStride * cast(u64, height) <= andData.count

    if dib.bitCount == 32
    {
        // A nonzero alpha byte means native alpha. The older all-zero
        // layout takes its transparency from the AND mask.
        if not hasAndMask or PackedPixel.hasPacked32Alpha(xorData[0 until cast(u64, width) * cast(u64, height) * 4])
        {
            Slice.copy(result.pixels.toSlice(), xorData[0 until result.pixels.count])
        }
        else
        {
            decodeTrueColorDib!{32, true}(result, xorData, andData, xorStride, andStride)
        }

        return
    }

    if dib.bitCount == 24
    {
        if hasAndMask
        {
            decodeTrueColorDib!{24, true}(result, xorData, andData, xorStride, andStride)
        }
        else
        {
            decodeTrueColorDib!{24, false}(result, xorData, andData, xorStride, andStride)
        }

        return
    }

    // At most 256 entries can be named, whatever the file declares.
    var colors: [256] u32
    let known = Math.min(paletteCount, 256_u32)
    Slice.copy(Slice.asMutableBytes(colors)[0 until known * 4], src[0 until known * 4])
    let palette = colors[0 to]
    if width >= 8
    {
        let fullPalette = paletteCount >= 1_u32 << dib.bitCount
        switch dib.bitCount
        {
        case 1:
            if fullPalette
            {
                try decodeIndexedDib!{1, false}(result, palette, xorData, andData, xorStride, andStride, hasAndMask, paletteCount)
                return
            }

        case 4:
            if fullPalette
            {
                try decodeIndexedDib!{4, false}(result, palette, xorData, andData, xorStride, andStride, hasAndMask, paletteCount)
            }
            else
            {
                try decodeIndexedDib!{4, true}(result, palette, xorData, andData, xorStride, andStride, hasAndMask, paletteCount)
            }

            return

        case 8:
            if fullPalette
            {
                try decodeIndexedDib!{8, false}(result, palette, xorData, andData, xorStride, andStride, hasAndMask, paletteCount)
            }
            else
            {
                try decodeIndexedDib!{8, true}(result, palette, xorData, andData, xorStride, andStride, hasAndMask, paletteCount)
            }

            return
        }
    }

    let output = result.pixels.toSlice()
    for y in height
    {
        let xorRow = xorData[xorStride * cast(u64, y) to]
        let andRow = hasAndMask ? andData[andStride * cast(u64, y) to] : andData
        let target = output[cast(u64, y) * cast(u64, width) * 4 until cast(u64, y + 1) * cast(u64, width) * 4]
        for x in width
        {
            let index = PackedPixel.indexAt(xorRow, dib.bitCount, x)
            if index >= paletteCount
            {
                fail InvalidFormatError{"invalid palette index"}
            }

            Slice.storeAt(target, x * 4, (palette[index] & DibColors) | (hasAndMask and maskBit(andRow, x) ? 0_u32 : DibAlpha))
        }
    }
}

func directoryEntry(buffer: [..] const u8, index: u64)->IconDirEntry => Slice.loadAt!{IconDirEntry}(buffer, #sizeof(IconDir) + index * #sizeof(IconDirEntry))

// Checks the directory of the file and returns how many entries it has.
func readDirectory(buffer: [..] const u8)->u32 fail
{
    if buffer.count < #sizeof(IconDir)
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    let dir = Slice.loadAt!{IconDir}(buffer)
    if dir.type != 1 and dir.type != 2
    {
        fail InvalidFormatError{"not an icon"}
    }

    if dir.count == 0
    {
        fail InvalidFormatError{"empty icon"}
    }

    try checkBytes(buffer, cast(u64, #sizeof(IconDir)) + cast(u64, dir.count) * #sizeof(IconDirEntry))
    return dir.count
}

func representativeIndex(buffer: [..] const u8, count: u32)->u32
{
    // The largest area wins, with bit depth breaking ties.
    var bestIndex: u32
    var bestScore: u64
    for i in count
    {
        let entry = directoryEntry(buffer, i)
        let area  = cast(u64, dimFromByte(entry.width)) * cast(u64, dimFromByte(entry.height))
        let score = (area << 16) + entry.bitCount
        if score > bestScore
        {
            bestScore = score
            bestIndex = i
        }
    }

    return bestIndex
}

func checkPngEntryGeometry(entry: IconDirEntry, image: [..] const u8) fail
{
    // PNG validates the full IHDR and its checksum before decoding. Check the
    // directory geometry as soon as its fixed-size PNG header is available.
    if image.count < 33
    {
        return
    }

    if Math.readBigEndian!{u32}(image, 8) != 13 or Math.readBigEndian!{u32}(image, 12) != 0x49484452
    {
        return
    }

    let width  = Math.readBigEndian!{u32}(image, 16)
    let height = Math.readBigEndian!{u32}(image, 20)
    if width != cast(u32, dimFromByte(entry.width)) or height != cast(u32, dimFromByte(entry.height))
    {
        fail InvalidFormatError{"icon entry dimensions do not match its directory"}
    }
}

func decodeEntry(buffer: [..] const u8, options: DecodeOptions, entry: IconDirEntry)->Image fail
    where waits
{
    if cast(u64, entry.imageOffset) + entry.bytesInRes > buffer.count
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    let data = buffer[entry.imageOffset until cast(u64, entry.imageOffset) + entry.bytesInRes]

    // PNG-compressed entry: delegate to the PNG decoder
    if isPngSignature(data)
    {
        if options.decodePixels
        {
            try checkPngEntryGeometry(entry, data)
        }

        var pngDec: Png.Decoder
        let itf    = Swag.makeInterface(ref pngDec, #typeof(Png.Decoder), IImageDecoder)
        var result = #move try itf.decode(data, options)
        try checkEntryDimensions(entry, result.width, result.height)
        return #move result
    }

    // BMP/DIB-encoded entry
    if data.count < #sizeof(DibHeader)
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    let dib = Slice.loadAt!{DibHeader}(data, 0)
    if dib.size < #sizeof(DibHeader)
    {
        fail UnsupportedFormatError{"unsupported icon header"}
    }

    if dib.planes != 1
    {
        fail UnsupportedFormatError{"icon DIB must have one color plane"}
    }

    if dib.width <= 0 or dib.height <= 0 or (dib.height & 1)
    {
        fail InvalidFormatError{"invalid dimensions"}
    }

    try checkEntryDimensions(entry, dib.width, dib.height / 2)

    var result: #returntype
    result.init(dib.width, dib.height / 2, PixelFormat.BGRA8)
    try options.checkImage(result.width, result.height, result.pixelFormat)

    if not options.decodePixels
    {
        return result
    }

    result.allocPixels()
    if dib.size > data.count
    {
        fail InvalidFormatError{"icon DIB header is truncated"}
    }

    try decodeDib(ref result, dib, data[dib.size to])
    return result
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"ICO - Windows Icon and Cursor", ".ico;.cur"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
        where waits
    {
        let count = try readDirectory(buffer)
        return try decodeEntry(buffer, options, directoryEntry(buffer, representativeIndex(buffer, count)))
    }
}

func describeEntry(buffer: [..] const u8, options: DecodeOptions, entry: IconDirEntry)->ImageFrameInfo fail
    where waits
{
    let probe = try decodeEntry(buffer, options, entry)
    return {kind: ImageFrameKind.Variant, width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat}
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
        where waits
    {
        let count        = try readDirectory(buffer)
        let selected     = representativeIndex(buffer, count)
        var probeOptions = options
        probeOptions.decodePixels   = false
        probeOptions.decodeMetadata = false
        let representative = try describeEntry(buffer, probeOptions, directoryEntry(buffer, selected))
        try options.checkFrameCount(count)

        var result: #returntype
        result.representativeIndex = selected
        result.frames.reserve(count)
        for i in count
        {
            if i == selected
            {
                result.frames.add(representative)
            }
            else
            {
                result.frames.add(try describeEntry(buffer, probeOptions, directoryEntry(buffer, i)))
            }
        }

        .bytes      = buffer
        .entryCount = count
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where waits
    {
        if index >= .entryCount
        {
            fail InvalidFormatError{"icon entry index is out of range"}
        }

        let buffer = unwrap .bytes
        return try decodeEntry(buffer, options, directoryEntry(buffer, index))
    }
}
