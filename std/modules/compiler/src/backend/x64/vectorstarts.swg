#global internal
#global namespace X64

using Core

// Holds a scalar known before the loop, folded as far as possible.
struct Known
{
    kind:    KnownKind
    value:   u32
    bits:    u64         // The constant, sign-extended
    address: Address     // The place, without a base value nor an index
}

private enum KnownKind: u8
{
    Value
    Constant
    Place     // An address in a slot or in the module data
}

// Names the first two blocks that go to a block.
struct Sources
{
    first:  u32 = NoValue
    second: u32 = NoValue
    isMany: bool     // There are other ones
}

private impl Sources
{
    mtd add(block: u32)
    {
        if .first == NoValue or .first == block
        {
            .first = block
        }
        else if .second == NoValue or .second == block
        {
            .second = block
        }
        else
        {
            .isMany = true
        }
    }
}

// Computes before a vector loop what its values hold in the first iteration, folded as far as possible.
private impl Vectorizer
{
    // Writes `op` on `a` and `b`, or on `a` and `imm` when `b` is absent, and returns its result.
    mtd compute(op: IrOp, type: IrType, a, b: u32, imm: u64 = 0)->Known
    {
        let dst    = .body().addTemporary(type)
        let hasImm = b == NoValue and (traits(op) & .TwoOperands)
        .emit(Inst{op: op, type: type, flags: hasImm ? .ImmB : .Zero, dst: dst, a: a, b: b, c: NoValue, imm: imm})
        return Known{value: dst}
    }

