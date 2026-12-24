#global private

// Cross-file (=> cross-Ast) inline of blockCopy/Swag.memcpy from inside a METHOD that copies its own
// member array, exactly like Hash.Sha1.final:
//     Memory.copy(result, &.state[0], #sizeof(.state))
// The auto-member argument `ref .state[0]` must resolve against the caller's receiver when the
// helper is inlined, and the full block must be copied.

struct CryptoState
{
    state: [5] u32
}

impl CryptoState
{
    mtd extract(result: [*] void)
    {
        InlineMem.blockCopy(result, ref .state[0], #sizeof(.state))
    }
}

#test
{
    var h: CryptoState
    h.state[0] = 0x11111111
    h.state[1] = 0x22222222
    h.state[2] = 0x33333333
    h.state[3] = 0x44444444
    h.state[4] = 0x55555555

    var dst: [5] u32
    h.extract(ref dst[0])

    Swag.require(dst[0] == 0x11111111)
    Swag.require(dst[1] == 0x22222222)
    Swag.require(dst[2] == 0x33333333)
    Swag.require(dst[3] == 0x44444444)
    Swag.require(dst[4] == 0x55555555)
}
