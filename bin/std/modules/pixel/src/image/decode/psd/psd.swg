//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK and CIE L*a*b* color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//! Not supported: Multichannel color, layer masks, layer effects, blend modes, and embedded CMYK profiles.
//! Role: This file reads the document header, the merged composite, and the indexed images.
//
#global namespace Psd

using Core, Core.Errors, Core.Math

const HeaderSize = 26_u64

// Fixed fields of a document.
struct Header
{
    big:      bool     // PSB documents widen sizes and packed row lengths.
    channels: u16
    width:    s32
    height:   s32
    layout:   ColorLayout
    format:   PixelFormat     // Pixels of the merged composite.
}

internal struct Decoder
{
    bytes:       maybe [..] const u8
    header:      Header
    layers:      Array!{Layer}
    imageLayers: Array!{u32}
}

#[Swag.Inline]
func readU16(source: [*] const u8)->u16 => (cast(u16, source[0]) << 8) | source[1]

#[Swag.Inline]
func readU32(source: [*] const u8)->u32
{
    return (cast(u32, source[0]) << 24) |
           (cast(u32, source[1]) << 16) |
           (cast(u32, source[2]) << 8) |
           cast(u32, source[3])
}

#[Swag.Inline]
func readU64(source: [*] const u8)->u64 => (cast(u64, readU32(source)) << 32) | readU32(source + 4)

// Returns the content of a section with a 32-bit size and moves `offset` after it.
func readSection(buffer: [..] const u8, offset: *u64)->[..] const u8 fail
{
    if deref offset > buffer.count or buffer.count - deref offset < 4
    {
        fail InvalidFormatError{"PSD section length is truncated"}
    }

    let size  = cast(u64, readU32(buffer.buffer + deref offset))
    let start = deref offset + 4
    if size > buffer.count - start
    {
        fail InvalidFormatError{"PSD section exceeds the file"}
    }

    deref offset = start + size
    return buffer[start until start + size]
}

func skipSection(buffer: [..] const u8, offset: *u64) fail
{
    discard try readSection(buffer, offset)
}

// Inflates `rows` consecutive rows and undoes their prediction.
func inflatePlanes(source: [..] const u8, rowBytes, rows: u64, depth, compression: u16)->Array!{u8} fail
{
    var zlib:   Compress.ZLib
    var result: #returntype = try zlib.decompress(source, rowBytes * rows)
    if result.count != rowBytes * rows
    {
        fail InvalidFormatError{"PSD ZIP channel has an invalid decoded size"}
    }

    if compression == CompressionPredictedZip
    {
        try restorePredictedRows(result.storage(), rowBytes, rows, depth)
    }

    return result
}

// The saved RGB composite has white mixed into its partially covered pixels.
// Recover straight RGB before the viewer applies the actual background.
private func removeWhiteMatte(image: *Image)
{
    let pixels = image.pixels.storage()
    for index in image.byteCount / 4
    {
        let pixel = pixels + index * 4
        let alpha = cast(s32, pixel[3])
        if alpha == 0 or alpha == 255
        {
            continue
        }

        let white = 255 - alpha
        for channel in 3
        {
            let withoutWhite = Math.max(0, cast(s32, pixel[channel]) - white)
            pixel[channel] = cast(u8, (withoutWhite * 255 + alpha / 2) / alpha)
        }
    }
}

impl Header
{
    func parse(buffer: [..] const u8)->Header fail
    {
        if buffer.count < HeaderSize
        {
            fail InvalidFormatError{"PSD header is truncated"}
        }

        let source = buffer.buffer
        if source[0] != '8' or source[1] != 'B' or source[2] != 'P' or source[3] != 'S'
        {
            fail InvalidFormatError{"PSD signature is invalid"}
        }

        let version = readU16(source + 4)
        if version != 1 and version != 2
        {
            fail UnsupportedFormatError{"PSD version is not supported"}
        }

        for i in 6 where source[6 + i]
        {
            fail InvalidFormatError{"PSD reserved header bytes must be zero"}
        }

        let channels = readU16(source + 12)
        let height   = readU32(source + 14)
        let width    = readU32(source + 18)
        if width == 0 or
           height == 0 or
           width > cast(u32, Swag.S32.Max) or
           height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"PSD dimensions exceed the image limits"}
        }

        var result: #returntype
        result.big          = version == 2
        result.channels     = channels
        result.width        = cast(s32, width)
        result.height       = cast(s32, height)
        result.layout.depth = readU16(source + 22)
        result.layout.mode  = readU16(source + 24)
        let colors = result.layout.colors()
        result.format = try result.layout.pixelFormat(channels > colors and result.layout.acceptsAlpha())
        if channels < colors
        {
            fail InvalidFormatError{"PSD color mode needs more channels"}
        }

        return result
    }

    // Returns the width of a size that large documents extend.
    mtd const sizeBytes()->u64 => .big ? 8_u64 : 4_u64

    mtd const readSize(source: [*] const u8)->u64 => .big ? readU64(source) : readU32(source)

    // Returns the layer and mask information, and moves `offset` after it.
    mtd const readLayerSection(buffer: [..] const u8, offset: *u64)->[..] const u8 fail
    {
        if not .big
        {
            return try readSection(buffer, offset)
        }

        if buffer.count - deref offset < 8
        {
            fail InvalidFormatError{"PSD section length is truncated"}
        }

        let start = deref offset + 8
        let size  = readU64(buffer.buffer + deref offset)
        if size > buffer.count - start
        {
            fail InvalidFormatError{"PSD section exceeds the file"}
        }

        deref offset = start + size
        return buffer[start until start + size]
    }

    // A negative layer count identifies the first extra composite plane as merged transparency.
    mtd const hasMergedTransparency(layerSection: [..] const u8)->bool
    {
        let start = .sizeBytes()
        if layerSection.count < start + 2
        {
            return false
        }

        let layerInfoSize = .readSize(layerSection.buffer)
        return layerInfoSize >= 2 and
               layerInfoSize <= layerSection.count - start and
               cast #bit(s16, readU16(layerSection.buffer + start)) < 0
    }
}

