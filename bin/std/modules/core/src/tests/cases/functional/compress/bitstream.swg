#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

func callBitStreamPeek32(stream: *Compress.BitStream)
{
    discard stream.peekBits(33)
}

func callBitStreamPeekUnchecked32(stream: *Compress.BitStream)
{
    discard stream.peekBitsUnchecked(33)
}

#test
{
    let input: [3] u8 = [0xCA, 0x74, 0x05]
    let start         = cast([*] const u8, input.buffer)

    var stream: Compress.BitStream
    stream.reset(input)

    Swag.require(stream.size() == 3)
    Swag.require(stream.currentPointer() == start)
    Swag.require(stream.bytePosition() == 0)

    Swag.require(stream.peekBits(4) == 0xA)
    Swag.require(stream.readBits(4) == 0xA)
    Swag.require(stream.peekBitsUnchecked(4) == 0xC)
    Swag.require(stream.readBitsUnchecked(4) == 0xC)
    Swag.require(stream.readBits(8) == 0x74)
    Swag.require(stream.readBits(8) == 0x05)
    Swag.require(stream.currentPointer() == start + 3)
    Swag.require(stream.isEof())
}

#test
{
    let input:  [5] u8 = [0x10, 0x20, 0x30, 0x40, 0x50]
    var stream: Compress.BitStream
    stream.reset(input)

    let checked = Swag.catchPanic(func|ref stream|() { callBitStreamPeek32(ref stream) })
    Swag.require(checked.raised)
    Swag.require(checked.message() == "bit width exceeds 32 bits")

    stream.refill()
    let unchecked = Swag.catchPanic(func|ref stream|() { callBitStreamPeekUnchecked32(ref stream) })
    Swag.require(unchecked.raised)
    Swag.require(unchecked.message() == "bit width exceeds 32 bits")
}

#test
{
    // Cross-check varying-width reads (non-byte-aligned) against a manual LSB-first
    // extraction. 64 bytes forces many bulk-refill fast paths at assorted numBits.
    var input: [64] u8
    for i in 64
    {
        input[i] = cast #bit (u8, (i * 173 + 41))
    }

    var stream: Compress.BitStream
    stream.reset(input)

    let widths: [8] u8 = [1, 3, 5, 7, 9, 11, 13, 2]
    var bitPos         = 0_u64
    var wi             = 0
    while bitPos + 16 <= 64 * 8
    {
        let w = widths[wi % 8]
        wi += 1
        let got = stream.readBits(w)

        var exp = 0_u32
        for b in w
        {
            let byteIdx = (bitPos + b) >> 3
            let bitIdx  = (bitPos + b) & 7
            let bit     = (input[byteIdx] >> bitIdx) & 1
            exp |= cast(u32, bit) << b
        }

        if got != exp
        {
            Console.println("BITSTREAM DIVERGE bitPos=", bitPos, " w=", w, " got=", got, " exp=", exp)
        }

        Swag.require(got == exp)
        bitPos += w
    }
}

#test
{
    // Exercise the bulk refill from a byte slice whose address is not u64-aligned.
    var backing: [72] u8
    let base   = cast(u64, cast([*] const u8, backing.buffer))
    let offset = (1 + 8 - (base & 7)) & 7
    var input  = backing[offset to offset + 64]
    for i in 64
    {
        input[i] = cast #bit (u8, (i * 173 + 41))
    }

    Swag.require((cast(u64, cast([*] const u8, input.buffer)) & 7) == 1)

    var stream: Compress.BitStream
    stream.reset(input)
    for i in 64
    {
        Swag.require(stream.readBits(8) == cast(u32, input[i]))
    }
}

#test
{
    let input: [2] u8 = [0b11010110, 0xAB]

    var stream: Compress.BitStream
    stream.reset(input)

    Swag.require(stream.readBits(3) == 6)
    stream.discardToNextByte()
    Swag.require(stream.readBits(8) == 0xAB)
}

#test
{
    let input: [3] u8 = [0x10, 0x20, 0x30]

    var stream: Compress.BitStream
    stream.reset(input)
    stream.advanceBytes(0)
    Swag.require(stream.bytePosition() == 0 and not stream.isEof())

    stream.advanceBytes(2)
    Swag.require(stream.bytePosition() == 2 and not stream.isEof())
    Swag.require(stream.readBits(8) == 0x30)
    Swag.require(stream.isEof() and stream.bytePosition() == input.count)
}

#test
{
    let input = [0x10_u8, 0x20, 0x30, 0x40]

    var stream: Compress.BitStream
    stream.reset(input)
    stream.curByte = Swag.U64.Max - 3
    stream.refill()

    Swag.require(stream.isEof())
    Swag.require(stream.bytePosition() == Swag.U64.Max - 3)
}

#test
{
    let input: [3] u8 = [0xAA, 0xBB, 0xCC]
    let start         = cast([*] const u8, input.buffer)

    var stream: Compress.BitStream
    stream.reset(input)
    stream.refill(8)

    Swag.require(stream.readBitsUnchecked(8) == 0xAA)
    stream.revert()

    Swag.require(stream.currentPointer() == start + 1)
    Swag.require(stream.readBits(8) == 0xBB)
    Swag.require(stream.readBits(8) == 0xCC)
}

#test
{
    let input: [5] u8 = [0x10, 0x20, 0x30, 0x40, 0x50]

    var stream: Compress.BitStream
    stream.reset(input)

    let expected: [3] u8 = [0x10, 0x20, 0x30]
    var bytes:    [3] u8
    stream.readBytes(3, ref bytes[0])

    Swag.require(Slice.equals(bytes, expected))
    Swag.require(stream.readBits(8) == 0x40)
    Swag.require(stream.readBits(8) == 0x50)
}

#test
{
    let input: [4] u8 = [0x10, 0x20, 0x30, 0x40]

    var littleEndianView: Compress.BitStream
    littleEndianView.reset(input)
    let expectedDirect: [4] u8 = [0x10, 0x20, 0x30, 0x40]
    var direct:         [4] u8
    littleEndianView.read32(ref direct[0])
    Swag.require(Slice.equals(direct, expectedDirect))

    var bigEndianView: Compress.BitStream
    bigEndianView.reset(input)
    var converted: [4] u8
    bigEndianView.read32Be(ref converted[0])

    #static if BIG_ENDIAN
    {
        Swag.require(Slice.equals(converted, expectedDirect))
    }
    else
    {
        Swag.require(Slice.equals(converted, [0x40, 0x30, 0x20, 0x10]))
    }
}

// Reset discards buffered bits and the old source position, including after
// refilling an empty stream to EOF.
#test
{
    let first:  [2] u8 = [0xD6, 0xA5]
    var empty:  Array!{u8}
    let second: [2] u8 = [0x39, 0x72]

    var stream: Compress.BitStream
    stream.reset(first)
    Swag.require(stream.readBits(3) == 6)

    stream.reset(empty.toSlice())
    Swag.require(stream.size() == 0 and stream.bytePosition() == 0)
    Swag.require(not stream.isEof())
    stream.refill()
    Swag.require(stream.isEof())

    stream.reset(second)
    Swag.require(stream.size() == second.count and stream.bytePosition() == 0)
    Swag.require(not stream.isEof())
    Swag.require(stream.readBits(8) == 0x39)
    Swag.require(stream.readBits(8) == 0x72)
    stream.refill()
    Swag.require(stream.isEof())
}
