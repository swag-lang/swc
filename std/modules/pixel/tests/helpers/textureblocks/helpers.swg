#global #[Swag.StrictSafety]
#global internal

using Swag, Core

// Advances a 64-bit xorshift state and returns it.
func nextRandom(state: *u64)->u64
{
    var x = deref state
    x ^= x << 13
    x ^= x >> 7
    x ^= x << 17
    deref state = x
    return x
}

// Draws random payloads until one is a valid UASTC block of the requested `mode`.
func randomUastcBlock(mode: u32, state: *u64)->[16] u8
{
    var code = 0_u8
    for i in 128 where Uastc.HuffModes[i] == mode
    {
        code = cast(u8, i)
        break
    }

    for
    {
        var block: [16] u8
        let low  = nextRandom(state)
        let high = nextRandom(state)
        for i in 8
        {
            block[i]     = Math.byteAt(low, i)
            block[i + 8] = Math.byteAt(high, i)
        }

        block[0] = (block[0] & 0x80) | code
        if Uastc.isValidBlock(block)
        {
            return block
        }
    }

    unreachable
}
