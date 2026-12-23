#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Folding of constants and algebraic simplification.
//
// Every rule here gives the same bits as the instruction it replaces, floats included: `x * 1` and
// `x - 0` are values, but `x + 0` is not, since it turns -0 into 0. No product and sum are fused, no
// division becomes a product. Constants are folded only for the operations that IEEE 754 defines to
// the last bit, so that every host gives the same module: `sin`, `exp`, `pow` and the like are left
// to the device.
impl Optimizer
{
    // Returns the value that stands for the result of an instruction, or [[NoRef]] after leaving
    // the instruction in its simplest form.
    mtd simplify(work: [*] u32)->Ref
    {
        let op    = cast(SpvOp, work[0] & 0xFFFF)
        let count = work[0] >> 16
        switch op
        {
        case .CompositeExtract:
            return .simplifyExtract(work)

        case .CompositeConstruct:
            return .simplifyConstruct(work)

        case .CompositeInsert:
            return .simplifyInsert(work)

        case .VectorShuffle:
            return .simplifyShuffle(work)

        case .CopyObject:
            return work[3]

        case .AccessChain, .InBoundsAccessChain:
            return .simplifyChain(work)

        case .CopyLogical:
            return .simplifyCopy(work)

        case .VectorExtractDynamic:
            let index = .constantIndex(work[4])
            if index >= .types.get(.typeOf(work[3])).rows
            {
                return NoRef
            }

            .become(work, .CompositeExtract, [work[3], index])
            return .simplifyExtract(work)

        case .VectorInsertDynamic:
            let index = .constantIndex(work[5])
            if index >= .types.get(work[1]).rows
            {
                return NoRef
            }

            .become(work, .CompositeInsert, [work[4], work[3], index])
            return .simplifyInsert(work)

        case .Select:
            return .simplifySelect(work)

        case .Image:
            let sampled = .definition(work[3])
            return sampled[0] & 0xFFFF == cast(u32, SpvOp.SampledImage) ? sampled[3] : NoRef

        case .ExtInst:
            return .simplifyExtInst(work)

        case .Any, .All:
            return .foldReduction(work, op)

        default:
            break
        }

        if count == 4
        {
            return .simplifyUnary(work, op)
        }

        return count == 5 ? .simplifyBinary(work, op) : NoRef
    }

    // Joins two access chains.
    private mtd simplifyChain(work: [*] u32)->Ref
    {
        const First = 4_u32
        let count = work[0] >> 16
        if count == First
        {
            return work[3]
        }

        let outer = .definition(work[3])
        let op    = outer[0] & 0xFFFF
        if op != cast(u32, SpvOp.AccessChain) and op != cast(u32, SpvOp.InBoundsAccessChain)
        {
            return NoRef
        }

        let added = (outer[0] >> 16) - First
        if count + added > 16
        {
            return NoRef
        }

        if .flags[work[3]] & .NonUniform and not (.flags[work[2]] & .NonUniform)
        {
            .flags[work[2]] |= .NonUniform
            .code.decorations.add({target: work[2], kind: SpvDecoration.NonUniform})
        }

        var at = count
        while at > First
        {
            at -= 1
            work[at + added] = work[at]
        }

        for index in added
        {
            work[First + index] = outer[First + index]
        }

        work[3] = outer[3]
        work[0] += added << 16
        return NoRef
    }

    private mtd simplifyCopy(work: [*] u32)->Ref
    {
        let source = work[3]
        if .typeOf(source) == work[1]
        {
            return source
        }

        if isConstant(source)
        {
            switch .constants.get(source).kind
            {
            case .Null:      return .constants.zero(work[1])
            case .Undefined: return .constants.undefined(work[1])
            default:         return NoRef
            }
        }

        let words = .definition(source)
        if words[0] & 0xFFFF != cast(u32, SpvOp.CopyLogical)
        {
            return NoRef
        }

        work[3] = words[3]
        return .typeOf(words[3]) == work[1] ? words[3] : NoRef
    }

