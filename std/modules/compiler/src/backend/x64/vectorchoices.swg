#global internal
#global namespace X64

using Core

// Chooses between two values in each lane, with an extremum or an absolute value when the choice is one.
private impl Vectorizer
{
    // Returns `index` in lanes of half the size, when an extension that keeps the sign or not gives it
    // back, or `NoValue`.
    mtd halfOf(index: u32, isSigned: bool)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Widen
        {
            let isSame = op.isSigned == isSigned or
                         (not op.isSigned and .body().vectorOps[op.a].max <= greatestSigned(.body().vectorOps[op.a].type))
            return isSame ? op.a : NoValue
        }

        if op.shape != .Constant or op.type == .I8 or isFloat(op.type)
        {
            return NoValue
        }

        let type  = integerOf(sizeLog2(op.type) - 1)
        let value = isSigned ? zeroExtend(op.type, cast #bit(u64, signExtend(type, op.max))) : zeroExtend(type, op.max)
        return value == op.max ? .constantOp(type, op.max) : NoValue
    }

    mtd classifySelect(inst: *const Inst, at: u32)->bool
    {
        let isFused  = (inst.flags & .Fused) == .Fused
        let compare  = isFused ? ref .body().insts[inst.c] : inst
        let position = isFused ? inst.c : at
        let isFloat  = (traits(compare.op) & .Float) == .Float
        let isBelow  = compare.op == .LtS or
                       compare.op == .LtU or
                       compare.op == .LtF or
                       compare.op == .LeS or
                       compare.op == .LeU
        let isSigned = compare.op == .LtS or compare.op == .LeS

        // `x < y ? x : y`, with a total on one side.
        let hasPlain = isFused and not (compare.flags & (.MemA | .MemB | .ImmB | .Swapped))
        if isBelow and hasPlain and inst.type == compare.type and not isFloat
        {
            let isSame    = inst.a == compare.a and inst.b == compare.b
            let isCrossed = inst.a == compare.b and inst.b == compare.a
            if isSame or isCrossed
            {
                let isMax = isSame == ((inst.flags & .Invert) == .Invert)
                let code  = extremumCodeOf(inst.type, isSigned, isMax)
                let left  = .factOf(inst.a, at)
                let right = .factOf(inst.b, at)
                if code.opcode and (left.kind == .Partial or right.kind == .Partial)
                {
                    let isLeft   = left.kind == .Partial
                    let greatest = isSigned ? greatestSigned(inst.type) : zeroExtend(inst.type, Swag.U64.Max)
                    let addend   = Addend{
                        total: isLeft ? left.index : right.index,
                        type: inst.type,
                        code: code,
                        b: .operand(isLeft ? inst.b : inst.a, inst.type, at),
                        identity: not isMax ? greatest : isSigned ? greatest + 1 : 0}
                    return .addPartial(inst.dst, isLeft ? left : right, addend, code, false)
                }
            }
        }

        var condition: Fact
        if not isFused
        {
            condition = .factOf(inst.c, at)
            if condition.kind == .Vector and not condition.isMask and .body().vectorOps[condition.index].type == .I8
            {
                // A byte used directly as a condition, such as a low bit, selects where it is nonzero.
                let zero = .constantOp(.I8, 0)
                condition.index  = .compareOp(.Ne, .I8, condition.index, zero, ref condition.isInverse)
                condition.isMask = true
            }
        }
        else if hasPlain and (.factOf(compare.a, position).kind == .Partial or .factOf(compare.b, position).kind == .Partial)
        {
            condition = .conditionOf(compare, position)
        }
        else
        {
            var x: u32
            var y: u32
            if not .comparedOperands(compare, position, ref x, ref y)
            {
                return false
            }

            // The minimum or the maximum of two vectors.
            let a         = .operand(inst.a, inst.type, at)
            let b         = .operand(inst.b, inst.type, at)
            let isInverse = (inst.flags & .Invert) == .Invert
            let isExact   = not isFloat or compare.op == .LtF
            if isBelow and
               isExact and
               inst.type == compare.type and
               ((a == x and b == y) or (a == y and b == x))
            {
                // The machine gives the second operand when they are equal or not ordered.
                let isMax = (a == x) == isInverse
                let code  = extremumCodeOf(inst.type, isSigned, isMax)
                if code.opcode
                {
                    let least = VectorOp{shape: .Binary, type: inst.type, code: code, a: isMax ? y : x, b: isMax ? x : y}
                    return .setVector(inst.dst, .addOp(least))
                }
            }

            condition = .maskOf(compare, x, y)
        }

        if condition.kind == .Search
        {
            return .classifySearch(inst, condition, at)
        }

        if condition.kind != .Vector or not condition.isMask or not .setField(condition.field)
        {
            return false
        }

        let left  = .factOf(inst.a, at)
        let right = .factOf(inst.b, at)
        if left.kind == .Partial or right.kind == .Partial
        {
            return left.kind == right.kind and .classifyLateChoice(inst, condition, left, right)
        }

        let isKept = condition.isInverse == ((inst.flags & .Invert) == .Invert)
        let lanes  = .body().vectorOps[condition.index].type
        if .fields == 1 and (lanes == .I32 or lanes == .I16) and sizeLog2(lanes) > sizeLog2(inst.type)
        {
            // The low bits of a choice are the choice of the low bits, and the mask has the size of the lanes.
            let first  = .wideOperand(inst.a, inst.type, condition.index, at)
            let second = .wideOperand(inst.b, inst.type, condition.index, at)
            if first != NoValue and
               second != NoValue and
               (left.kind == .Vector or right.kind == .Vector)
            {
                return .setVector(inst.dst, .choose(condition.index, isKept ? first : second, isKept ? second : first))
            }
        }

        let a = .operand(inst.a, inst.type, at)
        let b = .operand(inst.b, inst.type, at)
        if a == NoValue or b == NoValue
        {
            return false
        }

        return .setVector(inst.dst, .choose(condition.index, isKept ? a : b, isKept ? b : a))
    }

