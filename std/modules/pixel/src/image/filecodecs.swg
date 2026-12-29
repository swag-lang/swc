#global #[Swag.StrictSafety]

using Core, Core.Errors

private func findFileCodec!{T}(fileName: string, codecs: [..] const T)->maybe *const T
    where result from codecs
{
    var storage: String
    let extension = normalizedImageExtension(fileName, ref storage)
    if not extension.count
    {
        return null
    }

    for ref codec in codecs where codec.format.matchesLowercaseExtension(extension)
    {
        return codec
    }

    return null
}

private func openImageFile(fileName: string, options: DecodeOptions)->File.MappedFile fail
{
    var file = try File.MappedFile.open(fileName)
    if options.maxInputBytes and try file.size() > options.maxInputBytes
    {
        fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
    }

    return file
}

// The operations of one decoder. They can wait for a file or for workers, which a function pointer cannot say.
private interface IFileDecoding
{
    mtd const matches(bytes: [..] const u8)->bool
    mtd const decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
        where waits

    // Returns a closed reader when the decoder only reads still images.
    mtd const openAnimation(bytes: [..] const u8, options: DecodeOptions)->ImageReader fail
        where waits
}

private struct FileDecoding!{T, Animated: bool} {}

private impl IFileDecoding for FileDecoding
{
    mtd const impl matches(bytes: [..] const u8)->bool => matchesBuiltinSignature!{T}(bytes)

    mtd const impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
        where waits => try Image.decodeWith!{T}(bytes, options)

    mtd const impl openAnimation(bytes: [..] const u8, options: DecodeOptions)->ImageReader fail
        where waits
    {
        #static if Animated
        {
            return try ImageReader.decodeAnimationWith!{T}(bytes, options)
        }
        else
        {
            return {}
        }
    }
}

private interface IFileEncoding
{
    mtd const encode(image: *const Image, options: maybe any)->ConcatBuffer fail
        where waits
}

private struct FileEncoding!{T} {}

private impl IFileEncoding for FileEncoding
{
    mtd const impl encode(image: *const Image, options: maybe any)->ConcatBuffer fail
        where waits => try image.encodeWith!{T}(options)
}

// A concrete image decoder with its own filename extensions and checked decoding operations.
public struct ImageFileDecoder
{
    // Format metadata for selecting this decoder by its accepted filename extensions.
    public readonly format: ImageFormat = {"", ""}
    #[Swag.View]
    codec: maybe const IFileDecoding
}

public impl ImageFileDecoder
{
    // Returns the first codec that decodes this filename extension, or null when none matches.
    //
    // The returned codec borrows its storage from `codecs`.
    func find(fileName: string, codecs: [..] const ImageFileDecoder)->maybe *const ImageFileDecoder
        where result from codecs =>
            findFileCodec(fileName, codecs)

    // Selects a codec by its content signature, using the extension to resolve ties or as a fallback.
    //
    // The returned codec borrows its storage from `codecs`. Fails when no codec matches or matches
    // are ambiguous.
    func find(fileName: string, bytes: [..] const u8, codecs: [..] const ImageFileDecoder)->*const ImageFileDecoder fail
        where result from codecs
    {
        let extension        = find(fileName, codecs)
        var selected: maybe *const ImageFileDecoder
        var count:    u64
        var extensionMatched = false
        for ref codec in codecs where codec.codec and codec.codec.matches(bytes)
        {
            selected         = codec
            count            += 1
            extensionMatched = extensionMatched or extension == codec
        }

        if count > 1
        {
            if extension and extensionMatched
            {
                return extension
            }

            fail InvalidFormatError{"image signature matches multiple selected formats"}
        }

        if let codec = selected orelse extension
        {
            return codec
        }

        fail UnsupportedFormatError{"no matching image decoder"}
    }

    // Decodes owned pixels from borrowed encoded bytes, enforcing the limits in `options`.
    mtd const decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail
        where waits
    {
        if not .codec
        {
            fail UnsupportedFormatError{}
        }

        return try .codec.decode(bytes, options)
    }

    // Loads the file using this decoder, regardless of its filename extension.
    //
    // Fails if the file cannot be read, exceeds the input limit, or fails to decode.
    mtd const load(fileName: string, options: DecodeOptions = {})->Image fail
        where waits
    {
        var file   = try openImageFile(fileName, options)
        let region = try file.mapAll()
        return try .decode(region.bytes(), options)
    }

    // Loads a file with the codec selected from `codecs` by content and extension.
    //
    // File access, input limits, and decode errors report `fail`.
    func load(fileName: string, codecs: [..] const ImageFileDecoder, options: DecodeOptions = {})->Image fail
        where waits
    {
        var file   = try openImageFile(fileName, options)
        let region = try file.mapAll()
        let codec  = try find(fileName, region.bytes(), codecs)
        return try codec.decode(region.bytes(), options)
    }

