#global private

using Swag, Core, Core.Errors

struct Expectation
{
    name:     string
    checksum: u32
}

// libjpeg-turbo wrote each picture twice from the same coefficients. The checksums are those of the
// pixels of the interleaved Huffman files. The arithmetic files change the default conditioning.
#test
{
    const Expectations = [
        Expectation{"arithmetic-restart.jpg", 2749579613},
        Expectation{"arithmetic-progressive.jpg", 2099193744},
        Expectation{"arithmetic-separate.jpg", 2837100851},
        Expectation{"separate-scans.jpg", 2837100851}]
    for expected in Expectations
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(expected.name))
        let image = expect Image.decode(expected.name, bytes.toSlice())
        Swag.require(image.width == 41 and image.height == 35 and image.pixelFormat == .BGR8)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == expected.checksum)

        // The reduced decoder leaves these files to the complete one.
        var reduced: Image
        Swag.require(not expect Jpg.decodeReduced(ref reduced, bytes.toSlice(), 8, {}))
    }
}

func findMarker(bytes: [..] const u8, code: u8)->u64
{
    for index in bytes.count - 1
    {
        if bytes[index] == 0xFF and bytes[index + 1] == code
        {
            return index
        }
    }

    return U64.Max
}

func requireInvalid(bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Image.decode("damaged.jpg", bytes) into error
    Swag.require(error.value() is InvalidFormatError)
}

// Damaged conditioning, a missing restart marker, and a missing end are errors.
#test
{
    let original = expect File.readAllBytes(getTestFixturePath("arithmetic-restart.jpg"))
    let define   = findMarker(original.toSlice(), 0xCC)
    let restart  = findMarker(original.toSlice(), 0xD1)
    Swag.require(define != U64.Max and restart != U64.Max)

    var bytes = original
    bytes[define + 5] = 0x12     // The lower bound exceeds the upper one.
    requireInvalid(bytes.toSlice())

    bytes = original
    bytes[define + 4] = 0x24     // Neither a DC nor an AC table.
    requireInvalid(bytes.toSlice())

    bytes = original
    bytes[restart + 1] = 0xD5
    requireInvalid(bytes.toSlice())

    requireInvalid(original.toSlice()[until original.count - 2])
}
