#global private
using Swag

// `(x <=> y) op 0` compares two integers directly. Every relation keeps the
// order of the sign, for signed, unsigned and rune operands. A float pair
// keeps its sign: an unordered pair compares as 0, unlike `x == y`.

#[Swag.NoInline]
func signedRelations(x, y: s32)->u32
{
    var bits = 0_u32
    if (x <=> y) < 0 { bits |= 1 }
    if (x <=> y) <= 0 { bits |= 2 }
    if (x <=> y) > 0 { bits |= 4 }
    if (x <=> y) >= 0 { bits |= 8 }
    if (x <=> y) == 0 { bits |= 16 }
    if (x <=> y) != 0 { bits |= 32 }
    return bits
}

#[Swag.NoInline]
func unsignedBefore(x, y: u64)->bool => (x <=> y) < 0

#[Swag.NoInline]
func unsignedAfter(x, y: u64)->bool => (x <=> y) > 0

#[Swag.NoInline]
func runeNotAfter(x, y: rune)->bool => (x <=> y) <= 0

#[Swag.NoInline]
func floatSignIsZero(x, y: f64)->bool => (x <=> y) == 0

#test
{
    Swag.require(signedRelations(-5, 3) == 1 | 2 | 32)
    Swag.require(signedRelations(3, -5) == 4 | 8 | 32)
    Swag.require(signedRelations(7, 7) == 2 | 8 | 16)
    Swag.require(signedRelations(Swag.S32.Min, Swag.S32.Max) == 1 | 2 | 32)

    // Above the signed range, an unsigned order must not read as negative.
    Swag.require(unsignedBefore(1, 0xFFFF_FFFF_FFFF_FFFF))
    Swag.require(not unsignedBefore(0xFFFF_FFFF_FFFF_FFFF, 1))
    Swag.require(unsignedAfter(0x8000_0000_0000_0000, 0x7FFF_FFFF_FFFF_FFFF))
    Swag.require(not unsignedAfter(4, 4))

    Swag.require(runeNotAfter('a', 'b'))
    Swag.require(runeNotAfter('b', 'b'))
    Swag.require(not runeNotAfter('c', 'b'))

    let nan = Swag.F64.NaN
    Swag.require(floatSignIsZero(2.0, 2.0))
    Swag.require(not floatSignIsZero(1.0, 2.0))
    Swag.require(floatSignIsZero(nan, 1.0))
}
