#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors, Jp2Tier1

private const Expected: [16] s32 = [-105, -107, -105, 25, -107, -103, 23, -99, -97, 77, -45, -27, -5, 69, -101, -115]

// A 4x4 code block from a lossless JP2 encoding, with a marker on each cleanup pass.
#test
{
    const Bytes: [19] u8 = [17, 29, 215, 162, 113, 24, 47, 151, 27, 4, 163, 19, 108, 192, 27, 1, 124, 124, 1]
    var result:  [16] s32
    var segment: [1] Segment = [{bytes: Bytes, passes: 16}]
    expect decodeBlock(result, 4, 4, .LL, 6, 0x20, segment)
    Swag.require(Memory.compare(result.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    segment[0].passes = 1
    expect decodeBlock(result, 4, 4, .LL, 6, 0x20, segment)
    const Coarse: [16] s32 = [-96, -96, -96, 0, -96, -96, 0, -96, -96, 96, 0, 0, 0, 96, -96, -96]
    Swag.require(Memory.compare(result.buffer, Coarse.buffer, #sizeof(Coarse)) == 0)
}

// TERMALL, reset, vertical causality, predictable termination, raw bypass, and SEGSYM.
#test
{
    const Bytes:   [26] u8 = [17, 29, 215, 162, 113, 11, 94, 217, 43, 182, 8, 141, 148, 182, 0, 201, 58, 247, 182, 213, 14, 224, 182, 76, 71, 182]
    const Lengths: [16] u8 = [6, 1, 2, 1, 1, 2, 1, 1, 3, 1, 1, 2, 1, 0, 2, 1]
    var segments: Array!{Segment}
    var offset:   u64
    for length in Lengths
    {
        segments.add(Segment{Bytes[offset until offset + length], 1})
        offset += length
    }

    var result: [16] s32
    expect decodeBlock(result, 4, 4, .LL, 6, 0x3F, segments.toSlice())
    Swag.require(Memory.compare(result.buffer, Expected.buffer, #sizeof(Expected)) == 0)
}

// An untouched block is all zero. Geometry, pass count and SegSym are checked.
#test
{
    var result: [4] s32 = [1, 2, 3, 4]
    var empty:  Array!{Segment}
    expect decodeBlock(result, 2, 2, .HH, 0, 0, empty.toSlice())
    Swag.require(not result[0] and not result[1] and not result[2] and not result[3])

    var outcome: Swag.Error
    catch { try decodeBlock(result, 2, 3, .HH, 0, 0, empty.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    const BadBytes: [1] u8 = [0x55]
    var segment: [1] Segment = [{bytes: BadBytes, passes: 2}]
    catch { try decodeBlock(result, 2, 2, .HH, 1, 0, segment) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    segment[0].passes = 1
    catch { try decodeBlock(result, 2, 2, .HH, 1, 0x20, segment) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
