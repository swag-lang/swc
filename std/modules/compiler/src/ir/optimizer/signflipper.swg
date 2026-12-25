#global internal

using Core

// Changes the sign of a number without a branch, where one bit tells which sign it gets.
//
// ```text
// if bits & 4 != 0 { x = -y } else { x = y }          x = y ^ (bits & 4) << 29
// if bits & 4 != 0 { x = -2 * y } else { x = 2 * y }  x = 2 * y ^ (bits & 4) << 29
// ```
//
// Such a bit often comes from a hash or a table, and a jump that goes either way at random costs much more. The code
// also stays in one block, where the next passes compute several numbers at once.
struct SignFlipper
{
    private
    {
        definitions: maybe *Definitions
        flips:       Array!{Flip}
        code:        Array!{IrInst}
    }
}

// Describes a block whose branch only chooses a sign.
private struct Flip
{
    block:  u32
    kept:   u32     // Side whose code still runs, or `NoValue` when it has none
    join:   u32     // Where both sides go
    result: u32     // The number
    bit:    SignBit
}

// Tells that a number is negative when bit `place` of `value` is set, or clear.
private struct SignBit
{
    value:   u32
    place:   u32
    isClear: bool
}

// Describes the number that one side computes: `factor * base`.
private struct Scaled
{
    base:   u32 = NoValue
    factor: f64
}

