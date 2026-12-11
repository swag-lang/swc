//! Format: Adobe Photoshop document decoder.
//! Supported: PSD version 1 composites in RGB or grayscale at 8, 16, or 32 bits, with raw
//!            or PackBits channel data and optional alpha. Restores marked 8-bit RGB composite transparency.
//!            Raster layers support 8 and 16 bits.
//! Not supported: PSB, indexed/CMYK/Lab color, floating-point layers, layer effects, spot channels, or ZIP composites.
//! Role: This file imports the flattened composite that image viewers conventionally display.
//
#global namespace Psd

using Core, Core.Errors, Core.Math

const HeaderSize = 26_u64

internal struct Decoder
{
    bytes:       maybe [..] const u8
    layers:      Array!{Layer}
    imageLayers: Array!{u32}
    depth:       u16
    colorMode:   u16
}

struct LayerChannel
{
    id:     s16
    length: u32
    bytes:  maybe [..] const u8
}

struct Layer
{
    info:     ImageFrameInfo
    channels: Array!{LayerChannel}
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

func skipSection(buffer: [..] const u8, offset: *u64) fail
{
    if deref offset + 4 > buffer.count
    {
        fail InvalidFormatError{"PSD section length is truncated"}
    }

    let size = cast(u64, readU32(buffer.buffer + deref offset))
    deref offset += 4
    if size > buffer.count - deref offset
    {
        fail InvalidFormatError{"PSD section exceeds the file"}
    }

    deref offset += size
}

// A negative layer count identifies the first extra composite plane as merged transparency.
private func hasMergedTransparency(layerMaskSection: [..] const u8)->bool
{
    if layerMaskSection.count < 6
    {
        return false
    }

    let layerInfoSize = readU32(layerMaskSection.buffer)
    return layerInfoSize >= 2 and
           layerInfoSize <= layerMaskSection.count - 4 and
           cast #bit(s16, readU16(layerMaskSection.buffer + 4)) < 0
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

func storeChannel(image: *Image, channel: u16, sourceY: s32, source: [*] const u8, depth: u16)
{
    let targetY = image.height - sourceY - 1
    let row     = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride)
    let stride  = image.bytesPerPixel
    if depth == 8
    {
        var target = row + channel
        for x in image.width
        {
            target[0] = source[x]
            target    += stride
        }
    }
    else
    {
        let samples = cast([*] const u16, source)
        var target  = row + cast(u64, channel) * 2
        for x in image.width
        {
            cast([*] u16, target)[0] = Math.byteSwap(samples[x])
            target += stride
        }
    }
}

#[Swag.Inline]
func loadBigEndianWords(source: [*] const u8)->Simd.U16x8
{
    let samples = Simd.load(cast([*] const u16, source))
    return (samples >> 8) | (samples << 8)
}

func copyBigEndianWords(target: [*] u8, source: [*] const u8, count: u64)
{
    let words = cast([*] u16, target)
    var x: u64
    while count - x >= 8
    {
        Simd.store(words + x, loadBigEndianWords(source + x * 2))
        x += 8
    }

    while x < count
    {
        words[x] = readU16(source + x * 2)
        x        += 1
    }
}

private func storeWordRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    var target = cast([*] u16, destination)
    var x: u64
    while width - x >= 8
    {
        let offset = x * 2
        let a      = loadBigEndianWords(first + offset)
        let b      = loadBigEndianWords(second + offset)
        #static if CHANNELS == 2
        {
            Simd.store(target, Simd.interleaveLow(a, b))
            Simd.store(target + 8, Simd.interleaveHigh(a, b))
        }
        else
        {
            let p0  = cast #bit(Simd.U8x16, a)
            let p1  = cast #bit(Simd.U8x16, b)
            let p2  = cast #bit(Simd.U8x16, loadBigEndianWords(third + offset))
            let dst = cast([*] u8, target)
            #static if CHANNELS == 3
            {
                PackedPixel.storeTriplets!{2}(dst, p0, p1, p2)
            }
            else
            {
                let p3 = cast #bit(Simd.U8x16, loadBigEndianWords(fourth + offset))
                PackedPixel.storeQuads!{Simd.U16x8, Simd.U32x4}(dst, p0, p1, p2, p3)
            }
        }

        target += 8 * CHANNELS
        x      += 8
    }

