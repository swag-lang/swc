//! Format: Image decoder registry.
//! Supported: Extension-selected registration and dispatch for every built-in and user-registered image decoder.
//! Not supported: This file does not parse a concrete image format.
//! Role: This file owns format-neutral decoder registration and dispatch.
//
using Swag, Core, Core.Errors

// One registered decoder: the format it reads, and the type that reads it.
struct ImageDecoder
{
    format:         ImageFormat
    type:           *const TypeInfoStruct
    checksGeometry: bool
}

// Controls which parts of an encoded image are materialized.
public struct DecodeOptions
{
    public
    {
        decodePixels = true     // Decode pixel storage; disable for metadata and geometry probing.

        decodeMetadata = true     // Preserve supported format metadata in `Image.metadata`.

        maxFrames:       u32 = 65536         // Maximum number of images indexed by an image reader; zero removes the limit.
        maxPixels:       u64 = 134217728     // Maximum pixels in one decoded image or animation canvas; zero removes the limit.
        maxDecodedBytes: u64 = 536870912     // Maximum bytes in one decoded pixel buffer; zero removes the limit.
        maxInputBytes:   u64 = 536870912     // Maximum encoded bytes accepted by an image reader; zero removes the limit.

        keepJpegGrayscale  = false     // Decode single-component JPEG frames into [[Pixel.PixelFormat.Gray8]].
        keepJpegRgbSamples = false     // Read a three-component JPEG's stored samples as RGB, repeating subsampled values as needed. Adobe APP14 takes precedence.
    }
}

impl DecodeOptions
{
    // Rejects nonpositive dimensions and geometry beyond the configured decoded image limits.
    //
    // Call this before allocating pixels in an [[Pixel.IImageDecoder]].
    public mtd const checkImage(width, height: s32, format: PixelFormat) fail
    {
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"image dimensions must be positive"}
        }

        let pixels = cast(u64, width) * cast(u64, height)
        if .maxPixels and pixels > .maxPixels
        {
            fail UnsupportedFormatError{"image exceeds the decoded pixel limit"}
        }

        if .maxDecodedBytes
        {
            var exceedsByteLimit = false
            switch format
            {
            case .Yuv420, .Yuv422, .Yuv444:
                let chromaWidth  = cast(u64, format.chromaWidth(width))
                let chromaHeight = cast(u64, format.chromaHeight(height))
                exceedsByteLimit = pixels + 2 * chromaWidth * chromaHeight > .maxDecodedBytes

            default:
                let bytesPerPixel = cast(u64, (format.bitsPerPixel() / 8))
                exceedsByteLimit = bytesPerPixel != 0 and pixels > .maxDecodedBytes / bytesPerPixel
            }

            if exceedsByteLimit
            {
                fail UnsupportedFormatError{"image exceeds the decoded byte limit"}
            }
        }
    }

    mtd const checkFrameCount(count: u64) fail
    {
        if count > 0x7FFFFFFF or (.maxFrames and count > .maxFrames)
        {
            fail UnsupportedFormatError{"image set exceeds the frame limit"}
        }
    }
}

// Defines a decoder selected by filename extension and applied to encoded bytes.
public interface IImageDecoder
{
    // Describes the format this decoder reads.
    //
    // The registry stores the result once, at registration, and derives extension
    // matching from it. It is called on a decoder with no instance behind it, so it
    // must return a constant and must not read the decoder's own state.
    mtd format()->ImageFormat

    // Decodes one complete encoded buffer according to `opt`.
    //
    // Fails when the data is malformed, truncated, or uses unsupported features.
    mtd decode(buf: [..] const u8, opt: DecodeOptions)->Image fail
}

// Built-in entries are immutable and can be dropped with the extension-based API.
// Read the format directly at compile time. Building an interface table here would
// also need the codec's methods, which can call back into the registry.
#[Swag.Compiler]
private func builtinDecoderFormat!{T}()->ImageFormat
{
    var codec: T
    return codec.IImageDecoder.format()
}

