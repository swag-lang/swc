#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

// Tells what a value carried from one iteration to the next holds in the end.
private enum TotalKind: u8
{
    Sum          // The merge of the partial results
    Best         // The best element that a search found
    Position     // What `linear` was in the iteration of this element
}

struct Accumulated
{
    kind:      TotalKind
    value:     u32               // The value carried from one iteration to the next
    op:        u32               // Its accumulator, or `NoValue` when nothing uses it
    phase:     u32               // Operations so far
    group:     VectorCode        // Operation that merges two partial results
    side:      u32 = NoValue     // Accumulator of 32-bit lanes for small numbers added to a wider total
    sideCount: u32               // The most that one iteration adds to it
    search:    u32
    linear:    u32
}

// An operand to merge in a total. It waits for the end of the analysis when a condition can follow.
struct Addend
{
    total:     u32
    phase:     u32
    type:      IrType
    code:      VectorCode     // How it is merged
    b:         u32
    mask:      u32 = NoValue     // Only the lanes set there count
    isInverse: bool     // Only those that are not set
    isAdd:     bool     // It is added, or subtracted with `isMinus`
    isMinus:   bool
    identity:  u64     // The operand that changes nothing
}

// Names the partial totals that a later choice made meaningless: it changed what they had added.
struct StalePhases
{
    total: u32
    first: u32
    last:  u32
}

// Merges the values of all the iterations in one, such as a sum.
//
// Each lane has a partial result, and the end of the loop merges them.
private impl Vectorizer
{
    mtd setPartial(dst, total, phase: u32)
    {
        let fact = ref .facts[dst]
        fact.kind  = .Partial
        fact.index = total
        fact.phase = phase
    }

    // Adds operand `b` of `inst` to the total of `partial`.
    mtd accumulate(inst: *const Inst, partial: Fact, b: u32)->bool
    {
        if traits(inst.op) & .Float or inst.op == .Mul or b == NoValue
        {
            return false
        }

        let isMinus = inst.op == .Sub
        let isAdd   = inst.op == .Add or isMinus
        let addend  = Addend{
            total: partial.index,
            type: inst.type,
            code: vectorCodeOf(inst.op, inst.type),
            b: b,
            isAdd: isAdd,
            isMinus: isMinus,
            identity: inst.op == .And ? Swag.U64.Max : 0_u64}
        return .addPartial(inst.dst, partial, addend, vectorCodeOf(isMinus ? .Add : inst.op, inst.type), isAdd or inst.op == .Xor)
    }

    // Records that `dst` holds the total of `partial` with `addend`.
    mtd addPartial(dst: u32, partial: Fact, addend: Addend, group: VectorCode, isSplit: bool)->bool
    {
        let total = ref .totals[partial.index]
        let op    = ref .body().vectorOps[total.op]
        if .fields > 1 or
           addend.b == NoValue or
           not addend.code.opcode or
           not group.opcode or
           addend.type != op.type or
           partial.phase != total.phase or
           total.kind != .Sum
        {
            return false
        }

        if not total.phase
        {
            total.group = group
            op.code     = group
            op.isSplit  = isSplit
        }
        else if total.group.opcode != group.opcode or total.group.map != group.map
        {
            return false
        }

        total.phase += 1
        .setPartial(dst, partial.index, total.phase)
        var it = addend
        it.phase = total.phase
        if .isPatient
        {
            .addends.add(it)
        }
        else
        {
            .merge(it)
        }

        return true
    }

    // Classifies the choice between a total and what it was a few operations before.
    mtd classifyLateChoice(inst: *const Inst, condition, left, right: Fact)->bool
    {
        let isNewLeft = left.phase > right.phase
        let new       = isNewLeft ? left : right
        let old       = isNewLeft ? right : left
        let total     = ref .totals[new.index]
        if condition.kind != .Vector or
           not condition.isMask or
           left.index != right.index or
           left.phase == right.phase or
           new.phase != total.phase or
           total.kind != .Sum
        {
            return false
        }

        for it in .stale where it.total == old.index and old.phase >= it.first and old.phase <= it.last
        {
            return false
        }

        .stale.add(StalePhases{new.index, old.phase + 1, new.phase})
        for ref addend in .addends where addend.total == new.index and addend.phase > old.phase
        {
            var chosen = condition
            chosen.isInverse = (condition.isInverse != ((inst.flags & .Invert) == .Invert)) == isNewLeft
            if addend.mask != NoValue
            {
                chosen = .joinMasks(.And, Fact{kind: .Vector, index: addend.mask, isMask: true, isInverse: addend.isInverse}, chosen)
            }

            addend.mask      = chosen.index
            addend.isInverse = chosen.isInverse
        }

        total.phase += 1
        .setPartial(inst.dst, new.index, total.phase)
        return true
    }

