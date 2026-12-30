#global #[Swag.StrictSafety]
#global private

using Core.Compress

#test
{
    var output: [10] u8
    let fill = [0x8C_u8, 6, 7, 255, 255, 42]
    expect Kraken.decompressInto(output[1 until 9], fill)
    Swag.require(output[0] == 0 and output[9] == 0)
    for i in 8
    {
        Swag.require(output[i + 1] == 42)
    }

    let stored = [0xCC_u8, 6, 1, 2, 3, 4]
    expect Kraken.decompressInto(output[until 4], stored)
    Swag.require(Slice.equals(output[until 4], stored[2 to]))
}

// Hand-built streams for the alphabet {A, B}, with one-bit codes.
// Both representations interleave the same three lanes.
#test
{
    const Sparse = [140_u8, 6, 0, 0, 13, 32, 0, 92, 0, 9, 0, 130, 10, 16, 1, 0, 170, 170, 85]
    const Rice   = [140_u8, 6, 0, 0, 14, 32, 0, 92, 0, 10, 176, 21, 65, 164, 32, 1, 0, 170, 170, 85]
    var output: [24] u8
    expect Kraken.decompressInto(output, Sparse)
    Swag.require(Slice.equals(output, cast([..] const u8, "ABABABABABABABABABABABAB")))
    var modern: [24] u8
    expect Kraken.decompressInto(modern, Rice)
    Swag.require(Slice.equals(modern, cast([..] const u8, "ABABABABABABABABABABABAB")))

    var corrupt = Rice
    corrupt[15] = 90
    requireError(try Kraken.decompressInto(output, corrupt), Errors.InvalidFormatError)
}

#test
{
    // One literal followed by fifteen copies of a new fill byte.
    const Runs = [140_u8, 6, 0, 0, 9, 48, 0, 60, 0, 5, 0, 65, 66, 254, 1]
    var expanded: [16] u8
    expect Kraken.decompressInto(expanded, Runs)
    Swag.require(Slice.equals(expanded, cast([..] const u8, "BAAAAAAAAAAAAAAA")))

    // Eight seed bytes and one overlapping match with an extended length.
    const Match = [140_u8, 6, 0, 0, 25, 128, 0, 23, 65, 66, 67, 68, 69, 70, 71, 72,
                   0, 0, 0, 0, 0, 1, 60, 0, 0, 0, 0, 0, 1, 55, 128]
    var output: [80] u8
    expect Kraken.decompressInto(output, Match)
    for i in 10
    {
        Swag.require(Slice.equals(output[i * 8 until i * 8 + 8], cast([..] const u8, "ABCDEFGH")))
    }

    for size in Match.count
    {
        requireError(try Kraken.decompressInto(output, Match[until size]), Errors.InvalidFormatError)
    }

    requireError(try Kraken.decompressInto(output[until 79], Match), Errors.InvalidFormatError)
    requireError(try Kraken.decompressInto(output, output), Errors.BadParameterError)
}

// A delta of one after the seed turns A into B. In direct mode the
// same literal is copied verbatim before the overlapping match.
#test
{
    var block = [140_u8, 6, 0, 0, 26, 128, 0, 24, 65, 66, 67, 68, 69, 70, 71, 72,
                 0, 0, 1, 1, 0, 0, 1, 61, 0, 0, 0, 0, 0, 1, 54, 128]
    var output: [80] u8
    for mode in [128_u8, 136]
    {
        block[5] = mode
        expect Kraken.decompressInto(output, block)
        for i in 9
        {
            let at = (i + 1) * 8
            Swag.require(output[at] == (mode == 128 ? 66 : 1))
            Swag.require(Slice.equals(output[at + 1 until at + 8], cast([..] const u8, "BCDEFGH")))
        }
    }
}

#test
{
    // One Rice alphabet shared by two groups of three Huffman lanes.
    const Split = [140_u8, 6, 0, 0, 22, 64, 0, 188, 0, 18, 176, 21, 65, 164, 32, 5, 0, 0,
                   1, 0, 170, 170, 85, 1, 0, 170, 170, 85]
    var output: [48] u8
    expect Kraken.decompressInto(output, Split)
    Swag.require(Slice.equals(output, cast([..] const u8, "ABABABABABABABABABABABABABABABABABABABABABABABAB")))
    var broken = Split
    broken[15] = 90
    requireError(try Kraken.decompressInto(output, broken), Errors.InvalidFormatError)
}

// A nested literal stream supplies the run value. Both commands follow
// the nested payload and must be read from the remaining outer bytes.
#test
{
    const Runs = [140_u8, 6, 0, 0, 9, 48, 0, 56, 0, 5, 128, 1, 42, 255, 1]
    var output: [15] u8
    expect Kraken.decompressInto(output, Runs)
    for value in output
    {
        Swag.require(value == 42)
    }
}
