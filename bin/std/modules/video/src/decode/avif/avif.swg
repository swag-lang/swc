//! Format: AVIF still image with one reduced AV1 Main or High palette key frame.
//! Role: Validates the item container and adapts the palette decoder to Pixel.
#global namespace Avif
#global internal

using Swag, Core, Core.Errors, Pixel

private const DecoderFormat     = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}
private const AvifBrand         = Heif.boxType("avif")
private const SequenceBrand     = Heif.boxType("avis")
private const SequenceSyncBrand = Heif.boxType("avio")
private const VideoBox          = Heif.boxType("moov")
private const Av1Item           = Heif.boxType("av01")
private const Av1Config         = Heif.boxType("av1C")

// Registers the native `.avif` palette still decoder with [[Pixel.Image]].
//
// Reads single-item files with one reduced still-picture tile and dimensions
// up to 4096 pixels per axis and 8,912,896 pixels. It accepts full-range AV1
// Main monochrome at 8 or 10 bits, Professional monochrome at 12 bits, and
// 8-bit High 4:4:4 identity sRGB samples. Higher precision expands to Gray16.
// Blocks use square palettes with frozen or adaptive entropy probabilities and
// zero transform coefficients. Quarter-turn rotations and mirrors in item
// properties are applied before returning the image.
// Call during startup before decoding from worker threads. Registration is idempotent.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

private struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"AVIF exceeds the encoded byte limit"}
        }

        try checkStillBrand(bytes)
        let container = try Heif.openContainer(bytes)
        let item      = try container.requireItem(container.primary)
        if item.kind != Av1Item or container.items.count != 1 or container.auxiliary.count
        {
            fail UnsupportedFormatError{"AVIF palette decoding requires one AV1 image item"}
        }

        var storage: Array!{u8}
        let packet          = try readAv1(try container.itemBytes(item, ref storage))
        let width           = cast(s32, packet.sequence.width)
        let height          = cast(s32, packet.sequence.height)
        let format          = packet.sequence.color ? PixelFormat.RGB8 : packet.sequence.depth > 8 ? PixelFormat.Gray16 : PixelFormat.Gray8
        let orientation     = try checkItemProperties(ref container, item, packet.sequence)
        let swapsDimensions = orientation >= 5
        let outputWidth     = swapsDimensions ? height : width
        let outputHeight    = swapsDimensions ? width : height
        try options.checkImage(outputWidth, outputHeight, format)
        if not options.decodePixels
        {
            return Image.describe(outputWidth, outputHeight, format)
        }

        var result = Image.create(width, height, format)
        let pixels = result.pixels.toSlice()
        if packet.sequence.color
        {
            if packet.adaptive
            {
                try decodeTile!{true, true}(packet, pixels, bottomUp: true)
            }
            else
            {
                try decodeTile!{true}(packet, pixels, bottomUp: true)
            }
        }
        else if packet.sequence.depth == 12
        {
            if packet.adaptive
            {
                try decodeTile!{false, true, u16, 12}(packet, pixels, bottomUp: true)
            }
            else
            {
                try decodeTile!{false, false, u16, 12}(packet, pixels, bottomUp: true)
            }
        }
        else if packet.sequence.depth == 10
        {
            if packet.adaptive
            {
                try decodeTile!{false, true, u16, 10}(packet, pixels, bottomUp: true)
            }
            else
            {
                try decodeTile!{false, false, u16, 10}(packet, pixels, bottomUp: true)
            }
        }
        else if packet.adaptive
        {
            try decodeTile!{false, true}(packet, pixels, bottomUp: true)
        }
        else
        {
            try decodeTile(packet, pixels, bottomUp: true)
        }

        result.orient(orientation, keepWorkingBuffer: false)
        return #move result
    }
}

internal impl IImageSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => Heif.hasAvifBrand(bytes)
}

private func checkStillBrand(bytes: [..] const u8) fail
{
    var source = ByteSource.openMemory(bytes)
    var seen, still: bool
    while source.position() < bytes.count
    {
        let box = try Mp4.readBox(ref source, bytes.count)
        if box.kind == VideoBox
        {
            fail UnsupportedFormatError{"AVIF image sequences are outside the palette still profile"}
        }

        if box.kind == Heif.FileTypeId
        {
            if seen
            {
                fail InvalidFormatError{"AVIF contains multiple file type boxes"}
            }

            seen = true
            var brands = ByteStream.openRead(bytes[box.data until box.end])
            let major  = try brands.readBigEndian!{u32}()
            if major == SequenceBrand or major == SequenceSyncBrand
            {
                fail UnsupportedFormatError{"AVIF image sequences are outside the palette still profile"}
            }

            discard try brands.readBigEndian!{u32}()
            still = major == AvifBrand
            while brands.remainingBytes().count
            {
                let brand = try brands.readBigEndian!{u32}()
                if brand == SequenceBrand or brand == SequenceSyncBrand
                {
                    fail UnsupportedFormatError{"AVIF image sequences are outside the palette still profile"}
                }

                still = still or brand == AvifBrand
            }
        }

        try source.seek(box.end)
    }

    if not still
    {
        fail UnsupportedFormatError{"file has no AVIF still image brand"}
    }
}