    private mtd simplifySelect(work: [*] u32)->Ref
    {
        let condition = work[3]
        if work[4] == work[5]
        {
            return work[4]
        }

        let known = .constantIndex(condition)
        if known != Swag.U32.Max and .types.get(.typeOf(condition)).rows == 1
        {
            return known ? work[4] : work[5]
        }

        // A selection between two booleans is a logical operation.
        if .types.get(work[1]).scalar != .Bool or .typeOf(condition) != work[1]
        {
            return NoRef
        }

        let whenTrue  = .uniformConstant(work[4])
        let whenFalse = .uniformConstant(work[5])
        if whenTrue == 1 and whenFalse == 0
        {
            return condition
        }

        if whenTrue == 0 and whenFalse == 1
        {
            .become(work, .LogicalNot, [condition])
            return .simplifyUnary(work, .LogicalNot)
        }

        if whenTrue == 1
        {
            .become(work, .LogicalOr, [condition, work[5]])
        }
        else if whenFalse == 0
        {
            .become(work, .LogicalAnd, [condition, work[4]])
        }

        return NoRef
    }

    private mtd foldReduction(work: [*] u32, op: SpvOp)->Ref
    {
        var parts: [4] u32
        let rows = .readConstant(work[3], ref parts[0])
        if not rows
        {
            return NoRef
        }

        var set = 0_u32
        for index in rows
        {
            set += parts[index]
        }

        return .constants.boolean(op == .Any ? set != 0 : set == rows)
    }

    // Constants.

    // Reads the 32-bit components of a constant scalar or vector. Returns their count, or zero.
    mtd const readConstant(id: Ref, parts: [*] u32)->u32
    {
        if not isConstant(id)
        {
            return 0
        }

        let constant = .constants.get(id)
        let type     = .types.get(constant.type)
        if type.kind > .Vector or not isWord(type.scalar)
        {
            return 0
        }

        let rows = cast(u32, type.rows)
        switch constant.kind
        {
        case .Scalar:
            parts[0] = constant.low
            return 1

        case .Null:
            for index in rows
            {
                parts[index] = 0
            }

            return rows

        case .Composite:
            for index in rows
            {
                let part = .constants.get(.constants.part(id, index))
                if part.kind != .Scalar and part.kind != .Null
                {
                    return 0
                }

                parts[index] = part.kind == .Scalar ? part.low : 0
            }

            return rows

        default:
            return 0
        }
    }

    // Returns the constant scalar or vector of `type` that has these components.
    mtd makeConstant(type: TypeId, parts: [*] const u32)->Ref
    {
        let kind = .types.get(type)
        if kind.kind == .Scalar
        {
            return .constants.scalar(type, parts[0])
        }

        var refs: [4] Ref
        let rows    = cast(u32, kind.rows)
        let element = kind.element
        for index in rows
        {
            refs[index] = .constants.scalar(element, parts[index])
        }

        return .constants.composite(type, refs[0 until rows])
    }

    // Returns the bits that every component of a constant has, or `U32.Max` when they differ or are
    // not known. No rule looks for a constant that has these bits.
    mtd const uniformConstant(id: Ref)->u32
    {
        var parts: [4] u32
        let rows = .readConstant(id, ref parts[0])
        for index in 1_u32 until rows where parts[index] != parts[0]
        {
            return Swag.U32.Max
        }

        return rows ? parts[0] : Swag.U32.Max
    }

    // One operand.

    private mtd simplifyUnary(work: [*] u32, op: SpvOp)->Ref
    {
        let source = work[3]
        var parts: [4] u32
        let rows   = .readConstant(source, ref parts[0])
        if rows
        {
            let type = .types.get(work[1])
            if type.kind > .Vector or not isWord(type.scalar) or type.rows != rows
            {
                return NoRef
            }

            for index in rows
            {
                if not foldUnary(op, ref parts[index])
                {
                    return NoRef
                }
            }

            return .makeConstant(work[1], ref parts[0])
        }

        let inner   = .definition(source)
        let innerOp = cast(SpvOp, inner[0] & 0xFFFF)
        switch op
        {
        case .SNegate, .FNegate, .Not:
            return innerOp == op ? inner[3] : NoRef

        case .Bitcast:
            if .typeOf(source) == work[1]
            {
                return source
            }

            if innerOp == .Bitcast
            {
                work[3] = inner[3]
                return .typeOf(inner[3]) == work[1] ? inner[3] : NoRef
            }

            return NoRef

        case .LogicalNot:
            if innerOp == .LogicalNot
            {
                return inner[3]
            }

            let inverse = inverseComparison(innerOp)
            if inverse != .Nop
            {
                .become(work, inverse, [inner[3], inner[4]])
            }

            return NoRef

        default:
            return NoRef
        }
    }

    // Two operands.

