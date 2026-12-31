#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

const LessPredicate = 0x11_u64     // `vcmpps` for numbers that are ordered, without an exception

// Holds truth values as masks: each lane is all ones or all zeros.
private impl Vectorizer
{
    // Returns the zeros and ones, of type `type`, that the mask of `fact` stands for.
    mtd numberOf(fact: Fact, type: IrType)->u32
    {
        if .fields > 1 or isFloat(type)
        {
            return NoValue
        }

        let from = .body().vectorOps[fact.index].type
        let bits = .maskedOp(fact.index, fact.isInverse, .constantOp(from, 1))
        return sizeLog2(from) > sizeLog2(type) ? .resize(bits, type) : .widen(bits, type, false)
    }

    // Keeps the lanes of `value` where `mask`, of the same size, is set, or where it is not.
    mtd maskedOp(mask: u32, isInverse: bool, value: u32)->u32
    {
        let type = .body().vectorOps[mask].type
        let code = isInverse ? VectorCode{.P66, .Op0F, 0xDF} : vectorCodeOf(.And, type)
        return .addOp(VectorOp{shape: .Binary, type: type, code: code, a: mask, b: value})
    }

    // Classifies an operation between truth values that masks hold. Returns false when it is not one.
    mtd classifyTruth(inst: *const Inst, at: u32)->bool
    {
        if inst.type != .I8 or .fields > 1 or (inst.flags & (.MemA | .MemB))
        {
            return false
        }

        let isBitwise = inst.op == .And or inst.op == .Or or inst.op == .Xor
        if not isBitwise and inst.op != .Eq and inst.op != .Ne
        {
            return false
        }

        let left = .factOf(inst.a, at)
        if left.kind != .Vector or not left.isMask
        {
            return false
        }

        let fact = ref .facts[inst.dst]
        if inst.flags & .ImmB
        {
            let bit       = inst.imm & 0xFF
            let isKept    = (inst.op == .And or inst.op == .Eq) ? bit == 1 : (inst.op != .And and bit == 0)
            let isChanged = (inst.op == .Xor or inst.op == .Ne) ? bit == 1 : (inst.op == .Eq and bit == 0)
            if not isKept and not isChanged
            {
                return false
            }

            discard .setVector(inst.dst, left.index)
            fact.isMask    = true
            fact.isInverse = left.isInverse != isChanged
            return true
        }

        let right = .factOf(inst.b, at)
        if right.kind != .Vector or not right.isMask
        {
            return false
        }

        let both = .joinMasks(inst.op, left, right)
        discard .setVector(inst.dst, both.index)
        fact.isMask    = true
        fact.isInverse = both.isInverse
        return true
    }

    // Applies `And`, `Or`, `Xor`, `Eq` or `Ne` to two masks.
    mtd joinMasks(kind: IrOp, left, right: Fact)->Fact
    {
        // The narrower of the two costs less.
        let x    = ref .body().vectorOps[left.index]
        let y    = ref .body().vectorOps[right.index]
        let type = integerOf(Math.min(sizeLog2(x.type), sizeLog2(y.type)))
        var a    = .resize(left.index, type)
        var b    = .resize(right.index, type)
        var op   = VectorOp{shape: .Binary, type: type, isMask: true}
        var isInverse: bool
        if kind == .And or kind == .Or
        {
            // `not a or not b` is `not (a and b)`, and `not a and b` has its own operation.
            let isAnd = (kind == .And) != (left.isInverse and right.isInverse)
            if left.isInverse == right.isInverse
            {
                op.code   = vectorCodeOf(isAnd ? .And : .Or, type)
                isInverse = left.isInverse
            }
            else
            {
                op.code   = VectorCode{.P66, .Op0F, 0xDF}
                isInverse = kind == .Or
                if right.isInverse != isInverse
                {
                    exchange(ref a, ref b)
                }
            }
        }
        else
        {
            op.code   = vectorCodeOf(.Xor, type)
            isInverse = (left.isInverse != right.isInverse) != (kind == .Eq)
        }

        op.a = a
        op.b = b
        return Fact{kind: .Vector, index: .addOp(op), field: .field, isMask: true, isInverse: isInverse}
    }

    mtd classifyCompare(inst: *const Inst, at: u32)->bool
    {
        if .fields > 1
        {
            return false
        }

        var uses:     UseList
        var isVector: bool
        .body().collectUses(inst, ref uses)
        for u in uses.count
        {
            let kind = .factOf(uses.items[u], at).kind
            isVector = isVector or kind != .Invariant
        }

        let fact = ref .facts[inst.dst]
        if not isVector and not (inst.flags & (.MemA | .MemB))
        {
            fact.kind = .Invariant
            return true
        }

        if .classifyTruth(inst, at)
        {
            return true
        }

        let known = .conditionOf(inst, at)
        fact.kind      = known.kind
        fact.index     = known.index
        fact.field     = known.field
        fact.isMask    = known.isMask
        fact.isInverse = known.isInverse
        return known.kind != .None
    }