private func checkItemProperties(container: *const Heif.Container, item: *const Heif.Item, sequence: SequenceInfo)->u32 fail
{
    var haveExtents, haveConfig, haveColor, havePrecision: bool
    var turns:    u8
    var mirrored: bool
    for association in item.associations
    {
        let essential = association & 0x8000
        let index     = association & 0x7FFF
        if not index
        {
            continue
        }

        if index > container.properties.count
        {
            fail InvalidFormatError{"AVIF refers to a missing image property"}
        }

        let property = container.properties[index - 1]
        var source   = container.reader(property)
        switch property.kind
        {
        case Heif.ExtentsId:
            if haveExtents or
               (try source.readBigEndian!{u32}()) or
               (try source.readBigEndian!{u32}()) != sequence.width or
               (try source.readBigEndian!{u32}()) != sequence.height or
               source.remainingBytes().count
            {
                fail InvalidFormatError{"AVIF spatial extents do not match the AV1 picture"}
            }

            haveExtents = true

        case Av1Config:
            let profile         = sequence.color ? 0x20_u8 : sequence.depth == 12 ? 0x40_u8 : 0_u8
            let profileAndLevel = profile | sequence.level
            let samplingFlags   = sequence.color ? 0x00_u8 : sequence.depth == 12 ? 0x7C_u8 : sequence.depth == 10 ? 0x5C_u8 : 0x1C_u8
            if haveConfig or
               (try source.readNative!{u8}()) != 0x81 or
               (try source.readNative!{u8}()) != profileAndLevel or
               (try source.readNative!{u8}()) != samplingFlags or
               (try source.readNative!{u8}())
            {
                fail InvalidFormatError{"AVIF configuration does not match the AV1 sequence"}
            }

            if source.remainingBytes().count
            {
                fail UnsupportedFormatError{"AVIF palette decoding requires empty AV1 configuration OBU data"}
            }

            haveConfig = true

        case Heif.PixelInfoId:
            let channels = sequence.color ? 3_u8 : 1_u8
            if havePrecision or
               (try source.readBigEndian!{u32}()) or
               (try source.readNative!{u8}()) != channels or
               source.remainingBytes().count != channels
            {
                fail InvalidFormatError{"AVIF pixel information does not match the AV1 image channels"}
            }

            for channels
            {
                if (try source.readNative!{u8}()) != sequence.depth
                {
                    fail InvalidFormatError{"AVIF pixel information does not match the AV1 bit depth"}
                }
            }

            havePrecision = true

        case Heif.ColorId:
            if haveColor
            {
                fail InvalidFormatError{"AVIF contains multiple color properties"}
            }

            try checkColorProperty(ref source, sequence.color)
            haveColor = true

        case Heif.RotationId:
            let angle = try source.readNative!{u8}()
            if angle > 3 or source.remainingBytes().count
            {
                fail InvalidFormatError{"AVIF rotation property is malformed"}
            }

            turns = (turns + (mirrored ? angle : 4 - angle)) & 3

        case Heif.MirrorId:
            let axis = try source.readNative!{u8}()
            if axis > 1 or source.remainingBytes().count
            {
                fail InvalidFormatError{"AVIF mirror property is malformed"}
            }

            turns    = (turns + (axis == 0 ? 2 : 0)) & 3
            mirrored = not mirrored

        case Heif.ApertureId, Heif.PixelAspectId:
            fail UnsupportedFormatError{"AVIF palette decoding does not support clean apertures or nonsquare pixels"}

        default:
            if essential
            {
                fail UnsupportedFormatError{"AVIF uses an unsupported essential image property"}
            }
        }
    }

    if not haveExtents or not haveConfig
    {
        fail InvalidFormatError{"AVIF image is missing spatial extents or AV1 configuration"}
    }

    const Upright:  [4] u32 = [1, 6, 3, 8]
    const Mirrored: [4] u32 = [2, 5, 4, 7]
    return mirrored ? Mirrored[turns] : Upright[turns]
}

private func checkColorProperty(source: *ByteStream, color: bool) fail
{
    if try source.readBigEndian!{u32}() != Heif.NclxId
    {
        fail UnsupportedFormatError{"AVIF palette decoding supports only SDR CICP color properties"}
    }

    let primaries       = try source.readBigEndian!{u16}()
    let transfer        = try source.readBigEndian!{u16}()
    let matrix          = try source.readBigEndian!{u16}()
    let range           = try source.readNative!{u8}()
    let supportedMatrix = color ? matrix == 0 : (matrix == 1 or matrix == 2)
    if (primaries != 1 and primaries != 2) or
       (transfer != 13 and transfer != 2) or
       not supportedMatrix or
       range != 0x80
    {
        fail UnsupportedFormatError{"AVIF palette decoding requires matching full-range SDR color properties"}
    }

    if source.remainingBytes().count
    {
        fail InvalidFormatError{"invalid AVIF color property length"}
    }
}