    // Writes the operations that add `addend` to its total.
    mtd merge(addend: Addend)
    {
        if addend.isAdd and not isFloat(addend.type)
        {
            .mergeSum(addend)
            return
        }

        var b = addend.b
        if addend.mask != NoValue
        {
            let mask = .resize(addend.mask, addend.type)
            if addend.identity
            {
                let none = .constantOp(addend.type, addend.identity)
                b = .blend(mask, addend.isInverse ? none : b, addend.isInverse ? b : none)
            }
            else
            {
                b = .maskedOp(mask, addend.isInverse, b)
            }
        }

        let total = .totals[addend.total].op
        discard .addOp(VectorOp{shape: .Accumulate, type: addend.type, code: addend.code, a: total, b: b})
    }

    // Returns the lanes that `index` extends, as long as they have at least size `least`, and tells
    // whether the extension keeps a sign.
    mtd rootOf(index: u32, least: u8, isSigned: *bool)->u32
    {
        var at = index
        for
        {
            let op = ref .body().vectorOps[at]
            if op.shape != .Widen or op.b != NoValue or sizeLog2(.body().vectorOps[op.a].type) < least
            {
                return at
            }

            // Zeros put above a signed value are not an extension of it.
            if at != index and op.isSigned and not deref isSigned
            {
                return at
            }

            deref isSigned = op.isSigned
            at = op.a
        }
    }

    // Adds, in the narrowest lanes that hold it, an integer to its total.
    mtd mergeSum(addend: Addend)
    {
        var isMinus  = addend.isMinus
        var isSigned = false
        var root     = addend.b
        if addend.mask != NoValue
        {
            let least = sizeLog2(.body().vectorOps[addend.mask].type)
            let op    = .body().vectorOps[root]
            let from  = integerOf(least)
            let value = signExtend(addend.type, op.imm)
            if op.shape == .Constant and
               least < sizeLog2(addend.type) and
               Math.abs(value) <= cast(s64, greatestSigned(from))
            {
                isMinus = isMinus != (value < 0)
                root    = .constantOp(from, cast(u64, Math.abs(value)))
            }
            else
            {
                root = .rootOf(root, least, ref isSigned)
            }

            root = .maskedOp(.resize(addend.mask, .body().vectorOps[root].type), addend.isInverse, root)
        }
        else
        {
            root = .rootOf(root, 0, ref isSigned)
        }

        let pairs = .pairsOf(root, addend.type, isSigned)
        if pairs != NoValue
        {
            .addTo(addend.total, addend.type, pairs, isMinus)
            return
        }

        let op    = .body().vectorOps[root]
        let width = sizeLog2(addend.type)
        isSigned = isSigned and op.max > greatestSigned(op.type)
        if sizeLog2(op.type) == width
        {
            .addTo(addend.total, addend.type, root, isMinus)
            return
        }

        switch op.type
        {
        case .I8:
            if not isSigned
            {
                .addTo(addend.total, addend.type, .pairOp(PairSumBytes, .I64, root, .constantOp(.I8, 0)), isMinus)
                return
            }

            if width >= 2
            {
                let pairs = .addOp(VectorOp{shape: .Binary, type: .I16, code: VectorCode{.P66, .Op0F38, 0x04}, a: .constantOp(.I8, 1), b: root})
                .addWide(addend, .pairOp(PairSumWords, .I32, pairs, .constantOp(.I16, 1)), true, isMinus)
                return
            }

        case .I16:
            if op.max <= greatestSigned(.I16) or isSigned
            {
                // A mask is minus one: its square counts.
                let mask = .countedMask(root)
                let pair = mask != NoValue ? mask : root
                let sum  = .pairOp(PairSumWords, .I32, pair, mask != NoValue ? mask : .constantOp(.I16, 1))
                if mask != NoValue
                {
                    .body().vectorOps[sum].max = 2
                }

                .addWide(addend, sum, isSigned, isMinus)
                return
            }

        case .I32:
            .addWide(addend, root, isSigned, isMinus)
            return

        default:
            break
        }

        .addTo(addend.total, addend.type, .widen(root, addend.type, isSigned), isMinus)
    }