    func constant(type: IrType, bits: u64)->Known
    {
        return Known{kind: .Constant, bits: cast #bit(u64, signExtend(type, bits))}
    }

    // Returns a value that holds `known`.
    mtd valueOf(known: Known, type: IrType)->u32
    {
        switch known.kind
        {
        case .Value:    return known.value
        case .Constant: return .compute(.Const, type, NoValue, NoValue, zeroExtend(type, known.bits)).value
        case .Place:    return .pointerTo(known.address)
        }
    }

    // Returns a value that holds an address and stays in a register.
    mtd pointerTo(address: Address)->u32
    {
        let dst = .body().addTemporary(.I64)
        .body().values[dst].isKept = true
        .emit(Inst{op: .SlotAddress, type: .I64, dst: dst, a: NoValue, b: NoValue, c: .body().addAddress(address)})
        return dst
    }

    mtd binary(op: IrOp, type: IrType, x, y: Known)->Known
    {
        var a = x
        var b = y
        if a.kind == .Constant and b.kind != .Constant and (traits(op) & .Commutes)
        {
            a = y
            b = x
        }

        if b.kind != .Constant
        {
            return .compute(op, type, .valueOf(a, type), .valueOf(b, type))
        }

        if a.kind == .Constant
        {
            switch op
            {
            case .Add: return constant(type, a.bits + #wrap b.bits)
            case .Sub: return constant(type, a.bits - #wrap b.bits)
            case .Mul: return constant(type, a.bits * #wrap b.bits)
            case .And: return constant(type, a.bits & b.bits)
            case .Shl: return constant(type, a.bits << cast(u32, b.bits & 63))
            default:   break
            }
        }

        if op == .Sub
        {
            return .binary(.Add, type, a, constant(type, 0 - #wrap b.bits))
        }

        let imm = cast #bit(s64, b.bits)
        if op == .Add
        {
            if not imm
            {
                return a
            }

            if a.kind == .Place and fits32(a.address.disp + imm)
            {
                a.address.disp += imm
                return a
            }
        }

        if (op == .Mul and imm == 1) or (op == .Shl and not imm)
        {
            return a
        }

        if op == .Mul and imm == -1
        {
            return .compute(.Neg, type, .valueOf(a, type), NoValue)
        }

        if op == .Mul and imm > 0 and Math.isPowerOf2(b.bits)
        {
            return .compute(.Shl, type, .valueOf(a, type), NoValue, Math.trailingZeros(b.bits))
        }

        let left = .valueOf(a, type)
        return fits32(imm) ? .compute(op, type, left, NoValue, b.bits) : .compute(op, type, left, .valueOf(b, type))
    }

    mtd extend(x: Known, isSigned: bool)->Known
    {
        if x.kind == .Constant
        {
            return Known{kind: .Constant, bits: isSigned ? x.bits : zeroExtend(.I32, x.bits)}
        }

        return .compute(isSigned ? .ExtendS : .ExtendU, .I64, .valueOf(x, .I32), NoValue)
    }

    // Returns what `value` holds before the first iteration.
    mtd startOf(value: u32)->Known
    {
        let fact = ref .facts[value]
        if fact.defs
        {
            return fact.start
        }

        let def = .body().onlyDef(value)
        if def and def.op == .Const and not isFloat(def.type)
        {
            return constant(def.type, def.imm)
        }

        if def and def.op == .SlotAddress and .body().isRecomputable(def)
        {
            return Known{kind: .Place, address: .body().addresses[def.c]}
        }

        return Known{value: value}
    }

    // Finds the blocks that go to each block. A loop only has its entry and its last block.
    mtd findSources()
    {
        .sources.resize(.body().blocks.count)
        for block, k in .body().blocks
        {
            let last = ref .body().insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                .sources[last.a].add(cast(u32, k))
            }

            if last.op == .Branch
            {
                .sources[last.b].add(cast(u32, k))
            }
        }
    }

    // Returns the first value of `value`, which the loop makes grow.
    mtd firstValue(value: u32)->Known
    {
        let info = ref .body().values[value]

        // The slow copy of a checked loop can also write the same counter.
        // Only definitions on the path into this loop determine its start.
        if info.defs < 2
        {
            return Known{value: value}
        }

        // Walk back from the entry of the loop, as long as there is a single way.
        if .sources.isEmpty()
        {
            .findSources()
        }

        let sources = .sources[.block]
        if sources.isMany or (sources.first != .latch and sources.second != .latch)
        {
            return Known{value: value}
        }

        const MaxEntryBlocks = 8     // Bound the walk to the initialization of a loop variable.

        var source = value
        var from   = sources.first == .latch ? sources.second : sources.first
        for _ in MaxEntryBlocks
        {
            if from == NoValue
            {
                break
            }

            let block   = .body().blocks[from]
            let paths   = .sources[from]
            let repeats = paths.first == from or paths.second == from
            var i       = block.end
            while i > block.first
            {
                i -= 1
                let inst = ref .body().insts[i]
                if inst.op == .Nop or inst.dst != source
                {
                    continue
                }

                if repeats
                {
                    return Known{value: value}
                }

                // The counter and its total can start from the same zero. Follow the copy
                // backwards, before the loop changes either of them.
                if inst.op == .Copy and not (inst.flags & (.MemA | .Fused)) and .body().values[inst.a].type == info.type
                {
                    source = inst.a
                    continue
                }

                return inst.op == .Const ? constant(inst.type, inst.imm) : Known{value: value}
            }

            // A one-block scan can precede the vector loop. Look past it
            // only when it leaves the value untouched and has one entry.
            if repeats and block.predecessors == 2 and not paths.isMany
            {
                from = paths.first == from ? paths.second : paths.first
                continue
            }

            if block.predecessors != 1 or block.from == from
            {
                break
            }

            from = block.from
        }

        return Known{value: value}
    }

    // Returns `address` in the first iteration.
    mtd startAddress(address: Address)->Address
    {
        var result = address
        if result.kind == .Value
        {
            let base = .startOf(result.base)
            if base.kind == .Place and fits32(result.disp + base.address.disp)
            {
                result.kind = base.address.kind
                result.base = base.address.base
                result.disp += base.address.disp
            }
            else
            {
                result.base = .valueOf(base, .I64)
            }
        }

        if result.index != NoValue
        {
            let index = .startOf(result.index)
            let disp  = result.disp + #wrap cast #bit(s64, index.bits << result.scale)
            if index.kind == .Constant and fits32(disp)
            {
                result.index = NoValue
                result.scale = 0
                result.disp  = disp
            }
            else
            {
                result.index = .valueOf(index, .I64)
            }
        }

        return result
    }

    // Computes again, before the loop, what instruction `inst` gives in the first iteration.
    mtd computeStart(inst: *const Inst)->Known
    {
        let hasImm = (inst.flags & .ImmB) == .ImmB
        switch inst.op
        {
        case .Copy:
            return .startOf(inst.a)

        case .Const:
            if not isFloat(inst.type)
            {
                return constant(inst.type, inst.imm)
            }

        case .Add, .Sub, .Mul, .Shl:
            return .binary(inst.op, inst.type, .startOf(inst.a), hasImm ? constant(.I64, inst.imm) : .startOf(inst.b))

        case .ExtendS, .ExtendU:
            if .body().values[inst.a].type == .I32 and inst.type == .I64 and not (inst.flags & .MemA)
            {
                return .extend(.startOf(inst.a), inst.op == .ExtendS)
            }

        case .ShrU, .ShrS:
            let source = .startOf(inst.a)
            if source.kind == .Constant and hasImm and inst.imm < 32
            {
                let count = cast(u32, inst.imm)
                return constant(inst.type, inst.op == .ShrU ? zeroExtend(inst.type, source.bits) >> count : cast #bit(u64, cast #bit(s64, source.bits) >> count))
            }

        case .Truncate:
            let source = .startOf(inst.a)
            if source.kind == .Constant
            {
                return constant(inst.type, source.bits)
            }

        case .SlotAddress:
            let address = .startAddress(.body().addresses[inst.c])
            if address.index == NoValue
            {
                if address.kind != .Value
                {
                    return Known{kind: .Place, address: address}
                }

                return .binary(.Add, .I64, Known{value: address.base}, constant(.I64, cast #bit(u64, address.disp)))
            }

            return Known{value: .pointerTo(address)}

        default:
            break
        }

        var copy = deref inst
        if inst.op == .Load
        {
            copy.c = .body().addAddress(.startAddress(.body().addresses[inst.c]))
        }
        else if not (traits(inst.op) & .Address)
        {
            copy.a = .valueOf(.startOf(inst.a), .body().values[inst.a].type)
            if (traits(inst.op) & .TwoOperands) and not hasImm
            {
                copy.b = .valueOf(.startOf(inst.b), .body().values[inst.b].type)
            }

            if inst.form != .None
            {
                copy.c = .valueOf(.startOf(inst.c), .body().values[inst.c].type)
            }
        }

        copy.dst = .body().addTemporary(.body().values[inst.dst].type)
        .emit(copy)
        return Known{value: copy.dst}
    }

    mtd need(value: u32)
    {
        if value != NoValue
        {
            .facts[value].needed = true
        }
    }

    // Computes the first value of everything the vector loop starts from.
    mtd computeStarts()
    {
        for value in .touched
        {
            .facts[value].needed = false
        }

        for ref group in .groups
        {
            .need(group.address.kind == .Value ? group.address.base : NoValue)
            .need(group.address.index)
        }

        for guard in .guards
        {
            .need(guard.source)
        }

        for value in .halves
        {
            .need(value)
        }

        for total in .totals where total.kind == .Position
        {
            .need(total.linear)
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            if .body().vectorOps[i].shape == .Broadcast
            {
                .need(.body().vectorOps[i].scalar)
            }
        }

        var i = .end
        while i > .first
        {
            i -= 1
            let inst = ref .body().insts[i]
            if inst.dst == NoValue or not .facts[inst.dst].needed or .facts[inst.dst].grows
            {
                continue
            }

            var uses: UseList
            .body().collectUses(inst, ref uses)
            for u in uses.count
            {
                .need(uses.items[u])
            }
        }

        for value in .growing
        {
            .facts[value].start = .firstValue(value)
        }

        for at in .first until .end
        {
            let inst = .body().insts[at]
            if inst.dst != NoValue and .facts[inst.dst].needed and not .facts[inst.dst].grows
            {
                .facts[inst.dst].start = .computeStart(ref inst)
            }
        }
    }

    // Returns `known` in a form that an instruction of a loop can use.
    mtd valueOrConstant(known: Known)->Known
    {
        let isImmediate = known.kind == .Constant and fits32(cast #bit(s64, known.bits))
        return isImmediate ? known : Known{value: .valueOf(known, .I64)}
    }
}
