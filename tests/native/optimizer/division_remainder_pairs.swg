#global private

// A remainder and a quotient of the same operands share one division: the
// remainder becomes the dividend less the quotient multiplied back. Every
// order, width and signedness must answer as the unoptimized code does,
// negative operands included, with a divisor in a register or a constant.

const Digits = "0123456789ABCDEF"

#[Swag.NoInline]
func writeDigits(value: u64, base: u32, buffer: [*] u8)->u32
{
    var rest = value
    var at   = 64_u32
    for _ in 65
    {
        buffer[at] = Digits[rest % base]
        at         -= 1
        rest       /= cast(u64, base)
        if not rest
        {
            break
        }
    }
    return at
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceWriteDigits(value: u64, base: u32, buffer: [*] u8)->u32
{
    var rest = value
    var at   = 64_u32
    for _ in 65
    {
        buffer[at] = Digits[rest % base]
        at         -= 1
        rest       /= cast(u64, base)
        if not rest
        {
            break
        }
    }
    return at
}

// The base read from a field, widened differently for each operation, as
// `StrConv.convertInt` reads `fmt.base`.
struct DigitFormat
{
    width: u32
    base:  u32 = 10
}

#[Swag.NoInline]
func writeFieldDigits(value: u64, format: DigitFormat, buffer: [*] u8)->u32
{
    var rest = value
    var at   = 64_u32
    for _ in 65
    {
        let c = Digits[rest % format.base]
        buffer[at] = c
        at         -= 1
        rest       /= cast(u64, format.base)
        if not rest
        {
            break
        }
    }
    return at
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceWriteFieldDigits(value: u64, format: DigitFormat, buffer: [*] u8)->u32
{
    var rest = value
    var at   = 64_u32
    for _ in 65
    {
        let c = Digits[rest % format.base]
        buffer[at] = c
        at         -= 1
        rest       /= cast(u64, format.base)
        if not rest
        {
            break
        }
    }
    return at
}

// The quotient first, then the remainder.
#[Swag.NoInline]
func quotientThenRemainder(a, b: s64)->s64
{
    let q = a / b
    let r = a % b
    return q ^ (r * 7)
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceQuotientThenRemainder(a, b: s64)->s64
{
    let q = a / b
    let r = a % b
    return q ^ (r * 7)
}

// The remainder first, in 32 bits.
#[Swag.NoInline]
func remainderThenQuotient(a, b: s32)->s32
{
    let r = a % b
    let q = a / b
    return q ^ (r * 7)
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceRemainderThenQuotient(a, b: s32)->s32
{
    let r = a % b
    let q = a / b
    return q ^ (r * 7)
}

#[Swag.NoInline]
func splitUnsigned(a, b: u32)->u64
{
    let r = a % b
    let q = a / b
    return (cast(u64, q) << 32) | r
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceSplitUnsigned(a, b: u32)->u64
{
    let r = a % b
    let q = a / b
    return (cast(u64, q) << 32) | r
}

// A constant divisor: both operations would otherwise multiply by the same
// reciprocal. The grid walk splits a counter into a column and a row.
const GridWidth = 700

#[Swag.NoInline]
func gridDistances(cx, cy: s32, count: s32)->s64
{
    var total = 0_s64
    for i in count
    {
        let x = i % GridWidth
        let y = i / GridWidth
        total += (cx - x) * 3 + (cy - y)
    }
    return total
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceGridDistances(cx, cy: s32, count: s32)->s64
{
    var total = 0_s64
    for i in count
    {
        let x = i % GridWidth
        let y = i / GridWidth
        total += (cx - x) * 3 + (cy - y)
    }
    return total
}

#[Swag.NoInline]
func digitSum(value: u64)->u64
{
    var rest = value
    var sum  = 0_u64
    while rest
    {
        sum  = sum * 3 + rest % 10
        rest = rest / 10
    }
    return sum
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceDigitSum(value: u64)->u64
{
    var rest = value
    var sum  = 0_u64
    while rest
    {
        sum  = sum * 3 + rest % 10
        rest = rest / 10
    }
    return sum
}

#[Swag.NoInline]
func splitSignedByConstant(a: s64, b: s32)->s64
{
    let r64 = a % 1000
    let q64 = a / 1000
    let q32 = b / 7
    let r32 = b % 7
    return (q64 ^ (r64 * 7)) + cast(s64, q32) * 13 + r32
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceSplitSignedByConstant(a: s64, b: s32)->s64
{
    let r64 = a % 1000
    let q64 = a / 1000
    let q32 = b / 7
    let r32 = b % 7
    return (q64 ^ (r64 * 7)) + cast(s64, q32) * 13 + r32
}

#test
{
    var buffer:    [65] u8
    var reference: [65] u8
    let values:    [6] u64 = [0, 7, 1234567890, 0xFFFFFFFF, 0x1_0000_0000, 0xFFFFFFFF_FFFFFFFF]
    let bases:     [4] u32 = [2, 10, 16, 7]
    for value in values
    {
        for base in bases
        {
            let at = writeDigits(value, base, ref buffer[0])
            Swag.require(at == referenceWriteDigits(value, base, ref reference[0]))
            for i in at + 1 until 65
            {
                Swag.require(buffer[i] == reference[i])
            }
        }
    }
    for value in values
    {
        for base in bases
        {
            var format: DigitFormat
            format.base = base
            let at = writeFieldDigits(value, format, ref buffer[0])
            Swag.require(at == referenceWriteFieldDigits(value, format, ref reference[0]))
            for i in at + 1 until 65
            {
                Swag.require(buffer[i] == reference[i])
            }
        }
    }
    let at = writeDigits(1234567890, 10, ref buffer[0])
    Swag.require(at == 54 and buffer[55] == '1' and buffer[64] == '0')

    let signed64: [6] s64 = [0, 17, -17, 1000003, -9223372036854775807, 9223372036854775807]
    let divisors: [5] s64 = [1, -1, 3, -7, 1000]
    for a in signed64
    {
        for b in divisors
        {
            if a == -9223372036854775807 and b == -1
            {
                continue
            }
            Swag.require(quotientThenRemainder(a, b) == referenceQuotientThenRemainder(a, b))
        }
    }
    Swag.require(quotientThenRemainder(-17, 5) == 15)

    let signed32:   [5] s32 = [0, 17, -17, 2147483647, -2147483647]
    let divisors32: [4] s32 = [1, 3, -7, 1000]
    for a in signed32
    {
        for b in divisors32
        {
            Swag.require(remainderThenQuotient(a, b) == referenceRemainderThenQuotient(a, b))
        }
    }
    Swag.require(remainderThenQuotient(-17, 5) == 15)

    let unsigned32: [4] u32 = [0, 17, 0xFFFFFFFF, 0x80000000]
    let divisorsU:  [3] u32 = [1, 7, 0xFFFFFFFF]
    for a in unsigned32
    {
        for b in divisorsU
        {
            Swag.require(splitUnsigned(a, b) == referenceSplitUnsigned(a, b))
        }
    }
    Swag.require(splitUnsigned(0xFFFFFFFF, 7) == (cast(u64, 613566756) << 32) | 3)
    Swag.require(gridDistances(350, 350, 700 * 700) == referenceGridDistances(350, 350, 700 * 700))
    Swag.require(gridDistances(-5, 12, 1401) == referenceGridDistances(-5, 12, 1401))
    for value in values
    {
        Swag.require(digitSum(value) == referenceDigitSum(value))
    }
    Swag.require(digitSum(1234567890) == referenceDigitSum(1234567890))

    let mixed64: [6] s64 = [0, 999, -999, -1001, 9223372036854775807, -9223372036854775807 - 1]
    let mixed32: [5] s32 = [0, 6, -6, -7, -2147483647 - 1]
    for a in mixed64
    {
        for b in mixed32
        {
            Swag.require(splitSignedByConstant(a, b) == referenceSplitSignedByConstant(a, b))
        }
    }
    Swag.require(splitSignedByConstant(-1001, -8) == -8)
}