    // Returns what comparison `compare` gives: a mask, or the choices of a search.
    mtd conditionOf(compare: *const Inst, at: u32)->Fact
    {
        if not (compare.flags & (.MemA | .MemB | .ImmB))
        {
            let left  = .factOf(compare.a, at)
            let right = .factOf(compare.b, at)
            if (left.kind == .Partial) != (right.kind == .Partial)
            {
                return .startSearch(compare, left, right, at)
            }
        }

        var x: u32
        var y: u32
        return .comparedOperands(compare, at, ref x, ref y) ? .maskOf(compare, x, y) : Fact{}
    }

    // Finds what `compare` compares, in the order that its operation states.
    mtd comparedOperands(compare: *const Inst, at: u32, x, y: *u32)->bool
    {
        let first     = .firstOperand(compare, at)
        let second    = .secondOperand(compare, at)
        let isSwapped = (compare.flags & .Swapped) == .Swapped
        deref x = isSwapped ? second : first
        deref y = isSwapped ? first : second
        return first != NoValue and second != NoValue
    }

    mtd maskOf(compare: *const Inst, x, y: u32)->Fact
    {
        var isOpposite: bool
        let mask = .compareOp(compare.op, compare.type, x, y, ref isOpposite)
        return mask == NoValue ? Fact{} : Fact{kind: .Vector, index: mask, field: .field, isMask: true, isInverse: isOpposite}
    }

    // Returns the mask of the lanes where `op` holds, or fails when `isOpposite` is set.
    mtd compareOp(op: IrOp, type: IrType, x, y: u32, isOpposite: *bool)->u32
    {
        let lanes = integerOf(sizeLog2(type))
        var a     = x
        var b     = y
        var code:  VectorCode
        var least: bool
        switch op
        {
        case .EqF, .NeF, .LtF, .LeF:
            let predicate = op == .EqF ? 0_u64 : op == .NeF ? 4 : op == .LtF ? LessPredicate : 0x12
            let packed    = VectorCode{type == .F64 ? .P66 : .None, .Op0F, 0xC2}
            return .addOp(VectorOp{shape: .Compare, type: lanes, isMask: true, code: packed, a: x, b: y, imm: predicate})

        case .Eq:
            code = vectorCodeOf(.Eq, type)

        case .Ne:
            code = vectorCodeOf(.Eq, type)
            deref isOpposite = true

        case .LtS:
            code = vectorCodeOf(.LtS, type)
            a    = y
            b    = x

        case .LeS:
            code = vectorCodeOf(.LtS, type)
            deref isOpposite = true

        case .LeU:
            least = true

        case .LtU:

            // `x < y` is the opposite of `y <= x`.
            least = true
            a     = y
            b     = x
            deref isOpposite = true

        default:
            return NoValue
        }

        if least
        {
            // `128 <= x` tests the sign bit of a byte and `x <= 127` tests its opposite.
            let high      = greatestSigned(type) + 1
            let left      = ref .body().vectorOps[a]
            let right     = ref .body().vectorOps[b]
            let testsHigh = left.shape == .Constant and left.imm == repeatLane(type, high)
            let testsLow  = right.shape == .Constant and right.imm == repeatLane(type, high - 1)
            if testsHigh or testsLow
            {
                let value = testsHigh ? b : a
                let zero  = .constantOp(type, 0)
                if not testsHigh
                {
                    deref isOpposite = not deref isOpposite
                }

                return .addOp(VectorOp{shape: .Binary, type: lanes, isMask: true, code: vectorCodeOf(.LtS, type), a: zero, b: value})
            }

            // `a <= b` when `a` is the least of them.
            let minimum = extremumCodeOf(type, false, false)
            if minimum.opcode
            {
                b    = .addOp(VectorOp{shape: .Binary, type: type, code: minimum, a: a, b: b})
                code = vectorCodeOf(.Eq, type)
            }
            else
            {
                // Without such an operation, move the numbers so that their signs order them.
                let sign = .constantOp(type, greatestSigned(type) + 1)
                a    = .binaryOp(.Xor, type, a, sign)
                b    = .binaryOp(.Xor, type, b, sign)
                code = vectorCodeOf(.LtS, type)
                deref isOpposite = op == .LeU
            }
        }

        return .addOp(VectorOp{shape: .Binary, type: lanes, isMask: true, code: code, a: a, b: b})
    }
}