#[Swag.Macro]
private func builtinDecoder!{T}()->ImageDecoder =>
    {#run builtinDecoderFormat!{T}(), #typeof(T), true}

private const BuiltinDecoders = [
    builtinDecoder!{Bmp.Decoder}(),
    builtinDecoder!{Tga.Decoder}(),
    builtinDecoder!{Jpg.Decoder}(),
    builtinDecoder!{Png.Decoder}(),
    builtinDecoder!{Gif.SetDecoder}(),
    builtinDecoder!{Tiff.Decoder}(),
    builtinDecoder!{Ico.Decoder}(),
    builtinDecoder!{Webp.Decoder}(),
    builtinDecoder!{Qoi.Decoder}(),
    builtinDecoder!{Wbmp.Decoder}(),
    builtinDecoder!{Xbm.Decoder}(),
    builtinDecoder!{Sgi.Decoder}(),
    builtinDecoder!{Xwd.Decoder}(),
    builtinDecoder!{Fits.Decoder}(),
    builtinDecoder!{Mng.Decoder}(),
    builtinDecoder!{Jng.Decoder}(),
    builtinDecoder!{Dpx.Decoder}(),
    builtinDecoder!{Cineon.Decoder}(),
    builtinDecoder!{Rla.Decoder}(),
    builtinDecoder!{Xpm.Decoder}(),
    builtinDecoder!{Pes.Decoder}(),
    builtinDecoder!{Pict.Decoder}(),
    builtinDecoder!{Pcd.Decoder}(),
    builtinDecoder!{Wpg.Decoder}(),
    builtinDecoder!{Jp2.Decoder}(),
    builtinDecoder!{Jxr.Decoder}(),
    builtinDecoder!{Jxl.Decoder}(),
    builtinDecoder!{Xcf.Decoder}(),
    builtinDecoder!{Sfw.Decoder}(),
    builtinDecoder!{Pnm.Decoder}(),
    builtinDecoder!{Pcx.Decoder}(),
    builtinDecoder!{Ras.Decoder}(),
    builtinDecoder!{Hdr.Decoder}(),
    builtinDecoder!{Psd.Decoder}(),
    builtinDecoder!{Dds.Decoder}(),
    builtinDecoder!{Ktx2.Decoder}(),
    builtinDecoder!{Exr.Decoder}(),
    builtinDecoder!{Raw.Decoder}(),
]

impl Image
{
    private var customDecoders: Array!{ImageDecoder}

    // Returns the registered decoder claiming `fileName`, or `null` when none does.
    func getDecoder(fileName: string)->maybe *const ImageDecoder
    {
        var storage: String
        let ext = normalizedImageExtension(fileName, ref storage)
        if not ext.count
        {
            return null
        }

        for ref decoder in BuiltinDecoders where decoder.format.matchesLowercaseExtension(ext)
        {
            return decoder
        }

        for ref decoder in customDecoders where decoder.format.matchesLowercaseExtension(ext)
        {
            return decoder
        }

        return null
    }

    private func registerCustomDecoder(type: *const TypeInfoStruct)
    {
        for ref decoder in BuiltinDecoders where decoder.type == type
        {
            return
        }

        for ref decoder in customDecoders where decoder.type == type
        {
            return
        }

        let itf = unwrap Swag.makeInterface(null, type, IImageDecoder)
        customDecoders.add(ImageDecoder{itf.format(), type, false})
    }

    // Decodes a buffer with one registered decoder type, enforcing the limits of `options`.
    func decode(decoderType: *const TypeInfoStruct, bytes: [..] const u8, options: DecodeOptions, checksGeometry: bool)->Image fail
    {
        try checkDecodeInput(bytes, options)

        // Custom decoders may need a separate probe before they allocate pixels.
        if not checksGeometry and
           options.decodePixels and
           (options.maxPixels or options.maxDecodedBytes)
        {
            var probeOptions = options
            probeOptions.decodePixels   = false
            probeOptions.decodeMetadata = false
            let probe = try decode(decoderType, bytes, probeOptions, checksGeometry)
            try options.checkImage(probe.width, probe.height, probe.pixelFormat)
        }

        // Create a decoder instance
        let ptrDecoder = Memory.new(decoderType)
        defer
        {
            if decoderType.opDrop
            {
                decoderType.opDrop(ptrDecoder)
            }

            Memory.free(ptrDecoder, cast(u64, decoderType.sizeof))
        }

        // The registry only ever holds types that implement the interface, so the table resolves.
        let itf = unwrap Swag.makeInterface(ptrDecoder, decoderType, IImageDecoder)
        return try decodeUsing(itf, bytes, options)
    }

    // Decodes with a selected codec that checks geometry before allocating.
    internal func decodeWith!{T}(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        try checkDecodeInput(bytes, options)
        let decoder = Memory.new!{T}()
        defer Memory.delete(decoder)
        let itf: IImageDecoder = decoder
        return try decodeUsing(itf, bytes, options)
    }

    private func checkDecodeInput(bytes: [..] const u8, options: DecodeOptions) fail
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }
    }

    private func decodeUsing(itf: IImageDecoder, bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        var result = #move try itf.decode(bytes, options)
        try options.checkImage(result.width, result.height, result.pixelFormat)
        if options.decodePixels and not result.isValid()
        {
            fail InvalidFormatError{"decoder returned incomplete pixel storage"}
        }

        return #move result
    }
}