    // Returns pairs of products, counts or distances added together,
    // or `NoValue` when `index` computes something else.
    mtd pairsOf(index: u32, type: IrType, signedSum: bool)->u32
    {
        let op = .body().vectorOps[index]
        if op.isByteSum and type == .I64 and not .hasOneSize()
        {
            // Sum eight counts at once instead of forming and widening two four-byte sums.
            let bytes = .body().vectorOps[op.a].a
            return .pairOp(PairSumBytes, .I64, bytes, .constantOp(.I32, 0))
        }

        let product = vectorCodeOf(.Mul, .I32)
        let isLow   = op.type == .I32 and op.code.map == product.map and op.code.opcode == product.opcode
        if op.shape == .Binary and (isLow or (op.type == .I64 and isWideProduct(op.code)))
        {
            // Two squares of differences bounded by 32767 fit together in a signed 32-bit lane.
            if op.a == op.b and not .hasOneSize() and .differenceFits(op.a, .I16)
            {
                let delta = .resize(op.a, .I16)
                if delta != NoValue
                {
                    return .widen(.pairOp(PairSumWords, .I32, delta, delta), type, false)
                }
            }

            if type == .I64 and not .hasOneSize()
            {
                return .widePairs(op, signedSum)
            }

            if type != .I32 or op.type != .I32
            {
                return NoValue
            }

            let a = .wordsOf(op.a)
            let b = .wordsOf(op.b)
            return a == NoValue or b == NoValue ? NoValue : .pairOp(PairSumWords, .I32, a, b)
        }

        let less = op.a == NoValue ? op : .body().vectorOps[op.a]
        if op.shape == .Unary and
           op.code.map == .Op0F38 and
           op.code.opcode == 0x1C + cast(u16, sizeLog2(op.type)) and
           sizeLog2(type) > 0 and
           sizeLog2(op.type) > 0 and
           less.shape == .Binary and
           less.code.map == .Op0F and
           less.code.opcode == vectorCodeOf(.Sub, less.type).opcode
        {
            var signedA, signedB: bool
            var a    = .rootOf(less.a, 0, ref signedA)
            var b    = .rootOf(less.b, 0, ref signedB)
            let from = .body().vectorOps[a].type
            if from != .body().vectorOps[b].type or signedA != signedB
            {
                return NoValue
            }

            // Byte distances use unsigned lanes and word pairs use signed ones. Flipping both
            // sign bits when the inputs have the other sign shifts them by the same amount.
            let words = from == .I16 and less.type == .I32 and op.type == .I32 and not .hasOneSize()
            if from != .I8 and not words
            {
                return NoValue
            }

            if signedA != words
            {
                let sign = .constantOp(from, greatestSigned(from) + 1)
                a = .binaryOp(.Xor, from, a, sign)
                b = .binaryOp(.Xor, from, b, sign)
            }

            if not words
            {
                return .pairOp(PairSumBytes, .I64, a, b)
            }

            // A distance can reach 65535. Sum each pair of maxima and minima in 32 bits before subtracting.
            let high = .addOp(VectorOp{shape: .Binary, type: .I16, code: extremumCodeOf(.I16, true, true), a: a, b: b})
            let low  = .addOp(VectorOp{shape: .Binary, type: .I16, code: extremumCodeOf(.I16, true, false), a: a, b: b})
            let ones = .constantOp(.I16, 1)
            let top  = .pairOp(PairSumWords, .I32, high, ones)
            let bot  = .pairOp(PairSumWords, .I32, low, ones)
            return .widen(.binaryOp(.Sub, .I32, top, bot), type, false)
        }

        return NoValue
    }

