//! Format: Image encoder registry.
//! Supported: Extension-selected registration and dispatch for every built-in and user-registered image encoder.
//! Not supported: This file does not write a concrete image format.
//! Role: This file owns format-neutral encoder registration and dispatch.
//
#global #[Swag.StrictSafety]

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
        where ends buf
}

// Built-in entries are immutable and can be dropped with the extension-based API.
// Read the format directly at compile time. Building an interface table here would
// also need the codec's methods, which can call back into the registry.
#[Swag.Compiler]
internal func builtinEncoderFormat!{T}()->ImageFormat
    where drops T
{
    var codec: T
    return codec.IImageEncoder.format()
}

#[Swag.Macro]
private func builtinEncoder!{T}()->ImageEncoder =>
{#run builtinEncoderFormat!{T}(), #typeof(T)}

private const BuiltinEncoders = [
    builtinEncoder!{Bmp.Encoder}(),
    builtinEncoder!{Wbmp.Encoder}(),
    builtinEncoder!{Tga.Encoder}(),
    builtinEncoder!{Jpg.Encoder}(),
    builtinEncoder!{Png.Encoder}(),
    builtinEncoder!{Pcx.Encoder}(),
    builtinEncoder!{Mng.Encoder}(),
    builtinEncoder!{Jng.Encoder}(),
    builtinEncoder!{Gif.Encoder}(),
    builtinEncoder!{Tiff.Encoder}(),
    builtinEncoder!{Ico.Encoder}(),
    builtinEncoder!{Webp.Encoder}(),
    builtinEncoder!{Qoi.Encoder}(),
    builtinEncoder!{Pfm.Encoder}(),
    builtinEncoder!{Dds.Encoder}(),
    builtinEncoder!{Ktx2.Encoder}(),
    builtinEncoder!{Exr.Encoder}(),
    builtinEncoder!{Dpx.Encoder}(),
    builtinEncoder!{Cineon.Encoder}(),
    builtinEncoder!{Sgi.Encoder}(),
    builtinEncoder!{Fits.Encoder!{false}}(),
    builtinEncoder!{Fits.Encoder!{true}}(),
    builtinEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Auto}}(),
    builtinEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Bitmap}}(),
    builtinEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Gray}}(),
    builtinEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Color}}(),
    builtinEncoder!{Pnm.Encoder!{Pnm.EncodeKind.Arbitrary}}(),
    builtinEncoder!{Xpm.Encoder}(),
    builtinEncoder!{Xbm.Encoder}(),
    builtinEncoder!{Ras.Encoder}(),
    builtinEncoder!{Hdr.Encoder}(),
    builtinEncoder!{Xwd.Encoder}(),
    builtinEncoder!{Jp2.Encoder}(),
    builtinEncoder!{Jp2.CodestreamEncoder}(),
    builtinEncoder!{Jxr.Encoder}(),
    builtinEncoder!{Jxl.Encoder}()]

public impl Image
{
    private var customEncoders: SharedList!{ImageEncoder}

    // Returns the registered encoder claiming `fileName`, or `null` when none does.
    private func getEncoder(fileName: string)->maybe *const ImageEncoder
    {
        var storage: String
        let ext = normalizedImageExtension(fileName, ref storage)
        if not ext.count
        {
            return null
        }

        for ref encoder in BuiltinEncoders where encoder.format.matchesLowercaseExtension(ext)
        {
            return encoder
        }

        for encoder in customEncoders where encoder.format.matchesLowercaseExtension(ext)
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
    // metadata without reading an instance. Registration updates the module's shared registry, while
    // other threads can encode: an encoding already in progress keeps using its selected type.
    func registerEncoder(type: *const TypeInfoStruct)
    {
        for ref encoder in BuiltinEncoders where encoder.type == type
        {
            return
        }

        let itf = unwrap Swag.makeInterface(null, type, IImageEncoder)
        customEncoders.addOnce({itf.format(), type}, func|type|(encoder) => encoder.type == type)
    }

    // Returns the format written by each registered encoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another encoder
    // afterwards does not change it. Use it to build the format list of a save dialog.
    func encodableFormats()->Array!{ImageFormat}
        where result from customEncoders
    {
        var result: #returntype
        result.reserve(BuiltinEncoders.count + customEncoders.count())
        for ref encoder in BuiltinEncoders
        {
            result.add(encoder.format)
        }

        for encoder in customEncoders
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

        return try .encodeDataWith(found.type, options)
    }

    // Encodes with a selected codec, without consulting the filename registry.
    internal mtd const encodeWith!{T}(options: maybe any)->ConcatBuffer fail
        where result from nothing
    {
        if not .isValid()
        {
            fail InvalidFormatError{"invalid image"}
        }

        // Made from its type, as a registered codec: the caller of an interface cannot say that it drops a 'T'.
        let type: typeinfo = T
        return try .encodeDataWith(cast(*const TypeInfoStruct, type), options)
    }

    private mtd const encodeDataWith(encoderType: *const TypeInfoStruct, options: maybe any)->ConcatBuffer fail
    {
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

        // The registry only ever holds types that implement the interface, so the table resolves.
        #[Swag.Trusted("The object was made with this type, which implements the interface: no other type is registered")]
        {
            let itf = unwrap Swag.makeInterface(ptrEncoder, encoderType, IImageEncoder)
            return try .encodeUsing(itf, options)
        }
    }

    private mtd const encodeUsing(itf: IImageEncoder, options: maybe any)->ConcatBuffer fail
        where result from nothing
    {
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
    // [[Pixel.Image.encode]]. Encoding and file errors are reported through `fail`. The file is
    // replaced in one step: a failed write leaves the previous one whole.
    mtd const save(fileName: string, options: maybe any = null) fail
    {
        var result = try .encode(fileName, options)
        try File.writeAllBytesAtomic(fileName, result)
    }
}
