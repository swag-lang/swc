#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    // One chroma pair covers two luma samples that share their horizontal predictor.
    const Frame: [68] u8 = [
        0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x16, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x02, 0xFF, 0xC3, 0x00, 0x11, 0x0F, 0x00, 0x02, 0x00, 0x04, 0x03,
        0x01, 0x21, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0xFF, 0xDA, 0x00,
        0x0C, 0x03, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x01, 0x00, 0x00, 0x87,
        0x40, 0xA2, 0xAC, 0xA5, 0x2D, 0x3F, 0xFF, 0xD9]
    const Expected: [16] u16 = [
        16381, 16382, 16386, 16384, 16384, 16384, 16388, 16383,
        16382, 16381, 16383, 16386, 16382, 16383, 16387, 16384]
    let layout = Raw.CanonSliceLayout{4, 2, 1, 2, 2}
    var samples: [16] u16
    expect Raw.decodeCanonSmallLossless(Frame, ref layout, samples.buffer)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    var error: Swag.Error
    discard catch Raw.inspectCanonLossless(Frame, ref layout) into error
    Swag.require(error.value() is UnsupportedFormatError)
    let invalid = Raw.CanonSliceLayout{4, 2, 1, 1, 3}
    discard catch Raw.decodeCanonSmallLossless(Frame, ref invalid, samples.buffer) into error
    Swag.require(error.value() is InvalidFormatError)
}
