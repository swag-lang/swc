#global internal
#global namespace X64

using Core

// Replaces small trees of integer operations by the one machine instruction that does their work.
//
// This comes after everything that puts operations in vectors, which knows them one by one:
//
// - `a ? (b ? x : y) : y` chooses once;
// - `c ? x + 1 : x` adds a truth value, or a carry, and `x + c` does too when `c` is one;
// - `x & 0xFFFFFFFF` needs no constant;
// - `x & ((1 << n) - 1)` keeps the low bits of `x` at once;
// - `(x >> 8) & 0xFF` reads one byte of `x` when it is in memory, and so do `x & 0xFF` and `x >> 24`;
// - `x << n | x >> (width - n)` is a rotation, whether `n` is known or not;
// - bytes next to each other in memory, each one at its place in an integer, are one load, which exchanges
//   the bytes when the first one is the highest;
// - `~x & y` is one operation;
// - `-x * y + z` and `x * y - z`, rounded once, are one operation too;
// - `x << 3 + y` is one operation, and `x * 10 + y` is two that are faster than the product alone;
// - `(x & y) ^ (x & z)` is `x & (y ^ z)`, and the same with `|`.
//
// What a tree is made of must have no other use, and be computed in its block.
struct Combiner
{
    private
    {
        target: maybe *Body
        first:  u32     // First instruction of the block
        at:     u32     // Instruction that ends the tree
        parts:  Array!{LoadPart}
        inner:  Array!{u32}     // Values that the load replaces
    }
}

private const MaxDistance = 64_u32
private const MaxParts    = 8_u64

// Holds an integer of a tree that comes from memory, `shift` bits above its place.
private struct LoadPart
{
    at:    u32     // The `Load`
    shift: u64
}

impl Combiner
{
    // Before vectorization only assemble complete lanes from neighboring loads.
    mtd run(body: *Body, isEarly = false)
        where .target keeps body
        where ends .inner
        where ends .parts
    {
        .target = body
        for block in body.blocks where not isEarly or block.depth
        {
            // The root of a tree comes last, so it is seen before the smaller trees inside.
            .first = block.first
            var i = block.end
            while i > block.first
            {
                i -= 1
                let inst = ref body.insts[i]
                if isEarly
                {
                    if (inst.op == .Or or inst.op == .Xor) and
                       inst.form == .None and
                       inst.flags == .Zero and
                       inst.type != .I8 and
                       body.values[inst.dst].uses
                    {
                        .at = i
                        discard .joinLoads(inst, isLane: true)
                    }

                    continue
                }

                if inst.op == .Select and
                   inst.form == .None and
                   (inst.type == .I32 or inst.type == .I64) and
                   body.values[inst.dst].uses
                {
                    .at = i
                    .joinChoices(inst)
                    .count(inst)
                    continue
                }

                if inst.form == .MulAdd and body.values[inst.dst].uses
                {
                    .at = i
                    .foldOpposites(inst)
                    continue
                }

                if inst.op == .BitCast and
                   inst.form == .None and
                   isFloat(inst.type) and
                   body.values[inst.dst].uses
                {
                    .at = i
                    .flipSign(inst)
                    continue
                }

                if inst.op == .And and
                   inst.form == .None and
                   inst.flags == .ImmB and
                   body.values[inst.dst].uses
                {
                    .at = i
                    .takeField(inst)
                    continue
                }

                if inst.op == .ShrU and
                   inst.form == .None and
                   inst.flags == .ImmB and
                   (inst.type == .I32 or inst.type == .I64) and
                   body.values[inst.dst].uses
                {
                    .at = i
                    let width = (8_u64 << sizeLog2(inst.type)) - inst.imm
                    if width == 8 or width == 16
                    {
                        discard .loadField(inst, inst.imm, width)
                    }

                    continue
                }

                if (inst.type != .I32 and inst.type != .I64) or
                   inst.form != .None or
                   inst.flags != .Zero or
                   inst.dst == NoValue or
                   not body.values[inst.dst].uses
                {
                    continue
                }

                .at = i
                switch inst.op
                {
                case .Or, .Xor:
                    if not .joinLoads(inst) and not .rotate(inst) and not .rotateBy(inst)
                    {
                        .factor(inst)
                    }

                case .Add:

                    // The two parts share no bit.
                    if not .rotate(inst) and not .addCarry(inst)
                    {
                        .scale(inst)
                    }

                case .And:
                    if not .keepLowHalf(inst) and not .keepLowBits(inst) and not .findLowestBit(inst)
                    {
                        .invertOperand(inst)
                    }

                default:
                    break
                }
            }
        }
    }
}