    // Indexes a file that can hold animation frames, selecting its codec by content and extension.
    //
    // Returns a closed reader if the selected codec only reads still images. Otherwise the returned
    // reader owns its encoded bytes. File access, input limits, and malformed data report `fail`.
    func openAnimation(fileName: string, codecs: [..] const ImageFileDecoder, options: DecodeOptions = {})->ImageReader fail
        where result from nothing
        where waits
    {
        var file   = try openImageFile(fileName, options)
        let region = try file.mapAll()
        let codec  = try find(fileName, region.bytes(), codecs)
        if not codec.codec
        {
            return {}
        }

        return try codec.codec.openAnimation(region.bytes(), options)
    }
}

// A concrete image encoder with its own filename extensions.
public struct ImageFileEncoder
{
    // Format metadata for selecting this encoder by its accepted filename extensions.
    public readonly format: ImageFormat = {"", ""}
    #[Swag.View]
    codec: maybe const IFileEncoding
}

public impl ImageFileEncoder
{
    // Returns the first codec that encodes this filename extension, or null when none matches.
    //
    // The returned codec borrows its storage from `codecs`.
    func find(fileName: string, codecs: [..] const ImageFileEncoder)->maybe *const ImageFileEncoder
        where result from codecs =>
            findFileCodec(fileName, codecs)

    // Encodes a borrowed `image` into an owned buffer, using the encoder's options or defaults.
    //
    // Converts premultiplied images to straight alpha. Invalid images and encoder errors report
    // `fail`. See [[Pixel.Image.encode]] for the interpretation of `options`.
    mtd const encode(image: *const Image, options: maybe any = null)->ConcatBuffer fail
        where waits
    {
        if not .codec
        {
            fail UnsupportedFormatError{}
        }

        return try .codec.encode(image, options)
    }
}

private func fileDecoder!{T, Animated: bool = false}()->ImageFileDecoder
{
    const Codec = FileDecoding!{T, Animated}{}
    return {#run builtinDecoderFormat!{T}(), cast(const IFileDecoding, ref Codec)}
}

private func fileEncoder!{T}()->ImageFileEncoder
{
    const Codec = FileEncoding!{T}{}
    return {#run builtinEncoderFormat!{T}(), cast(const IFileEncoding, ref Codec)}
}

// Selectable built-in image codecs, with one entry per supported format and operation.
public namespace ImageCodecs
{
    // Decodes PNG images, including animations.
    func pngDecoder()->ImageFileDecoder => fileDecoder!{Png.Decoder, true}()

    // Encodes still images as PNG.
    func pngEncoder()->ImageFileEncoder => fileEncoder!{Png.Encoder}()

    // Decodes JPEG images.
    func jpgDecoder()->ImageFileDecoder => fileDecoder!{Jpg.Decoder}()

    // Encodes still images as JPEG.
    func jpgEncoder()->ImageFileEncoder => fileEncoder!{Jpg.Encoder}()

    // Decodes GIF images, including animations.
    func gifDecoder()->ImageFileDecoder => fileDecoder!{Gif.SetDecoder, true}()

    // Encodes still images as GIF.
    func gifEncoder()->ImageFileEncoder => fileEncoder!{Gif.Encoder}()

    // Decodes WebP images, including animations.
    func webpDecoder()->ImageFileDecoder => fileDecoder!{Webp.Decoder, true}()

    // Encodes still images as WebP.
    func webpEncoder()->ImageFileEncoder => fileEncoder!{Webp.Encoder}()

    // Decodes BMP images.
    func bmpDecoder()->ImageFileDecoder => fileDecoder!{Bmp.Decoder}()

    // Encodes still images as BMP.
    func bmpEncoder()->ImageFileEncoder => fileEncoder!{Bmp.Encoder}()

    // Decodes TIFF images.
    func tiffDecoder()->ImageFileDecoder => fileDecoder!{Tiff.Decoder}()

    // Encodes still images as TIFF.
    func tiffEncoder()->ImageFileEncoder => fileEncoder!{Tiff.Encoder}()

    // Decodes TGA images.
    func tgaDecoder()->ImageFileDecoder => fileDecoder!{Tga.Decoder}()

    // Encodes still images as TGA.
    func tgaEncoder()->ImageFileEncoder => fileEncoder!{Tga.Encoder}()

    // Decodes ICO images.
    func icoDecoder()->ImageFileDecoder => fileDecoder!{Ico.Decoder}()

    // Decodes Apple ICNS icons.
    func icnsDecoder()->ImageFileDecoder => fileDecoder!{Icns.Decoder}()

    // Decodes WMF and EMF drawings, rasterized at the size that they state.
    func metafileDecoder()->ImageFileDecoder => fileDecoder!{Metafile.Decoder}()

    // Encodes still images as ICO.
    func icoEncoder()->ImageFileEncoder => fileEncoder!{Ico.Encoder}()
}
