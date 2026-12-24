#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const DivisionOps: [4] IrOp = [.DivU, .RemU, .DivS, .RemS]

// Odd and even numbers whose inverse has any length, some next to a power of two, and some with
// more low zeros than a short dividend has bits.
const Divisors: [38] u64 = [
    3, 5, 6, 7, 9, 10, 11, 12, 14, 24, 25, 28, 60, 100, 125, 127, 129, 641, 1000, 10007, 65535, 65537, 460000,
    1_000_000_007, 0x7FFF_FFFF, 0x8000_0001, 0xFFFF_FFFB, 0xFFFF_FFFF, 0x1_0000_0001, 10_000_000_000, 6_700_417_000,
    0xFF00_0000, 0xC000_0000_0000_0000, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0001, 0xFFFF_FFFF_FFFF_FFF0, 0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFD]

// What makes the dividend shorter than its type.
enum Shortening
{
    None
    Shift     // Without its low bits
    LongShift
    Mask
    Extend     // From the type that has half the bits
}

func shorten(form: Shortening, type: IrType, value: u64)->u64
{
    let width = widthOf(type) * 8
    let bits  = clip(type, value)
    switch form
    {
    case .None:      return bits
    case .Shift:     return bits >> 1
    case .LongShift: return bits >> cast(u32, width / 2 + 1)
    case .Mask:      return bits & 0x7FFF
    case .Extend:    return bits & ((1_u64 << cast(u32, width / 2)) - 1)
    }
}

func addDivision(b: *IrBuilder, op: IrOp, type: IrType, form: Shortening, divisor: u64, keepsDividend: bool)
{
    let half: IrType = type == .I64 ? .I32 : type == .I32 ? .I16 : .I8
    discard b.begin("divide", .I64, [type, .I64])
    var dividend = 0_u32
    let width    = cast(u64, widthOf(type)) * 8
    switch form
    {
    case .None:      break
    case .Shift:     dividend = b.binary(.ShrU, type, 0, b.constant(type, 1))
    case .LongShift: dividend = b.binary(.ShrU, type, 0, b.constant(type, width / 2 + 1))
    case .Mask:      dividend = b.binary(.And, type, 0, b.constant(type, 0x7FFF))
    case .Extend:    dividend = type == .I8 ? b.binary(.And, type, 0, b.constant(type, 15)) : b.emit(.ExtendU, type, type, b.emit(.Truncate, half, half, 0))
    }

    var result = b.binary(op, type, dividend, b.constant(type, divisor))
    if keepsDividend
    {
        result = b.binary(.Xor, type, result, dividend)
    }

    b.ret(.I64, type == .I64 ? result : b.emit(.ExtendU, .I64, .I64, result))
}

#test
{
    const Types: [4] IrType = [.I8, .I16, .I32, .I64]
    for type in Types
    {
        for op in DivisionOps
        {
            var b: IrBuilder
            for divisor in Divisors where clip(type, divisor)
            {
                for form in Shortening
                {
                    addDivision(ref b, op, type, form, divisor, keepsDividend: false)
                    addDivision(ref b, op, type, form, divisor, keepsDividend: true)
                }
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                var index   = 0_u32
                for divisor in Divisors where clip(type, divisor)
                {
                    // The multiples of the divisor and the numbers around them are where a factor fails first.
                    let d = clip(type, divisor)
                    var dividends: [32] u64
                    for i in 32
                    {
                        let ones     = clip(type, Swag.U64.Max)
                        let multiple = i < 8 ? d * (i + 1) : i < 16 ? ones - ones % d - d * (i - 8) : i < 24 ? (ones >> cast(u32, i - 15)) / d * d : ones / 2 + i - 27
                        dividends[i] = multiple + i % 3 - 1
                    }

                    for form in Shortening
                    {
                        for x in dividends
                        {
                            let value  = shorten(form, type, x)
                            let dirty  = type == .I64 ? x : clip(type, x) | (0xA5A5_A5A5_A5A5_A5A5 << cast(u32, widthOf(type) * 8))
                            let wanted = clip(type, compute(op, type, type, value, d))
                            Swag.require(variant.call(index, dirty, 0, 0, 0) == wanted)
                            Swag.require(variant.call(index + 1, dirty, 0, 0, 0) == wanted ^ value)
                        }

                        index += 2
                    }
                }
            }
        }
    }
}