    for sample in x until width
    {
        let offset = sample * 2
        target[0] = readU16(first + offset)
        target[1] = readU16(second + offset)
        #static if CHANNELS >= 3
        {
            target[2] = readU16(third + offset)
        }

        #static if CHANNELS == 4
        {
            target[3] = readU16(fourth + offset)
        }

        target += CHANNELS
    }
}

private func storeByteRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    var x: u64
    while width - x >= 16
    {
        let a      = Simd.load(first + x)
        let b      = Simd.load(second + x)
        let target = destination + x * CHANNELS
        #static if CHANNELS == 2
        {
            Simd.store(target, Simd.interleaveLow(a, b))
            Simd.store(target + 16, Simd.interleaveHigh(a, b))
        }
        else if CHANNELS == 3
        {
            PackedPixel.storeTriplets16(target, a, b, Simd.load(third + x))
        }
        else
        {
            PackedPixel.storeQuads16(target, a, b, Simd.load(third + x), Simd.load(fourth + x))
        }

        x += 16
    }

    for i in x until width
    {
        let target = destination + i * CHANNELS
        target[0] = first[i]
        target[1] = second[i]
        #static if CHANNELS >= 3
        {
            target[2] = third[i]
        }

        #static if CHANNELS == 4
        {
            target[3] = fourth[i]
        }
    }
}

// A 32-bit PSD channel stores IEEE float words in big-endian order.
private func storeFloatRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    let target = cast([*] u32, destination)
    for x in width
    {
        let source = x * 4
        let pixel  = target + x * CHANNELS
        pixel[0] = readU32(first + source)
        #static if CHANNELS >= 2
        {
            pixel[1] = readU32(second + source)
        }

        #static if CHANNELS >= 3
        {
            pixel[2] = readU32(third + source)
        }

        #static if CHANNELS == 4
        {
            pixel[3] = readU32(fourth + source)
        }
    }
}

private func storePlanarRow(image: *Image, y: s32, first, second, third, fourth: [*] const u8)
{
    let target = image.pixels.storage() + cast(u64, (image.height - y - 1)) * cast(u64, image.rowStride)
    let width  = cast(u64, image.width)
    switch image.pixelFormat
    {
    case .Gray8:        Memory.copy(target, first, width)
    case .Gray16:       copyBigEndianWords(target, first, width)
    case .GrayF32:      storeFloatRow!{1}(target, first, second, third, fourth, width)
    case .GrayAlpha8:   storeByteRow!{2}(target, first, second, third, fourth, width)
    case .GrayAlpha16:  storeWordRow!{2}(target, first, second, third, fourth, width)
    case .GrayAlphaF32: storeFloatRow!{2}(target, first, second, third, fourth, width)
    case .RGB8:         storeByteRow!{3}(target, first, second, third, fourth, width)
    case .RGB16:        storeWordRow!{3}(target, first, second, third, fourth, width)
    case .RGBF32:       storeFloatRow!{3}(target, first, second, third, fourth, width)
    case .RGBA8:        storeByteRow!{4}(target, first, second, third, fourth, width)
    case .RGBA16:       storeWordRow!{4}(target, first, second, third, fourth, width)
    case .RGBAF32:      storeFloatRow!{4}(target, first, second, third, fourth, width)
    default:            unreachable
    }
}

private func storeCompositeRow(image: *Image, y: s32, source: [*] const u8, planeBytes: u64)
{
    storePlanarRow(image, y, source, source + planeBytes, source + planeBytes * 2, source + planeBytes * 3)
}

func storeRawComposite(image: *Image, source: [*] const u8, rowBytes: u64)
{
    let planeBytes = rowBytes * cast(u64, image.height)
    for y in image.height
    {
        storeCompositeRow(image, y, source + cast(u64, y) * rowBytes, planeBytes)
    }
}

