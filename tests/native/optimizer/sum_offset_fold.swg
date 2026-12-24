#global private

// `a + x + K`: the constant joins the earlier add as a lea displacement.
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func roundStep(a, b, x: u32)->u32 => b + Swag.rol(a + x + 0xD76AA478, 7)
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func wideOffset(a, b: u64)->u64 => a + b - 0x30
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func scaledOffset(base, index: u64)->u64 => base + index * 8 + 0x7FFFFFF0 + 0x20

#[Swag.Safety(.Overflow, false)]
#test
{
    let values = [0_u64, 1, 0x7FFFFFFF, 0xFFFFFFFF, 0x100000000, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    for a in values
    {
        for b in values
        {
            let a32 = cast(u32, a & 0xFFFFFFFF)
            let b32 = cast(u32, b & 0xFFFFFFFF)
            Swag.require(roundStep(a32, b32, b32 ^ 0x5A5A) == b32 + Swag.rol(a32 + (b32 ^ 0x5A5A) + 0xD76AA478, 7))
            Swag.require(wideOffset(a, b) == a + b - 0x30)
            Swag.require(scaledOffset(a, b) == a + b * 8 + 0x80000010)
        }
    }
}
