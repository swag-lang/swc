#global internal
#global namespace X64

using Core

// Tells how to divide by a constant that is no power of two.
//
// The quotient is the high part of a product with the scaled inverse of the divisor.
enum DivideForm: u8
{
    Short       // The product fits 64 bits
    Wide        // The product has 128 bits
    WideAdd     // The same, with a factor of 65 bits
    ShortSigned
    WideSigned
    WideSignedAdd     // The factor, less than `2^64`, does not fit a signed integer
}

struct DividePlan
{
    form:     DivideForm
    preShift: u8     // Shift of the dividend, before the product
    shift:    u8     // Shift of the product, or of its high half when it is wide
    factor:   u64
}

// Tells how to divide by a constant: multiply by `factor`, keep the high half and shift it right.
struct Magic
{
    factor:   u64
    shift:    u8
    needsAdd: bool     // The factor has one more bit than a register
}

// Finds the scaled inverse of the unsigned `divisor`, over integers of `bits` bits.
//
// See Hacker's Delight, chapter 10.
func unsignedMagic(divisor: u64, bits: u32)->Magic
{
    let mask     = Swag.U64.Max >> (64 - bits)
    let half     = 1_u64 << (bits - 1)
    let limit    = mask - ((mask - #wrap divisor + #wrap 1) & mask) % divisor
    var needsAdd = false
    var p        = bits - 1
    var q1       = half / limit
    var r1       = half - q1 * limit
    var q2       = (half - 1) / divisor
    var r2       = (half - 1) - q2 * divisor
    for
    {
        p += 1
        if r1 >= limit - r1
        {
            q1 = (q1 * #wrap 2 + #wrap 1) & mask
            r1 = (r1 * #wrap 2 - #wrap limit) & mask
        }
        else
        {
            q1 = (q1 * #wrap 2) & mask
            r1 = r1 * 2
        }

        if r2 + 1 >= divisor - r2
        {
            needsAdd = needsAdd or q2 >= half - 1
            q2       = (q2 * #wrap 2 + #wrap 1) & mask
            r2       = (r2 * #wrap 2 + #wrap 1 - #wrap divisor) & mask
        }
        else
        {
            needsAdd = needsAdd or q2 >= half
            q2       = (q2 * #wrap 2) & mask
            r2       = r2 * 2 + 1
        }

        let delta = divisor - 1 - r2
        if p >= 2 * bits or not (q1 < delta or (q1 == delta and not r1))
        {
            break
        }
    }

    return {(q2 + #wrap 1) & mask, cast(u8, p - bits), needsAdd}
}

// Finds the scaled inverse of the signed `divisor`, given sign-extended to 64 bits.
func signedMagic(divisor: u64, bits: u32)->Magic
{
    let mask       = Swag.U64.Max >> (64 - bits)
    let half       = 1_u64 << (bits - 1)
    let isNegative = cast #bit(s64, divisor) < 0
    let size       = isNegative ? 0 - #wrap divisor : divisor
    let t          = half + (isNegative ? 1_u64 : 0)
    let limit      = t - 1 - t % size
    var p          = bits - 1
    var q1         = half / limit
    var r1         = half - q1 * limit
    var q2         = half / size
    var r2         = half - q2 * size
    for
    {
        p  += 1
        q1 = (q1 * #wrap 2) & mask
        r1 = (r1 * #wrap 2) & mask
        if r1 >= limit
        {
            q1 += 1
            r1 -= limit
        }

        q2 = (q2 * #wrap 2) & mask
        r2 = (r2 * #wrap 2) & mask
        if r2 >= size
        {
            q2 += 1
            r2 -= size
        }

        let delta = size - r2
        if not (q1 < delta or (q1 == delta and not r1))
        {
            break
        }
    }

    let factor = (q2 + #wrap 1) & mask
    return {(isNegative ? 0 - #wrap factor : factor) & mask, cast(u8, p - bits), false}
}

// Returns the number of bits of `value` without the zeros above.
func bitCount(value: u64)->u32 => value ? 64 - cast(u32, Math.leadingZeros(value)) : 0

// Returns the 64 high bits of `high * 2^64 / divisor`, where `high` is less than `divisor`.
private func divideHigh(high, divisor: u64)->u64
{
    var rest   = high
    var result = 0_u64
    for _ in 64
    {
        let isLarge = rest >> 63
        rest   = rest << 1
        result = result << 1
        if isLarge or rest >= divisor
        {
            rest   -= #wrap divisor
            result |= 1
        }
    }

    return result
}

// Finds a factor for dividends of `bits` bits, at most 32, whose product with any of them fits 64 bits.
func planShort(divisor: u64, bits: u32, plan: *DividePlan)->bool
{
    for shift in bits to Math.min(bits + 32, 63_u32)
    {
        // Rounding the factor up is harmless as long as the error stays below one unit of the result.
        let one    = 1_u64 << shift
        let factor = one / divisor + 1
        if factor * #wrap divisor - #wrap one > 1_u64 << (shift - bits)
        {
            continue
        }

        deref plan = DividePlan{.Short, plan.preShift, cast(u8, shift), factor}
        return factor <= Swag.U64.Max / ((1_u64 << bits) - 1)
    }

    return false
}

// Finds how to divide unsigned integers of `bits` bits by `divisor`.
private func planUnsigned(divisor: u64, dividendBits: u32)->DividePlan
{
    let bits  = Math.max(dividendBits, 1_u32)
    var plan: DividePlan
    let zeros = cast(u32, Math.trailingZeros(divisor))
    if bits <= 32
    {
        if planShort(divisor, bits, ref plan)
        {
            return plan
        }

        // Without its low bits, the dividend leaves room for a longer factor.
        plan.preShift = cast(u8, zeros)
        if zeros and zeros < bits and planShort(divisor >> zeros, bits - zeros, ref plan)
        {
            return plan
        }

        return DividePlan{.Wide, 0, 0, Swag.U64.Max / divisor + 1}
    }

    if bits == 64
    {
        let magic = unsignedMagic(divisor, 64)
        if not magic.needsAdd or not zeros
        {
            return DividePlan{magic.needsAdd ? .WideAdd : .Wide, 0, magic.shift, magic.factor}
        }

        plan.preShift = cast(u8, zeros)
    }

    // One bit less in the dividend is enough for a factor of 64 bits.
    let rest = divisor >> plan.preShift
    plan.form   = .Wide
    plan.shift  = cast(u8, bitCount(rest) - 1)
    plan.factor = divideHigh(1_u64 << plan.shift, rest) + 1
    while plan.shift and not (plan.factor & 1)
    {
        plan.shift  -= 1
        plan.factor >>= 1
    }

    return plan
}

impl Body
{
    // Returns how many low bits of the integer `value` can be set, as an unsigned integer.
    mtd const unsignedBits(value: u32)->u32
    {
        const MaxDepth = 4

        var limit = .widths.widthAtMost(value, 8_u32 << sizeLog2(.values[value].type))
        var at    = value
        for _ in MaxDepth
        {
            let info = ref .values[at]
            if info.defs != 1 or not info.lastDef
            {
                break
            }

            let inst = ref .insts[info.lastDef - 1]
            if inst.dst != at or inst.form != .None
            {
                break
            }

            let width = 8_u32 << sizeLog2(inst.type)
            switch inst.op
            {
            case .Load:
                return Math.min(limit, width)

            case .ShrU:
                return inst.flags & .ImmB ? Math.min(limit, width - cast(u32, inst.imm)) : limit

            case .And:
                return inst.flags & .ImmB ? Math.min(limit, bitCount(zeroExtend(inst.type, inst.imm))) : limit

            case .ExtendU, .Truncate, .Copy:
                at    = inst.a
                limit = Math.min(limit, 8_u32 << sizeLog2(.values[at].type))

            default:
                return limit
            }
        }

        return limit
    }

    // Returns how to run `inst`, the division by an immediate that is no power of two, nor its opposite.
    mtd const planDivision(inst: *const Inst)->DividePlan
    {
        let isSigned = inst.op == .DivS or inst.op == .RemS
        let width    = 8_u32 << sizeLog2(inst.type)
        let known    = .unsignedBits(inst.a)
        let bits     = inst.width ? Math.min(known, cast(u32, inst.width)) : known
        if not isSigned
        {
            return planUnsigned(zeroExtend(inst.type, inst.imm), bits)
        }

        let size = magnitudeOf(inst)
        if bits < width
        {
            return planUnsigned(size, bits)
        }

        let isWide  = width == 64
        let magic   = signedMagic(size, isWide ? 64 : 32)
        let isLarge = magic.factor >> 63 != 0
        return isWide ? DividePlan{isLarge ? .WideSignedAdd : .WideSigned, 0, magic.shift, magic.factor}
               : DividePlan{.ShortSigned, 0, magic.shift + 32, magic.factor}
    }
}

// Returns the divisor of the signed division `inst`, without its sign.
private func magnitudeOf(inst: *const Inst)->u64
{
    let divisor = signExtend(inst.type, inst.imm)
    return divisor < 0 ? 0 - #wrap cast #bit(u64, divisor) : cast #bit(u64, divisor)
}

// Returns whether dividing by the immediate of `inst` takes the high half of a 128-bit product, which
// uses rax and rdx.
func dividesByWideProduct(body: *const Body, inst: *const Inst)->bool
{
    let isSigned = inst.op == .DivS or inst.op == .RemS
    let size     = isSigned ? magnitudeOf(inst) : zeroExtend(inst.type, inst.imm)
    if Math.isPowerOf2(size)
    {
        return false
    }

    let form = body.planDivision(inst).form
    return form != .Short and form != .ShortSigned
}

impl Emitter
{
    // Divides by a constant through a multiplication by its scaled inverse.
    mtd emitDivideMagic(inst: *const Inst)
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let asm        = ref .asm
        let plan       = .body.planDivision(inst)
        let isQuotient = inst.op == .DivS or inst.op == .DivU
        let isSigned   = inst.op == .DivS or inst.op == .RemS
        let isNegative = isSigned and signExtend(inst.type, inst.imm) < 0
        let size       = isSigned ? magnitudeOf(inst) : zeroExtend(inst.type, inst.imm)
        let dst        = .regOf(inst.dst)
        var dividend: Reg
        var quotient   = R11
        switch plan.form
        {
        case .Short:
            dividend = .dividendOf(inst, false)
            if isQuotient and dst != NoReg and dst != dividend
            {
                quotient = dst
            }

            .multiplyShort(quotient, dividend, plan)
            if plan.preShift and not isQuotient
            {
                dividend = .dividendOf(inst, false)
            }

        case .ShortSigned:
            dividend = .dividendOf(inst, true)
            .multiplyShort(R11, dividend, plan)

            // Add one to a negative quotient, to round toward zero.
            asm.shiftImm(.Shr, true, regOperand(R10), 63)
            asm.alu(.Add, false, R11, regOperand(R10))
            if not isQuotient
            {
                dividend = .dividendOf(inst, true)
            }

        default:
            let isWideSigned = plan.form == .WideSigned or plan.form == .WideSignedAdd
            dividend = .dividendOf(inst, false)
            quotient = Rdx
            if dividend == Rax or dividend == Rdx
            {
                asm.mov(true, R10, dividend)
                dividend = R10
            }

            var factor = dividend
            if plan.preShift
            {
                factor = R11
                asm.mov(true, R11, dividend)
                asm.shiftImm(.Shr, true, regOperand(R11), plan.preShift)
            }

            asm.movImm(Rax, plan.factor)
            asm.unary(isWideSigned ? 5 : 4, true, regOperand(factor))
            var shift = plan.shift
            switch plan.form
            {
            case .WideAdd:

                // ((n - high) / 2 + high) >> (shift - 1)
                asm.mov(true, Rax, dividend)
                asm.alu(.Sub, true, Rax, regOperand(Rdx))
                asm.shiftImm(.Shr, true, regOperand(Rax), 1)
                asm.alu(.Add, true, Rdx, regOperand(Rax))
                shift -= 1

            case .WideSignedAdd:
                asm.alu(.Add, true, Rdx, regOperand(dividend))

            default:
                break
            }

            if shift
            {
                asm.shiftImm(isWideSigned ? .Sar : .Shr, true, regOperand(Rdx), shift)
            }

            if isWideSigned
            {
                asm.mov(true, Rax, dividend)
                asm.shiftImm(.Shr, true, regOperand(Rax), 63)
                asm.alu(.Add, true, Rdx, regOperand(Rax))
            }
        }

        if isQuotient
        {
            if isNegative
            {
                asm.unary(3, inst.type == .I64, regOperand(quotient))
            }

            .storePlace(inst.dst, quotient)
            return
        }

        .emitRemainder(inst, dividend, quotient, size, inst.type == .I64 and plan.form != .Short)
    }

    // Returns a register that holds the dividend of `inst` extended to 64 bits, `r10` if it is not the one
    // of the value.
    private mtd dividendOf(inst: *const Inst, isSigned: bool)->Reg
    {
        let size    = sizeLog2(inst.type)
        let isKnown = not .body.values[inst.a].dirty and not isSigned
        if size == 3 or isKnown
        {
            return .registerOf(inst.a, R10)
        }

        let operand = .source(inst.a, R10)
        if size < 2
        {
            .asm.extend(isSigned, size, isSigned, R10, operand)
        }
        else if isSigned
        {
            .asm.extendDword(R10, operand)
        }
        else if operand.reg != NoReg
        {
            .asm.mov(false, R10, operand.reg)
        }
        else
        {
            .asm.loadZero(2, R10, operand.mem)
        }

        return R10
    }

    // `dst = (src >> plan.preShift) * plan.factor >> plan.shift`. It can change `r10` and `r11`, the
    // first one only when the dividend is shifted.
    private mtd multiplyShort(dst, src: Reg, plan: DividePlan)
    {
        let asm     = ref .asm
        let isShort = plan.factor <= cast(u64, Swag.S32.Max)
        var from    = src
        if plan.preShift
        {
            // The factor needs a register of its own when it does not fit the instruction.
            from = isShort ? dst : R11
            asm.mov(true, from, src)
            asm.shiftImm(.Shr, true, regOperand(from), plan.preShift)
        }

        if isShort
        {
            asm.imulImm(true, dst, regOperand(from), cast(s32, plan.factor))
        }
        else if from != dst
        {
            asm.movImm(dst, plan.factor)
            asm.imul(true, dst, regOperand(from))
        }
        else
        {
            asm.movImm(R10, plan.factor)
            asm.imul(true, dst, regOperand(R10))
        }

        asm.shiftImm(plan.form == .ShortSigned ? .Sar : .Shr, true, regOperand(dst), plan.shift)
    }

    // Writes `dividend - quotient * divisor` where the result of `inst` goes. `quotient` can change.
    private mtd emitRemainder(inst: *const Inst, dividend, quotient: Reg, divisor: u64, wide: bool)
    {
        let asm = ref .asm
        if divisor == 3 or divisor == 5 or divisor == 9
        {
            asm.lea(wide, quotient, Mem{base: quotient, index: quotient, scale: divisor == 3 ? 1 : divisor == 5 ? 2 : 3})
        }
        else if not wide or fits32(cast #bit(s64, divisor))
        {
            asm.imulImm(wide, quotient, regOperand(quotient), cast #bit(s32, cast #wrap(u32, divisor)))
        }
        else
        {
            asm.movImm(Rax, divisor)
            asm.imul(true, quotient, regOperand(Rax))
        }

        let dst    = .regOf(inst.dst)
        let target = dst == NoReg or dst == quotient ? R10 : dst
        if target != dividend
        {
            asm.mov(true, target, dividend)
        }

        asm.alu(.Sub, wide, target, regOperand(quotient))
        .storePlace(inst.dst, target)
    }
}
