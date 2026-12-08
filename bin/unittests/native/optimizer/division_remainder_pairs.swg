#global private

// A remainder and a quotient of the same operands share one division: the
// remainder becomes the dividend less the quotient multiplied back. Every
// order, width and signedness must answer as the unoptimized code does,
// negative operands included.

const Digits = "0123456789ABCDEF"

#[Swag.NoInline]
func writeDigits(value: u64, base: u32, buffer: [*] u8)->u32
{
    var rest = value
    var at   = 64_u32
    for 65
    {
        buffer[at] = Digits[rest % base]
        at -= 1
        rest /= cast(u64, base)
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
    for 65
    {
        buffer[at] = Digits[rest % base]
        at -= 1
        rest /= cast(u64, base)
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
    for 65
    {
        let c = Digits[rest % format.base]
        buffer[at] = c
        at -= 1
        rest /= cast(u64, format.base)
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
    for 65
    {
        let c = Digits[rest % format.base]
        buffer[at] = c
        at -= 1
        rest /= cast(u64, format.base)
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

#test
{
    var buffer:    [65] u8
    var reference: [65] u8
    let values: [6] u64 = [0, 7, 1234567890, 0xFFFFFFFF, 0x1_0000_0000, 0xFFFFFFFF_FFFFFFFF]
    let bases:  [4] u32 = [2, 10, 16, 7]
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

    let signed32: [5] s32  = [0, 17, -17, 2147483647, -2147483647]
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
}