// Opens the visible planes of a composite and checks the data of every plane.
private func openComposite(header: Header, source: [..] const u8, compression: u16, unpacked: *Array!{u8})->[MaxPlanes] Plane fail
{
    let layout   = ref header.layout
    let rowBytes = layout.rowBytes(cast(u64, header.width))
    let height   = cast(u64, header.height)
    let rows     = height * header.channels
    let visible  = layout.colors() + cast(u32, header.format.hasAlpha())
    if rowBytes > Swag.U32.Max or rows > Swag.U64.Max / rowBytes
    {
        fail UnsupportedFormatError{"PSD composite is too large"}
    }

    var result: #returntype
    switch compression
    {
    case CompressionPackBits:
        var all: Plane
        try all.openPacked(source, rows, header.big)
        let tableRow = height * all.lengthSize
        for channel in cast(u64, header.channels)
        {
            var plane = all
            plane.lengths = all.lengths[channel * tableRow until (channel + 1) * tableRow]
            var size = 0_u64
            for y in height
            {
                size += plane.packedSize(y)
            }

            if size > all.packed.count
            {
                fail InvalidFormatError{"PSD PackBits row is truncated"}
            }

            plane.packed = all.packed[0 until size]
            all.packed   = all.packed[size to]
            if channel < visible
            {
                result[channel] = plane
                continue
            }

            // The output does not store this channel, but damaged data still fails.
            var scratch: Array!{u8}
            scratch.reserve(rowBytes)
            for y in height
            {
                discard try plane.readRow(y, scratch.storage(), rowBytes)
            }
        }

        return result

    case CompressionRaw:
        if rows * rowBytes > source.count
        {
            fail InvalidFormatError{"PSD raw composite is truncated"}
        }

    case CompressionZip, CompressionPredictedZip:
        deref unpacked = try inflatePlanes(source, rowBytes, rows, layout.depth, compression)

    default:
        fail UnsupportedFormatError{"PSD composite compression is not supported"}
    }

    let data = compression == CompressionRaw ? source.buffer : unpacked.storage()
    for channel in visible
    {
        result[channel].stored = data + channel * height * rowBytes
        result[channel].stride = rowBytes
    }

    return result
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PSD - Adobe Photoshop Document", ".psd;.psb"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var header = try Header.parse(buffer)
        if cast(u32, header.width) > cast(u32, Swag.S32.Max) / (header.format.bitsPerPixel() / 8)
        {
            fail UnsupportedFormatError{"PSD image row exceeds the image limits"}
        }

        try options.checkImage(header.width, header.height, header.format)

        var result: #returntype
        result.init(header.width, header.height, header.format)
        if not options.decodePixels
        {
            return result
        }

        var offset = HeaderSize
        header.layout.palette = try readSection(buffer, ref offset)
        if header.layout.mode == ModeIndexed and header.layout.palette.count < PaletteSize
        {
            fail InvalidFormatError{"PSD palette is truncated"}
        }

        try skipSection(buffer, ref offset)     // Image resources.
        let layerSection = try header.readLayerSection(buffer, ref offset)
        if buffer.count - offset < 2
        {
            fail InvalidFormatError{"PSD composite compression is missing"}
        }

        let compression = readU16(buffer.buffer + offset)
        var unpacked: Array!{u8}
        var planes      = try openComposite(header, buffer[offset + 2 to], compression, ref unpacked)
        result.allocPixels()
        try header.layout.storeRows(ref result, planes)
        if header.layout.mode == ModeRgb and
           header.format == .RGBA8 and
           header.hasMergedTransparency(layerSection)
        {
            removeWhiteMatte(ref result)
        }

        return result
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        .bytes = buffer
        .layers.clear()
        .imageLayers.clear()
        var probeOptions = options
        probeOptions.decodePixels = false
        let single: IImageDecoder = me
        let probe = try single.decode(buffer, probeOptions)
        .header = try Header.parse(buffer)
        var result: #returntype
        result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat, name: String.from("Composite")})

        var offset = HeaderSize
        try skipSection(buffer, ref offset)
        try skipSection(buffer, ref offset)
        let section = try .header.readLayerSection(buffer, ref offset)
        if not section.count
        {
            return result
        }

        try .indexDocument(section, options)
        for index in .layers.count
        {
            let layer = ref .layers[index]
            if layer.info.width and layer.info.height
            {
                result.frames.add(layer.info)
                .imageLayers.add(cast(u32, index))
            }
        }

        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if not index
        {
            let single: IImageDecoder = me
            return try single.decode(unwrap .bytes, options)
        }

        if index > .imageLayers.count
        {
            fail InvalidFormatError{"PSD layer index is out of range"}
        }

        return try .layers[.imageLayers[index - 1]].decode(.header, options)
    }
}
