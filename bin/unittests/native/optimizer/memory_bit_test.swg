#global private

#[Swag.NoInline]
func low(p: *u64, a, b: u64)->u64 => (deref p & 1) != 0 ? a : b
#[Swag.NoInline]
func mask(p: *u64, a, b: u64)->u64 => (deref p & 0x65) == 0 ? a : b
#[Swag.NoInline]
func word(p: *u32, a, b: u64)->u64 => (deref p & 3) != 0 ? a : b
#[Swag.NoInline]
func offset(p: [*]u64, a, b: u64)->u64 => (p[31] & 3) != 0 ? a : b
#[Swag.NoInline]
func shared(p: *u64, a, b: u64)->u64
{
    let value = deref p
    return ((value & 1) != 0 ? a : b) ^ value
}
#[Swag.NoInline]
func high(p: *u64, a, b: u64)->u64 => (deref p & 0x8000000000000000) != 0 ? a : b

#test
{
    let values = [0_u64, 1, 2, 3, 4, 0x40, 0x7F, 0x80, 0x100, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    var displaced: [32]u64
    for value in values
    {
        var cell  = value
        var small = cast(u32, (value & 0xFFFFFFFF))
        displaced[31] = value
        Swag.require(low(ref cell, 17, 29) == ((value & 1) != 0 ? 17 : 29))
        Swag.require(mask(ref cell, 17, 29) == ((value & 0x65) == 0 ? 17 : 29))
        Swag.require(word(ref small, 17, 29) == ((value & 3) != 0 ? 17 : 29))
        Swag.require(offset(ref displaced[0], 17, 29) == ((value & 3) != 0 ? 17 : 29))
        Swag.require(shared(ref cell, 17, 29) == (((value & 1) != 0 ? 17_u64 : 29) ^ value))
        Swag.require(high(ref cell, 17, 29) == ((value & 0x8000000000000000) != 0 ? 17 : 29))
        Swag.require(cell == value and displaced[31] == value)
    }
}
