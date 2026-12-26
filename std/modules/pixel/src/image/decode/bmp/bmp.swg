//! Format: Windows Bitmap (BMP/DIB) decoder component.
//! Supported: Windows and OS/2 headers; 1-, 4-, 8-, 16-, 24-, and 32-bit pixels; palettes, RGB, bitfields, RLE4, RLE8, and either row direction.
//! Not supported: JPEG/PNG-compressed BMP payloads and other compression modes.
//! Role: This file owns container header parsing, validation, decoder registration, and top-level pixel dispatch.
//
#global #[Swag.StrictSafety]
#global namespace Bmp

using Core, Core.Errors

const FILL_RLE_COMMAND     = 0
const FILL_RLE_ENDOFLINE   = 0
const FILL_RLE_ENDOFBITMAP = 1
const FILL_RLE_DELTA       = 2

public const BI_RGB       = 0     // Uncompressed RGB bitmap data.
public const BI_RLE8      = 1     // Run-length encoded 8-bit indexed data.
public const BI_RLE4      = 2     // Run-length encoded 4-bit indexed data.
public const BI_BITFIELDS = 3     // Direct-color data described by channel masks.

const BMP_SIGNATURE = 0x4D42_u16

// The shortest OS/2 2.x header ends after the bits per pixel.
const ShortHeaderSize = 16_u32

// Represents the Windows `BITMAPINFOHEADER` binary layout.
//
// Fields retain the names and units defined by the BMP file format. The structure
// can also be used when exchanging DIB data with Windows APIs.
#[Swag.Pack(1)]
public struct Header
{
    public
    {
        biSize:          u32     // Size of this header in bytes.
        biWidth:         s32     // Bitmap width in pixels.
        biHeight:        s32     // Signed height; a negative value denotes top-down rows.
        biPlanes:        u16     // Number of color planes; valid BMP data uses `1`.
        biBitCount:      u16     // Bits stored for one pixel.
        biCompression:   u32     // Compression mode, such as `BI_RGB` or `BI_BITFIELDS`.
        biSizeImage:     u32     // Encoded pixel-data size in bytes, or zero when permitted by the format.
        biXPelsPerMeter: u32     // Preferred horizontal resolution in pixels per meter.
        biYPelsPerMeter: u32     // Preferred vertical resolution in pixels per meter.
        biClrUsed:       u32     // Number of palette entries used, or zero for the format default.
        biClrImportant:  u32     // Number of important palette entries, or zero when all are important.
    }
}

#[Swag.Pack(1)]
struct CoreHeader
{
    bcSize:     u32
    bcWidth:    u16
    bcHeight:   u16
    bcPlanes:   u16
    bcBitCount: u16
}

#[Swag.Pack(1)]
struct FileHeader
{
    bfType:      u16
    bfSize:      u32
    bfReserved1: u16
    bfReserved2: u16
    bfOffBits:   u32
}

// The fields that every version of the DIB header but the first has.
#[Swag.Pack(1)]
private struct ShortHeader
{
    biSize:     u32
    biWidth:    s32
    biHeight:   s32
    biPlanes:   u16
    biBitCount: u16
}

// The file signature also begins ordinary words. Read enough of the DIB header to recognize a
// bitmap without needing its palette or pixels.
internal func hasBitmapHeader(bytes: [..] const u8)->bool
{
    const FileHeaderSize = #sizeof(FileHeader)
    if bytes.count < FileHeaderSize + #sizeof(CoreHeader)
    {
        return false
    }

    let fileHeader = Slice.loadAt!{FileHeader}(bytes, 0)
    if fileHeader.bfType != BMP_SIGNATURE
    {
        return false
    }

    let dib  = bytes[FileHeaderSize to]
    let size = Slice.loadAt!{u32}(dib, 0)
    if size == #sizeof(CoreHeader)
    {
        let header = Slice.loadAt!{CoreHeader}(dib, 0)
        return header.bcWidth != 0 and header.bcHeight != 0 and header.bcPlanes == 1
    }

    if size < ShortHeaderSize or bytes.count < FileHeaderSize + ShortHeaderSize
    {
        return false
    }

    let header = Slice.loadAt!{ShortHeader}(dib, 0)
    return header.biWidth > 0 and header.biHeight != 0 and header.biPlanes == 1
}

struct Mask
{
    value: u32
    shift: u8
    bits:  u8
}

struct Masks
{
    r: Mask
    g: Mask
    b: Mask
    a: Mask
}

// Decodes Windows BMP/DIB images, including palettes, bitfields, and RLE data.
internal struct Decoder {}

func rowStride(width: s32, bitCount: u16)->u64
    where never writes => ((cast(u64, width) * cast(u64, bitCount) + 31) / 32) * 4

