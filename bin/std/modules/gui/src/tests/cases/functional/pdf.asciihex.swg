#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Packed groups recognize both cases, with scalar handling of spaces and the final digit.
#test
{
    const Encoded         = "0123456789aBcDeF0123456789aBcDeF 0123456789aBcDeF0123456789aBcDeF C> ignored"
    const Pattern: [8] u8 = [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF]
    let decoded = expect decodeAsciiHex(Encoded)
    Swag.require(decoded.count == 33)
    for group in 4
    {
        Swag.require(Slice.equals(decoded.toSlice()[group * 8 until group * 8 + 8], Pattern))
    }

    Swag.require(decoded[32] == 0xC0)
    let spaced = expect decodeAsciiHex(" 0 1 2 3 4 5 6 7 8 9 a B c D e F 0 1 2 3 4 5 6 7 8 9 a B c D e F 0 1 2 3 4 5 6 7 8 9 a B c D e F 0 1 2 3 4 5 6 7 8 9 a B c D e F C> ignored")
    Swag.require(Slice.equals(spaced.toSlice(), decoded.toSlice()))

    let scattered = expect decodeAsciiHex(" a f 1 4 D >")
    Swag.require(Slice.equals(scattered.toSlice(), [0xAF_u8, 0x14, 0xD0]))
}
