//! Format: AVIF still image with one reduced AV1 Main monochrome key frame.
//! Role: Validates the item container and adapts the palette decoder to Pixel.
#global namespace Avif
#global internal

using Swag, Core, Core.Errors, Pixel

private const DecoderFormat = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}
private const AvifBrand = Heif.boxType("avif")
private const SequenceBrand = Heif.boxType("avis")
private const SequenceSyncBrand = Heif.boxType("avio")
private const VideoBox = Heif.boxType("moov")
private const Av1Item = Heif.boxType("av01")
private const Av1Config = Heif.boxType("av1C")

// Registers the native `.avif` monochrome still decoder with [[Pixel.Image]].
//
// Reads single-item AV1 Main files with one reduced still-picture tile,
// full-range 8-bit monochrome samples, and dimensions from 1 to 1024 pixels.
// This profile decodes square palette blocks with frozen entropy probabilities
// and either skipped transforms or only zero coefficients. It accepts sRGB
// and unspecified SDR color. Call during startup before decoding from worker
// threads. Registration is idempotent.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

private struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: const [..] u8, options: DecodeOptions)->Image fail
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
            fail UnsupportedFormatError{"AVIF monochrome decoding requires one AV1 image item"}
        }

        var storage: Array!{u8}
        let packet = try readAv1(try container.itemBytes(item, &storage))
        let width  = cast(s32, packet.sequence.width)
        let height = cast(s32, packet.sequence.height)
        try options.checkImage(width, height, .Gray8)
        try checkItemProperties(&container, item, packet.sequence)
        if not options.decodePixels
        {
            return Image.describe(width, height, .Gray8)
        }

        var result = Image.create(width, height, .Gray8)
        try decodeTile(packet, result.pixels.toSlice(), bottomUp: true)
        return #move result
    }
}

private func checkStillBrand(bytes: const [..] u8) fail
{
    var source = ByteSource.openMemory(bytes)
    var seen, still: bool
    while source.position() < bytes.count
    {
        let box = try Mp4.readBox(&source, bytes.count)
        if box.kind == VideoBox
        {
            fail UnsupportedFormatError{"AVIF image sequences are outside the monochrome still profile"}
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
                fail UnsupportedFormatError{"AVIF image sequences are outside the monochrome still profile"}
            }
            discard try brands.readBigEndian!{u32}()
            still = major == AvifBrand
            while brands.remainingBytes().count
            {
                let brand = try brands.readBigEndian!{u32}()
                if brand == SequenceBrand or brand == SequenceSyncBrand
                {
                    fail UnsupportedFormatError{"AVIF image sequences are outside the monochrome still profile"}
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

private func checkItemProperties(container: const *Heif.Container, item: const *Heif.Item, sequence: SequenceInfo) fail
{
    var haveExtents, haveConfig, haveColor, havePrecision: bool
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
            if haveExtents or (try source.readBigEndian!{u32}()) or
               (try source.readBigEndian!{u32}()) != sequence.width or
               (try source.readBigEndian!{u32}()) != sequence.height or source.remainingBytes().count
            {
                fail InvalidFormatError{"AVIF spatial extents do not match the AV1 picture"}
            }
            haveExtents = true

        case Av1Config:
            if haveConfig or (try source.readNative!{u8}()) != 0x81 or
               (try source.readNative!{u8}()) != sequence.level or
               (try source.readNative!{u8}()) != 0x1C or (try source.readNative!{u8}())
            {
                fail InvalidFormatError{"AVIF configuration does not match the AV1 monochrome sequence"}
            }
            if source.remainingBytes().count
            {
                fail UnsupportedFormatError{"AVIF monochrome decoding requires empty AV1 configuration OBU data"}
            }
            haveConfig = true

        case Heif.PixelInfoId:
            if havePrecision or (try source.readBigEndian!{u32}()) or
               (try source.readNative!{u8}()) != 1 or (try source.readNative!{u8}()) != 8 or source.remainingBytes().count
            {
                fail InvalidFormatError{"AVIF pixel information does not match 8-bit monochrome"}
            }
            havePrecision = true

        case Heif.ColorId:
            if haveColor
            {
                fail InvalidFormatError{"AVIF contains multiple color properties"}
            }
            try checkColorProperty(&source)
            haveColor = true

        case Heif.ApertureId, Heif.RotationId, Heif.MirrorId, Heif.PixelAspectId:
            fail UnsupportedFormatError{"AVIF monochrome decoding does not support item geometry transformations"}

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
}

private func checkColorProperty(source: *ByteStream) fail
{
    if try source.readBigEndian!{u32}() != Heif.NclxId
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding supports only SDR CICP color properties"}
    }
    let primaries = try source.readBigEndian!{u16}()
    let transfer  = try source.readBigEndian!{u16}()
    let matrix    = try source.readBigEndian!{u16}()
    let range     = try source.readNative!{u8}()
    if (primaries != 1 and primaries != 2) or (transfer != 13 and transfer != 2) or
       (matrix != 1 and matrix != 2) or range != 0x80
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires full-range SDR sRGB or unspecified color"}
    }
    if source.remainingBytes().count
    {
        fail InvalidFormatError{"invalid AVIF color property length"}
    }
}
