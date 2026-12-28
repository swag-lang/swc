using Core

func orientedCodecPacket(extension: string)->Array!{u8} fail
{
    let input = rearrangeInput(.RGB8, 17, 9)
    Swag.require(Exif.orientationOf(input.metadata.toSlice()) == 6)
    return try input.encodeToBytes(extension)
}

func assertDecodedOrientation(actual, reference: *const Image)
{
    Swag.require(actual.width == 9 and actual.height == 17)
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.alphaMode == reference.alphaMode)
    Swag.require(actual.colorEncoding == reference.colorEncoding and actual.metadata.count == reference.metadata.count)
    Swag.require(Exif.orientationOf(actual.metadata.toSlice()) == 1)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}