// Decoder registration and extension-selected decoding.
public impl Image
{
    // Registers a decoder type unless it is already present.
    func registerDecoder!{T}()
    {
        #assert(Reflection.hasInterface(#typeof(T), IImageDecoder))
        registerDecoder(#typeof(T))
    }

    // Registers a decoder described by reflection, unless that type is already registered.
    //
    // `type` must implement [[Pixel.IImageDecoder]]. Its format method must return static
    // metadata without reading an instance. Registration updates the module's shared registry;
    // a decoding already in progress keeps using its selected type, including its metadata probe.
    func registerDecoder(type: *const TypeInfoStruct)
    {
        registerCustomDecoder(type)
    }

    // Returns the format read by each registered decoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another decoder
    // afterwards does not change it. Use it to build the format list of an open dialog.
    func decodableFormats()->Array!{ImageFormat}
    {
        var result: #returntype
        result.reserve(BuiltinDecoders.count + customDecoders.count)
        for ref decoder in BuiltinDecoders
        {
            result.add(decoder.format)
        }

        for ref decoder in customDecoders
        {
            result.add(decoder.format)
        }

        return result
    }

    // Returns whether a registered decoder claims the extension of `fileName`.
    func canLoad(fileName: string)->bool => getDecoder(fileName) != null

    // Decodes an encoded buffer with the decoder selected by the extension of `fileName`.
    //
    // No file is opened; `fileName` only selects the decoder. `options` bounds the input and the
    // decoded image. Fails when `bytes` is null, no decoder claims the extension, a limit is
    // exceeded, or the data is malformed or unsupported.
    func decode(fileName: string, bytes: maybe [..] const u8, options: DecodeOptions = {})->Image fail
    {
        if not bytes
        {
            fail InvalidFormatError{"invalid image buffer"}
        }

        let found = getDecoder(fileName)
        if not found
        {
            fail UnsupportedFormatError{"no matching image decoder"}
        }

        // Both the metadata probe and decoding may register more codec types.
        return try decode(found.type, bytes, options, found.checksGeometry)
    }

    // Loads and decodes an image file, selecting the decoder by its extension.
    //
    // `options` bounds the file size and the decoded image. File access errors and decoding
    // failures are reported through `fail`.
    #[Swag.Propagate]
    func load(fileName: string, options: DecodeOptions = {})->Image fail
    {
        let found = getDecoder(fileName)
        if not found
        {
            fail UnsupportedFormatError{"no matching image decoder"}
        }

        let decoderType    = found.type
        let checksGeometry = found.checksGeometry
        var file           = File.MappedFile.open(fileName)
        if options.maxInputBytes and file.size() > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        let region = file.mapAll()
        var result = #move decode(decoderType, region.bytes(), options, checksGeometry)
        return #move result
    }

    // Decodes an image carried inline in a `data:` URI.
    //
    // This is how HTML and SVG documents embed a picture in their own source. Only the base64
    // form is read: `data:image/png;base64,...`. The media type selects the decoder the same way
    // a file extension does, and the payload is decoded with [[Core.Base64.decode]]. A reference
    // that is not an image data URI or names a media type with no decoder reports
    // `UnsupportedFormatError`; a malformed payload reports the codec's own failure.
    func fromDataUri(uri: string, options: DecodeOptions = {})->Image fail
    {
        if not Utf8.startsWith(uri, "data:image/", .Latin1NoCase)
        {
            fail UnsupportedFormatError{"not an image data URI"}
        }

        let marker = Utf8.indexOf(uri, ";base64,")
        if marker == Swag.U64.Max
        {
            fail UnsupportedFormatError{"data URI images must use base64 encoding"}
        }

        // The media type can carry parameters of its own; only its subtype names the format.
        var mediaType = uri[11 until marker]
        let semicolon = Utf8.indexOf(mediaType, ';'_rune)
        if semicolon != Swag.U64.Max
        {
            mediaType = mediaType[0 until semicolon]
        }

        var extension = String.from(mediaType).toLower()
        switch extension.toString()
        {
        case "jpeg": extension = "jpg"
        case "x-icon", "vnd.microsoft.icon": extension = "ico"
        }

        let fileName = #move Format.toString("embedded.%", extension.toString())
        let bytes    = #move try Base64.decode(uri[marker + 8 to], options.maxInputBytes)
        var result   = #move try decode(fileName.toString(), bytes.toSlice(), options)
        return #move result
    }
}
