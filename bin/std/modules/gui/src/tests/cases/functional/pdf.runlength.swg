#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Literal and repeated runs share one tightly packed output up to the end marker.
#test
{
    const Encoded: [10] u8 = [2, 0x11, 0x22, 0x33, 255, 0x55, 129, 0xAA, 128, 0xFF]
    let decoded = expect decodeRunLength(Encoded)
    Swag.require(decoded.count == 133)
    Swag.require(Slice.equals(decoded.toSlice()[until 5], [0x11_u8, 0x22, 0x33, 0x55, 0x55]))
    for byte in decoded.toSlice()[5 until decoded.count]
    {
        Swag.require(byte == 0xAA)
    }
}
