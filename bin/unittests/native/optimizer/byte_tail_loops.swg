#global private
using Swag

// A byte loop over the tail of a buffer: whole blocks first, then the bytes left over. The tail
// count is the length minus the whole blocks, so it is always below one block and the vector
// path of the loop can never run. The optimizer must settle on that scalar loop instead of
// vectorizing it again on every sweep, and the bytes must keep their scalar meaning.

#[Swag.Optimize(true), Swag.NoInline]
func xorBlocksAndTail(destination: [*] u8, source: [*] const u8, mask: *[64] u8, length: u64)
{
    var offset = 0_u64
    while offset + 64 <= length
    {
        for byte in 64
        {
            destination[offset + byte] = source[offset + byte] ^ (deref mask)[byte]
        }

        offset += 64
    }

    let remaining = length - offset
    if remaining
    {
        for byte in remaining
        {
            destination[offset + byte] = source[offset + byte] ^ (deref mask)[byte]
        }
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func xorTailOnly(destination: [*] u8, source: [*] const u8, mask: *[16] u8, length: u64)
{
    let remaining = length % 16
    let offset    = length - remaining
    for byte in remaining
    {
        destination[offset + byte] = source[offset + byte] ^ (deref mask)[byte]
    }
}

#test
{
    var mask: [64] u8
    for i in 64
    {
        mask[i] = cast #wrap (u8, i * 7 + 3)
    }

    for length in 200
    {
        var source:      [256] u8
        var destination: [256] u8
        for i in 256
        {
            source[i]      = cast #wrap (u8, i * 5 + 1)
            destination[i] = 0xAA
        }

        xorBlocksAndTail(ref destination[0], ref source[0], ref mask, cast(u64, length))
        for i in 256
        {
            var want = destination[i]
            if i < length
            {
                want = source[i] ^ mask[i % 64]
            }
            else
            {
                want = 0xAA
            }

            Swag.require(destination[i] == want)
        }
    }
}

#test
{
    var mask: [16] u8
    for i in 16
    {
        mask[i] = cast #wrap (u8, i * 11 + 5)
    }

    for length in 100
    {
        var source:      [128] u8
        var destination: [128] u8
        for i in 128
        {
            source[i]      = cast #wrap (u8, i * 3 + 9)
            destination[i] = 0x55
        }

        xorTailOnly(ref destination[0], ref source[0], ref mask, cast(u64, length))
        let offset = length - length % 16
        for i in 128
        {
            var want = destination[i]
            if i >= offset and i < length
            {
                want = source[i] ^ mask[i - offset]
            }
            else
            {
                want = 0x55
            }

            Swag.require(destination[i] == want)
        }
    }
}