    // Returns the lanes of type `lanes` whose low bits, of type `type`, are `value`, or `NoValue`.
    //
    // They are a constant, the one that `mask` compares when it has these bits, or what a truncation has left
    // as it was.
    mtd wideOperand(value: u32, type: IrType, mask, at: u32)->u32
    {
        let test  = .body().vectorOps[mask]
        let lanes = test.type
        let fact  = .factOf(value, at)
        if fact.kind == .Invariant
        {
            var bits: u64
            if not .body().constantOf(value, ref bits)
            {
                return NoValue
            }

            for operand in [test.a, test.b] where operand != NoValue
            {
                let known = .body().vectorOps[operand]
                if known.shape == .Constant and zeroExtend(type, known.max) == zeroExtend(type, bits)
                {
                    return operand
                }
            }

            return .constantOp(lanes, zeroExtend(type, bits))
        }

        if fact.kind != .Vector or fact.isMask or not .setField(fact.field)
        {
            return NoValue
        }

        let op = ref .body().vectorOps[fact.index]
        if op.type != lanes or op.shape == .Widen
        {
            return NoValue
        }

        op.isRead = true
        return fact.index
    }

    // Returns the lanes of `x` where `mask` is set, and those of `y` elsewhere.
    mtd choose(mask, x, y: u32)->u32
    {
        // Choose before an extension, not after it.
        var a        = x
        var b        = y
        let size     = sizeLog2(.body().vectorOps[mask].type)
        let type     = .body().vectorOps[a].type
        let isSigned = (.body().vectorOps[a].shape == .Widen and .body().vectorOps[a].isSigned) or
                       (.body().vectorOps[b].shape == .Widen and .body().vectorOps[b].isSigned)
        while .fields == 1 and sizeLog2(.body().vectorOps[a].type) > size
        {
            let left  = .halfOf(a, isSigned)
            let right = .halfOf(b, isSigned)
            if left == NoValue or right == NoValue
            {
                break
            }

            a = left
            b = right
        }

        let lanes = .body().vectorOps[a].type
        let bits  = .resize(mask, lanes)
        if bits == NoValue
        {
            return NoValue
        }

        var chosen = .clampOf(bits, a, b)
        if chosen == NoValue
        {
            chosen = .absoluteOf(bits, a, b)
        }

        if chosen == NoValue
        {
            chosen = .extremumOf(bits, a, b)
        }

        if chosen == NoValue
        {
            chosen = .blend(bits, a, b)
        }

        // What cannot be negative extends either way, and zeros cost less.
        let isKept = isSigned and .body().vectorOps[chosen].max > greatestSigned(lanes)
        return sizeLog2(lanes) == sizeLog2(type) ? chosen : .widen(chosen, type, isKept)
    }

    // Returns the operation that takes the lanes of `a` where `mask` is set, and those of `b` elsewhere.
    mtd blend(mask, a, b: u32)->u32
    {
        let type = .body().vectorOps[a].type
        if not isFloat(type)
        {
            if .isZero(b)
            {
                return .maskedOp(mask, false, a)
            }

            if .isZero(a)
            {
                return .maskedOp(mask, true, b)
            }
        }

        return .addOp(VectorOp{shape: .Blend, type: type, a: a, b: b, c: mask})
    }

    mtd isZero(index: u32)->bool
    {
        let op = ref .body().vectorOps[index]
        return op.shape == .Constant and op.max == 0
    }