    private mtd simplifyBinary(work: [*] u32, op: SpvOp)->Ref
    {
        var left, right: [4] u32
        let leftRows  = .readConstant(work[3], ref left[0])
        let rightRows = .readConstant(work[4], ref right[0])
        if leftRows and leftRows == rightRows
        {
            let result = .foldBinaryConstants(work, op, leftRows, ref left[0], ref right[0])
            if result != NoRef
            {
                return result
            }
        }

        let a = leftRows ? .uniformConstant(work[3]) : Swag.U32.Max
        let b = rightRows ? .uniformConstant(work[4]) : Swag.U32.Max
        if not leftRows and not rightRows and work[3] != work[4]
        {
            return .simplifyFloat(work, op)
        }

        let x = work[3]
        let y = work[4]
        const AllBits = Swag.U32.Max
        switch op
        {
        case .IAdd, .BitwiseOr, .BitwiseXor:
            if leftRows and a == 0
            {
                return y
            }

            if rightRows and b == 0
            {
                return x
            }

            if x == y and op != .IAdd
            {
                return op == .BitwiseOr ? x : .constants.zero(work[1])
            }

        case .ISub:
            if rightRows and b == 0
            {
                return x
            }

            if x == y
            {
                return .constants.zero(work[1])
            }

        case .IMul:
            if (leftRows and a == 1) or (rightRows and b == 0)
            {
                return y
            }

            if (rightRows and b == 1) or (leftRows and a == 0)
            {
                return x
            }

        case .UDiv, .SDiv:
            if rightRows and b == 1
            {
                return x
            }

        case .ShiftLeftLogical, .ShiftRightLogical, .ShiftRightArithmetic:
            if rightRows and b == 0
            {
                return x
            }

        case .BitwiseAnd:
            if x == y or
               (leftRows and a == 0) or
               (rightRows and .isFilled(ref right[0], rightRows, AllBits))
            {
                return x
            }

            if (rightRows and b == 0) or (leftRows and .isFilled(ref left[0], leftRows, AllBits))
            {
                return y
            }

        case .LogicalAnd:
            if x == y or (leftRows and a == 0) or (rightRows and b == 1)
            {
                return x
            }

            if (leftRows and a == 1) or (rightRows and b == 0)
            {
                return y
            }

        case .LogicalOr:
            if x == y or (leftRows and a == 1) or (rightRows and b == 0)
            {
                return x
            }

            if (leftRows and a == 0) or (rightRows and b == 1)
            {
                return y
            }

        case .LogicalEqual, .LogicalNotEqual:
            let same = op == .LogicalEqual ? 1_u32 : 0
            if rightRows and b == same
            {
                return x
            }

            if leftRows and a == same
            {
                return y
            }

        case .IEqual, .UGreaterThanEqual, .SGreaterThanEqual, .ULessThanEqual, .SLessThanEqual:
            return x == y ? .filledConstant(work[1], 1) : NoRef

        case .INotEqual, .UGreaterThan, .SGreaterThan, .ULessThan, .SLessThan:
            return x == y ? .filledConstant(work[1], 0) : NoRef

        default:
            return .simplifyFloat(work, op)
        }

        return NoRef
    }

    private func isFilled(parts: [*] const u32, rows, value: u32)->bool
    {
        for index in rows where parts[index] != value
        {
            return false
        }

        return true
    }

    private mtd filledConstant(type: TypeId, value: u32)->Ref
    {
        var parts: [4] u32 = [value, value, value, value]
        return .makeConstant(type, ref parts[0])
    }

    private mtd foldBinaryConstants(work: [*] u32, op: SpvOp, rows: u32, left: [*] u32, right: [*] const u32)->Ref
    {
        let type = .types.get(work[1])
        if type.kind > .Vector or not isWord(type.scalar) or type.rows != rows
        {
            return NoRef
        }

        for index in rows
        {
            if not foldBinary(op, ref left[index], right[index])
            {
                return NoRef
            }
        }

        return .makeConstant(work[1], left)
    }

    // The functions of GLSL.std.450.
    private mtd simplifyExtInst(work: [*] u32)->Ref
    {
        let count    = (work[0] >> 16) - 5
        let function = cast(GlslOp, work[4])
        if count == 1
        {
            let inner = .definition(work[5])
            let same  = inner[0] == work[0] and inner[4] == work[4]
            switch function
            {
            case .FAbs, .SAbs, .Floor, .Ceil, .Trunc, .RoundEven, .Round:
                if same
                {
                    return work[5]
                }

            default:
                break
            }
        }

        var parts: [3, 4] u32
        let type = .types.get(work[1])
        if count > 3 or type.kind > .Vector or not isWord(type.scalar)
        {
            return NoRef
        }

        for index in count
        {
            if .readConstant(work[5 + index], ref parts[index, 0]) != type.rows
            {
                return NoRef
            }
        }

        for row in cast(u32, type.rows)
        {
            if not foldFunction(function, ref parts[0, row], parts[1, row], parts[2, row])
            {
                return NoRef
            }
        }

        return .makeConstant(work[1], ref parts[0, 0])
    }
}

