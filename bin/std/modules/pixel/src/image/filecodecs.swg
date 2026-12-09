using Core, Core.Errors

private func findFileCodec!{T}(fileName: string, codecs: [..] const T)->maybe *const T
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

// A concrete image decoder with its own filename extensions and checked decoding operations.
public struct ImageFileDecoder
{
    // Format metadata for selecting this decoder by its accepted filename extensions.
    public readonly format: ImageFormat = {"", ""}
    decodeFunc:             maybe func([..] const u8, DecodeOptions)->Image fail
    openAnimationFunc:      maybe func([..] const u8, DecodeOptions)->ImageReader fail
}

public impl ImageFileDecoder
{
    // Returns the first codec that decodes this filename extension, or null when none matches.
    //
    // The returned codec borrows its storage from `codecs`.
    func find(fileName: string, codecs: [..] const ImageFileDecoder)->maybe *const ImageFileDecoder =>
        findFileCodec(fileName, codecs)

    // Decodes owned pixels from borrowed encoded bytes, enforcing the limits in `options`.
    mtd const decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail
    {
        if not .decodeFunc
        {
            fail UnsupportedFormatError{}
        }

        return try .decodeFunc(bytes, options)
    }

    // Loads the file using this decoder, regardless of its filename extension.
    //
    // Fails if the file cannot be read, exceeds the input limit, or fails to decode.
    mtd const load(fileName: string, options: DecodeOptions = {})->Image fail
    {
        var file = try File.MappedFile.open(fileName)
        if options.maxInputBytes and try file.size() > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        let region = try file.mapAll()
        return try .decode(region.bytes(), options)
    }

    // Indexes a file that can hold animation frames.
    //
    // Returns a closed reader if this decoder only reads still images. Otherwise the returned
    // reader owns its encoded bytes. File access, input limits and malformed data report `fail`.
    mtd const openAnimation(fileName: string, options: DecodeOptions = {})->ImageReader fail
    {
        if not .openAnimationFunc
        {
            return {}
        }

        let limit = options.maxInputBytes ? options.maxInputBytes : Swag.U64.Max
        let bytes = try File.readAllBytes(fileName, limit)
        return try .openAnimationFunc(bytes.toSlice(), options)
    }
}

// A concrete image encoder with its own filename extensions.
public struct ImageFileEncoder
{
    // Format metadata for selecting this encoder by its accepted filename extensions.
    public readonly format: ImageFormat = {"", ""}
    encodeFunc: maybe func(*const Image, maybe any)->ConcatBuffer fail
}

public impl ImageFileEncoder
{
    // Returns the first codec that encodes this filename extension, or null when none matches.
    //
    // The returned codec borrows its storage from `codecs`.
    func find(fileName: string, codecs: [..] const ImageFileEncoder)->maybe *const ImageFileEncoder =>
        findFileCodec(fileName, codecs)

    // Encodes a borrowed `image` into an owned buffer, using the encoder's options or defaults.
    //
    // Converts premultiplied images to straight alpha. Invalid images and encoder errors report
    // `fail`. See [[Pixel.Image.encode]] for the interpretation of `options`.
    mtd const encode(image: *const Image, options: maybe any = null)->ConcatBuffer fail
    {
        if not .encodeFunc
        {
            fail UnsupportedFormatError{}
        }

        return try .encodeFunc(image, options)
    }
}

private func fileDecoder!{T}()->ImageFileDecoder =>
{#run builtinDecoderFormat!{T}(),
 func(bytes: [..] const u8, options: DecodeOptions)->Image fail => try Image.decodeWith!{T}(bytes, options),
 null}

private func animationFileDecoder!{T}()->ImageFileDecoder =>
{#run builtinDecoderFormat!{T}(),
 func(bytes: [..] const u8, options: DecodeOptions)->Image fail => try Image.decodeWith!{T}(bytes, options),
 func(bytes: [..] const u8, options: DecodeOptions)->ImageReader fail => try ImageReader.decodeAnimationWith!{T}(bytes, options)}

private func fileEncoder!{T}()->ImageFileEncoder =>
{#run builtinEncoderFormat!{T}(),
 func(image: *const Image, options: maybe any)->ConcatBuffer fail => try image.encodeWith!{T}(options)}

// Selectable built-in image codecs, with one entry per supported format and operation.
public namespace ImageCodecs
{
    // Decodes PNG images, including animations.
    func pngDecoder()->ImageFileDecoder => animationFileDecoder!{Png.Decoder}()

    // Encodes still images as PNG.
    func pngEncoder()->ImageFileEncoder => fileEncoder!{Png.Encoder}()

    // Decodes JPEG images.
    func jpgDecoder()->ImageFileDecoder => fileDecoder!{Jpg.Decoder}()

    // Encodes still images as JPEG.
    func jpgEncoder()->ImageFileEncoder => fileEncoder!{Jpg.Encoder}()

    // Decodes GIF images, including animations.
    func gifDecoder()->ImageFileDecoder => animationFileDecoder!{Gif.SetDecoder}()

    // Encodes still images as GIF.
    func gifEncoder()->ImageFileEncoder => fileEncoder!{Gif.Encoder}()

    // Decodes WebP images, including animations.
    func webpDecoder()->ImageFileDecoder => animationFileDecoder!{Webp.Decoder}()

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

    // Encodes still images as ICO.
    func icoEncoder()->ImageFileEncoder => fileEncoder!{Ico.Encoder}()
}
