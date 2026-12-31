#global #[Swag.StrictSafety]
#global internal

// The IR defines what the checks of this program would stop: wrapping, conversions out of range, NaN.
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]

// Holds the result of an operation on constants, when it can be known without running the program.
struct Folded
{
    isKnown: bool
    bits:    u64     // Zero-extended to 64 bits
}

#[Swag.Inline]
private func known(bits: u64, type: IrType)->Folded => {true, bits & maskOf(type)}

// Computes a binary operation of type `type` on the bits of two constants.
//
// Only the bits of the type count in `left` and `right`: a constant can be written with its sign beyond
// them. Integers wrap as the operation states. Nothing that the program must do itself is folded: a
// division that traps, a shift whose count is out of range, a float result that is not a number,
// since its bits depend on the processor.
func foldBinary(op: IrOp, type: IrType, left, right: u64)->Folded
{
    let a = left & maskOf(type)
    let b = right & maskOf(type)
    if traitsOf(op) & .Divides
    {
        return foldDivision(op, type, a, b)
    }

    let bits = cast(u64, sizeOf(type)) * 8
    switch op
    {
    case .Add:
        return known(a + #wrap b, type)

    case .Sub:
        return known(a - #wrap b, type)

    case .Mul:
        return known(a * #wrap b, type)

    case .MulHigh:
        var high: u64
        discard Swag.mulWide(a, b, ref high)
        return known(high, type)

    case .And:
        return known(a & b, type)

    case .Or:
        return known(a | b, type)

    case .Xor:
        return known(a ^ b, type)

    case .Shl, .ShrU, .ShrS:
        if b >= bits
        {
            return {}
        }

        switch op
        {
        case .Shl:  return known(a << b, type)
        case .ShrU: return known(a >> b, type)
        default:    return known(cast #bit (u64, signedOf(a, type) >> b), type)
        }

    case .Eq:
        return known(a == b ? 1 : 0, .I8)

    case .Ne:
        return known(a != b ? 1 : 0, .I8)

    case .LtS:
        return known(signedOf(a, type) < signedOf(b, type) ? 1 : 0, .I8)

    case .LeS:
        return known(signedOf(a, type) <= signedOf(b, type) ? 1 : 0, .I8)

    case .LtU:
        return known(a < b ? 1 : 0, .I8)

    case .LeU:
        return known(a <= b ? 1 : 0, .I8)

    case .EqF, .NeF, .LtF, .LeF:

        // A 32-bit float converts exactly, so both widths compare as 64-bit ones.
        return foldFloatComparison(op, floatOf(a, type), floatOf(b, type))

    case .AddF, .SubF, .MulF, .DivF:
        return type == .F32 ? foldFloat(op, float32Of(a), float32Of(b)) : foldFloat(op, cast #bit (f64, a), cast #bit (f64, b))

    default:
        return {}
    }
}

// Computes `a * b + c`, rounded once, on the bits of three constants.
func foldMulAdd(type: IrType, a, b, c: u64)->Folded
{
    if type == .F32
    {
        return knownFloat(Swag.fusedMulAdd(float32Of(a), float32Of(b), float32Of(c)))
    }

    return knownFloat(Swag.fusedMulAdd(cast #bit (f64, a), cast #bit (f64, b), cast #bit (f64, c)))
}

private func foldDivision(op: IrOp, type: IrType, a, b: u64)->Folded
{
    if b == 0
    {
        return {}
    }

    let dividend = signedOf(a, type)
    let divisor  = signedOf(b, type)
    switch op
    {
    case .DivU:
        return known(a / b, type)

    case .RemU:
        return known(a % b, type)

    default:

        // The machine refuses the most negative value over -1, where the IR wraps.
        if divisor == -1
        {
            return known(op == .DivS ? 0_u64 - #wrap a : 0, type)
        }

        return known(cast #bit (u64, op == .DivS ? dividend / divisor : dividend % divisor), type)
    }
}

private func foldFloatComparison(op: IrOp, a, b: f64)->Folded
{
    var holds = false
    switch op
    {
    case .EqF: holds = a == b
    case .NeF: holds = a != b
    case .LtF: holds = a < b
    default:   holds = a <= b
    }

    return known(holds ? 1 : 0, .I8)
}

private func foldFloat!{T}(op: IrOp, a, b: T)->Folded
{
    var result: T
    switch op
    {
    case .AddF: result = a + b
    case .SubF: result = a - b
    case .MulF: result = a * b
    default:    result = a / b
    }

    return knownFloat(result)
}

// Computes an operation with one constant operand of type `from`, giving a result of type `type`.
func foldUnary(op: IrOp, type, from: IrType, operand: u64)->Folded
{
    let a = operand & maskOf(from)
    switch op
    {
    case .Copy, .BitCast, .ExtendU, .Truncate:
        return known(a, type)

    case .ExtendS:
        return known(cast #bit (u64, signedOf(a, from)), type)

    case .Neg:
        return known(0_u64 - #wrap a, type)

    case .Not:
        return known(~a, type)

    case .CountOnes:
        return known(Swag.countOnes(a), type)

    case .LeadingZeros:
        return known(Swag.leadingZeros(a) - (64 - sizeOf(type) * 8), type)

    case .TrailingZeros:
        return known(Swag.min(Swag.trailingZeros(a), sizeOf(type) * 8), type)

    case .SwapBytes:
        return known(Swag.byteSwap(a) >> (64 - sizeOf(type) * 8), type)

    case .NegF:
        return known(a ^ (1_u64 << (sizeOf(type) * 8 - 1)), type)

    case .SqrtF:
        if floatOf(a, type) < 0
        {
            return {}
        }

        return type == .F32 ? knownFloat(Swag.sqrt(float32Of(a))) : knownFloat(Swag.sqrt(cast #bit (f64, a)))

    case .FloorF, .CeilF, .TruncF, .RoundF:
        let x      = floatOf(a, type)
        let result = op == .FloorF ? Swag.floor(x) : op == .CeilF ? Swag.ceil(x) : op == .TruncF ? Swag.trunc(x) : roundAway(x)
        return type == .F32 ? knownFloat(cast(f32, result)) : knownFloat(result)

    case .IntToFloatS:
        let value = signedOf(a, from)
        return type == .F32 ? knownFloat(cast(f32, value)) : knownFloat(cast(f64, value))

    case .IntToFloatU:
        return type == .F32 ? knownFloat(cast(f32, a)) : knownFloat(cast(f64, a))

    case .FloatToFloat:
        return type == .F32 ? knownFloat(cast(f32, cast #bit (f64, a))) : knownFloat(cast(f64, float32Of(a)))

    case .FloatToIntS, .FloatToIntU:
        return foldToInteger(floatOf(a, from), type, op == .FloatToIntS)

    default:
        return {}
    }
}

// Converts a float when the integer type can hold the result, which is unspecified otherwise.
private func foldToInteger(value: f64, type: IrType, signed: bool)->Folded
{
    let bits   = cast(s32, sizeOf(type)) * 8
    let range  = cast(f64, 1_u64 << (signed ? bits - 1 : bits - 2)) * (signed ? 1.0_f64 : 4.0)
    let lowest = signed ? -range : 0.0_f64
    if not (value >= lowest and value < range)
    {
        return {}
    }

    return known(signed ? cast #bit (u64, cast(s64, value)) : cast(u64, value), type)
}

private func knownFloat(value: f32)->Folded => {value == value, cast #bit (u32, value)}
private func knownFloat(value: f64)->Folded => {value == value, cast #bit (u64, value)}

// Returns the nearest whole number, away from zero when there are two. `Swag.round` can come from a
// compiler that adds one half first, which is not always exact.
func roundAway(x: f64)->f64
{
    let whole = Swag.trunc(x)
    return Swag.abs(x - whole) >= 0.5 ? whole + (x < 0 ? -1.0 : 1.0) : whole
}

private func float32Of(bits: u64)->f32 => cast #bit (f32, cast(u32, bits & 0xFFFF_FFFF))
private func floatOf(bits: u64, type: IrType)->f64 => type == .F32 ? cast(f64, float32Of(bits)) : cast #bit (f64, bits)

#[Swag.Inline]
func isPowerOfTwo(bits: u64)->bool => bits != 0 and (bits & (bits - 1)) == 0
