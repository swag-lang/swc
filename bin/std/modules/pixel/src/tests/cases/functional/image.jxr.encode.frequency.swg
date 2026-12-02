#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Options = Jxr.EncodeOptions{frequency: true}
    var image = Image.create(1088, 960, .Gray8)
    for i in image.byteCount
    {
        image.pixels[i] = cast(u8, (i + i / 1088) & 255)
    }

    let encoded   = expect image.encodeToBytes("frequency.jxr", Options)
    let container = expect Jxr.readContainer(encoded.toSlice())
    let stream    = expect Jxr.readStreamHeader(container.data)
    Swag.require(stream.frequency and stream.offsets.count == 8)

    // The index is tile-major and the stored packets are band-major.
    for band in 4
    {
        Swag.require(stream.offsets[band] < stream.offsets[band + 4])
        if band < 3
        {
            Swag.require(stream.offsets[band + 4] < stream.offsets[band + 1])
        }
    }

    let decoded = expect Image.decode("frequency.jxr", encoded.toSlice())
    Swag.require(decoded.pixelFormat == image.pixelFormat and
                 decoded.width == image.width and
                 decoded.height == image.height)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))

    var rgba = Image.create(29, 21, .RGBA8)
    for i in rgba.byteCount
    {
        rgba.pixels[i] = cast(u8, (i * 13 + i / 37) & 255)
    }

    let packed   = expect rgba.encodeToBytes("frequency-alpha.jxr", Options)
    let unpacked = expect Image.decode("frequency-alpha.jxr", packed.toSlice())
    Swag.require(unpacked.pixelFormat == rgba.pixelFormat and Slice.equals(unpacked.pixels.toSlice(), rgba.pixels.toSlice()))
}
