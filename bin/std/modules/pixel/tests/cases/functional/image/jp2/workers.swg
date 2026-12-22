#global private

using Swag, Core, Core.Errors

// The code blocks of a large tile are decoded by workers. An error in one of them must refuse the picture.
#test
{
    var image = Image.create(421, 307, .RGB8)
    var seed  = 1_u32
    for ref value in image.pixels
    {
        seed        = (seed * #wrap 1664525) + #wrap 1013904223
        deref value = cast(u8, seed >> 24)
    }

    var encoded = expect image.encodeToBytes("workers.jp2")
    let decoded = expect Image.decode("workers.jp2", encoded.toSlice())
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))

    // The last bytes of the file belong to the body of the last code block. They now hold a marker.
    let last = encoded.count - 40
    encoded[last]     = 0xFF
    encoded[last + 1] = 0xFF
    var error: Swag.Error
    discard catch Image.decode("workers.jp2", encoded.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