private func decodePackedComposite(image: *Image, buffer: [..] const u8, rowLengths: [*] const u8, offset, rowBytes: u64, channels: u16) fail
{
    let visible = cast(u64, image.pixelFormat.channels())
    let height  = cast(u64, image.height)

    // Index the planar data once, then reconstruct one row across the visible channels.
    var cursors: [4] u64
    var end = offset
    for channel in visible
    {
        cursors[channel] = end
        for y in height
        {
            let size = cast(u64, readU16(rowLengths + (channel * height + y) * 2))
            if size > buffer.count - end
            {
                fail InvalidFormatError{"PSD PackBits row is truncated"}
            }

            end += size
        }
    }

    var planes: Array!{u8}
    planes.reserve(rowBytes * visible)
    let rows = planes.storage()
    for y in height
    {
        for channel in visible
        {
            let size = cast(u64, readU16(rowLengths + (channel * height + y) * 2))
            let at   = cursors[channel]
            try PackedPixel.decodePackBits!{false}(rows + rowBytes * channel, rowBytes, Swag.makeSlice(buffer.buffer + at, size))
            cursors[channel] += size
        }

        storeCompositeRow(image, cast(s32, y), rows, rowBytes)
    }

    // Validate the remaining channel data even though the output does not store those channels.
    for channel in visible until channels
    {
        for y in height
        {
            let size = cast(u64, readU16(rowLengths + (channel * height + y) * 2))
            if size > buffer.count - end
            {
                fail InvalidFormatError{"PSD PackBits row is truncated"}
            }

            try PackedPixel.decodePackBits!{false}(rows, rowBytes, Swag.makeSlice(buffer.buffer + end, size))
            end += size
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PSD - Adobe Photoshop Document", ".psd"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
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

        if readU16(source + 4) != 1
        {
            fail UnsupportedFormatError{"only PSD version 1 files are supported"}
        }

        for i in 6 where source[6 + i]
        {
            fail InvalidFormatError{"PSD reserved header bytes must be zero"}
        }

        let channels  = readU16(source + 12)
        let height    = readU32(source + 14)
        let width     = readU32(source + 18)
        let depth     = readU16(source + 22)
        let colorMode = readU16(source + 24)
        if width == 0 or
           height == 0 or
           width > cast(u32, Swag.S32.Max) or
           height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"PSD dimensions exceed the image limits"}
        }

        if depth != 8 and depth != 16 and depth != 32
        {
            fail UnsupportedFormatError{"PSD composite depth must be 8, 16, or 32 bits"}
        }

        var format: PixelFormat
        switch colorMode
        {
        case 1:
            if channels < 1
            {
                fail InvalidFormatError{"grayscale PSD data has no channel"}
            }

            if depth == 8
            {
                format = channels >= 2 ? .GrayAlpha8 : .Gray8
            }
            else if depth == 16
            {
                format = channels >= 2 ? .GrayAlpha16 : .Gray16
            }
            else
            {
                format = channels >= 2 ? .GrayAlphaF32 : .GrayF32
            }

        case 3:
            if channels < 3
            {
                fail InvalidFormatError{"RGB PSD data has fewer than three channels"}
            }

            if depth == 8
            {
                format = channels >= 4 ? .RGBA8 : .RGB8
            }
            else if depth == 16
            {
                format = channels >= 4 ? .RGBA16 : .RGB16
            }
            else
            {
                format = channels >= 4 ? .RGBAF32 : .RGBF32
            }

        default:
            fail UnsupportedFormatError{"PSD color mode is not RGB or grayscale"}
        }

        let bytesPerPixel = format.bitsPerPixel() / 8
        if width > cast(u32, Swag.S32.Max) / bytesPerPixel
        {
            fail UnsupportedFormatError{"PSD image row exceeds the image limits"}
        }

        try options.checkImage(cast(s32, width), cast(s32, height), format)

        var result: #returntype
        result.init(cast(s32, width), cast(s32, height), format)
        if not options.decodePixels
        {
            return result
        }

        var offset = HeaderSize
        try skipSection(buffer, ref offset)     // Color-mode data.
        try skipSection(buffer, ref offset)     // Image resources.
        let layerSectionStart = offset + 4
        try skipSection(buffer, ref offset)     // Layer and mask information.
        let removeMatte = format == .RGBA8 and hasMergedTransparency(buffer[layerSectionStart until offset])
        if offset + 2 > buffer.count
        {
            fail InvalidFormatError{"PSD composite compression is missing"}
        }

        let compression = readU16(source + offset)
        offset += 2
        if compression > 1
        {
            fail UnsupportedFormatError{"PSD composite compression must be raw or PackBits"}
        }

        let rowBytes = cast(u64, width) * (depth / 8)
        if rowBytes > Swag.U32.Max or cast(u64, channels) * height > Swag.U64.Max / rowBytes
        {
            fail UnsupportedFormatError{"PSD composite is too large"}
        }

        let rowCount = cast(u64, channels) * height
        if compression == 0
        {
            if rowCount * rowBytes > buffer.count - offset
            {
                fail InvalidFormatError{"PSD raw composite is truncated"}
            }

            result.allocPixels()
            storeRawComposite(ref result, source + offset, rowBytes)
        }
        else
        {
            if rowCount > (buffer.count - offset) / 2
            {
                fail InvalidFormatError{"PSD PackBits row table is truncated"}
            }

            let rowLengths = source + offset
            offset += rowCount * 2
            result.allocPixels()
            try decodePackedComposite(ref result, buffer, rowLengths, offset, rowBytes, channels)
        }

        if removeMatte
        {
            removeWhiteMatte(ref result)
        }

        return result
    }
}

