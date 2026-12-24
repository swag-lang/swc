#global private

// A call expanded inside a '#static if' branch must keep the callee's locals in the callee's
// own scope: the branch publishes only its own declarations to the enclosing scope. Here the
// caller and the auto-inlined callee both declare 'word'.
struct StaticIfReader
{
    size:   u64
    bitPos: u64
}

impl StaticIfReader
{
    mtd readAligned!{Guarded: bool}(count: u32)->u32
    {
        let start     = .bitPos
        let byteStart = start >> 3
        .bitPos = start + count
        var word: u32
        #static if Guarded
        {
            if byteStart + 4 <= .size
            {
                word = 5
            }
            else
            {
                word = .readTail(byteStart)
            }
        }
        else
        {
            word = 7
        }
        return word << cast(u32, (start & 7))
    }

    mtd readTail(byteStart: u64)->u32
    {
        if byteStart >= .size
        {
            return 0
        }

        var word: u32
        for byte in .size - byteStart
        {
            word |= cast(u32, (byte + 1)) << cast(u32, (24 - 8 * byte))
        }
        return word
    }
}

#test
{
    var reader = StaticIfReader{size: 6, bitPos: 24}
    Swag.require(reader.readAligned!{true}(16) == 0x0102_0300)
    Swag.require(reader.bitPos == 40)

    reader.bitPos = 0
    Swag.require(reader.readAligned!{true}(8) == 5)
    Swag.require(reader.readAligned!{false}(8) == 7)
}
