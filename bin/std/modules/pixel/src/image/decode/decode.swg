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

impl Image
{
    var decoders: Array!{ImageDecoder}

    // Returns the registered decoder claiming `fileName`, or `null` when none does.
    func getDecoder(fileName: string)->maybe *ImageDecoder
    {
        var storage: String
        let ext = normalizedImageExtension(fileName, ref storage)
        if not ext.count
        {
            return null
        }

        for ref decoder in decoders where decoder.format.matchesLowercaseExtension(ext)
        {
            return decoder
        }

        return null
    }

    func registerDecoderEntry(type: *const TypeInfoStruct, checksGeometry: bool)
    {
        for ref decoder in decoders where decoder.type == type
        {
            return
        }

        let itf = unwrap Swag.makeInterface(null, type, IImageDecoder)
        decoders.add(ImageDecoder{itf.format(), type, checksGeometry})
    }

    // Decodes a buffer with one registered decoder type, enforcing the limits of `options`.
    func decode(decoderType: *const TypeInfoStruct, bytes: [..] const u8, options: DecodeOptions, checksGeometry: bool)->Image fail
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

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

        // Decode
        // The registry only ever holds types that implement the interface, so the table resolves.
        let itf    = unwrap Swag.makeInterface(ptrDecoder, decoderType, IImageDecoder)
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
        registerDecoderEntry(type, false)
    }

    // Returns the format read by each registered decoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another decoder
    // afterwards does not change it. Use it to build the format list of an open dialog.
    func decodableFormats()->Array!{ImageFormat}
    {
        var result: #returntype
        result.reserve(decoders.count)
        for ref decoder in decoders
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

// Initialize predefined decoders
#init
{
    Image.registerDecoderEntry(#typeof(Bmp.Decoder), true)
    Image.registerDecoderEntry(#typeof(Tga.Decoder), true)
    Image.registerDecoderEntry(#typeof(Jpg.Decoder), true)
    Image.registerDecoderEntry(#typeof(Png.Decoder), true)
    Image.registerDecoderEntry(#typeof(Gif.SetDecoder), true)
    Image.registerDecoderEntry(#typeof(Tiff.Decoder), true)
    Image.registerDecoderEntry(#typeof(Ico.Decoder), true)
    Image.registerDecoderEntry(#typeof(Webp.Decoder), true)
    Image.registerDecoderEntry(#typeof(Qoi.Decoder), true)
    Image.registerDecoderEntry(#typeof(Wbmp.Decoder), true)
    Image.registerDecoderEntry(#typeof(Xbm.Decoder), true)
    Image.registerDecoderEntry(#typeof(Sgi.Decoder), true)
    Image.registerDecoderEntry(#typeof(Xwd.Decoder), true)
    Image.registerDecoderEntry(#typeof(Fits.Decoder), true)
    Image.registerDecoderEntry(#typeof(Mng.Decoder), true)
    Image.registerDecoderEntry(#typeof(Jng.Decoder), true)
    Image.registerDecoderEntry(#typeof(Dpx.Decoder), true)
    Image.registerDecoderEntry(#typeof(Cineon.Decoder), true)
    Image.registerDecoderEntry(#typeof(Rla.Decoder), true)
    Image.registerDecoderEntry(#typeof(Xpm.Decoder), true)
    Image.registerDecoderEntry(#typeof(Pes.Decoder), true)
    Image.registerDecoderEntry(#typeof(Pict.Decoder), true)
    Image.registerDecoderEntry(#typeof(Pcd.Decoder), true)
    Image.registerDecoderEntry(#typeof(Wpg.Decoder), true)
    Image.registerDecoderEntry(#typeof(Jp2.Decoder), true)
    Image.registerDecoderEntry(#typeof(Jxr.Decoder), true)
    Image.registerDecoderEntry(#typeof(Jxl.Decoder), true)
    Image.registerDecoderEntry(#typeof(Xcf.Decoder), true)
    Image.registerDecoderEntry(#typeof(Sfw.Decoder), true)
    Image.registerDecoderEntry(#typeof(Pnm.Decoder), true)
    Image.registerDecoderEntry(#typeof(Pcx.Decoder), true)
    Image.registerDecoderEntry(#typeof(Ras.Decoder), true)
    Image.registerDecoderEntry(#typeof(Hdr.Decoder), true)
    Image.registerDecoderEntry(#typeof(Psd.Decoder), true)
    Image.registerDecoderEntry(#typeof(Dds.Decoder), true)
    Image.registerDecoderEntry(#typeof(Ktx2.Decoder), true)
    Image.registerDecoderEntry(#typeof(Exr.Decoder), true)
    Image.registerDecoderEntry(#typeof(Raw.Decoder), true)
}