// Returns whether the bits of a scalar fit the low word of a constant.
#[Swag.Inline]
private func isWord(scalar: Scalar)->bool => scalar >= .Bool and scalar <= .Float

// Returns the comparison of integers that is true when `op` is false, or `Nop`.
private func inverseComparison(op: SpvOp)->SpvOp
{
    switch op
    {
    case .IEqual:            return .INotEqual
    case .INotEqual:         return .IEqual
    case .UGreaterThan:      return .ULessThanEqual
    case .UGreaterThanEqual: return .ULessThan
    case .ULessThan:         return .UGreaterThanEqual
    case .ULessThanEqual:    return .UGreaterThan
    case .SGreaterThan:      return .SLessThanEqual
    case .SGreaterThanEqual: return .SLessThan
    case .SLessThan:         return .SGreaterThanEqual
    case .SLessThanEqual:    return .SGreaterThan
    case .LogicalEqual:      return .LogicalNotEqual
    case .LogicalNotEqual:   return .LogicalEqual
    default:                 return .Nop
    }
}

// The bits of numbers.
#[Swag.Inline]
{
    func toFloat(bits: u32)->f32     => cast #bit(f32, bits)
    func toBits(value: f32)->u32     => cast #bit(u32, value)
    func toSigned(bits: u32)->s32    => cast #bit(s32, bits)
    func fromSigned(value: s32)->u32 => cast #bit(u32, value)
}

// Stores the result of a float operation. A NaN is left to the device, which chooses its bits.
#[Swag.Inline]
private func foldFloat(result: *u32, value: f32)->bool
{
    if value != value
    {
        return false
    }

    deref result = toBits(value)
    return true
}

#[Swag.Inline]
private func foldBits(result: *u32, value: u32)->bool
{
    deref result = value
    return true
}

// Computes `op` of the bits `value` in place. Returns false when it cannot be done here.
private func foldUnary(op: SpvOp, value: *u32)->bool
{
    let bits  = deref value
    let float = toFloat(bits)
    #[Swag.Safety(.Overflow, false)]
    switch op
    {
    case .Bitcast:     return true
    case .SNegate:     return foldBits(value, 0 - bits)
    case .FNegate:     return foldBits(value, bits ^ 0x8000_0000)
    case .Not:         return foldBits(value, ~bits)
    case .LogicalNot:  return foldBits(value, bits ^ 1)
    case .BitCount:    return foldBits(value, cast(u32, Math.countOnes(bits)))
    case .BitReverse:  return foldBits(value, Math.reverse(bits))
    case .IsNan:       return foldBits(value, float != float ? 1 : 0)
    case .ConvertSToF: return foldFloat(value, cast(f32, toSigned(bits)))
    case .ConvertUToF: return foldFloat(value, cast(f32, bits))
    case .ConvertFToS: return float > -2147483648.0 and float < 2147483648.0 and foldBits(value, fromSigned(cast(s32, float)))
    case .ConvertFToU: return float > -1.0 and float < 4294967296.0 and foldBits(value, cast(u32, cast(s64, float)))
    default:           return false
    }
}

