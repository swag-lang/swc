#global #[Swag.StrictSafety]
#global private

using Core.Math

struct Padded
{
    byte: u8
    word: u32
}

// Any byte can be read or written, so a type with values that are not valid, or with unused bytes, does not pass.
#assert(Slice.isNumberValue(u8))
#assert(Slice.isNumberValue(f64))
#assert(Slice.isNumberValue(Simd.U8x16))
#assert(Slice.isNumberValue(#type [4] u32))
#assert(not Slice.isNumberValue(bool))
#assert(not Slice.isNumberValue(rune))
#assert(not Slice.isNumberValue(Padded))
#assert(not Slice.isNumberValue(*u8))
#assert(not Slice.isNumberValue(string))

struct Guarded
{
    private index: u32
}

struct Addressed
{
    #[Swag.View]
    place: maybe *u8
}

// A struct of numbers can be read and written, but neither an address nor what only its owner can write.
#assert(Slice.isRecordValue(Padded))
#assert(Slice.isRecordValue(#type [2] Padded))
#assert(not Slice.isPackedValue(Padded))
#assert(not Slice.isRecordValue(Guarded))
#assert(not Slice.isRecordValue(Addressed))
#assert(not Slice.isRecordValue(bool))
#assert(not Slice.isRecordValue(maybe *u8))
#assert(not Slice.isRecordValue(maybe [..] u8))
#assert(not Slice.isRecordValue(String))

#test
{
    var words: [3] u32 = [0x04030201, 0x08070605, 0x0C0B0A09]
    let bytes = Slice.asBytes(words)
    Swag.require(bytes.count == 12)
    Swag.require(bytes[0] == 1 and bytes[11] == 12)

    Slice.asMutableBytes(words)[4] = 0xFF
    Swag.require(words[1] == 0x080706FF)
    Swag.require(Slice.asBytes(words[1 until 1]).count == 0)
}

#test
{
    var bytes: [24] u8
    for ref byte, i in bytes
    {
        deref byte = cast(u8, i)
    }

    Swag.require(Slice.loadAt!{u8}(bytes, 23) == 23)
    Swag.require(Slice.loadAt!{u32}(bytes, 5) == 0x08070605)
    let lanes = Slice.loadAt!{Simd.U8x16}(bytes, 8)
    Swag.require(lanes[0] == 8 and lanes[15] == 23)

    Slice.storeAt(bytes, 1, 0xAABBCCDD_u32)
    Swag.require(bytes[0] == 0 and bytes[1] == 0xDD and bytes[4] == 0xAA and bytes[5] == 5)
    Slice.storeAt(bytes, 8, lanes + lanes)
    Swag.require(bytes[7] == 7 and bytes[8] == 16 and bytes[23] == 46)

    Slice.storeAt(bytes, 3, Padded{7, 0x01020304})
    let padded = Slice.loadAt!{Padded}(bytes, 3)
    Swag.require(padded.byte == 7 and padded.word == 0x01020304)

    // The index counts the elements of the slice.
    var words: [6] u32 = [0, 1, 2, 3, 4, 5]
    let four = Slice.loadAt!{Simd.U32x4}(words, 2)
    Swag.require(four[0] == 2 and four[3] == 5)
    Slice.storeAt(words, 1, four)
    Swag.require(Slice.equals(words, [0_u32, 2, 3, 4, 5, 5]))
}

#test
{
    var bytes: [8] u8
    Math.writeLittleEndian(bytes, 1, 0x11223344_u32)
    Math.writeBigEndian(bytes, 5, 0x5566_u16)
    Swag.require(Slice.equals(bytes, [0_u8, 0x44, 0x33, 0x22, 0x11, 0x55, 0x66, 0]))
    Swag.require(Math.readLittleEndian!{u32}(bytes, 1) == 0x11223344)
    Swag.require(Math.readBigEndian!{u16}(bytes, 5) == 0x5566)
}

#test
{
    var bytes: Array!{u8}
    bytes.add(7)
    #[Swag.Trusted("The next line writes the three elements")]
    {
        let room = bytes.emplaceSlice(3)
        Slice.fill(room, 9)
        Swag.require(room.count == 3)
        Swag.require(Slice.equals(bytes.toSlice(), [7_u8, 9, 9, 9]))
        Swag.require(bytes.emplaceSlice(0).count == 0 and bytes.count == 4)
    }

    // The elements that a call adds with a value have the one of their type, also in a place that was used before.
    bytes.clear()
    let zeros = bytes.emplaceInitSlice(4)
    Swag.require(Slice.equals(zeros, [0_u8, 0, 0, 0]))
    zeros[3] = 5
    Swag.require(bytes.count == 4 and bytes[3] == 5)
    Swag.require(bytes.emplaceInitSlice(0).count == 0 and bytes.count == 4)
}

#test
{
    // One value is a slice of one element, which shows the value and not a copy.
    var value = 5_u32
    let one   = Slice.ofValue(ref value)
    value = 7
    Swag.require(one.count == 1 and one[0] == 7)
    Swag.require(Slice.asBytes(one).count == #sizeof(u32))
}

#test
{
    // The lanes come in the order of the indexes, and the last element can be read.
    let table: [5] u32 = [10, 11, 0xFFFFFFFF, 13, 14]
    let lanes = Slice.gather(table, cast(Math.Simd.U32x4, [4_u32, 0, 2, 2]))
    Swag.require(lanes[0] == 14 and lanes[1] == 10 and lanes[2] == 0xFFFFFFFF and lanes[3] == 0xFFFFFFFF)
}