// Bytes that a packed picture needs. Some files omit the padding of their last row.
func packedBytes(width: s32, bitCount: u16, height: s32)->u64
{
    let lastRow = (cast(u64, width) * bitCount + 7) / 8
    return rowStride(width, bitCount) * (cast(u64, height) - 1) + lastRow
}

func defaultPaletteCount(bitCount: u16)->u32
{
    if bitCount <= 8
    {
        return 1_u32 << cast(u32, bitCount)
    }

    return 0
}

func readMask(mask: u32)->Mask
{
    var result: #returntype
    result.value = mask

    var cur = mask
    while cur and (cur & 1) == 0
    {
        result.shift += 1
        cur >>= 1
    }

    while cur and (cur & 1)
    {
        result.bits += 1
        cur         >>= 1
    }

    return result
}

func validMask(mask: Mask, bitCount: u16)->bool
{
    if not mask.value or not mask.bits or cast(u32, mask.shift) + mask.bits > bitCount
    {
        return false
    }

    let expected = ((1_u64 << cast(u64, mask.bits)) - 1) << cast(u64, mask.shift)
    return cast(u64, mask.value) == expected
}

func maskToByte(pixel: u32, mask: Mask)->u8
{
    if not mask.value or not mask.bits
    {
        return 0
    }

    let value = cast(u64, ((pixel & mask.value) >> cast(u32, mask.shift)))
    let max   = (1_u64 << cast(u64, mask.bits)) - 1
    return cast(u8, ((value * 255 + (max >> 1)) / max))
}

func makeDefaultMasks(bitCount: u16, compression: u32)->Masks
{
    var result: #returntype

    if bitCount == 16
    {
        result.r = readMask(0x7C00)
        result.g = readMask(0x03E0)
        result.b = readMask(0x001F)
    }
    else if bitCount == 32
    {
        result.r = readMask(0x00FF0000)
        result.g = readMask(0x0000FF00)
        result.b = readMask(0x000000FF)
        if compression == BI_RGB
        {
            result.a = readMask(0xFF000000)
        }
    }

    return result
}

struct Layout
{
    header:           Header
    height:           s32
    format:           PixelFormat
    masks:            Masks
    #[Swag.View]
    palette:          [..] const u8     // At least `paletteCount` entries.
    paletteEntrySize: u32
    paletteCount:     u32
    #[Swag.View]
    data:             [..] const u8     // The pixels, up to the end of the input.
}

// Checks that `bytes` holds at least `size` bytes.
#[Swag.Inline]
func checkBytes(bytes: [..] const u8, size: u64) fail
{
    if size > bytes.count
    {
        fail InvalidFormatError{"invalid source buffer"}
    }
}