impl SignFlipper
{
    // Changes the branches that can be, and tells whether there was one. `graph` must be built. The blocks that nothing
    // reaches any more stay.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
    {
        .flips.clear()
        .definitions = null
        for block in cast(u32, function.blocks.count) where function.terminatorOf(block).op == .Branch
        {
            .visit(function, graph, block)
        }

        if .flips.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl SignFlipper
{
    mtd visit(function: *IrFunction, graph: *FlowGraph, block: u32)
    {
        let last  = function.terminatorOf(block)
        let yes   = isSide(function, graph, block, last.a)
        let no    = isSide(function, graph, block, last.b)
        let after = yes ? function.terminatorOf(last.a).a : last.a
        if not yes and not no or after != (no ? function.terminatorOf(last.b).a : last.b)
        {
            return
        }

        .definitions = graph.describeValues(function)

        // The same variable, whichever side is taken.
        let result = resultOf(function, yes ? last.a : last.b)
        if result == NoValue or
           not isFloat(function.values[result]) or
           (no and resultOf(function, last.b) != result)
        {
            return
        }

        let one   = yes ? .scaleOf(function, last.a, result) : .scaleBefore(function, block, result, no ? last.b : last.a)
        let other = no ? .scaleOf(function, last.b, result) : .scaleBefore(function, block, result, last.a)
        if one.base == NoValue or
           one.base != other.base or
           one.factor == 0 or
           one.factor != -other.factor
        {
            return
        }

        var bit: SignBit
        if not .findBit(function, last.dst, function.values[result], ref bit)
        {
            return
        }

        // The side that keeps the sign runs, and the other condition changes it.
        let isYesKept = one.factor > 0
        bit.isClear = bit.isClear != isYesKept
        let kept = isYesKept ? (yes ? last.a : NoValue) : no ? last.b : NoValue
        .flips.add(Flip{block, kept, after, result, bit})
    }

    // Tells whether `side` is a few instructions that only `block` reaches.
    func isSide(function: *IrFunction, graph: *const FlowGraph, block, side: u32)->bool
    {
        const MaxSize = 4_u32
        return side != block and
               function.blocks[side].count <= MaxSize and
               function.terminatorOf(side).op == .Jump and
               graph.predecessorsOf(side).count == 1
    }

    // Returns what `side` writes last. Everything before must be a constant.
    func resultOf(function: *IrFunction, side: u32)->u32
    {
        let block = function.blocks[side]
        if block.count < 2
        {
            return NoValue
        }

        for i in block.first until block.first + block.count - 2 where function.code[i].op != .Const
        {
            return NoValue
        }

        let inst = ref function.code[block.first + block.count - 2]
        return writesValue(inst) ? inst.dst : NoValue
    }

    mtd scaleOf(function: *IrFunction, side, result: u32)->Scaled
    {
        let block = function.blocks[side]
        for i in block.first until block.first + block.count - 2 where .definitions!.isVariable[function.code[i].dst]
        {
            return Scaled{}
        }

        let inst = ref function.code[block.first + block.count - 2]
        if inst.type != function.values[result]
        {
            return Scaled{}
        }

        switch inst.op
        {
        case .Copy:
            return Scaled{inst.a, 1}

        case .NegF:
            return Scaled{inst.a, -1}

        case .AddF:
            return inst.a == inst.b and not isRounded(inst) ? Scaled{inst.a, 2} : Scaled{}

        case .MulF:
            for isSecond in [true, false] where not isRounded(inst)
            {
                let at = .definitions!.at[isSecond ? inst.b : inst.a]
                if .definitions.isVariable[isSecond ? inst.b : inst.a] or
                   at == NoValue or
                   function.code[at].op != .Const
                {
                    continue
                }

                let bits   = function.code[at].imm
                let factor = inst.type == .F64 ? cast #bit(f64, bits) : cast(f64, cast #bit(f32, cast(u32, bits & 0xFFFF_FFFF)))
                return Scaled{isSecond ? inst.a : inst.b, factor}
            }

        default:
            break
        }

        return Scaled{}
    }

    // Returns what `result` is when `side`, which `block` goes to, does not run.
    mtd scaleBefore(function: *IrFunction, block, result, side: u32)->Scaled
    {
        let range = function.blocks[block]
        for i in range.count - 1
        {
            // The side can read the number that was copied, or the copy.
            let inst = ref function.code[range.first + range.count - 2 - i]
            if inst.dst == result
            {
                let base   = .scaleOf(function, side, result).base
                let isCopy = inst.op == .Copy and inst.a == base and not .definitions!.isVariable[base]
                return Scaled{isCopy ? base : result, 1}
            }
        }

        return Scaled{result, 1}
    }

    // Finds the bit whose value is `condition`, when it can become the sign of a number of type `type`.
    mtd findBit(function: *IrFunction, condition: u32, type: IrType, bit: *SignBit)->bool
    {
        var test = .single(function, condition)
        if not test
        {
            return false
        }

        // `x & 4 != 0`, or `x & 1` alone.
        if (test.op == .Ne or test.op == .Eq) and .isNumber(function, test.b, 0)
        {
            bit.isClear = test.op == .Eq
            test        = .single(function, test.a)
        }

        if not test or test.op != .And
        {
            return false
        }

        let mask = .single(function, test.b)
        if not mask or mask.op != .Const
        {
            return false
        }

        let bits = mask.imm & maskOf(test.type)
        if bits == 0 or bits & (bits - 1)
        {
            return false
        }

        bit.value = test.dst
        bit.place = cast(u32, Math.trailingZeros(bits))
        return bit.place < sizeOf(type) * 8
    }

    // Returns the only instruction that writes `value`, when what it gives is still there.
    mtd single(function: *IrFunction, value: u32)->maybe *const IrInst
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue ? null : ref function.code[at]
    }

    mtd isNumber(function: *IrFunction, value: u32, number: u64)->bool
    {
        let inst = .single(function, value)
        return inst and inst.op == .Const and (inst.imm & maskOf(inst.type)) == number
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .code.reserve(function.code.count + .flips.count * 10)
        var next = 0_u64
        for ref block, i in function.blocks
        {
            let old    = deref block
            let isFlip = next < .flips.count and .flips[next].block == i
            block.first = cast(u32, .code.count)
            .code.add(function.code.toSlice()[old.first until old.first + old.count - (isFlip ? 1 : 0)])
            if isFlip
            {
                .write(function, ref .flips[next], function.code[old.first + old.count - 1].position)
                next += 1
            }

            block.count = cast(u32, .code.count) - block.first
        }

        swap(ref function.code, ref .code)
    }

    mtd write(function: *IrFunction, flip: *const Flip, position: u32)
    {
        if flip.kept != NoValue
        {
            let side = function.blocks[flip.kept]
            .code.add(function.code.toSlice()[side.first until side.first + side.count - 1])
        }

        let type  = function.values[flip.result]
        let whole = type == .F64 ? IrType.I64 : .I32
        let top   = sizeOf(type) * 8 - 1
        let from  = function.values[flip.bit.value]
        var sign  = flip.bit.value
        if from != whole
        {
            sign = .emit(function, IrInst{op: sizeOf(from) < sizeOf(whole) ? .ExtendU : .Truncate, type: whole, dst: NoValue, a: sign, position: position})
        }

        if flip.bit.place < top
        {
            let count = .emit(function, IrInst{op: .Const, type: whole, dst: NoValue, imm: top - flip.bit.place, position: position})
            sign = .emit(function, IrInst{op: .Shl, type: whole, dst: NoValue, a: sign, b: count, position: position})
        }

        if flip.bit.isClear
        {
            let mask = .emit(function, IrInst{op: .Const, type: whole, dst: NoValue, imm: 1_u64 << top, position: position})
            sign = .emit(function, IrInst{op: .Xor, type: whole, dst: NoValue, a: sign, b: mask, position: position})
        }

        let bits  = .emit(function, IrInst{op: .BitCast, type: whole, dst: NoValue, a: flip.result, position: position})
        let other = .emit(function, IrInst{op: .Xor, type: whole, dst: NoValue, a: bits, b: sign, position: position})
        .code.add(IrInst{op: .BitCast, type: type, dst: flip.result, a: other, position: position})
        .code.add(IrInst{op: .Jump, dst: NoValue, a: flip.join, position: position})
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .code.add(inst)
        .code.backPtr().dst = value
        return value
    }
}
