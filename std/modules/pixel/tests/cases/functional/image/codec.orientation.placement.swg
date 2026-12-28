#global private

using Core

#test
{
    for extension in ["upright.tiff", "upright.jxl"]
    {
        let packet = expect orientedCodecPacket(extension)
        let expected = expect Image.decode(extension, packet.toSlice(), {orientationPlacement: .Cpu})
        var reader = expect ImageReader.decode(extension, packet.toSlice(), {orientationPlacement: .Auto})
        let actual = expect reader.read(0)
        assertDecodedOrientation(ref actual, ref expected)
        let description = expect Image.decode(extension, packet.toSlice(), {decodePixels: false, orientationPlacement: .Gpu})
        Swag.require(description.width == actual.width and description.height == actual.height and description.pixels.isEmpty())

        var rejected: Swag.Error
        discard catch Image.decode(extension, packet.toSlice(), {maxDecodedBytes: 4, orientationPlacement: .Gpu}) into rejected
        Swag.require(rejected.value() is Errors.UnsupportedFormatError)
    }
}

#test
{
    let path = getTestFixturePath("layout-deflate-tiles-u16be.tiff")
    var reference = expect ImageReader.load(path, {orientationPlacement: .Cpu})
    var reader = expect ImageReader.load(path, {orientationPlacement: .Gpu})
    Swag.require(reader.canReadRegion(0))
    let expected = expect reference.readRegion(0, 5, 3, 30, 25)
    let actual = expect reader.readRegion(0, 5, 3, 30, 25)
    Swag.require(actual.width == 30 and actual.height == 25 and actual.pixelFormat == .RGB16)
    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
}
