#global private

using Compress

// Starts an uncompressed block of `size` bytes, whose header is one 32-bit group of two words.
func addStored(packed: *Array!{u8}, first: bool, bytes: [..] const u8)
{
    // The first block follows one bit that says that no x86 call was converted.
    let header = (3_u32 << 24 | cast(u32, bytes.count)) << (first ? 4 : 5)
    packed.add(Math.byteAt(header, 2))
    packed.add(Math.byteAt(header, 3))
    packed.add(Math.byteAt(header, 0))
    packed.add(Math.byteAt(header, 1))
    for 3
    {
        packed.add([1, 0, 0, 0])
    }

    packed.add(bytes)
    if bytes.count & 1
    {
        packed.add(0)
    }
}

// The byte that pads an odd uncompressed block belongs to the frame that holds the end of the block.
#test
{
    var frame: [32768] u8
    for index in frame.count
    {
        frame[index] = cast(u8, index % 251)
    }

    var first:  Array!{u8}
    var second: Array!{u8}
    addStored(ref first, true, frame[until 1])
    addStored(ref first, false, frame[1 to])
    addStored(ref second, false, frame[until 7])

    var decoder: Lzx.Decoder
    var plain:   Array!{u8}
    expect decoder.reset(15)
    expect decoder.decodeFrame(ref plain, first.toSlice(), frame.count)
    expect decoder.decodeFrame(ref plain, second.toSlice(), 7)
    Swag.require(plain.count == frame.count + 7)
    Swag.require(Slice.equals(plain.toSlice()[until frame.count], frame))
    Swag.require(Slice.equals(plain.toSlice()[frame.count to], frame[until 7]))
}

// Window sizes that LZX does not define are refused.
#test
{
    var decoder: Lzx.Decoder
    for bits in [0_u32, 14, 22, Swag.U32.Max]
    {
        var error: Swag.Error
        catch decoder.reset(bits) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
    }
}
