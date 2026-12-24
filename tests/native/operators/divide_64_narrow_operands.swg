#global private

// A 64-bit division by a runtime divisor takes a 32-bit divide when both operands fit in
// 32 bits, and the 64-bit divide otherwise. Each operation is checked on both paths, for
// either signedness, with a dividend or a divisor that crosses the 32-bit boundary alone,
// with negative operands, and with the divisor in an extended register.

#[Swag.NoInline]
func quotientU(a, b: u64)->u64 => a / b
#[Swag.NoInline]
func remainderU(a, b: u64)->u64 => a % b
#[Swag.NoInline]
func quotientS(a, b: s64)->s64 => a / b
#[Swag.NoInline]
func remainderS(a, b: s64)->s64 => a % b

// Many live values push the divisor out of the low registers.
#[Swag.NoInline]
func crowded(a, b, c, d, e, f, g, h: u64)->u64
{
    let q = h / g
    let r = h % f
    return a + b + c + d + e + q * 1000 + r
}

// The quotient and the remainder of a loop that crosses the boundary on its way.
#[Swag.NoInline]
func digits(value, base: u64)->u64
{
    var count = 0_u64
    var rest  = value
    var sum   = 0_u64
    while rest != 0
    {
        sum   += rest % base
        rest  /= base
        count += 1
    }

    return count * 1000 + sum
}

#test
{
    // Both operands fit in 32 bits.
    Swag.require(quotientU(100, 7) == 14 and remainderU(100, 7) == 2)
    Swag.require(quotientU(0xFFFFFFFF, 1) == 0xFFFFFFFF and remainderU(0xFFFFFFFF, 0xFFFFFFFF) == 0)
    Swag.require(quotientU(0x80000000, 3) == 0x2AAAAAAA and remainderU(0x80000000, 3) == 2)

    // Only the dividend, only the divisor, or both cross the boundary.
    Swag.require(quotientU(0x100000000, 3) == 0x55555555 and remainderU(0x100000000, 3) == 1)
    Swag.require(quotientU(0xFFFFFFFFFFFFFFFF, 10) == 1844674407370955161 and remainderU(0xFFFFFFFFFFFFFFFF, 10) == 5)
    Swag.require(quotientU(7, 0x100000000) == 0 and remainderU(7, 0x100000000) == 7)
    Swag.require(quotientU(0x300000005, 0x100000000) == 3 and remainderU(0x300000005, 0x100000000) == 5)
}

#test
{
    // Non-negative operands below 2^32 take the narrow path, including 2^31 and above.
    Swag.require(quotientS(100, 7) == 14 and remainderS(100, 7) == 2)
    Swag.require(quotientS(0xFFFFFFFF, 2) == 0x7FFFFFFF and remainderS(0xFFFFFFFF, 2) == 1)
    Swag.require(quotientS(0x80000000, 0x80000000) == 1 and remainderS(0x80000001, 0x80000000) == 1)

    // A negative operand always takes the wide path and truncates toward zero.
    Swag.require(quotientS(-7, 2) == -3 and remainderS(-7, 2) == -1)
    Swag.require(quotientS(7, -2) == -3 and remainderS(7, -2) == 1)
    Swag.require(quotientS(-7, -2) == 3 and remainderS(-7, -2) == -1)
    Swag.require(quotientS(-0x100000000, 3) == -1431655765 and remainderS(-0x100000000, 3) == -1)
    Swag.require(quotientS(0x7FFFFFFFFFFFFFFF, 0x100000000) == 0x7FFFFFFF)
    Swag.require(remainderS(0x7FFFFFFFFFFFFFFF, 0x100000000) == 0xFFFFFFFF)
}

#test
{
    Swag.require(crowded(1, 2, 3, 4, 5, 7, 9, 100) == 11017)
    Swag.require(crowded(1, 2, 3, 4, 5, 0x100000000, 0x100000000, 0x500000003) == 5018)
    Swag.require(digits(1234567890123, 10) == 13051)
    Swag.require(digits(0xFFFFFFFFFFFFFFFF, 16) == 16240)
}
