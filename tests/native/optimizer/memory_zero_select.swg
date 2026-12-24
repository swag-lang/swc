#global private

#[Swag.NoInline]
func below(p: *u64, limit, value: u64)->u64 => deref p < limit ? value : 0
#[Swag.NoInline]
func equal(p: *u64, limit, value: u64)->u64 => deref p == limit ? value : 0
#[Swag.NoInline]
func constant(p: *u64, value: u64)->u64 => deref p == 17 ? value : 0
#[Swag.NoInline]
func above32(p: *u32, limit, value: u32)->u32 => deref p > limit ? value : 0
#[Swag.NoInline]
func live(p: *u64, limit, value: u64)->u64
{
    let selected = deref p < limit ? value : 0
    return selected ^ value ^ deref p
}
#[Swag.NoInline]
func bit(a, value: u64)->u64 => (a & 7) != 0 ? value : 0

#test
{
    let values = [0_u64, 1, 7, 17, 0xFFFFFFFF, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    for a in values
    {
        var stored = a
        var narrow = cast(u32, (a & 0xFFFFFFFF))
        for b in values
        {
            let expected = a < b ? 91_u64 : 0
            Swag.require(below(ref stored, b, 91) == expected)
            Swag.require(equal(ref stored, b, 91) == (a == b ? 91 : 0))
            Swag.require(live(ref stored, b, 91) == (expected ^ 91 ^ a))
            let limit = cast(u32, (b & 0xFFFFFFFF))
            Swag.require(above32(ref narrow, limit, 91) == (narrow > limit ? 91 : 0))
        }
        Swag.require(constant(ref stored, 91) == (a == 17 ? 91 : 0))
        Swag.require(bit(a, 91) == ((a & 7) != 0 ? 91 : 0))
    }
}
