#global private

using Swag, Core, Core.Errors

struct Expectation
{
    name:          string
    width, height: s32
    format:        PixelFormat
    checksum:      u32
}

// Checksums of the stored rows. libjpeg-turbo 3 decoded the pixels, without smoothing the chroma,
// except for the subsampled and separate lossless files: their samples are those of their encoder.
#test
{
    const Expectations = [
        Expectation{"deep-sequential.jpg", 67, 41, .RGB16, 1391086418},
        Expectation{"deep-arithmetic.jpg", 67, 41, .Gray16, 2384612354},
        Expectation{"deep-inks.jpg", 67, 41, .RGB16, 3180470886},
        Expectation{"lossless-restart.jpg", 67, 41, .Gray16, 3689080104},
        Expectation{"lossless-subsampled.jpg", 29, 21, .RGB16, 1440375231},
        Expectation{"lossless-separate.jpg", 29, 21, .BGR8, 3281409521},
        Expectation{"lossless-above.jpg", 67, 41, .BGR8, 2883099506},
        Expectation{"jpeg-deep.tiff", 96, 64, .RGB16, 1466342208}]
    for expected in Expectations
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(expected.name))
        let image = expect Image.decode(expected.name, bytes.toSlice())
        Swag.require(image.width == expected.width and image.height == expected.height)
        Swag.require(image.pixelFormat == expected.format)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == expected.checksum)

        // A probe reports the same layout.
        let reader = expect ImageReader.decode(expected.name, bytes.toSlice())
        Swag.require(reader.info.frames[0].pixelFormat == expected.format)
        Swag.require(reader.info.frames[0].width == expected.width)
    }
}

// The predictor of the scan header changes how the differences are read.
#test
{
    let first = expect Image.load(getTestFixturePath("lossless-above.jpg"))
    for predictor in 1_u8 to 7
    {
        var bytes = expect File.readAllBytes(getTestFixturePath("lossless-above.jpg"))
        let scan  = findScan(bytes.toSlice())
        Swag.require(bytes[scan + 11] == 2)
        bytes[scan + 11] = predictor
        let other = expect Image.decode("predictor.jpg", bytes.toSlice())
        Swag.require(Slice.equals(other.pixels.toSlice(), first.pixels.toSlice()) == (predictor == 2))
    }
}

func findScan(bytes: [..] const u8)->u64
{
    for index in bytes.count - 1
    {
        if bytes[index] == 0xFF and bytes[index + 1] == 0xDA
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

// Damaged scans fail, and the operations on eight-bit frames refuse deeper ones.
#test
{
    let original = expect File.readAllBytes(getTestFixturePath("lossless-above.jpg"))
    let scan     = findScan(original.toSlice())
    for predictor in [0_u8, 8]
    {
        var bytes = original
        bytes[scan + 11] = predictor
        requireInvalid(bytes.toSlice())
    }

    requireInvalid(original.toSlice()[until original.count - 2])
    for name in ["lossless-above.jpg", "deep-sequential.jpg"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        var error:  Swag.Error
        var target: Image
        catch Jpg.decodeRgbInto(ref target, bytes.toSlice()) into error
        Swag.require(error.value() is UnsupportedFormatError)
        Swag.require(not expect Jpg.decodeReduced(ref target, bytes.toSlice(), 8, {}))
    }
}