impl Decoder
{
    mtd indexLayers(buffer: [..] const u8, options: DecodeOptions) fail
    {
        .layers.clear()
        if buffer.count < 2
        {
            fail InvalidFormatError{"PSD layer count is truncated"}
        }

        let signedCount = cast(s32, cast #bit(s16, readU16(buffer.buffer)))
        let count       = cast(u32, Math.abs(signedCount))
        try options.checkFrameCount(cast(u64, count) + 1)
        var offset = 2_u64
        for index in count
        {
            if buffer.count - offset < 18
            {
                fail InvalidFormatError{"PSD layer record is truncated"}
            }

            let top      = cast #bit(s32, readU32(buffer.buffer + offset))
            let left     = cast #bit(s32, readU32(buffer.buffer + offset + 4))
            let bottom   = cast #bit(s32, readU32(buffer.buffer + offset + 8))
            let right    = cast #bit(s32, readU32(buffer.buffer + offset + 12))
            let channels = readU16(buffer.buffer + offset + 16)
            offset += 18
            let width  = cast(s64, right) - left
            let height = cast(s64, bottom) - top
            if width < 0 or height < 0 or width > Swag.S32.Max or height > Swag.S32.Max
            {
                fail InvalidFormatError{"PSD layer dimensions are invalid"}
            }

            if cast(u64, channels) * 6 + 16 > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer channels are truncated"}
            }

            var layer:  Layer
            var format: PixelFormat
            if .colorMode == 1
            {
                format = .depth == 16 ? .GrayAlpha16 : .GrayAlpha8
            }
            else
            {
                format = .depth == 16 ? .RGBA16 : .RGBA8
            }

            layer.info = {kind: .Layer, width: cast(s32, width), height: cast(s32, height), x: left, y: top, pixelFormat: format, layer: index}
            if width and height
            {
                try options.checkImage(layer.info.width, layer.info.height, format)
            }

            for channels
            {
                layer.channels.add({id: cast #bit(s16, readU16(buffer.buffer + offset)), length: readU32(buffer.buffer + offset + 2)})
                offset += 6
            }

            if readU32(buffer.buffer + offset) != 0x3842494D
            {
                fail InvalidFormatError{"PSD layer blend signature is invalid"}
            }

            let extraLength = cast(u64, readU32(buffer.buffer + offset + 12))
            offset += 16
            if extraLength > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer extra data is truncated"}
            }

            let extra       = buffer[offset until offset + extraLength]
            var extraOffset = 0_u64
            try skipSection(extra, ref extraOffset)
            try skipSection(extra, ref extraOffset)
            if extraOffset >= extra.count
            {
                fail InvalidFormatError{"PSD layer name is truncated"}
            }

            let nameLength = cast(u64, extra[extraOffset])
            if nameLength + 1 > extra.count - extraOffset
            {
                fail InvalidFormatError{"PSD layer name exceeds its record"}
            }

            layer.info.name = cast(string, extra[extraOffset + 1 until extraOffset + 1 + nameLength])
            offset += extraLength
            .layers.add(#move layer)
        }

        for ref layer in .layers
        {
            for ref channel in layer.channels
            {
                if channel.length > buffer.count - offset
                {
                    fail InvalidFormatError{"PSD layer channel data is truncated"}
                }

                channel.bytes = buffer[offset until offset + channel.length]
                offset        += channel.length
            }
        }
    }
}

// Photoshop's 16-bit channel predictor uses modulo-65536 differences.
private func restorePredictedWords(row: [*] u8, width: u64)
{
    const Shift1 = cast(Simd.U8x16, [128_u8, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
    const Shift2 = cast(Simd.U8x16, [128_u8, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
    const Shift4 = cast(Simd.U8x16, [128_u8, 128, 128, 128, 128, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7])
    let target = cast([*] u16, row)
    var carry  = Simd.splat(0_u16)
    var x: u64
    while width - x >= 8
    {
        var words = loadBigEndianWords(row + x * 2)
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift1))
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift2))
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift4))
        words += carry
        carry = Simd.splat(words[7])
        Simd.store(target + x, (words >> 8) | (words << 8))
        x += 8
    }

