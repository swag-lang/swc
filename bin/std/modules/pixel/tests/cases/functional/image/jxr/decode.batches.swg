using Swag, Core, Core.Errors

// A tile of more than two batches is read while workers reconstruct the previous batches.
#test
{
    for format in [PixelFormat.RGB8, .RGBA8, .Gray16]
    {
        var image = Image.create(701, 503, format)
        var seed  = 1_u32
        for ref value, index in image.pixels
        {
            seed        = (seed * #wrap 1664525) + #wrap 1013904223
            deref value = cast(u8, ((index / 97) + (seed >> 28)) & 255)
        }

        for overlap in 3_u8
        {
            let encoded = expect image.encodeToBytes("batches.jxr", Jxr.EncodeOptions{overlap: overlap, interleavedAlpha: format == .RGBA8})
            let decoded = expect Image.decode("batches.jxr", encoded.toSlice())
            Swag.require(decoded.pixelFormat == format and decoded.width == image.width)
            Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))

            // The missing end is noticed after several batches.
            var error: Swag.Error
            discard catch Image.decode("batches.jxr", encoded.toSlice()[until encoded.count - 2000]) into error
            Swag.require(error.value() is InvalidFormatError)
        }
    }
}
