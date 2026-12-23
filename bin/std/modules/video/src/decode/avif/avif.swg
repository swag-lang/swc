//! Format: AVIF still images.
//! Supported: AV1 stills of the three profiles, tile grids, overlays, alpha, and the item properties of HEIF.
//! Supported: PQ and HLG pictures, as linear light.
//! Not supported: Image sequences.
//! Role: Recognizes AVIF files and adapts the HEIF container reader and its AV1 items to Pixel.
#global namespace Avif
#global internal

using Swag, Core, Core.Errors, Pixel

private const DecoderFormat     = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}
private const AvifBrand         = Heif.boxType("avif")
private const SequenceBrand     = Heif.boxType("avis")
private const SequenceSyncBrand = Heif.boxType("avio")
private const VideoBox          = Heif.boxType("moov")

// Registers the native `.avif` still picture decoder with [[Pixel.Image]].
//
// Reads 8-, 10- and 12-bit AV1 stills in 4:2:0, 4:2:2, 4:4:4 and RGB as RGB8, and grids of them.
// Deeper color samples are rounded to eight bits. Monochrome stills return Gray8, or Gray16 above
// eight bits. An alpha auxiliary image produces RGBA and preserves the container's alpha mode.
// Whole-pixel clean apertures, rotations and mirrors in the item properties are applied before
// returning the image. PQ and HLG pictures return linear light like those of [[Video.Heif.registerImageDecoder]].
// Image sequences are refused.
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
        return try container.decodeItem(container.primary, options)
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
            fail UnsupportedFormatError{"AVIF image sequences are not supported"}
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
                fail UnsupportedFormatError{"AVIF image sequences are not supported"}
            }

            discard try brands.readBigEndian!{u32}()
            still = major == AvifBrand
            while brands.remainingBytes().count
            {
                let brand = try brands.readBigEndian!{u32}()
                if brand == SequenceBrand or brand == SequenceSyncBrand
                {
                    fail UnsupportedFormatError{"AVIF image sequences are not supported"}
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