    var previous = carry[0]
    for sample in x until width
    {
        previous       += #wrap Math.byteSwap(target[sample])
        target[sample] = Math.byteSwap(previous)
    }
}

impl Layer
{
    mtd const storeRawPlanes(result: *Image, alpha: u16, rowBytes, planeBytes: u64)->bool
    {
        var present: u8
        let unused = cast([*] const u8, result.pixels.storage())
        var planes = [unused, unused, unused, unused]
        for channel in .channels where channel.id >= -1 and channel.id < cast(s16, alpha)
        {
            let component = channel.id == -1 ? alpha : cast(u16, channel.id)
            let bytes     = unwrap channel.bytes
            if bytes.count < 2 or bytes.count - 2 != planeBytes or readU16(bytes.buffer) != 0
            {
                return false
            }

            present |= 1_u8 << component
            planes[component] = bytes.buffer + 2
        }

        if present != (1_u8 << (alpha + 1)) - 1
        {
            return false
        }

        for y in result.height
        {
            let offset = cast(u64, y) * rowBytes
            storePlanarRow(result, y, planes[0] + offset, planes[1] + offset, planes[2] + offset, planes[3] + offset)
        }

        return true
    }

    mtd decode(depth: u16, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        result.init(.info.width, .info.height, .info.pixelFormat)
        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()
        let rowBytes = cast(u64, result.width) * (depth / 8)
        let required = rowBytes * cast(u64, result.height)
        let alpha    = result.pixelFormat.isGrayscale() ? 1_u16 : 3_u16
        if .storeRawPlanes(ref result, alpha, rowBytes, required)
        {
            return result
        }

        var present: u8
        for channel in .channels where channel.id >= -1 and channel.id < cast(s16, alpha)
        {
            let component = channel.id == -1 ? alpha : cast(u16, channel.id)
            present |= 1_u8 << component
        }

        if present != (1_u8 << (alpha + 1)) - 1
        {
            result.fill(Argb.Black)
        }

        var rowScratch: Array!{u8}
        for channel in .channels
        {
            if channel.id < -1 or cast(s32, channel.id) >= cast(s32, alpha)
            {
                continue
            }

            let component = channel.id == -1 ? alpha : cast(u16, channel.id)
            let bytes     = unwrap channel.bytes
            if bytes.count < 2
            {
                fail InvalidFormatError{"PSD layer channel compression is missing"}
            }

            let compression = readU16(bytes.buffer)
            var offset      = 2_u64
            var unpacked: Array!{u8}
            var pixels      = bytes[offset to]
            if compression == 0
            {
                if bytes.count - offset != required
                {
                    fail InvalidFormatError{"PSD raw layer channel has an invalid size"}
                }
            }
            else if compression == 1
            {
                let tableBytes = cast(u64, result.height) * 2
                if tableBytes > bytes.count - offset
                {
                    fail InvalidFormatError{"PSD layer row table is truncated"}
                }

                offset += tableBytes
                rowScratch.reserve(rowBytes)
                let row = rowScratch.storage()
                for y in result.height
                {
                    let length = cast(u64, readU16(bytes.buffer + 2 + cast(u64, y) * 2))
                    if length > bytes.count - offset
                    {
                        fail InvalidFormatError{"PSD compressed layer row is truncated"}
                    }

                    try PackedPixel.decodePackBits!{false}(row, rowBytes, bytes[offset until offset + length])
                    storeChannel(ref result, component, y, row, depth)
                    offset += length
                }

                if offset != bytes.count
                {
                    fail InvalidFormatError{"PSD layer channel has trailing bytes"}
                }

                continue
            }
            else if compression == 2 or compression == 3
            {
                var zlib: Compress.ZLib
                unpacked = try zlib.decompress(pixels, required)
                if unpacked.count != required
                {
                    fail InvalidFormatError{"PSD ZIP layer channel has an invalid decoded size"}
                }

                if compression == 3
                {
                    for y in result.height
                    {
                        let row = unpacked.storage() + cast(u64, y) * rowBytes
                        if depth == 8
                        {
                            PackedPixel.restoreHorizontalDeltas(row, row, rowBytes, 1)
                        }
                        else
                        {
                            restorePredictedWords(row, cast(u64, result.width))
                        }
                    }
                }

                pixels = unpacked.toSlice()
            }
            else
            {
                fail UnsupportedFormatError{"PSD layer compression is not supported"}
            }

            for y in result.height
            {
                storeChannel(ref result, component, y, pixels.buffer + cast(u64, y) * rowBytes, depth)
            }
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
        .depth     = readU16(buffer.buffer + 22)
        .colorMode = readU16(buffer.buffer + 24)
        var result: #returntype
        result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat, name: String.from("Composite")})
        if .depth == 32
        {
            // Floating-point layer records and predictors are separate from the flattened image.
            return result
        }