    // Computes products of words for a total of 64 bits, pairing them when they fit.
    mtd widePairs(op: VectorOp, signedSum: bool)->u32
    {
        var signedA, signedB: bool
        let a = .rootOf(op.a, 1, ref signedA)
        let b = .rootOf(op.b, 1, ref signedB)
        let x = .body().vectorOps[a]
        let y = .body().vectorOps[b]
        if x.type != .I16 or y.type != .I16
        {
            return NoValue
        }

        if (not signedA and x.max > greatestSigned(.I16)) or (not signedB and y.max > greatestSigned(.I16))
        {
            // Unsigned words multiply exactly in 32 bits. Interleave the low and high
            // halves of each product before extending to the width of the total.
            if signedA or signedB
            {
                return NoValue
            }

            .isWordDot = true
            let low     = .binaryOp(.Mul, .I16, a, b)
            let high    = .addOp(VectorOp{shape: .Binary, type: .I16, code: VectorCode{.P66, .Op0F, 0xE4}, a: a, b: b})
            let product = .addOp(VectorOp{shape: .Widen, type: .I32, a: low, b: high})
            return .widen(product, .I64, op.type == .I32 and signedSum)
        }

        // Extending a negative product without its sign changes the sum.
        let nonnegative = a == b or (not signedA and not signedB)
        if op.type == .I32 and not signedSum and not nonnegative
        {
            return NoValue
        }

        .isWordDot = true
        let pair = .pairOp(PairSumWords, .I32, a, b)

        // Squares never need a sign, and a byte or a nonnegative operand excludes -32768.
        if nonnegative or not signedA or not signedB or x.shape == .Widen or y.shape == .Widen
        {
            return .widen(pair, .I64, not nonnegative)
        }

        // Two signed products add up to -2147418112..2147483648. Shift the interval
        // down one in 32 bits before extending it and restore the unit in 64 bits.
        let biased = .binaryOp(.Sub, .I32, pair, .constantOp(.I32, 1))
        return .binaryOp(.Add, .I64, .widen(biased, .I64, true), .constantOp(.I64, 1))
    }

    // Returns 16-bit lanes with the values, read with a sign, of the 32-bit lanes of `index`, or
    // `NoValue`.
    mtd wordsOf(index: u32)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Constant
        {
            let value = signExtend(.I32, op.max)
            return value == signExtend(.I16, op.max) ? .constantOp(.I16, op.max) : NoValue
        }

        if op.shape != .Widen
        {
            return NoValue
        }

        let from = .body().vectorOps[op.a]
        return from.type == .I16 and (op.isSigned or from.max <= greatestSigned(.I16)) ? op.a : NoValue
    }

    // Adds up neighbor lanes of the products of `a` and `b`, or of their differences.
    mtd pairOp(opcode: u16, type: IrType, a, b: u32)->u32
    {
        return .addOp(VectorOp{shape: .Binary, type: type, code: VectorCode{.P66, .Op0F, opcode}, a: a, b: b})
    }

    // Returns the mask whose lanes `index` turns into ones, or `NoValue`.
    mtd countedMask(index: u32)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape != .Binary or op.b == NoValue or op.code.opcode != 0xDB or op.code.map != .Op0F
        {
            return NoValue
        }

        let one = ref .body().vectorOps[op.b]
        return .body().vectorOps[op.a].isMask and one.shape == .Constant and one.max == 1 ? op.a : NoValue
    }

    // Adds 32-bit lanes to a total of 32 or 64 bits.
    mtd addWide(addend: Addend, lanes: u32, isSigned, isMinus: bool)
    {
        const MostSide = 2_u64

        if addend.type != .I64
        {
            .addTo(addend.total, .I32, lanes, isMinus)
            return
        }

        let most = .body().vectorOps[lanes].max
        if most > MostSide
        {
            .addTo(addend.total, .I64, .widen(lanes, .I64, isSigned), isMinus)
            return
        }

        // Lanes of 32 bits can count as long as the loop is not too long.
        let total = ref .totals[addend.total]
        if total.side == NoValue
        {
            total.side = .addOp(VectorOp{shape: .Accumulator, type: .I32, isSplit: true, code: vectorCodeOf(.Add, .I32)})
        }

        total.sideCount += cast(u32, Math.max(most, 1))
        .mostCount      = Math.min(.mostCount, cast(u64, Swag.S32.Max) / total.sideCount)
        .addLanes(total.side, .I32, lanes, isMinus)
    }

    mtd addTo(total: u32, type: IrType, lanes: u32, isMinus: bool)
    {
        .addLanes(.totals[total].op, type, lanes, isMinus)
    }

    mtd addLanes(accumulator: u32, type: IrType, lanes: u32, isMinus: bool)
    {
        // To add one where a mask is set is to subtract the mask.
        let mask    = .countedMask(lanes)
        let isOther = mask != NoValue
        let code    = vectorCodeOf(isMinus != isOther ? .Sub : .Add, type)
        discard .addOp(VectorOp{shape: .Accumulate, type: type, code: code, a: accumulator, b: isOther ? mask : lanes})
    }

    // Merges the partial results of accumulator `op` in `value`.
    mtd writeTotal(value, op: u32)
    {
        .body().values[value].defs += 1
        .addPart(.Total, value, .body().arguments.count, op)
        .lastInst().a -= 1
    }
}