private impl Combiner
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    // Returns the instruction of the block that computes `value` for its only use, if there is one.
    mtd innerDef(value: u32)->maybe *Inst
    {
        let info = ref .body().values[value]
        if info.uses != 1 or
           info.defs != 1 or
           info.lastDef <= .first or
           info.lastDef > .at or
           .at - info.lastDef > MaxDistance
        {
            return null
        }

        let def = ref .body().insts[info.lastDef - 1]
        return def.dst == value ? def : null
    }

    // Returns whether `value` is the same at the end of the tree as where instruction `since` reads it.
    mtd isSame(value, since: u32)->bool
    {
        if value == NoValue or .body().values[value].defs == 1
        {
            return true
        }

        for i in since + 1 until .at where .body().insts[i].dst == value
        {
            return false
        }

        return true
    }

    mtd indexOf(inst: *const Inst)->u32 => .body().values[inst.dst].lastDef - 1

    // Takes away an instruction whose operands are now read by the end of the tree.
    mtd erase(inst: *Inst)
    {
        .body().values[inst.dst].uses = 0
        .body().values[inst.dst].defs = 0
        deref inst = Inst{op: .Nop, dst: NoValue}
    }

    mtd rotate(inst: *Inst)->bool
    {
        let left  = .innerDef(inst.a)
        let right = .innerDef(inst.b)
        if not left or
           not right or
           left == right or
           left.op == right.op or
           (left.op != .Shl and left.op != .ShrU) or
           (right.op != .Shl and right.op != .ShrU) or
           left.flags != .ImmB or
           right.flags != .ImmB or
           left.form != .None or
           right.form != .None or
           left.type != inst.type or
           right.type != inst.type or
           left.a != right.a or
           left.imm + right.imm != 8_u64 << sizeLog2(inst.type) or
           not .isSame(left.a, Math.min(.indexOf(left), .indexOf(right)))
        {
            return false
        }

        let source = left.a
        inst.imm   = left.op == .Shl ? left.imm : right.imm
        inst.op    = .Shl
        inst.form  = .Rotate
        inst.flags = .ImmB
        inst.a     = source
        inst.b     = NoValue
        inst.c     = NoValue
        .erase(left)
        .erase(right)
        .body().values[source].uses -= 1
        return true
    }

    // Finds a rotation whose count is not a constant.
    mtd rotateBy(inst: *Inst)->bool
    {
        let body  = .body()
        let left  = .innerDef(inst.a)
        let right = .innerDef(inst.b)

        // With `^`, a count of zero would give zero.
        if inst.op != .Or or
           not left or
           not right or
           left.op == right.op or
           (left.op != .Shl and left.op != .ShrU) or
           (right.op != .Shl and right.op != .ShrU) or
           left.flags != .Zero or
           right.flags != .Zero or
           left.form != .None or
           right.form != .None or
           left.type != inst.type or
           right.type != inst.type or
           left.a != right.a
        {
            return false
        }

        // One count is what the other one lacks to make the width, or its opposite.
        let source = left.a
        var since  = Math.min(.indexOf(left), .indexOf(right))
        for isRight in [false, true]
        {
            let turn  = isRight ? right : left
            let other = isRight ? left : right
            let rest  = body.onlyDef(.countOf(other.b, ref since))
            var bits  = 0_u64
            if not rest or
               not .isInBlock(rest) or
               not (rest.op == .Neg or rest.op == .Sub and rest.flags == .Zero and body.constantOf(rest.a, ref bits)) or
               bits & ((8_u64 << sizeLog2(inst.type)) - 1)
            {
                continue
            }

            since = Math.min(since, .indexOf(rest))
            let count = .countOf(turn.b, ref since)
            if .countOf(rest.op == .Neg ? rest.a : rest.b, ref since) != count or
               not .isSame(source, since) or
               not .isSame(count, since)
            {
                continue
            }

            let op    = turn.op
            let shift = inst.a
            let back  = inst.b
            body.values[source].uses += 1
            body.values[count].uses  += 1
            inst.op                  = op
            inst.form                = .Rotate
            inst.a                   = source
            inst.b                   = count
            inst.c                   = NoValue
            body.release(shift)
            body.release(back)
            return true
        }

        return false
    }

    mtd isInBlock(inst: *const Inst)->bool => .indexOf(inst) >= .first and .indexOf(inst) < .at

    // Returns the value that has the bits of the count `value` that the machine reads, and lowers `since` to
    // the first instruction that reads it.
    mtd countOf(value: u32, since: *u32)->u32
    {
        const MaxSteps = 6

        let body   = .body()
        var result = value
        for _ in MaxSteps
        {
            let def = body.onlyDef(result)
            if not def or not .isInBlock(def)
            {
                break
            }

            let isMask = def.op == .And and def.form == .None and def.flags == .ImmB and (def.imm & 63) == 63 or def.op == .And and def.form == .None and def.flags == .ImmB and (def.imm & 31) == 31 and body.insts[.at].type == .I32
            if not isMask and (def.op != .Truncate and def.op != .ExtendU and def.op != .ExtendS or def.flags != .Zero)
            {
                break
            }

            deref since = Math.min(deref since, .indexOf(def))
            result      = def.a
        }

        return result
    }

    // Returns whether `value` is 0 or 1.
    mtd isBit(value: u32, depth = 0_u32)->bool
    {
        const MaxDepth = 3

        let def = .body().onlyDef(value)
        if not def
        {
            return false
        }

        if def.op == .MemEqual or traits(def.op) & .Compare
        {
            return true
        }

        return def.type == .I8 and
               (def.op == .And or def.op == .Or) and
               def.flags == .Zero and
               def.form == .None and
               depth < MaxDepth and
               .isBit(def.a, depth + 1) and
               .isBit(def.b, depth + 1)
    }

    // Makes one choice out of a choice inside another one, when they share a value.
    mtd joinChoices(inst: *Inst)
    {
        const MaxChoices = 8
        for _ in MaxChoices
        {
            var wasJoined = false
            for isSecond in [false, true]
            {
                wasJoined = wasJoined or .joinChoice(inst, isSecond)
            }

            if not wasJoined
            {
                return
            }
        }
    }

    // Tries with the second value of `inst` when `isSecond` is set, or else with the first one.
    mtd joinChoice(inst: *Inst, isSecond: bool)->bool
    {
        let inner = .innerDef(isSecond ? inst.b : inst.a)
        let base  = isSecond ? inst.a : inst.b
        if not inner or
           inst.a == inst.b or
           inner.op != .Select or
           inner.type != inst.type or
           inner.form != .None or
           ((inner.flags | inst.flags) & ~.Invert) != .Zero or
           inner.a == inner.b or
           (inner.a != base and inner.b != base)
        {
            return false
        }

        // Both conditions must be known where the first choice is made.
        let body   = .body()
        let at     = .indexOf(inner)
        let first  = inner.c
        let second = inst.c
        let value  = inner.a == base ? inner.b : inner.a
        if not .isBit(first) or
           not .isBit(second) or
           body.values[second].lastDef > at or
           not .isSame(base, at) or
           not .isSame(value, at)
        {
            return false
        }

        // `value` is the result when each condition, or its opposite, holds.
        let isFirst  = (inner.a == value) != ((inner.flags & .Invert) == .Invert)
        let isOther  = isSecond == ((inst.flags & .Invert) == .Invert)
        let truth    = inner.dst
        let isEither = not isFirst and not isOther
        inner.op    = isEither ? .Or : .And
        inner.type  = .I8
        inner.flags = .Zero
        inner.a     = isFirst ? second : first
        inner.b     = isFirst ? first : second
        inner.c     = NoValue
        if isFirst != isOther
        {
            inner.form = .AndNot
        }

        body.values[truth].type = .I8
        body.values[base].uses  -= 1
        inst.a                  = value
        inst.b                  = base
        inst.c                  = truth
        inst.flags              = isEither ? .Invert : .Zero
        return true
    }

    // Finds an integer that a condition increases by one.
    mtd count(inst: *Inst)
    {
        let body = .body()
        for isSecond in [false, true]
        {
            let sum  = .innerDef(isSecond ? inst.b : inst.a)
            let base = isSecond ? inst.a : inst.b
            if not sum or
               inst.a == inst.b or
               sum.op != .Add or
               sum.type != inst.type or
               sum.form != .None or
               sum.flags != .ImmB or
               sum.imm != 1 or
               sum.a != base or
               not .isSame(base, .indexOf(sum))
            {
                continue
            }

            let isInverted = isSecond != ((inst.flags & .Invert) == .Invert)
            if inst.flags & .Fused
            {
                if not .isCarry(ref body.insts[inst.c])
                {
                    return
                }
            }
            else if not .isBit(inst.c)
            {
                return
            }

            .erase(sum)
            body.values[base].uses -= 1
            inst.form  = .Count
            inst.flags &= ~.Invert
            inst.flags |= isInverted ? .Invert : .Zero
            inst.a     = NoValue
            inst.b     = base
            return
        }
    }

    // Finds the sum of an integer and of a comparison that the carry tells.
    mtd addCarry(inst: *Inst)->bool
    {
        let body = .body()
        for isSecond in [false, true]
        {
            let extended = .innerDef(isSecond ? inst.b : inst.a)
            let base     = isSecond ? inst.a : inst.b
            if not extended or
               extended.op != .ExtendU or
               extended.flags != .Zero or
               extended.form != .None or
               inst.a == inst.b
            {
                continue
            }

            let truth   = extended.a
            let compare = .innerDef(truth)
            if not compare or
               not (traits(compare.op) & .Compare) or
               compare.flags & (.MemA | .MemB) or
               not .isCarry(compare) or
               not .isSame(compare.a, .indexOf(compare)) or
               not .isSame(compare.b, .indexOf(compare))
            {
                continue
            }

            .erase(extended)
            body.values[truth].uses = 0
            compare.flags |= .Fused
            inst.c        = .indexOf(compare)
            inst.op       = .Select
            inst.form     = .Count
            inst.flags    = .Fused
            inst.a        = NoValue
            inst.b        = base
            return true
        }

        return false
    }

    // Adds twice, four or eight times a value with the instruction that computes addresses. Another factor can leave
    // three, five or nine, which the same instruction multiplies by.
    mtd scale(inst: *Inst)
    {
        if inst.a == inst.b
        {
            return
        }

        for isSecond in [true, false]
        {
            let scaled = .innerDef(isSecond ? inst.b : inst.a)
            if not scaled or scaled.form != .None or scaled.flags != .ImmB or scaled.type != inst.type
            {
                continue
            }

            var value = scaled.dst
            var shift = scaled.imm
            if scaled.op == .Shl and shift >= 1 and shift <= 3 and .isSame(scaled.a, .indexOf(scaled))
            {
                value = scaled.a
                .erase(scaled)
            }
            else if scaled.op == .Mul and scaled.imm
            {
                shift = Swag.trailingZeros(scaled.imm)
                let odd = scaled.imm >> shift
                if shift < 1 or shift > 3 or odd != 3 and odd != 5 and odd != 9
                {
                    continue
                }

                scaled.imm = odd
            }
            else
            {
                continue
            }

            inst.a    = isSecond ? inst.a : inst.b
            inst.b    = value
            inst.imm  = shift
            inst.form = .Scaled
            return
        }
    }

    // Returns whether the carry can tell the result of a comparison.
    mtd isCarry(compare: *Inst)->bool
    {
        if compare.form != .None or isFloat(compare.type)
        {
            return false
        }

        // A comparison with one sets the carry exactly when the unsigned value is zero.
        if (compare.op == .Eq or compare.op == .Ne) and (compare.flags & .ImmB) and not compare.imm
        {
            let isEqual = compare.op == .Eq
            compare.op    = isEqual ? .LtU : .LeU
            compare.flags = isEqual ? compare.flags & ~.Swapped : compare.flags | .Swapped
            compare.imm   = 1
            return true
        }

        if compare.op == .LeU and (compare.flags & .ImmB) and not (compare.flags & .Swapped)
        {
            // `x <= 9` is `x < 10`. The constant is signed.
            let limit = compare.type == .I8 ? 0x7F_u64 : compare.type == .I16 ? 0x7FFF : 0x7FFF_FFFF
            if compare.imm >= limit
            {
                return false
            }

            compare.op  = .LtU
            compare.imm += 1
        }

        return compare.op == ((compare.flags & .Swapped) ? .LeU : .LtU)
    }

    // A mask of the low 32 bits is a move between two registers, without the constant.
    mtd keepLowHalf(inst: *Inst)->bool
    {
        let body = .body()
        var bits = 0_u64
        if inst.type != .I64 or not body.constantOf(inst.b, ref bits) or bits != 0xFFFF_FFFF
        {
            return false
        }

        body.release(inst.b)
        inst.b    = NoValue
        inst.c    = NoValue
        inst.form = .LowHalf
        return true
    }

    // Finds the lowest bit of an integer in `x & -x`, and the other ones in `x & (x - 1)`.
    mtd findLowestBit(inst: *Inst)->bool
    {
        let body = .body()
        for isSecond in [true, false] where inst.a != inst.b
        {
            let def   = .innerDef(isSecond ? inst.b : inst.a)
            let value = isSecond ? inst.a : inst.b
            if not def or
               def.type != inst.type or
               def.form != .None or
               not .isSame(value, .indexOf(def))
            {
                continue
            }

            let isNegated = def.op == .Neg and def.flags == .Zero
            let isLess    = def.flags == .ImmB and
                            (def.op == .Add and cast #bit(s64, def.imm) == -1 or def.op == .Sub and def.imm == 1)
            if def.a != value or not isNegated and not isLess
            {
                continue
            }

            .erase(def)
            body.values[value].uses -= 1
            inst.a    = value
            inst.b    = NoValue
            inst.c    = NoValue
            inst.form = isNegated ? .LowestBit : .NoLowestBit
            return true
        }

        return false
    }

    // Finds the mask that `(1 << n) - 1` gives.
    mtd keepLowBits(inst: *Inst)->bool
    {
        let body = .body()
        for isSecond in [true, false] where inst.a != inst.b
        {
            let mask = .innerDef(isSecond ? inst.b : inst.a)
            if not mask or
               mask.type != inst.type or
               mask.form != .None or
               mask.flags != .ImmB or
               not (mask.op == .Add and cast #bit(s64, mask.imm) == -1 or mask.op == .Sub and mask.imm == 1)
            {
                continue
            }

            let shift = .innerDef(mask.a)
            var bits  = 0_u64
            if not shift or
               shift.op != .Shl or
               shift.type != inst.type or
               shift.form != .None or
               shift.flags != .Zero or
               not body.constantOf(shift.a, ref bits) or
               bits != 1 or
               not .isSame(shift.b, .indexOf(shift))
            {
                continue
            }

            let count = shift.b
            let taken = isSecond ? inst.b : inst.a
            body.values[count].uses += 1
            inst.a    = isSecond ? inst.a : inst.b
            inst.b    = count
            inst.c    = NoValue
            inst.form = .LowBits
            body.release(taken)
            return true
        }

        return false
    }

    mtd takeField(inst: *Inst)
    {
        let width = inst.imm == 0xFF ? 8_u64 : inst.imm == 0xFFFF ? 16 : 0
        let shift = .innerDef(inst.a)
        if width and .loadField(inst, 0, width)
        {
            return
        }

        if not width or
           not shift or
           shift.op != .ShrU or
           shift.type != inst.type or
           (inst.type != .I32 and inst.type != .I64) or
           shift.form != .None or
           shift.flags != .ImmB or
           shift.imm % 8 != 0 or
           shift.imm + width > 8_u64 << sizeLog2(inst.type) or
           not .isSame(shift.a, .indexOf(shift))
        {
            return
        }

        let place = shift.imm
        inst.a    = shift.a
        inst.imm  |= place << 16
        inst.form = .Field
        .erase(shift)
        discard .loadField(inst, place, width)
    }

    // Loads the `width` bits from bit `shift` on of the integer that `inst` reads, when nothing else needs the other ones.
    mtd loadField(inst: *Inst, shift, width: u64)->bool
    {
        let body = .body()
        let load = .innerDef(inst.a)
        if not load or
           load.op != .Load or
           load.form != .None or
           load.flags != .Zero or
           (load.type != .I32 and load.type != .I64) or
           shift + width > 8_u64 << sizeLog2(load.type)
        {
            return false
        }

        let since   = .indexOf(load)
        var address = body.addresses[load.c]
        for i in since + 1 until .at
        {
            let other = ref body.insts[i]
            if traits(other.op) & .Writes or other.flags & .Vector
            {
                return false
            }
        }

        if not .isSame(address.index, since) or (address.kind == .Value and not .isSame(address.base, since))
        {
            return false
        }

        address.disp += cast(s64, shift / 8)
        inst.op      = .Load
        inst.type    = width == 8 ? .I8 : .I16
        inst.form    = .None
        inst.flags   = .Zero
        inst.imm     = 0
        inst.a       = NoValue
        inst.b       = NoValue
        inst.c       = cast(u32, body.addresses.count)
        body.addresses.add(address)
        .erase(load)
        return true
    }

    // `-x * y + z` subtracts the product, two opposites cancel out, and `x * y + -z` subtracts `z`.
    mtd foldOpposites(inst: *Inst)
    {
        for isSecond in [false, true]
        {
            if isSecond and inst.flags & .MemB
            {
                break
            }

            let def = .innerDef(isSecond ? inst.c : inst.a)
            if not def or
               def.op != .NegF or
               def.form != .None or
               def.flags != .Zero or
               not .isSame(def.a, .indexOf(def))
            {
                continue
            }

            if isSecond
            {
                inst.c = def.a
            }
            else
            {
                inst.a = def.a
            }

            inst.flags ^= .Invert
            .erase(def)
        }

        let def = .innerDef(inst.b)
        if def and
           def.op == .NegF and
           def.form == .None and
           def.flags == .Zero and
           .isSame(def.a, .indexOf(def))
        {
            inst.b     = def.a
            inst.flags |= .Swapped
            .erase(def)
        }
    }

    // Changes the sign of a number that stays in a register of floats.
    mtd flipSign(inst: *Inst)
    {
        let both = .innerDef(inst.a)
        if not both or
           both.op != .Xor or
           both.form != .None or
           both.flags != .Zero
        {
            return
        }

        for isSecond in [false, true]
        {
            let bits = .innerDef(isSecond ? both.b : both.a)
            let sign = isSecond ? both.a : both.b
            if not bits or
               bits.op != .BitCast or
               bits.form != .None or
               bits.flags != .Zero or
               .body().values[bits.a].type != inst.type or
               not .isSame(bits.a, .indexOf(bits)) or
               not .isSame(sign, .indexOf(both))
            {
                continue
            }

            deref inst = Inst{op: .NegF, type: inst.type, form: .FlipSign, dst: inst.dst, a: bits.a, b: sign, c: NoValue, position: inst.position}
            .erase(both)
            .erase(bits)
            return
        }
    }

    mtd invertOperand(inst: *Inst)
    {
        for isSecond in [false, true]
        {
            let def = .innerDef(isSecond ? inst.b : inst.a)
            if not def or
               def.op != .Not or
               def.type != inst.type or
               def.flags != .Zero or
               inst.a == inst.b or
               not .isSame(def.a, .indexOf(def))
            {
                continue
            }

            if isSecond
            {
                inst.b = inst.a
            }

            inst.a    = def.a
            inst.c    = NoValue
            inst.form = .AndNot
            .erase(def)
            return
        }
    }

    // Applies a mask that both operands share once, after them.
    mtd factor(inst: *Inst)
    {
        var first  = .innerDef(inst.a)
        var second = .innerDef(inst.b)
        if not first or not second or first == second
        {
            return
        }

        if .indexOf(first) > .indexOf(second)
        {
            swap(ref first, ref second)
        }

        let head = unwrap first
        let tail = unwrap second
        if head.op != .And or
           tail.op != .And or
           head.flags != .Zero or
           tail.flags != .Zero or
           head.form != .None or
           tail.form != .None or
           head.type != inst.type or
           tail.type != inst.type
        {
            return
        }

        let isFirst = head.a == tail.a or head.a == tail.b
        let shared  = isFirst ? head.a : head.b
        if not isFirst and head.b != tail.a and head.b != tail.b
        {
            return
        }

        let y  = isFirst ? head.b : head.a
        let z  = shared == tail.a ? tail.b : tail.a
        let at = .indexOf(head)
        if not .isSame(shared, at) or not .isSame(y, at) or y == z
        {
            return
        }

        // The second mask becomes the operation, and the operation the mask.
        tail.op = inst.op
        tail.a  = y
        tail.b  = z
        inst.op = .And
        inst.a  = shared
        inst.b  = tail.dst
        .erase(head)
        .body().values[shared].uses -= 1
    }
}

// Loads.
private impl Combiner
{
    mtd joinLoads(inst: *Inst, isLane = false)->bool
    {
        .parts.clear()
        .inner.clear()
        if not .collect(inst.a, inst.type, 0) or not .collect(inst.b, inst.type, 0)
        {
            return false
        }

        // Put the parts in the order of their place.
        for i in 1 until .parts.count
        {
            var k = i
            while k and .parts[k].shift < .parts[k - 1].shift
            {
                swap(ref .parts[k], ref .parts[k - 1])
                k -= 1
            }
        }

        let body = .body()
        let low  = body.insts[.parts[0].at]
        let high = body.insts[.parts.back().at]
        var size = 0_u64
        for part in .parts
        {
            if part.shift != size * 8
            {
                return false
            }

            size += 1_u64 << sizeLog2(body.insts[part.at].type)
        }

        if (size != 2 and size != 4 and size != 8) or size > 1_u64 << sizeLog2(inst.type)
        {
            return false
        }

        // The addresses go up with the place, or down.
        let start  = body.addresses[low.c]
        let end    = body.addresses[high.c]
        let isSwap = end.disp < start.disp
        if isLane and size != 1_u64 << sizeLog2(inst.type)
        {
            return false
        }

        let lowest = isSwap ? high.c : low.c
        let base   = body.addresses[lowest]
        var oldest = .at
        for part in .parts
        {
            let load    = body.insts[part.at]
            let address = body.addresses[load.c]
            let bytes   = 1_u64 << sizeLog2(load.type)
            let place   = cast(s64, isSwap ? size - part.shift / 8 - 1 : part.shift / 8)
            if address.kind != base.kind or
               address.scale != base.scale or
               address.base != base.base or
               (isLane and address.object != base.object) or
               address.index != base.index or
               address.disp != base.disp + place or
               (isSwap and bytes != 1)
            {
                return false
            }

            oldest = Math.min(oldest, part.at)
        }

        for i in oldest + 1 until .at
        {
            let other = ref body.insts[i]
            if traits(other.op) & .Writes or other.flags & .Vector
            {
                return false
            }
        }

        if not .isSame(base.index, oldest) or (base.kind == .Value and not .isSame(base.base, oldest))
        {
            return false
        }

        // One load reads the address for all of them.
        let uses = cast(u32, .parts.count - 1)
        if base.kind == .Value
        {
            body.values[base.base].uses -= uses
        }

        if base.index != NoValue
        {
            body.values[base.index].uses -= uses
        }

        for value in .inner
        {
            .erase(ref body.insts[body.values[value].lastDef - 1])
        }

        if isLane and isSwap
        {
            deref inst = Inst{op: .SwapBytes, type: inst.type, flags: .MemA, dst: inst.dst, c: lowest}
            return true
        }

        inst.op   = .Load
        inst.type = size == 2 ? .I16 : size == 4 ? .I32 : .I64
        inst.form = isSwap ? .SwapBytes : .None
        inst.a    = NoValue
        inst.b    = NoValue
        inst.c    = lowest
        return true
    }

    // Finds the loads that make `value`, of type `type`, once shifted by `shift` bits.
    mtd collect(value: u32, type: IrType, shift: u64)->bool
    {
        let found = .innerDef(value)
        if not found or .inner.count >= MaxParts * 4
        {
            return false
        }

        let def = found
        .inner.add(value)
        if def.op == .Load
        {
            if isFloat(def.type) or def.form != .None or .parts.count == MaxParts
            {
                return false
            }

            .parts.add(LoadPart{.indexOf(def), shift})
            return true
        }

        if (def.flags & ~InstFlags.ImmB) != .Zero or def.form != .None
        {
            return false
        }

        switch def.op
        {
        case .Or, .Xor, .Add:
            return def.type == type and
                   def.flags == .Zero and
                   .collect(def.a, type, shift) and
                   .collect(def.b, type, shift)

        case .Shl:

            // Nothing may be shifted out, which the places of the parts tell: they follow each other.
            return def.type == type and
                   (def.flags & .ImmB) and
                   .collect(def.a, type, shift + def.imm)

        case .ExtendU:
            let from = .body().values[def.a].type
            return def.type == type and from != type and .collectNarrow(def.a, from, type, shift)

        default:
            return false
        }
    }

    // Finds the loads of an integer that is extended from type `from` to `type`.
    mtd collectNarrow(value: u32, from, type: IrType, shift: u64)->bool
    {
        let known = .parts.count
        if not .collect(value, from, shift)
        {
            return false
        }

        // The narrow type must hold every part.
        for i in known until .parts.count
        {
            let bits = 8_u64 << sizeLog2(.body().insts[.parts[i].at].type)
            if .parts[i].shift - shift + bits > 8_u64 << sizeLog2(from)
            {
                return false
            }
        }

        return sizeLog2(type) > sizeLog2(from)
    }
}
