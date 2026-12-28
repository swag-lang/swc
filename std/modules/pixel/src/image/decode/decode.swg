//! Format: Image decoder registry.
//! Supported: Signature and extension-hint dispatch for every built-in and user-registered image decoder.
//! Not supported: This file does not parse a concrete image format.
//! Role: This file owns format-neutral decoder registration and dispatch.
//
using Swag, Core, Core.Errors

// One registered decoder: the format it reads, and the type that reads it.
struct ImageDecoder
{
    format:            ImageFormat
    type:              *const TypeInfoStruct
    checksGeometry:    bool
    hasSignatureProbe: bool
}

// Lets a decoder with a distinctive header participate in content-based selection.
//
// This interface is optional and does not change the [[Pixel.IImageDecoder]] contract.
// Implementations inspect a bounded prefix, allocate no storage, and return true only
// when the complete signature identifies their format.
public interface IImageSignatureProbe
{
    // Reports whether `bytes` begins with this decoder's format signature.
    mtd matchesSignature(bytes: [..] const u8)->bool
}

private struct ImageSignaturePattern
{
    offset:     u32
    length:     u8
    value:      u64
    tailOffset: u32
    tailLength: u8
    tailValue:  u64
}

private struct ImageSignature
{
    type:    *const TypeInfoStruct
    pattern: ImageSignaturePattern
}

