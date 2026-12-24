#global private

// `b ^ (c ^ d)` with `b` read again afterwards: the inner value dies at the
// outer operation, which then writes over it instead of over a copy of `b`.
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func parityStep(a, b, c, d, x: u32)->u32 => b + Swag.rol(a + (b ^ (c ^ d)) + x + 0xD4EF3085, 16)
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func mixedOperations(a, b, c: u64)->u64 => (a & (b | c)) + (a | (b & c)) + a * (b + c) + a
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func narrowOperations(a, b, c: u16)->u16 => (a ^ (b + c)) + (a & (b | c)) + a

#[Swag.Safety(.Overflow, false)]
#test
{
    let values = [0_u64, 1, 0x7FFF, 0xFFFF, 0x7FFFFFFF, 0xFFFFFFFF, 0x100000000, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    for a in values
    {
        for b in values
        {
            let a32    = cast(u32, a & 0xFFFFFFFF)
            let b32    = cast(u32, b & 0xFFFFFFFF)
            let c32    = b32 + 0x9E3779B9
            let d32    = a32 ^ 0x5A5A5A5A
            let parity = ((b32 | c32 | d32) & ~((b32 & c32) | (b32 & d32) | (c32 & d32))) | (b32 & c32 & d32)
            Swag.require(parityStep(a32, b32, c32, d32, a32 ^ b32) == b32 + Swag.rol(a32 + parity + (a32 ^ b32) + 0xD4EF3085, 16))

            let c = a ^ b
            Swag.require(mixedOperations(a, b, c) == ((b | c) & a) + ((b & c) | a) + (c + b) * a + a)

            let a16 = cast(u16, a & 0xFFFF)
            let b16 = cast(u16, b & 0xFFFF)
            let c16 = cast(u16, c & 0xFFFF)
            Swag.require(narrowOperations(a16, b16, c16) == ((c16 + b16) ^ a16) + ((c16 | b16) & a16) + a16)
        }
    }
}
