#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

struct HeaderCase
{
    encoded: string
    width:   s32
}

// OpenJPEG coded each tile of a ramp on its own. The streams join the tiles, whose settings differ.
const Cases: [6] HeaderCase = [
    // The second tile replaces the coding style, the quantization and the region of interest.
    {"/0//UQApAAAAAAAQAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/kAAKAAAAAABcAAH/k8+0GAejF/ewv8PqBZ+ALD7QUAycK8vPEIUda88MG58Cyc/ANn4B0PtCQCMalVOuiqGf0CcmVx8BPJjcbJqK3FU79+7QHwDc8fvcjM4CL/+QAAoAAQAAAG0AAf9SAAwAAAABAAEEBAAB/1wAB0BASEhQ/14ABQAAB/+Tz7RIDZszCGtRJJYUag6Lyagv5c7bx9obPwDofaEAFgGH4mHj5mlHJhdS9R0f0aN2lun5m5Gv9JYrDHnauguBdaf/2Q==", 16},

    // The component markers of the second tile win over its common ones.
    {"/0//UQApAAAAAAAQAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/kAAKAAAAAABcAAH/k8+0GAejF/ewv8PqBZ+ALD7QUAycK8vPEIUda88MG58Cyc/ANn4B0PtCQCMalVOuiqGf0CcmVx8BPJjcbJqK3FU79+7QHwDc8fvcjM4CL/+QAAoAAQAAAH4AAf9SAAwAAAABAAIEBAAB/1wACkBASEhQSEhQ/1MACQAAAQQEAAH/XQAIAEBASEhQ/5PPtEgNmzMIa1EklhRqDovJqC/lztvH2hs/AOh9oQAWAYfiYePmaUcmF1L1HR/Ro3aW6fmbka/0lisMedq6C4F1p//Z", 16},

    // Packed packet headers are in two segments out of order, which split the header of the first tile.
    {"/0//UQApAAAAAAAQAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/YAAMAbT4AAAAA8+07P9gAAgAAAAAA8//kAAKAAAAAABMAAH/kxDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//5AACgABAAAASQAB/5MEnuuqNU5lu9asporTqJAnR2J/wrNmJtlSepQ2n/4vHf9UBcDUCjMx97QtiJZY6qEfmOvbVVVUuA6rH//Z", 16},
    {"/0//UQApAAAAAAAQAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAABZAAH/YQAFAbT4/2EABADP/5MQ263ePTPzfwhyRCKdqwYR73TLtwPMwmrXNllICR2MVKUb2o2jMm/dS1CMfQ/2hb73qlfS7Z8OrNk+MTiJv/+QAAoAAQAAAFEAAf9hAAYAz7Ts/5MEnuuqNU5lu9asporTqJAnR2J/wrNmJtlSepQ2n/4vHf9UBcDUCjMx97QtiJZY6qEfmOvbVVVUuA6rH//Z", 16},

    // Padding follows the end marker.
    {"/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABPAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//9kACg==", 8},

    // The block announces six passes below its last bit plane.
    {"/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAABPAAH/k8/M+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//9k=", 8}]

func assertRamp(encoded: string, width: s32)
{
    let bytes = expect Base64.decode(encoded)
    let image = expect Image.decode("ramp.j2k", bytes.toSlice())
    assertImage(image, width, 8, .Gray8)
    for y in 8_u64
    {
        for x in cast(u64, width)
        {
            Swag.require(image.pixels[(7 - y) * cast(u64, width) + x] == (x * 13 + y * 29) % 200 + 20)
        }
    }
}

#test
{
    for entry in Cases
    {
        assertRamp(entry.encoded, entry.width)
    }
}

// A damaged run of packed headers is refused.
#test
{
    const PackedMarker: [2] u8 = [0xFF, 0x60]
    let bytes = expect Base64.decode(Cases[2].encoded)

    // The first segment is the second part of the run. Both now have the same position.
    var duplicate = #copy bytes
    let first     = Slice.findSubslice(duplicate.toSlice(), PackedMarker)
    duplicate[first + 4] = 0
    requireError(try Image.decode("duplicate.j2k", duplicate.toSlice()), InvalidFormatError)

    // The size of the first run exceeds the segments.
    var oversized = #copy bytes
    let second    = first + 2 + Slice.findSubslice(oversized.toSlice()[first + 2 to], PackedMarker)
    oversized[second + 5] = 0x7F
    requireError(try Image.decode("oversized.j2k", oversized.toSlice()), InvalidFormatError)
}

// Later tile parts cannot replace the coding parameters.
#test
{
    const TileMarker: [2] u8 = [0xFF, 0x90]
    var bytes  = expect Base64.decode(Cases[0].encoded)
    let first  = Slice.findSubslice(bytes.toSlice(), TileMarker)
    let second = first + 2 + Slice.findSubslice(bytes.toSlice()[first + 2 to], TileMarker)
    bytes[first + 11]  = 2
    bytes[second + 5]  = 0
    bytes[second + 10] = 1
    bytes[second + 11] = 2
    requireError(try Image.decode("late.j2k", bytes.toSlice()), InvalidFormatError)
}

// A color that describes the whole image is the only color of a grayscale one.
#test
{
    const Encoded = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABDanAyaAAAABZpaGRyAAAACAAAAAgAAgcHAAAAAAAPY29scgEAAAAAABEAAAAWY2RlZgACAAAAAAAAAAEAAQAAAAABAmpwMmP/T/9RACwAAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAIHAQEHAQH/UgAMAAAAAQAABAQAAf9cAARAQP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuNP+QAAoAAAAAAI0AAf+Tz7T4ENut3j0z838IckQinasGEe90y7cDzMJq1zZZSAkdjFSlG9qNozJv3UtQjH0P9oW+96pX0u2fDqzZPjE4ib/PtOwEnuuqNU5lu9asporTqJAnR2J/wrNmJtlSepQ2n/4vHf9UBcDUCjMx97QtiJZY6qEfmOvbVVVUuA6rH//Z"
    let bytes = expect Base64.decode(Encoded)
    let image = expect Image.decode("whole.jp2", bytes.toSlice())
    assertImage(image, 8, 8, .GrayAlpha8)
    for y in 8_u64
    {
        for x in 8_u64
        {
            let at = ((7 - y) * 8 + x) * 2
            Swag.require(image.pixels[at] == (x * 13 + y * 29) % 200 + 20)
            Swag.require(image.pixels[at + 1] == (x * 13 + 104 + y * 29) % 200 + 20)
        }
    }
}