// Computes `left op right` in `left`. Returns false when it cannot be done here.
func foldBinary(op: SpvOp, left: *u32, right: u32)->bool
{
    let a  = deref left
    let b  = right
    let sa = toSigned(a)
    let sb = toSigned(b)
    let fa = toFloat(a)
    let fb = toFloat(b)

    #[Swag.Safety(.Overflow, false)]
    switch op
    {
    case .IAdd:                        return foldBits(left, a + b)
    case .ISub:                        return foldBits(left, a - b)
    case .IMul:                        return foldBits(left, a * b)
    case .UDiv:                        return b != 0 and foldBits(left, a / b)
    case .UMod:                        return b != 0 and foldBits(left, a % b)
    case .SDiv:                        return sb > 0 and foldBits(left, fromSigned(sa / sb))
    case .SRem:                        return sb > 0 and foldBits(left, fromSigned(sa % sb))
    case .SMod:                        return sb > 0 and sa >= 0 and foldBits(left, fromSigned(sa % sb))
    case .FAdd:                        return foldFloat(left, fa + fb)
    case .FSub:                        return foldFloat(left, fa - fb)
    case .FMul:                        return foldFloat(left, fa * fb)
    case .FDiv:                        return fb != 0 and foldFloat(left, fa / fb)
    case .ShiftLeftLogical:            return b < 32 and foldBits(left, a << b)
    case .ShiftRightLogical:           return b < 32 and foldBits(left, a >> b)
    case .ShiftRightArithmetic:        return b < 32 and foldBits(left, fromSigned(sa >> b))
    case .BitwiseAnd, .LogicalAnd:     return foldBits(left, a & b)
    case .BitwiseOr, .LogicalOr:       return foldBits(left, a | b)
    case .BitwiseXor:                  return foldBits(left, a ^ b)
    case .IEqual, .LogicalEqual:       return foldBits(left, a == b ? 1 : 0)
    case .INotEqual, .LogicalNotEqual: return foldBits(left, a != b ? 1 : 0)
    case .UGreaterThan:                return foldBits(left, a > b ? 1 : 0)
    case .UGreaterThanEqual:           return foldBits(left, a >= b ? 1 : 0)
    case .ULessThan:                   return foldBits(left, a < b ? 1 : 0)
    case .ULessThanEqual:              return foldBits(left, a <= b ? 1 : 0)
    case .SGreaterThan:                return foldBits(left, sa > sb ? 1 : 0)
    case .SGreaterThanEqual:           return foldBits(left, sa >= sb ? 1 : 0)
    case .SLessThan:                   return foldBits(left, sa < sb ? 1 : 0)
    case .SLessThanEqual:              return foldBits(left, sa <= sb ? 1 : 0)
    case .FOrdEqual:                   return foldBits(left, fa == fb ? 1 : 0)
    case .FUnordNotEqual:              return foldBits(left, fa != fb ? 1 : 0)
    case .FOrdLessThan:                return foldBits(left, fa < fb ? 1 : 0)
    case .FOrdLessThanEqual:           return foldBits(left, fa <= fb ? 1 : 0)
    case .FOrdGreaterThan:             return foldBits(left, fa > fb ? 1 : 0)
    case .FOrdGreaterThanEqual:        return foldBits(left, fa >= fb ? 1 : 0)
    default:                           return false
    }
}

// Returns whether the least of two floats has only one answer: neither is a NaN, and they are not zeros
// of opposite signs.
private func isOrdered(left, right: u32)->bool
{
    let a = toFloat(left)
    let b = toFloat(right)
    return left == right ? a == a : (a < b or b < a)
}

// Computes a function of GLSL.std.450 whose result is exact, in `first`.
private func foldFunction(function: GlslOp, first: *u32, second, third: u32)->bool
{
    let a  = deref first
    let b  = second
    let c  = third
    let sa = toSigned(a)
    let sb = toSigned(b)
    let sc = toSigned(c)
    let fa = toFloat(a)
    let fb = toFloat(b)
    let fc = toFloat(c)
    switch function
    {
    case .FAbs:
        return foldBits(first, a & 0x7FFF_FFFF)

    case .Floor:
        return foldFloat(first, Math.floor(fa))

    case .Ceil:
        return foldFloat(first, Math.ceil(fa))

    case .Trunc:
        return foldFloat(first, Math.trunc(fa))

    case .FSign:
        return (fa > 0 or fa < 0) and foldFloat(first, fa > 0 ? 1 : -1)

    case .UMin:
        return foldBits(first, b < a ? b : a)

    case .UMax:
        return foldBits(first, a < b ? b : a)

    case .SMin:
        return foldBits(first, sb < sa ? b : a)

    case .SMax:
        return foldBits(first, sa < sb ? b : a)

    case .FMin:
        return isOrdered(a, b) and foldFloat(first, fb < fa ? fb : fa)

    case .FMax:
        return isOrdered(a, b) and foldFloat(first, fa < fb ? fb : fa)

    case .UClamp:
        return b <= c and foldBits(first, a < b ? b : (a > c ? c : a))

    case .SClamp:
        return sb <= sc and foldBits(first, sa < sb ? b : (sa > sc ? c : a))

    case .FClamp:
        return isOrdered(a, b) and
               isOrdered(a, c) and
               fb <= fc and
               foldFloat(first, fa < fb ? fb : (fa > fc ? fc : fa))

    default:
        return false
    }
}