        var offset = HeaderSize
        try skipSection(buffer, ref offset)
        try skipSection(buffer, ref offset)
        if buffer.count - offset < 4
        {
            fail InvalidFormatError{"PSD layer section is truncated"}
        }

        let sectionLength = cast(u64, readU32(buffer.buffer + offset))
        offset += 4
        if sectionLength > buffer.count - offset
        {
            fail InvalidFormatError{"PSD layer section exceeds the file"}
        }

        if not sectionLength
        {
            return result
        }

        let section = buffer[offset until offset + sectionLength]
        if section.count < 4
        {
            fail InvalidFormatError{"PSD layer information length is truncated"}
        }

        let layerLength = cast(u64, readU32(section.buffer))
        if layerLength > section.count - 4
        {
            fail InvalidFormatError{"PSD layer information exceeds its section"}
        }

        if layerLength
        {
            try .indexLayers(section[4 until 4 + layerLength], options)
        }

        var tail = 4 + layerLength
        if tail < section.count
        {
            try skipSection(section, ref tail)
            while section.count - tail >= 12
            {
                let key  = readU32(section.buffer + tail + 4)
                let size = cast(u64, readU32(section.buffer + tail + 8))
                tail += 12
                if size > section.count - tail
                {
                    fail InvalidFormatError{"PSD additional layer block is truncated"}
                }

                if key == 0x4C723136 and .depth == 16
                {
                    try .indexLayers(section[tail until tail + size], options)
                }

                tail += size + (size & 1)
                if tail > section.count
                {
                    fail InvalidFormatError{"PSD additional layer padding is truncated"}
                }
            }
        }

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

        return try .layers[.imageLayers[index - 1]].decode(.depth, options)
    }
}