    // Returns the extremum that `mask ? a : b` computes, or `NoValue`.
    mtd extremumOf(mask, a, b: u32)->u32
    {
        let test  = .body().vectorOps[mask]
        let type  = test.type
        let less  = vectorCodeOf(.LtS, type)
        let other = .unsignedExtremumOf(test, a, b)
        if other != NoValue
        {
            return other
        }

        if test.shape == .Compare and
           isFloat(.body().vectorOps[a].type) and
           test.imm == LessPredicate and
           ((a == test.a and b == test.b) or (a == test.b and b == test.a))
        {
            // The machine gives the second operand when they are equal or not ordered, and so does the comparison.
            let lanes = .body().vectorOps[a].type
            return .addOp(VectorOp{shape: .Binary, type: lanes, code: extremumCodeOf(lanes, false, a == test.b), a: a, b: b})
        }

        if sizeLog2(type) > 2 or
           test.shape != .Binary or
           test.code.opcode != less.opcode or
           test.code.map != less.map or
           isFloat(.body().vectorOps[a].type) or
           not ((a == test.a and b == test.b) or (a == test.b and b == test.a))
        {
            return NoValue
        }

        return .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, true, a == test.a), a: a, b: b})
    }

    // Returns the extremum that `test ? a : b` computes when the test of numbers without a sign has an extremum of them too:
    // `x <= y` is `x == min(x, y)`. Returns `NoValue` for another test.
    mtd unsignedExtremumOf(test: VectorOp, a, b: u32)->u32
    {
        let type  = test.type
        let equal = vectorCodeOf(.Eq, type)
        if test.shape != .Binary or
           not test.isMask or
           test.code.opcode != equal.opcode or
           test.code.map != equal.map or
           isFloat(.body().vectorOps[a].type)
        {
            return NoValue
        }

        let least = .body().vectorOps[test.b]
        let code  = extremumCodeOf(type, false, false)
        if not code.opcode or
           least.shape != .Binary or
           least.code.opcode != code.opcode or
           least.code.map != code.map or
           not ((a == least.a and b == least.b) or (a == least.b and b == least.a)) or
           (test.a != a and test.a != b)
        {
            return NoValue
        }

        return .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, false, test.a != a), a: a, b: b})
    }

    // Returns the extremum that `mask ? a : b` computes when `b` is already the other one, or `NoValue`:
    // `x < low ? low : min(x, high)` is `max(low, min(x, high))` when `low` is not above `high`.
    mtd clampOf(mask, a, b: u32)->u32
    {
        let test = .body().vectorOps[mask]
        let type = test.type
        let less = vectorCodeOf(.LtS, type)
        let ends = .body().vectorOps[b]
        if .fields > 1 or
           test.shape != .Binary or
           test.code.opcode != less.opcode or
           test.code.map != less.map or
           ends.shape != .Binary or
           .body().vectorOps[a].shape != .Constant or
           (a != test.a and a != test.b)
        {
            return NoValue
        }

        // The comparison is `test.a > test.b`.
        let isMax = a == test.a
        let x     = isMax ? test.b : test.a
        let inner = extremumCodeOf(type, true, not isMax)
        let other = ends.a == x ? ends.b : ends.a
        if (ends.a != x and ends.b != x) or
           ends.code.opcode != inner.opcode or
           ends.code.map != inner.map or
           .body().vectorOps[other].shape != .Constant
        {
            return NoValue
        }

        let first = signExtend(type, .body().vectorOps[a].max)
        let last  = signExtend(type, .body().vectorOps[other].max)
        let low   = isMax ? first : last
        let high  = isMax ? last : first
        if low > high
        {
            return NoValue
        }

        let result = .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, true, isMax), a: a, b: b})
        if low >= 0
        {
            .body().vectorOps[result].max = cast(u64, high)
        }

        return result
    }

    // Returns the absolute value that `mask ? a : b` computes, or `NoValue`.
    mtd absoluteOf(mask, a, b: u32)->u32
    {
        let ops  = .body().vectorOps.storage()
        let test = ref ops[mask]
        let type = test.type
        let size = sizeLog2(type)
        if .fields > 1 or
           size > 2 or
           test.shape != .Binary or
           test.code.opcode != vectorCodeOf(.LtS, type).opcode or
           test.code.map != .Op0F
        {
            return NoValue
        }

        // `0 > x`, or `x > 0` and `x > -1`.
        let isNegative = ops[test.a].shape == .Constant and ops[test.a].max == 0
        let isPositive = ops[test.b].shape == .Constant and (ops[test.b].max == 0 or ops[test.b].max == zeroExtend(type, Swag.U64.Max))
        if isNegative == isPositive
        {
            return NoValue
        }

        let x        = isNegative ? test.b : test.a
        let opposite = isNegative ? a : b
        let less     = ref ops[opposite]
        if (isNegative ? b : a) != x or
           less.shape != .Binary or
           less.code.opcode != vectorCodeOf(.Sub, type).opcode or
           less.b != x or
           ops[less.a].shape != .Constant or
           ops[less.a].max != 0
        {
            return NoValue
        }

        let result = .addOp(VectorOp{shape: .Unary, type: type, code: VectorCode{.P66, .Op0F38, 0x1C + cast(u16, size)}, a: x})
        .body().vectorOps[result].max = greatestSigned(type) + 1
        return result
    }
}
