#global #[Swag.StrictSafety]
#global public

using Core

// Decodes images stored in a form that [[Pixel.Image.decode]] does not read on its own.
//
// An importer names the implementation in [[Prism.ImageDecoder]], so the renderer reads the
// source file directly when it needs the image. The implementation has no instance behind it
// and must not read its own state. Streaming workers call it concurrently.
interface IImageDecoder
{
    // Decodes the bytes of [[Prism.ImageFile]] with the parameters its importer recorded.
    //
    // Fails when either input is malformed or the image exceeds `options`.
    mtd decodeImage(source, parameters: [..] const u8, options: Pixel.DecodeOptions)->Pixel.Image fail
}

// Optional small image for a deferred source whose full cook cannot fit.
//
// Like [[Prism.IImageDecoder]], this implementation has no instance state.
// The image stays local to the view and never replaces the full asset in a cache.
interface IImagePreviewDecoder
{
    // Returns a temporary image no larger than `side` on either axis.
    // Fails on malformed input or when the decoder limits would be exceeded.
    mtd decodePreview(source, parameters: [..] const u8, side: s32, options: Pixel.DecodeOptions)->Pixel.Image fail
}

// How a deferred image is decoded when its bytes are not a standard image file.
struct ImageDecoder
{
    public
    {
        previewBytes: u64     // Decoder workspace for [[Prism.IImagePreviewDecoder]], excluding source and output. Zero disables previews.
        width:  u32     // Width of the decoded image, in pixels.
        height: u32     // Height of the decoded image, in pixels.
    }

    selection:  Gltf.DecoderSelection
    parameters: Array!{u8}
}

impl ImageDecoder
{
    // Selects `T`, an implementation of [[Prism.IImageDecoder]], for an image of a known size.
    //
    // `parameters` is copied and passed to each decode. The name of `T`, `version` and
    // `parameters` identify the cooked image: change the nonzero `version` whenever the same
    // inputs produce different pixels. When the image depends on another file, include
    // the size and modification time of that file in `parameters`.
    func create!{T}(version: u64, width, height: u32, parameters: [..] const u8 = [])->ImageDecoder
    {
        #assert(Reflection.hasInterface(#typeof(T), IImageDecoder))
        Swag.assert(version != 0, "an image decoder needs a nonzero version")
        var result = ImageDecoder{width: width, height: height}
        result.selection = {type: #typeof(T), version: version}
        result.parameters.add(parameters)
        return result
    }

    // Decodes a temporary view of `source`, bounded by `side` on both axes.
    // Fails when no preview decoder is selected or the returned size is invalid.
    mtd const preview(source: [..] const u8, side: s32, options: Pixel.DecodeOptions = {})->Pixel.Image fail
    {
        if not .selection.type or side <= 0
        {
            fail Errors.BadParameterError{"a texture preview needs a decoder and a positive size"}
        }

        let decoder = Swag.makeInterface(null, .selection.type, IImagePreviewDecoder)
        if not decoder
        {
            fail Errors.UnsupportedFormatError{"the image decoder has no reduced decode"}
        }

        var image = try decoder.decodePreview(source, .parameters.toSlice(), side, options)
        if not image.isValid() or image.width > side or image.height > side
        {
            fail Errors.InvalidFormatError{"invalid texture preview size"}
        }

        return #move image
    }

    // Returns whether no decoder is selected.
    mtd const isEmpty()->bool => .selection.type == null

    // Decodes `source` and checks that the image has the recorded size.
    //
    // Safe to call from any thread. A decoder must be selected.
    mtd const decode(source: [..] const u8, options: Pixel.DecodeOptions = {})->Pixel.Image fail
    {
        let decoder = unwrap Swag.makeInterface(null, unwrap .selection.type, IImageDecoder)
        var image   = try decoder.decodeImage(source, .parameters.toSlice(), options)
        if image.width <= 0 or image.height <= 0 or
           cast(u32, image.width) != .width or cast(u32, image.height) != .height
        {
            fail Errors.InvalidFormatError{"a deferred image does not have its recorded size"}
        }

        return #move image
    }
}

internal impl ImageDecoder
{
    mtd const addTo(recipe: *Cook.Recipe)
    {
        .selection.addTo(recipe, "image decoder")
        recipe.addNumber("image decoder width", .width)
        recipe.addNumber("image decoder height", .height)
        recipe.addParameter("image decoder parameters", .parameters.toSlice())
    }
}
