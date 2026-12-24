#global private

#[Swag.NoInline]
func bit8(a, b: u64)->u64 => a < b ? 256 : 0

#[Swag.NoInline]
func bit32(a, b: u64)->u64 => a < b ? 0x100000000 : 0

#[Swag.NoInline]
func bit63(a, b: u64)->u64 => a < b ? 0x8000000000000000 : 0

#[Swag.NoInline]
func inverseBit(a, b: u64)->u64 => a < b ? 0 : 256

#[Swag.NoInline]
func mask64(a, b: u64)->u64 => a < b ? 0xFFFFFFFFFFFFFFFF : 0

#[Swag.NoInline]
func mask32(a, b: u64)->u32 => a < b ? 0xFFFFFFFF : 0

#[Swag.NoInline]
func signedMask(a, b: s64)->s64 => a < b ? -1 : 0

#[Swag.NoInline]
func multipleUses(a, b: u64)->u64
{
    let first  = a < b ? 0x100000000 : 0
    let second = a < b ? 0 : 0x8000000000000000
    return cast(u64, first) | second
}

#[Swag.NoInline]
func conditionalNot32(value, flag: u32)->u32 => flag != 0 ? ~value : value

#[Swag.NoInline]
func conditionalNot64(value, flag: u64)->u64 => flag != 0 ? ~value : value

#test
{
    let values = [0_u64, 1, 0xFFFFFFFF, 0x100000000, 0x7FFFFFFFFFFFFFFF, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    for a in values
    {
        for b in values
        {
            let bit = cast(u64, (a < b))
            Swag.require(bit8(a, b) == bit << 8)
            Swag.require(bit32(a, b) == bit << 32)
            Swag.require(bit63(a, b) == bit << 63)
            Swag.require(inverseBit(a, b) == (1 - bit) << 8)
            Swag.require(mask64(a, b) == (bit == 0 ? 0 : ~0_u64))
            Swag.require(mask32(a, b) == (bit == 0 ? 0 : ~0_u32))
            Swag.require(multipleUses(a, b) == ((bit << 32) | ((1 - bit) << 63)))
            Swag.require(conditionalNot64(a, b) == (b == 0 ? a : ~a))
            Swag.require(conditionalNot32(cast #wrap (u32, a), cast #wrap (u32, b)) == (cast #wrap (u32, b) == 0 ? cast #wrap (u32, a) : ~cast #wrap (u32, a)))
        }
    }
    Swag.require(signedMask(-0x7FFFFFFFFFFFFFFF - 1, 0x7FFFFFFFFFFFFFFF) == -1)
    Swag.require(signedMask(0, -1) == 0)
    Swag.require(signedMask(0, 0) == 0)
}
