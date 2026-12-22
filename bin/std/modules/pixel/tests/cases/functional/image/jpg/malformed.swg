#global private

using Swag, Core, Core.Errors

// Returns the offset of the first segment of `source` with the given marker.
func findSegment(source: [..] const u8, marker: u8)->u64
{
    var at = 2_u64
    while source[at + 1] != marker
    {
        at += 2 + (cast(u64, source[at + 2]) << 8) + source[at + 3]
    }

    return at
}

func requireRefused(bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Image.decode("malformed.jpg", bytes) into error
    Swag.require(error.value() is InvalidFormatError)
}

func encodeSample()->Array!{u8}
{
    var image = Image.create(40, 30, .RGB8)
    for index in image.byteCount
    {
        image.pixels.storage()[index] = cast(u8, index * 7 % 256)
    }

    return (expect image.encode("sample.jpg")).toArray()
}

// A component cannot select a quantization table that does not exist.
#test
{
    const StartOfFrame     = 0xC0_u8
    const FirstTableOffset = 12_u64
    var bytes = encodeSample()
    discard expect Image.decode("sample.jpg", bytes.toSlice())
    let frame = findSegment(bytes.toSlice(), StartOfFrame)
    for table in [4_u8, 30, 255]
    {
        bytes[frame + FirstTableOffset] = table
        requireRefused(bytes.toSlice())
    }
}

// A Huffman table cannot hold more codes of a length than this length allows.
#test
{
    const DefineHuffman = 0xC4_u8
    const FirstCount    = 5_u64
    var bytes  = encodeSample()
    let counts = findSegment(bytes.toSlice(), DefineHuffman) + FirstCount
    var total  = 0_u8
    for index in 16_u64
    {
        total += bytes[counts + index]
        bytes[counts + index] = 0
    }

    for length in 3_u64
    {
        bytes[counts + length] = total
        requireRefused(bytes.toSlice())
        bytes[counts + length] = 0
    }
}
