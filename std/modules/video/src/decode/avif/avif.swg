#global #[Swag.StrictSafety]
//! Format: AVIF still images and image sequences.
//! Supported: AV1 stills of the three profiles, tile grids, overlays, alpha, and the item properties of HEIF.
//! Supported: PQ and HLG pictures, as linear light.
//! Supported: Image sequences with their alpha, durations and loops.
//! Role: Recognizes AVIF files and adapts the HEIF container reader, its AV1 items and the picture track to Pixel.
#global namespace Avif
#global internal

using Swag, Core, Core.Errors, Pixel, Audio

private const DecoderFormat = ImageFormat{"AVIF - AV1 Image File Format", ".avif;.avifs"}
private const StillBrand    = Heif.boxType("avif")

// Registers the native `.avif` and `.avifs` picture decoder with [[Pixel.Image]].
//
// Reads 8-, 10- and 12-bit AV1 stills in 4:2:0, 4:2:2, 4:4:4 and RGB as RGB8, and grids of them.
// Deeper color samples are rounded to eight bits. Monochrome stills return Gray8, or Gray16 above
// eight bits. An alpha auxiliary image produces RGBA and preserves the container's alpha mode.
// Whole-pixel clean apertures, rotations and mirrors in the item properties are applied before
// returning the image. PQ and HLG pictures return linear light like those of [[Video.Heif.registerImageDecoder]].
//
// [[Pixel.ImageReader]] plays an image sequence as an animation, with the opacity of its alpha track. A file that states
// how often it repeats keeps its count, and one that does not loops without end. [[Pixel.Image.load]] returns the
// still of such a file, or its first picture when it has none.
// Call during startup before decoding from worker threads. Registration is idempotent.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

private struct Decoder
{
    bytes:    [..] const u8 = ""
    sequence: Sequence
    animated: bool
}

private impl Decoder
{
    // Finds the pictures to play. A file whose main brand is `avif` presents its still, even beside a track.
    mtd openSequence(bytes: [..] const u8, options: DecodeOptions)->bool fail
    {
        var source = ByteSource.openMemory(bytes)
        let box    = try Mp4.readBox(ref source, bytes.count)
        if box.kind == Heif.FileTypeId and (try source.readBigEndian!{u32}()) == StillBrand
        {
            return false
        }

        return try .sequence.open(bytes, options)
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"AVIF exceeds the encoded byte limit"}
        }

        let container = try openFile(bytes)
        if container.primary
        {
            return try container.decodeItem(container.primary, options)
        }

        if not try .sequence.open(bytes, options)
        {
            fail UnsupportedFormatError{"AVIF contains no AV1 picture"}
        }

        return try .sequence.decode(bytes, 0, options)
    }
}

internal impl IImageSetDecoder for Decoder
{
    mtd impl open(bytes: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps bytes
    {
        let container = try openFile(bytes)
        .bytes = bytes

        var sequenceError: Error
        .animated = catch .openSequence(bytes, options) into sequenceError orelse false
        if not sequenceError.isEmpty() and not container.primary
        {
            fail sequenceError.value()
        }

        if .animated and (.sequence.frameCount() > 1 or not container.primary)
        {
            var animation = .sequence.describe()
            if animation.frames.count == 1
            {
                animation.frames[0].kind = .Still
            }

            return #move animation
        }

        .animated = false
        var probeOptions = options
        probeOptions.decodePixels   = false
        probeOptions.decodeMetadata = false
        let probe = try container.decodeItem(container.primary, probeOptions)
        var result: #returntype
        result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        result.isAnimationDropped = not sequenceError.isEmpty()
        return #move result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if .animated
        {
            return try .sequence.decode(.bytes, index, options)
        }

        if index
        {
            fail InvalidFormatError{"AVIF image index is out of range"}
        }

        let container = try openFile(.bytes)
        return try container.decodeItem(container.primary, options)
    }
}

internal impl IImageSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => Heif.hasAvifBrand(bytes)
}

private func openFile(bytes: [..] const u8)->Heif.Container fail
{
    if not Heif.hasAvifBrand(bytes)
    {
        fail UnsupportedFormatError{"file has no AVIF brand"}
    }

    return try Heif.openContainer(bytes, allowSequence: true)
}
