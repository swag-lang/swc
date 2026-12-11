#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

#test
{
    func samplesMatchWithinTwoCodes(actual, expected: [..] const u8)->bool
    {
        if actual.count != expected.count
        {
            return false
        }

        for index in actual.count
        {
            if Math.abs(cast(s32, actual[index]) - cast(s32, expected[index])) > 2
            {
                return false
            }
        }

        return true
    }

    let encoded  = expect File.readAllBytes(getTestFixturePath("jpeg-440-odd.jpg"))
    let expected = expect Image.load(getTestFixturePath("jpeg-440-odd.ppm"))
    let image    = expect Image.decode("jpeg-440-odd.jpg", encoded.toSlice())

    var frameMarker: u64
    for index in encoded.count - 1
    {
        if encoded[index] == 0xFF and encoded[index + 1] == 0xC0
        {
            frameMarker = index
            break
        }
    }

    Swag.require(frameMarker > 0)
    Swag.require(encoded[frameMarker + 11] == 0x12)
    Swag.require(encoded[frameMarker + 14] == 0x11 and encoded[frameMarker + 17] == 0x11)

    Swag.require(image.width == 37 and image.height == 29 and image.pixelFormat == .BGR8)
    Swag.require(expected.width == 37 and expected.height == 29 and expected.pixelFormat == .RGB8)
    let rgb = image.convertedTo(.RGB8)
    Swag.require(samplesMatchWithinTwoCodes(rgb.pixels.toSlice(), expected.pixels.toSlice()))

    var reader = expect ImageReader.decode("jpeg-440-odd.jpg", encoded.toSlice())
    Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].pixelFormat == .BGR8)
    let frame = expect reader.read(0)
    Swag.require(frame.width == 37 and frame.height == 29 and frame.pixelFormat == .BGR8)
    let readerRgb = frame.convertedTo(.RGB8)
    Swag.require(samplesMatchWithinTwoCodes(readerRgb.pixels.toSlice(), expected.pixels.toSlice()))
}