private const BuiltinImageSignatures = [
    ImageSignature{#typeof(Bmp.Decoder), {0, 2, 0x424D, 0, 0, 0}},
    ImageSignature{#typeof(Jpg.Decoder), {0, 3, 0xFFD8FF, 0, 0, 0}},
    ImageSignature{#typeof(Png.Decoder), {0, 8, 0x89504E470D0A1A0A, 0, 0, 0}},
    ImageSignature{#typeof(Gif.SetDecoder), {0, 6, 0x474946383761, 0, 0, 0}},
    ImageSignature{#typeof(Gif.SetDecoder), {0, 6, 0x474946383961, 0, 0, 0}},
    ImageSignature{#typeof(Tiff.Decoder), {0, 4, 0x49492A00, 0, 0, 0}},
    ImageSignature{#typeof(Tiff.Decoder), {0, 4, 0x4D4D002A, 0, 0, 0}},
    ImageSignature{#typeof(Tiff.Decoder), {0, 4, 0x49492B00, 0, 0, 0}},
    ImageSignature{#typeof(Tiff.Decoder), {0, 4, 0x4D4D002B, 0, 0, 0}},
    ImageSignature{#typeof(Webp.Decoder), {0, 4, 0x52494646, 8, 4, 0x57454250}},
    ImageSignature{#typeof(Icns.Decoder), {0, 4, 0x69636E73, 0, 0, 0}},
    ImageSignature{#typeof(Qoi.Decoder), {0, 4, 0x716F6966, 0, 0, 0}},
    ImageSignature{#typeof(Sgi.Decoder), {0, 2, 0x01DA, 0, 0, 0}},
    ImageSignature{#typeof(Sgi.Decoder), {0, 2, 0xDA01, 0, 0, 0}},
    ImageSignature{#typeof(Fits.Decoder), {0, 8, 0x53494D504C452020, 8, 1, 0x3D}},
    ImageSignature{#typeof(Jp2.Decoder), {0, 8, 0x0000000C6A502020, 8, 4, 0x0D0A870A}},
    ImageSignature{#typeof(Jp2.Decoder), {0, 4, 0xFF4FFF51, 0, 0, 0}},
    ImageSignature{#typeof(Jxl.Decoder), {0, 2, 0xFF0A, 0, 0, 0}},
    ImageSignature{#typeof(Jxl.Decoder), {0, 8, 0x0000000C4A584C20, 8, 4, 0x0D0A870A}},
    ImageSignature{#typeof(Xcf.Decoder), {0, 8, 0x67696D7020786366, 8, 1, 0x20}},
    ImageSignature{#typeof(Psd.Decoder), {0, 4, 0x38425053, 0, 0, 0}},
    ImageSignature{#typeof(Dds.Decoder), {0, 4, 0x44445320, 0, 0, 0}},
    ImageSignature{#typeof(Ktx2.Decoder), {0, 8, 0xAB4B5458203230BB, 0, 0, 0}},
    ImageSignature{#typeof(Ktx.Decoder), {0, 8, 0xAB4B5458203131BB, 0, 0, 0}},
    ImageSignature{#typeof(Pvr.Decoder), {0, 4, 0x50565203, 0, 0, 0}},
    ImageSignature{#typeof(Pvr.Decoder), {44, 4, 0x50565221, 0, 0, 0}},
    ImageSignature{#typeof(Astc.Decoder), {0, 4, 0x13ABA15C, 0, 0, 0}},
    ImageSignature{#typeof(Exr.Decoder), {0, 4, 0x762F3101, 0, 0, 0}},
    ImageSignature{#typeof(Dpx.Decoder), {0, 4, 0x53445058, 0, 0, 0}},
    ImageSignature{#typeof(Dpx.Decoder), {0, 4, 0x58504453, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5031, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5032, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5033, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5034, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5035, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5036, 0, 0, 0}},
    ImageSignature{#typeof(Pnm.Decoder), {0, 2, 0x5037, 0, 0, 0}},
    ImageSignature{#typeof(Hdr.Decoder), {0, 8, 0x233F52414449414E, 8, 2, 0x4345}},
    ImageSignature{#typeof(Hdr.Decoder), {0, 6, 0x233F52474245, 0, 0, 0}},
    ImageSignature{#typeof(Ras.Decoder), {0, 4, 0x59A66A95, 0, 0, 0}},
    ImageSignature{#typeof(Ras.Decoder), {0, 4, 0x956AA659, 0, 0, 0}},
    ImageSignature{#typeof(Wpg.Decoder), {0, 4, 0xFF575043, 0, 0, 0}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 4, 0x01000000, 40, 4, 0x20454D46}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 4, 0xD7CDC69A, 0, 0, 0}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 6, 0x010009000003, 0, 0, 0}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 6, 0x010009000001, 0, 0, 0}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 6, 0x020009000003, 0, 0, 0}},
    ImageSignature{#typeof(Metafile.Decoder), {0, 6, 0x020009000001, 0, 0, 0}},
    ImageSignature{#typeof(Sfw.Decoder), {0, 6, 0x534657393441, 0, 0, 0}}]

private struct DecoderMatch
{
    decoder:   maybe *const ImageDecoder
    ambiguous: bool
}

// Checks that `size` bytes remain between `ptr` and `last`.
#[Swag.Inline]
internal func checkBuffer(ptr, last: [*] const u8, size: u64) fail
{
    if ptr > last or size > cast(u64, last - ptr)
    {
        fail InvalidFormatError{"invalid source buffer"}
    }
}

// Fails when `bytes` holds less than `size` bytes.
#[Swag.Inline]
internal func checkBytes(bytes: [..] const u8, size: u64) fail
{
    if size > bytes.count
    {
        fail InvalidFormatError{"invalid source buffer"}
    }
}

// Runs a decoding step once per lane. Lanes must write to disjoint memory.
internal func runLanes!{T}(work: *T, lanes: u32, step: func(*T, u32, u32) fail) fail
{
    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        jobs.spawn(func|work, lane, lanes, step|() fail
        {
            try step(work, lane, lanes)
        })
    }

    try step(work, 0, lanes)
    try jobs.join()
}

private func readSignatureValue(bytes: [..] const u8, offset: u32, length: u8)->u64
{
    var value: u64
    for index in length
    {
        value = (value << 8) | bytes[offset + cast(u32, index)]
    }

    return value
}

private func matchesSignature(bytes: [..] const u8, signature: ImageSignaturePattern)->bool
{
    if bytes.count < cast(u64, signature.offset) + signature.length
    {
        return false
    }

    if readSignatureValue(bytes, signature.offset, signature.length) != signature.value
    {
        return false
    }

    if not signature.tailLength
    {
        return true
    }

    if bytes.count < cast(u64, signature.tailOffset) + signature.tailLength
    {
        return false
    }

    return readSignatureValue(bytes, signature.tailOffset, signature.tailLength) == signature.tailValue
}

#[Swag.Compiler]
private func builtinSignatureCount!{T}()->u64
{
    var result: u64
    for signature in BuiltinImageSignatures where signature.type == #typeof(T)
    {
        result += 1
    }

    return result
}

#[Swag.Compiler]
private func builtinSignatures!{T, Count: u64}()->[Count] ImageSignaturePattern
{
    var result: #returntype
    var index:  u64
    for signature in BuiltinImageSignatures where signature.type == #typeof(T)
    {
        result[index] = signature.pattern
        index         += 1
    }

    return result
}

internal func matchesBuiltinSignature!{T}(bytes: [..] const u8)->bool
{
    const Count = #run builtinSignatureCount!{T}()
    #static if Count != 0
    {
        const Signatures = #run builtinSignatures!{T, Count}()
        for signature in Signatures where matchesSignature(bytes, signature)
        {
            return true
        }
    }

    return false
}

private func hasSignatureProbe(type: *const TypeInfoStruct)->bool
{
    let interfaceType: typeinfo = IImageSignatureProbe
    for implemented in type.interfaces
    {
        if implemented.pointedType
        {
            if implemented.pointedType.crc == interfaceType.crc
            {
                return true
            }
        }
        else if implemented.name == interfaceType.fullname
        {
            return true
        }
    }

    return false
}

// Selects the block format that universal textures, KTX2 BasisLZ and UASTC, transcode to.
public enum CompressedTextureTarget
{
    BC7         // BC7 blocks, for desktop GPUs.
    ASTC4x4     // ASTC 4x4 LDR blocks, for mobile GPUs; UASTC keeps its exact decoding.
    ETC2        // ETC2 RGB blocks, or ETC2 RGBA blocks when the texture has alpha.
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

        // Caps estimated live storage retained by [[Pixel.ImageReader]].
        //
        // The estimate includes encoded input, the public frame index, the decoder value, and active animation buffers.
        // Decoder-private indexes and scratch storage are not included. Set this to zero to remove the aggregate limit.
        maxRetainedBytes: u64 = 1073741824

        keepJpegGrayscale   = false     // Decode single-component JPEG frames into [[Pixel.PixelFormat.Gray8]].
        keepJpegRgbSamples  = false     // Read a three-component JPEG's stored samples as RGB, repeating subsampled values as needed. Adobe APP14 takes precedence.
        useExrDisplayWindow = false     // Project OpenEXR samples into their display window, filling missing pixels with zero. By default, return the data window.
        useDisplayColors    = false     // Convert integer samples to sRGB when their file describes other colors, as [[Pixel.Image.convertToDisplayColors]] does.
        useDisplayRange     = false     // Map the finite measurements of grayscale FITS and TIFF files linearly to [0, 1] for display. By default, return physical values.

        // Selects the processor for turning decoded TIFF and JPEG XL pixels upright.
        // Metadata-only reads and frames already upright do not need a device.
        orientationPlacement = Swag.ComputePlacement.Auto

        // Selects the processor for converting DDS YUY2/UYVY, standard eight-bit JPEG YCbCr and WebP VP8 to color pixels.
        // JPEG and WebP decode and reconstruct samples on the CPU. Auto uses the CPU for conversion.
        yuvPlacement = Swag.ComputePlacement.Auto

        // Selects the processor for expanding BC1 through BC7, ETC2, EAC, first-generation PVRTC, ASTC or Basis Universal blocks.
        // ASTC parses the block on the CPU and synthesizes texels on the selected processor.
        // UASTC LDR uses an exact CPU transcode to ASTC before GPU synthesis.
        // BasisLZ ETC1S decodes codebooks and slices on the CPU before GPU synthesis.
        // Decoded channel formats and bits match native decoding.
        // Auto uses the CPU for block expansion. Metadata and compressed reads need no device.
        blockPlacement = Swag.ComputePlacement.Auto

        // Block format that [[Pixel.ImageReader.readCompressedTexture]] transcodes BasisLZ (ETC1S)
        // and UASTC textures to.
        transcodeTarget = CompressedTextureTarget.BC7

        // Selects the processor for mapping PNG palette indices to RGB8 or RGBA8.
        // The CPU validates and unfilters the scanlines. The GPU also unpacks noninterlaced 1/2/4-bit indices.
        // Auto uses the CPU for all stages.
        palettePlacement = Swag.ComputePlacement.Auto

        // Selects the processor for PNG and APNG noninterlaced packed grayscale, 16-bit byte order,
        // and non-palette transparency keys.
        // Auto uses the CPU. Metadata and samples already in native order need no device.
        samplePlacement = Swag.ComputePlacement.Auto

        // Selects the processor for compositing APNG and WebP frame rectangles in ImageReader.
        // GPU Replace takes straight RGBA8 or BGRA8 into RGBA8. Over takes straight RGBA8 into RGBA8.
        // Auto uses the CPU.
        frameCompositionPlacement = Swag.ComputePlacement.Auto
    }

    // A decoder leaves out a color profile that it cannot read, instead of failing.
    internal skipsDamagedProfile = false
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

    // Checks whether retained storage plus a pending allocation fits this decode option's total budget.
    //
    // Pass estimates in bytes. Zero for [[Pixel.DecodeOptions.maxRetainedBytes]] removes the limit.
    public mtd const checkRetainedBytes(retainedBytes, additionalBytes: u64) fail
    {
        if not .maxRetainedBytes
        {
            return
        }

        if retainedBytes > .maxRetainedBytes
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        if additionalBytes > .maxRetainedBytes - retainedBytes
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }
    }
}

// Defines a registered image decoder for encoded bytes.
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
        where ends me
        where waits
}

// Built-in entries are immutable and can be dropped with the extension-based API.
// Read the format directly at compile time. Building an interface table here would
// also need the codec's methods, which can call back into the registry.
#[Swag.Compiler]
internal func builtinDecoderFormat!{T}()->ImageFormat
{
    var codec: T
    return codec.IImageDecoder.format()
}

#[Swag.Macro]
private func builtinDecoder!{T}()->ImageDecoder =>
{#run builtinDecoderFormat!{T}(), #typeof(T), true, false}

private const BuiltinDecoders = [
    builtinDecoder!{Bmp.Decoder}(),
    builtinDecoder!{Tga.Decoder}(),
    builtinDecoder!{Jpg.Decoder}(),
    builtinDecoder!{Png.Decoder}(),
    builtinDecoder!{Gif.SetDecoder}(),
    builtinDecoder!{Tiff.Decoder}(),
    builtinDecoder!{Ico.Decoder}(),
    builtinDecoder!{Icns.Decoder}(),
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
    builtinDecoder!{Metafile.Decoder}(),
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
    builtinDecoder!{Ktx.Decoder}(),
    builtinDecoder!{Pvr.Decoder}(),
    builtinDecoder!{Astc.Decoder}(),
    builtinDecoder!{Exr.Decoder}(),
    builtinDecoder!{Raw.Decoder}()]

private func builtinDecoder(type: *const TypeInfoStruct)->maybe *const ImageDecoder
{
    for ref decoder in BuiltinDecoders where decoder.type == type
    {
        return decoder
    }

    return null
}

impl Image
{
    private var customDecoders: SharedList!{ImageDecoder}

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

        for decoder in customDecoders where decoder.format.matchesLowercaseExtension(ext)
        {
            return decoder
        }

        return null
    }

    // The short BMP and Netpbm prefixes can also begin ordinary text. Discovery of an
    // unknown file needs the recognizable header that follows those prefixes.
    private func matchesDiscoveryHeader(bytes: [..] const u8, decoderType: *const TypeInfoStruct)->bool
    {
        if decoderType == #typeof(Bmp.Decoder)
        {
            return Bmp.hasBitmapHeader(bytes)
        }

        if decoderType == #typeof(Pnm.Decoder)
        {
            return Pnm.hasAnymapHeader(bytes)
        }

        return true
    }

    private func matchDecoderSignature(bytes: [..] const u8,
                                       extensionMatch: maybe *const ImageDecoder)->DecoderMatch
    {
        var selected:     maybe *const ImageDecoder
        var selectedType: maybe *const TypeInfoStruct
        var matchedCount: u32
        var extensionMatched = false

        for signatureIndex in BuiltinImageSignatures.count
        {
            let signature = BuiltinImageSignatures[signatureIndex]
            if not matchesSignature(bytes, signature.pattern)
            {
                continue
            }

            var matchedEarlierSignature = false
            for earlierIndex in signatureIndex
            {
                let earlier = BuiltinImageSignatures[earlierIndex]
                if earlier.type == signature.type and matchesSignature(bytes, earlier.pattern)
                {
                    matchedEarlierSignature = true
                    break
                }
            }

            if matchedEarlierSignature
            {
                continue
            }

            let decoder = builtinDecoder(signature.type)
            if not decoder
            {
                continue
            }

            selectedType     = signature.type
            selected         = decoder
            matchedCount     += 1
            extensionMatched = extensionMatched or (extensionMatch and extensionMatch.type == signature.type)
        }

        for decoder in customDecoders
        {
            if not decoder.hasSignatureProbe
            {
                continue
            }

            let probe = unwrap Swag.makeInterface(null, decoder.type, IImageSignatureProbe)
            if not probe.matchesSignature(bytes) or (selectedType and selectedType == decoder.type)
            {
                continue
            }

            selectedType     = decoder.type
            selected         = decoder
            matchedCount     += 1
            extensionMatched = extensionMatched or (extensionMatch and extensionMatch.type == decoder.type)
        }

        if matchedCount > 1
        {
            if extensionMatch and extensionMatched
            {
                return {decoder: extensionMatch}
            }

            return {ambiguous: true}
        }

        if matchedCount == 1
        {
            return {decoder: selected}
        }

        return {}
    }

    func selectDecoder(fileName: string, bytes: [..] const u8)->*const ImageDecoder fail
        where result from nothing
    {
        let extensionMatch = getDecoder(fileName)
        let signature      = matchDecoderSignature(bytes, extensionMatch)
        if let decoder = signature.decoder
        {
            return decoder
        }

        if signature.ambiguous
        {
            fail InvalidFormatError{"image signature matches multiple registered formats"}
        }

        if extensionMatch
        {
            return extensionMatch
        }

        fail UnsupportedFormatError{"no matching image decoder"}
    }

    private func registerCustomDecoder(type: *const TypeInfoStruct)
    {
        for ref decoder in BuiltinDecoders where decoder.type == type
        {
            return
        }

        let itf = unwrap Swag.makeInterface(null, type, IImageDecoder)
        customDecoders.addOnce({itf.format(), type, false, hasSignatureProbe(type)}, func|type|(decoder) => decoder.type == type)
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
        var result = #move try itf.decode(bytes, options.withoutDisplayColors())
        try options.checkImage(result.width, result.height, result.pixelFormat)
        if options.decodePixels and not result.isValid()
        {
            fail InvalidFormatError{"decoder returned incomplete pixel storage"}
        }

        options.finishColors(ref result)

        return #move result
    }
}

// Decoder registration and content-selected decoding.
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
    // metadata without reading an instance. Registration updates the module's shared registry, while
    // other threads can decode: a decoding already in progress keeps using its selected type, including
    // its metadata probe.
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
        result.reserve(BuiltinDecoders.count + customDecoders.count())
        for ref decoder in BuiltinDecoders
        {
            result.add(decoder.format)
        }

        for decoder in customDecoders
        {
            result.add(decoder.format)
        }

        return result
    }

    // Returns whether a registered decoder claims the extension of `fileName`.
    func canLoad(fileName: string)->bool => getDecoder(fileName) != null

    // Identifies the image format from the first 4 KiB of `bytes` using registered signatures.
    //
    // Returns false when the prefix is empty, insufficient, or matches several formats.
    // On success, `format` receives the codec's static metadata when provided. On failure it is
    // left untouched. The probe opens no file and does not validate or decode the image payload.
    func tryDetectFormat(bytes: [..] const u8, format: maybe *ImageFormat = null)->bool
    {
        let head = bytes[until Math.min(bytes.count, 4096)]
        if let decoder = matchDecoderSignature(head, null).decoder where matchesDiscoveryHeader(head, decoder.type)
        {
            if format
            {
                deref format = decoder.format
            }

            return true
        }

        return false
    }

    // Decodes an encoded buffer with the decoder selected by its content, using `fileName` as a hint.
    //
    // No file is opened. A unique registered signature takes precedence over the extension; the
    // extension breaks ties and remains the fallback for formats without a distinctive signature.
    // `options` bounds the input and decoded image. Fails when `bytes` is null, no decoder accepts
    // the content or extension, the signature is ambiguous, a limit is exceeded, or data is invalid.
    func decode(fileName: string, bytes: maybe [..] const u8, options: DecodeOptions = {})->Image fail
    {
        if not bytes
        {
            fail InvalidFormatError{"invalid image buffer"}
        }

        let found = try selectDecoder(fileName, bytes)
        return try decode(found.type, bytes, options, found.checksGeometry)
    }

    // Decodes an encoded buffer by a unique registered signature.
    //
    // Formats without a distinctive registered signature require the filename overload because
    // their headers are ambiguous or depend on a filename extension.
    func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail
    {
        let found = try selectDecoder("", bytes)
        return try decode(found.type, bytes, options, found.checksGeometry)
    }

    // Loads and decodes an image file, selecting the decoder by its content and extension hint.
    //
    // `options` bounds the file size and the decoded image. File access errors and decoding
    // failures are reported through `fail`.
    #[Swag.Propagate]
    func load(fileName: string, options: DecodeOptions = {})->Image fail
    {
        var file = File.MappedFile.open(fileName)
        if options.maxInputBytes and file.size() > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        let region = file.mapAll()
        return .decode(fileName, region.bytes(), options)
    }

    // Decodes an image carried inline in a `data:` URI.
    //
    // This is how HTML and SVG documents embed a picture in their own source. Only the base64
    // form is read: `data:image/png;base64,...`. The media type is an extension hint; a unique
    // registered signature takes precedence. The payload is decoded with [[Core.Base64.decode]].
    // A reference that is not an image data URI or names a media type with no matching decoder
    // reports `UnsupportedFormatError`; malformed data reports the codec's own failure.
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