func readLayout(buffer: [..] const u8)->Layout fail
    where result from buffer
{
    var dataof: u64
    let countof = buffer.count

    if countof < 4
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    // FileHeader
    var hasFileHeader: bool
    var bfOffBits:     u32
    if countof >= #sizeof(FileHeader)
    {
        let fh = Slice.loadAt!{FileHeader}(buffer, 0)
        if fh.bfType == BMP_SIGNATURE
        {
            hasFileHeader = true
            dataof        += #sizeof(FileHeader)
            bfOffBits     = fh.bfOffBits

            // Many OS/2 files store the size of the headers in bfSize, so nothing depends on it.
            if bfOffBits > countof
            {
                fail InvalidFormatError{"invalid source buffer"}
            }
        }
    }

    try checkBytes(buffer[dataof to], #sizeof(u32))
    let headerStart = dataof
    let size        = Slice.loadAt!{u32}(buffer, dataof)
    if size < #sizeof(CoreHeader)
    {
        fail UnsupportedFormatError{"unsupported BMP header"}
    }

    // DIB header
    var bh: Header
    var paletteEntrySize = 4_u32
    if size == #sizeof(CoreHeader)
    {
        try checkBytes(buffer[dataof to], #sizeof(CoreHeader))
        let ch = Slice.loadAt!{CoreHeader}(buffer, dataof)
        dataof += #sizeof(CoreHeader)
        paletteEntrySize = 3

        bh.biSize        = ch.bcSize
        bh.biWidth       = cast(s32, ch.bcWidth)
        bh.biHeight      = cast(s32, ch.bcHeight)
        bh.biPlanes      = ch.bcPlanes
        bh.biBitCount    = ch.bcBitCount
        bh.biCompression = BI_RGB
    }
    else
    {
        if size < ShortHeaderSize
        {
            fail UnsupportedFormatError{"unsupported BMP header"}
        }

        // An OS/2 header can end after any field, and the missing ones are zero.
        try checkBytes(buffer[dataof to], size)
        let stored = Math.min(cast(u64, size), #sizeof(Header))
        var fields: [#sizeof(Header)] u8
        Slice.copy(fields[until stored], buffer[dataof until dataof + stored])
        bh     = Slice.loadAt!{Header}(fields, 0)
        dataof = headerStart + size
    }

    if bh.biPlanes != 1
    {
        fail UnsupportedFormatError{"unsupported planes"}
    }

    if bh.biWidth <= 0 or bh.biHeight == 0 or bh.biHeight == Swag.S32.Min
    {
        fail InvalidFormatError{"invalid dimensions"}
    }

    let height = Math.abs(bh.biHeight)

    var masks = makeDefaultMasks(bh.biBitCount, bh.biCompression)
    if bh.biCompression == BI_BITFIELDS and (bh.biBitCount == 16 or bh.biBitCount == 32)
    {
        let maskPtr = headerStart + #sizeof(Header)
        if size >= 52
        {
            masks.r = readMask(Slice.loadAt!{u32}(buffer, maskPtr))
            masks.g = readMask(Slice.loadAt!{u32}(buffer, maskPtr + 4))
            masks.b = readMask(Slice.loadAt!{u32}(buffer, maskPtr + 8))
            if size >= 56
            {
                masks.a = readMask(Slice.loadAt!{u32}(buffer, maskPtr + 12))
            }
        }
        else if size == #sizeof(Header)
        {
            try checkBytes(buffer[dataof to], 12)
            masks.r = readMask(Slice.loadAt!{u32}(buffer, dataof))
            masks.g = readMask(Slice.loadAt!{u32}(buffer, dataof + 4))
            masks.b = readMask(Slice.loadAt!{u32}(buffer, dataof + 8))
            dataof  += 12
        }
        else
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        if not validMask(masks.r, bh.biBitCount) or
           not validMask(masks.g, bh.biBitCount) or
           not validMask(masks.b, bh.biBitCount) or
           (masks.a.value and not validMask(masks.a, bh.biBitCount))
        {
            fail InvalidFormatError{"invalid bit masks"}
        }

        if (masks.r.value & masks.g.value) or
           (masks.r.value & masks.b.value) or
           (masks.g.value & masks.b.value) or
           (masks.a.value & (masks.r.value | masks.g.value | masks.b.value))
        {
            fail InvalidFormatError{"overlapping bit masks"}
        }
    }

    var format: PixelFormat
    switch bh.biBitCount
    {
    case 1, 4, 8, 16, 24: format = .BGR8
    case 32: format = .BGRA8
    default: fail UnsupportedFormatError{"unsupported bit count"}
    }

    if bh.biWidth > Swag.S32.Max / (format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"BMP image row exceeds the image limits"}
    }

    if bh.biCompression == BI_RLE8 and bh.biBitCount != 8
    {
        fail UnsupportedFormatError{"unsupported compression"}
    }

    if bh.biCompression == BI_RLE4 and bh.biBitCount != 4
    {
        fail UnsupportedFormatError{"unsupported compression"}
    }

    if bh.biCompression == BI_BITFIELDS and
       bh.biBitCount != 16 and
       bh.biBitCount != 24 and
       bh.biBitCount != 32
    {
        fail UnsupportedFormatError{"unsupported compression"}
    }

    if bh.biCompression != BI_RGB and
       bh.biCompression != BI_BITFIELDS and
       bh.biCompression != BI_RLE8 and
       bh.biCompression != BI_RLE4
    {
        fail UnsupportedFormatError{"unsupported compression"}
    }

    var paletteCount = bh.biClrUsed ? bh.biClrUsed : defaultPaletteCount(bh.biBitCount)
    let palette      = dataof
    var pixelData:   u64     // Zero when the pixels follow the colors.
    if hasFileHeader and bfOffBits
    {
        let declared = cast(u64, bfOffBits)
        if declared < palette
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        // The pixels start after the colors, which can be fewer than the header declares. An offset
        // that leaves no room for the colors of an indexed picture is the offset of these colors.
        if declared != palette or bh.biBitCount > 8
        {
            pixelData    = declared
            paletteCount = cast(u32, Math.min(cast(u64, paletteCount), (declared - palette) / paletteEntrySize))
        }
    }

    try checkBytes(buffer[palette to], cast(u64, paletteCount) * paletteEntrySize)
    let pixels = pixelData ? pixelData : palette + cast(u64, paletteCount) * paletteEntrySize
    return {bh, height, format, masks, buffer[palette to], paletteEntrySize, paletteCount, buffer[pixels to]}
}

// Forgets the alpha of a 32-bit `BI_RGB` picture that never sets it.
//
// The format reserves the fourth byte. Some writers store an alpha there and the others leave it at
// zero, which must not hide the picture. Checks that the pixels lie within the input.
func dropUnusedAlpha(layout: *Layout) fail
{
    let bh = ref layout.header
    if bh.biBitCount != 32 or bh.biCompression != BI_RGB
    {
        return
    }

    let pixelCount = cast(u64, bh.biWidth) * cast(u64, layout.height)
    try checkBytes(layout.data, pixelCount * 4)
    if not PackedPixel.hasPacked32Alpha(layout.data[until pixelCount * 4])
    {
        layout.masks.a = {}
    }
}

// Decodes BMP or packed DIB bytes using the supplied input and decoded image limits.
//
// Malformed or unsupported input fails. The returned image owns its pixel data.
public func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail =>
    try Image.decodeWith!{Decoder}(bytes, options)

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"BMP - Windows Bitmap", ".bmp;.dib"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var layout  = try readLayout(buffer)
        let bh      = ref layout.header
        let topDown = bh.biHeight < 0
        var result: #returntype
        result.init(bh.biWidth, layout.height, layout.format)
        try options.checkImage(result.width, result.height, result.pixelFormat)
        if options.decodeMetadata and bh.biXPelsPerMeter and bh.biYPelsPerMeter
        {
            result.metadata.add(Metadata.meterRecord(bh.biXPelsPerMeter, bh.biYPelsPerMeter))
        }

        if not options.decodePixels
        {
            return result
        }

        try dropUnusedAlpha(ref layout)
        result.allocPixels()

        // Decode
        let dataof           = layout.data
        let palette          = layout.palette
        let paletteEntrySize = layout.paletteEntrySize
        let paletteCount     = layout.paletteCount

        if bh.biCompression == BI_RLE8
        {
            result.clear()
            try decodeRle8(ref result, dataof, palette, paletteEntrySize, paletteCount)
            if topDown
            {
                result.flip()
            }
        }
        else if bh.biCompression == BI_RLE4
        {
            result.clear()
            try decodeRle4(ref result, dataof, palette, paletteEntrySize, paletteCount)
            if topDown
            {
                result.flip()
            }
        }
        else
        {
            switch bh.biBitCount
            {
            case 1, 4, 8:
                try decodePackedPalette(ref result, dataof, palette, paletteEntrySize, paletteCount, bh.biBitCount, topDown)

            case 16:
                try decode16(ref result, dataof, layout.masks, topDown)

            case 24:
                try decodeUncompressedDirect(ref result, dataof, bh.biBitCount, topDown)

            case 32:
                if bh.biCompression == BI_BITFIELDS or not layout.masks.a.value
                {
                    try decode32(ref result, dataof, layout.masks, topDown)
                }
                else
                {
                    try decodeUncompressedDirect(ref result, dataof, bh.biBitCount, topDown)
                }
            }
        }

        return result
    }
}

internal impl IImageRegionDecoder for Decoder
{
    mtd const impl supportsRegion(buffer: [..] const u8, _: u32)->bool
    {
        var layout: Layout
        catch { layout = try readLayout(buffer) }
        {
            return false
        }

        return layout.header.biCompression == BI_RGB or layout.header.biCompression == BI_BITFIELDS
    }

    mtd const impl decodeRegion(buffer: [..] const u8, _: u32, region: ImageRegion, options: DecodeOptions)->Image fail
    {
        var layout = try readLayout(buffer)
        try dropUnusedAlpha(ref layout)
        let stride = rowStride(layout.header.biWidth, layout.header.biBitCount)
        try checkBytes(layout.data, packedBytes(layout.header.biWidth, layout.header.biBitCount, layout.height))

        let width  = region.sampleWidth()
        let height = region.sampleHeight()
        try options.checkImage(width, height, layout.format)
        var result = Image.create(width, height, layout.format)
        for y in height
        {
            let sourceY = region.sampleY(y)
            let storedY = layout.header.biHeight < 0 ? sourceY : layout.height - 1 - sourceY
            let source  = layout.data[stride * cast(u64, storedY) to]
            let target  = result.pixels.toSlice()[cast(u64, height - 1 - y) * cast(u64, result.rowStride) to]
            try decodeRegionRow(ref layout, region, source, target, width)
        }

        return result
    }
}

internal impl IImagePreviewDecoder for Decoder
{
    mtd impl decodePreview(target: *Image, buffer: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
        where ends target
    {
        if index or maximumSide <= 0
        {
            return false
        }

        let sourceSide  = Math.max(sourceWidth, sourceHeight)
        let quarterSide = (sourceSide - 1) / 4 + 1
        if quarterSide < maximumSide
        {
            return false
        }

        var decoder: Decoder
        let regionDecoder = Swag.makeInterface(ref decoder, #typeof(decoder), IImageRegionDecoder)
        if not regionDecoder.supportsRegion(buffer, index)
        {
            return false
        }

        let preview = try regionDecoder.decodeRegion(buffer, index, {0, 0, sourceWidth, sourceHeight, 4}, options)
        deref target = #move preview
        return true
    }
}
