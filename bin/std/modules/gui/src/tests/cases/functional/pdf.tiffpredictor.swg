#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

private func checkTiffPrediction(bits, colors: u8, filtered, expected: [..] const u8)
{
    let dictionary = Format.toString("<< /Predictor 2 /Columns 5 /Colors % /BitsPerComponent % >>", colors, bits)
    var parser     = PdfParser{bytes: cast([..] const u8, dictionary.toString())}
    let parameters = expect parser.parseValue()
    var samples: Array!{u8} = filtered
    let storage    = samples.storage()
    expect parser.applyPredictor(ref samples, parameters)
    Swag.require(samples.storage() == storage)
    Swag.require(Slice.equals(samples.toSlice(), expected))
}

// Differencing is per component, with independent rows and unused padding bits.
#test
{
    checkTiffPrediction(1, 1, [0xE8_u8, 0x58], [0xB0_u8, 0x68])
    checkTiffPrediction(2, 1, [0xC8_u8, 0x80, 0x08, 0x80], [0xF5_u8, 0xC0, 0x0A, 0x00])
    checkTiffPrediction(4, 3, [0xFB_u8, 0xD6, 0x8A, 0xCE, 0x02, 0x46, 0x8A, 0xC0, 0x0C, 0xE6, 0x8A, 0xCE, 0x02, 0x46, 0x8A, 0xC0], [0xFB_u8, 0xD5, 0x37, 0x11, 0x73, 0x5D, 0xBF, 0x90, 0x0C, 0xE6, 0x48, 0x22, 0x84, 0x6E, 0xC0, 0xA0])
}

// Big-endian sixteen-bit differences carry from one byte to the next within each sample.
#test
{
    checkTiffPrediction(16,
                        1,
                        [0x00_u8, 0xFF, 0x00, 0x03, 0xFE, 0xFD, 0x00, 0x01, 0x12, 0x34,
                         0xFF, 0x00, 0x03, 0x00, 0x00, 0xFF, 0xFF, 0xF1, 0xFD, 0x11],
                        [0x00_u8, 0xFF, 0x01, 0x02, 0xFF, 0xFF, 0x00, 0x00, 0x12, 0x34,
                         0xFF, 0x00, 0x02, 0x00, 0x02, 0xFF, 0x02, 0xF0, 0x00, 0x01])
}

// A DecodeParms dictionary with no active predictor keeps the inflate result as is.
#test
{
    var parser     = PdfParser{bytes: cast([..] const u8, "<< /Columns 3 >>")}
    let parameters = expect parser.parseValue()
    const Samples: [3] u8 = [29, 55, 246]
    var samples: Array!{u8} = Samples
    let storage = samples.storage()
    expect parser.applyPredictor(ref samples, parameters)
    Swag.require(samples.storage() == storage)
    Swag.require(Slice.equals(samples.toSlice(), Samples))
}
