#global internal
#global namespace X64

using Core

// Replaces small trees of integer operations by the one machine instruction that does their work.
//
// This comes after everything that puts operations in vectors, which knows them one by one:
//
// - `x & 0xFFFFFFFF` needs no constant;
// - `x << n | x >> (width - n)` is a rotation, whether `n` is known or not;
// - bytes next to each other in memory, each one at its place in an integer, are one load, which exchanges
//   the bytes when the first one is the highest;
// - `~x & y` is one operation;
// - `(x & y) ^ (x & z)` is `x & (y ^ z)`, and the same with `|`.
//
// What a tree is made of must have no other use, and be computed in its block.
struct Combiner
{
    private
    {
        target: maybe *Body
        first:  u32      // First instruction of the block
        at:     u32      // Instruction that ends the tree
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
    mtd run(body: *Body)
    {
        .target = body
        for block in body.blocks
        {
            // The root of a tree comes last, so it is seen before the smaller trees inside.
            .first = block.first
            var i  = block.end
            while i > block.first
            {
                i -= 1
                let inst = ref body.insts[i]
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
                    discard .rotate(inst)

                case .And:
                    if not .keepLowHalf(inst)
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
        if info.uses != 1 or info.defs != 1 or info.lastDef <= .first or info.lastDef > .at or .at - info.lastDef > MaxDistance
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
            inst.op   = op
            inst.form = .Rotate
            inst.a    = source
            inst.b    = count
            inst.c    = NoValue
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
        for MaxSteps
        {
            let def = body.onlyDef(result)
            if not def or not .isInBlock(def)
            {
                break
            }

            let isMask = def.op == .And and def.form == .None and def.flags == .ImmB and (def.imm & 63) == 63 or
                         def.op == .And and def.form == .None and def.flags == .ImmB and (def.imm & 31) == 31 and body.insts[.at].type == .I32
            if not isMask and (def.op != .Truncate and def.op != .ExtendU and def.op != .ExtendS or def.flags != .Zero)
            {
                break
            }

            deref since = Math.min(deref since, .indexOf(def))
            result = def.a
        }

        return result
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
    mtd joinLoads(inst: *Inst)->bool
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
        let start   = body.addresses[low.c]
        let end     = body.addresses[high.c]
        let isSwap  = end.disp < start.disp
        let lowest  = isSwap ? high.c : low.c
        let base    = body.addresses[lowest]
        var oldest  = .at
        for part in .parts
        {
            let load    = body.insts[part.at]
            let address = body.addresses[load.c]
            let bytes   = 1_u64 << sizeLog2(load.type)
            let place   = cast(s64, isSwap ? size - part.shift / 8 - 1 : part.shift / 8)
            if address.kind != base.kind or
               address.scale != base.scale or
               address.base != base.base or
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
