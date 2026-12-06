//! Format: Image encoder registry.
//! Supported: Extension-selected registration and dispatch for every built-in and user-registered image encoder.
//! Not supported: This file does not write a concrete image format.
//! Role: This file owns format-neutral encoder registration and dispatch.
//
using Swag, Core, Core.Errors

// One registered encoder: the format it writes, and the type that writes it.
struct ImageEncoder
{
    format: ImageFormat
    type:   *const TypeInfoStruct
}

// Defines an encoder selected by filename extension.
public interface IImageEncoder
{
    // Describes the format this encoder writes.
    //
    // The registry stores the result once, at registration, and derives extension
    // matching from it. It is called on an encoder with no instance behind it, so it
    // must return a constant and must not read the encoder's own state.
    mtd format()->ImageFormat

    // Appends an encoded image to `buf`.
    //
    // `opt` is `null` for defaults or points to the encoder-specific options
    // structure. Fails for invalid images or unsupported dimensions/formats.
    mtd encode(buf: *ConcatBuffer, img: Image, opt: maybe any) fail
}

public impl Image
{
    private var encoders: Array!{ImageEncoder}

    // Returns the registered encoder claiming `fileName`, or `null` when none does.
    private func getEncoder(fileName: string)->maybe *const ImageEncoder
    {
        var storage: String
        let ext = normalizedImageExtension(fileName, ref storage)
        if not ext.count
        {
            return null
        }

        for ref encoder in encoders where encoder.format.matchesLowercaseExtension(ext)
        {
            return encoder
        }

        return null
    }

    // Registers an encoder type unless it is already present.
    func registerEncoder!{T}()
    {
        #assert(Reflection.hasInterface(#typeof(T), IImageEncoder))
        registerEncoder(#typeof(T))
    }

    // Registers an encoder described by reflection, unless that type is already registered.
    //
    // `type` must implement [[Pixel.IImageEncoder]]. Its format method must return static
    // metadata without reading an instance. Registration updates the module's shared registry;
    // an encoding already in progress keeps using its selected type.
    func registerEncoder(type: *const TypeInfoStruct)
    {
        for ref encoder in encoders where encoder.type == type
        {
            return
        }

        let itf = unwrap Swag.makeInterface(null, type, IImageEncoder)
        encoders.add(ImageEncoder{itf.format(), type})
    }

    // Returns the format written by each registered encoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another encoder
    // afterwards does not change it. Use it to build the format list of a save dialog.
    func encodableFormats()->Array!{ImageFormat}
    {
        var result: #returntype
        result.reserve(encoders.count)
        for ref encoder in encoders
        {
            result.add(encoder.format)
        }

        return result
    }

    // Returns whether a registered encoder claims the extension of `fileName`.
    func canSave(fileName: string)->bool => getEncoder(fileName) != null

    // Encodes the image to an owned segmented memory buffer.
    //
    // `fileName` selects the encoder by extension; no file is opened. `options` is `null` for
    // the encoder defaults, or the encoder's own options value, such as
    // [[Pixel.Png.EncodeOptions]]. A premultiplied image is converted to straight alpha first.
    // Fails if the image is invalid, no encoder accepts the extension, or the encoder rejects
    // the image.
    mtd const encode(fileName: string, options: maybe any = null)->ConcatBuffer fail
    {
        if not .isValid()
        {
            fail InvalidFormatError{"invalid image"}
        }

        let found = getEncoder(fileName)
        if not found
        {
            fail UnsupportedFormatError{"no matching image encoder"}
        }

        // Codec code may register more encoders and relocate the registry.
        let encoderType = found.type

        // Create an encoder instance
        let ptrEncoder = Memory.new(encoderType)
        defer
        {
            if encoderType.opDrop
            {
                encoderType.opDrop(ptrEncoder)
            }

            Memory.free(ptrEncoder, cast(u64, encoderType.sizeof))
        }

        // Encode
        // The registry only ever holds types that implement the interface, so the table resolves.
        let itf = unwrap Swag.makeInterface(ptrEncoder, encoderType, IImageEncoder)
        var result: #returntype
        if .alphaMode == .Premultiplied
        {
            let straight = .convertedAlphaTo(.Straight)
            try itf.encode(ref result, straight, options)
        }
        else
        {
            try itf.encode(ref result, me, options)
        }

        return result
    }

    // Encodes the image to one contiguous owned block.
    //
    // Selection works exactly as in [[Pixel.Image.encode]]. This is what a caller handing the
    // bytes to something that wants a single slice asks for — a clipboard medium, a drag payload,
    // a request body — rather than flattening the segmented buffer itself every time.
    mtd const encodeToBytes(fileName: string, options: maybe any = null)->Array!{u8} fail
    {
        var buffer = try .encode(fileName, options)
        return buffer.moveToArray()
    }

    // Encodes the image and writes it to `fileName`.
    //
    // The extension of `fileName` selects the encoder, and `options` is interpreted as by
    // [[Pixel.Image.encode]]. Encoding and file errors are reported through `fail`.
    mtd const save(fileName: string, options: maybe any = null) fail
    {
        var result = try .encode(fileName, options)
        try File.writeAllBytes(fileName, result)
    }
}

// Initialize predefined encoders
#init
{
    Image.registerEncoder!{Bmp.Encoder}()
    Image.registerEncoder!{Wbmp.Encoder}()
    Image.registerEncoder!{Tga.Encoder}()
    Image.registerEncoder!{Jpg.Encoder}()
    Image.registerEncoder!{Png.Encoder}()
    Image.registerEncoder!{Pcx.Encoder}()
    Image.registerEncoder!{Mng.Encoder}()
    Image.registerEncoder!{Jng.Encoder}()
    Image.registerEncoder!{Gif.Encoder}()
    Image.registerEncoder!{Tiff.Encoder}()
    Image.registerEncoder!{Ico.Encoder}()
    Image.registerEncoder!{Webp.Encoder}()
    Image.registerEncoder!{Qoi.Encoder}()
    Image.registerEncoder!{Pfm.Encoder}()
    Image.registerEncoder!{Dds.Encoder}()
    Image.registerEncoder!{Ktx2.Encoder}()
    Image.registerEncoder!{Exr.Encoder}()
    Image.registerEncoder!{Dpx.Encoder}()
    Image.registerEncoder!{Cineon.Encoder}()
    Image.registerEncoder!{Sgi.Encoder}()
    Image.registerEncoder!{Fits.Encoder!{false}}()
    Image.registerEncoder!{Fits.Encoder!{true}}()
    Image.registerEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Auto}}()
    Image.registerEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Bitmap}}()
    Image.registerEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Gray}}()
    Image.registerEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Color}}()
    Image.registerEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Arbitrary}}()
    Image.registerEncoder!{Xpm.Encoder}()
    Image.registerEncoder!{Xbm.Encoder}()
    Image.registerEncoder!{Ras.Encoder}()
    Image.registerEncoder!{Hdr.Encoder}()
    Image.registerEncoder!{Xwd.Encoder}()
    Image.registerEncoder!{Jp2.Encoder}()
    Image.registerEncoder!{Jp2.CodestreamEncoder}()
    Image.registerEncoder!{Jxr.Encoder}()
    Image.registerEncoder!{Jxl.Encoder}()
}
