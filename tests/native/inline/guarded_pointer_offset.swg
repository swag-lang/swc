#global private

// An inlined constant offset can leave the pointer range in a branch its guard never takes.

#[Swag.Inline]
func firstByte(bytes: [*] const u8)->u8 => bytes[0]

#[Swag.Inline]
func byteAt(bytes: [..] const u8, offset: u64)->u8
{
    if offset >= bytes.count
    {
        return 0
    }

    return firstByte(bytes.buffer + offset)
}

#test
{
    const Bytes: [4] u8 = [1, 2, 3, 4]
    Swag.require(byteAt(Bytes, 2) == 3)
    Swag.require(byteAt(Bytes, Swag.U64.Max) == 0)
    Swag.require(byteAt(Bytes, Swag.U64.Max - 1) == 0)
    Swag.require(byteAt(Bytes, 0xFFFF_FFFF_FFFF_FFFF) == 0)
}
