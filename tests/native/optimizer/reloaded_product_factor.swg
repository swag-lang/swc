#global private
#global #[Swag.Safety(.Overflow, false)]

using Swag

#[Swag.NoInline]
func add(p: *u64, a: u64)->u64 => deref p * a + deref p
#[Swag.NoInline]
func subtract(p: *u64, a: u64)->u64 => deref p * a - deref p
#[Swag.NoInline]
func reversed(p: *u64, a: u64)->u64 => deref p + deref p * a
#[Swag.NoInline]
func sharedFactor(p: *u64, a: u64)->u64 => (deref p * a + deref p) ^ a
#[Swag.NoInline]
func offset(p: [*]u64, a: u64)->u64 => p[17] * a + p[17]
#[Swag.NoInline]
func distinct(p, q: *u64, a: u64)->u64 => deref p * a + deref q
#[Swag.NoInline]
func sharedProduct(p: *u64, a: u64)->u64
{
    let product = deref p * a
    return (product + deref p) ^ product
}
#[Swag.NoInline]
func overwrite(p, q: *u64, a: u64)->u64
{
    let product = deref p * a
    deref q = 17
    return product + deref p
}
#[Swag.NoInline]
func update(p: *u64) { deref p += 7 }
#[Swag.NoInline]
func callBetween(p: *u64, a: u64)->u64
{
    let product = deref p * a
    update(p)
    return product + deref p
}
#[Swag.NoInline, Swag.Safety(.Overflow, true)]
func checked(p: *u64, a: u64)->u64 => deref p * a + deref p

#test
{
    let values = [0_u64, 1, 7, 0xFFFFFFFF, 0x100000000, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    var cells: [18]u64
    for value in values
    {
        for factor in values
        {
            var cell = value
            cells[17] = value
            let product = value * factor
            Swag.require(add(ref cell, factor) == product + value)
            Swag.require(subtract(ref cell, factor) == product - value)
            Swag.require(reversed(ref cell, factor) == product + value)
            Swag.require(sharedFactor(ref cell, factor) == ((product + value) ^ factor))
            Swag.require(offset(ref cells[0], factor) == product + value)
            Swag.require(sharedProduct(ref cell, factor) == ((product + value) ^ product))
            var other = 29_u64
            Swag.require(distinct(ref cell, ref other, factor) == product + 29)
            Swag.require(distinct(ref cell, ref cell, factor) == product + value)
            Swag.require(overwrite(ref cell, ref other, factor) == product + value)
            Swag.require(other == 17 and cell == value)
            Swag.require(overwrite(ref cell, ref cell, factor) == product + 17)
            Swag.require(cell == 17)
            cell = value
            Swag.require(callBetween(ref cell, factor) == product + (value + 7))
            Swag.require(cell == value + 7)
        }
    }
    var safe = 7_u64
    Swag.require(checked(ref safe, 9) == 70)
    safe = 0xFFFFFFFFFFFFFFFF
    Swag.require(checked(ref safe, 0) == safe)
}
