#global internal
#global namespace X64

using Core

// Reads arrays at the half of an index that grows by one, such as the colors of a picture that two pixels share.
//
// Two iterations read each element. A vector then takes half as many elements, and each one fills two lanes, when the first
// iteration is an even one. The half can also be a number like others: all the lanes of a vector then hold their own.
private impl Vectorizer
{
    // Recognizes the half of a value that grows by one: it only grows every other iteration.
    mtd startsHalf(inst: *const Inst, at: u32)->bool
    {
        if (inst.op != .ShrU and inst.op != .ShrS) or
           not (inst.flags & .ImmB) or
           inst.imm != 1 or
           .fields > 1 or
           .factOf(inst.a, at).step != 1
        {
            return false
        }

        let fact = ref .facts[inst.dst]
        fact.kind     = .Halved
        fact.index    = inst.a
        fact.step     = 1
        fact.isSigned = inst.op == .ShrS
        return true
    }

    // Finds how much a value computed from such a half grows, every other iteration.
    mtd classifyHalved(inst: *const Inst, at: u32)->bool
    {
        let fact   = ref .facts[inst.dst]
        let hasImm = (inst.flags & .ImmB) == .ImmB
        let first  = inst.op == .SlotAddress ? Fact{} : .factOf(inst.a, at)
        var source = first
        switch inst.op
        {
        case .SlotAddress:
            fact.step = .halvedStep(inst.c, at)
            if fact.step == UnknownStep
            {
                return false
            }

            source = .sourceOf(inst.c, at)

        case .Add:
            let second = hasImm ? Fact{kind: .Invariant} : .factOf(inst.b, at)
            source    = first.kind == .Halved ? first : second
            fact.step = source.step
            if (first.kind == .Halved ? second : first).kind != .Invariant
            {
                return false
            }

        case .Sub:
            if first.kind != .Halved or (not hasImm and .factOf(inst.b, at).kind != .Invariant)
            {
                return false
            }

            fact.step = first.step

        case .Mul, .Shl:
            if not hasImm
            {
                return false
            }

            fact.step = inst.op == .Mul ? first.step * #wrap cast #bit(s64, inst.imm) : first.step << cast(u32, inst.imm)

        case .Truncate:
            fact.step = first.step

        case .ExtendS, .ExtendU:
            if .body().values[inst.a].type != .I32 or inst.type != .I64
            {
                return false
            }

            // The guard takes the value to grow twice as fast as it does.
            fact.step = first.step
            .guards.add(ExtendGuard{inst.a, first.step, inst.op == .ExtendS})

        default:
            return false
        }

        if inst.type != .I32 and inst.type != .I64
        {
            return false
        }

        fact.kind     = .Halved
        fact.index    = source.index
        fact.isSigned = source.isSigned
        fact.step     = signExtend(inst.type, cast #bit(u64, fact.step))
        return true
    }

    // Returns the bytes that address `index` moves by every other iteration, or `UnknownStep`.
    mtd halvedStep(index, at: u32)->s64
    {
        let address = .body().addresses[index]
        let base    = address.kind == .Value ? .factOf(address.base, at) : Fact{kind: .Invariant}
        let number  = address.index != NoValue ? .factOf(address.index, at) : Fact{kind: .Invariant}
        if base.kind == .Halved and number.kind == .Invariant
        {
            return base.step
        }

        return number.kind == .Halved and base.kind == .Invariant ? number.step << address.scale : UnknownStep
    }

    // Returns the half that address `index` depends on.
    mtd sourceOf(index, at: u32)->Fact
    {
        let address = .body().addresses[index]
        let base    = address.kind == .Value ? .factOf(address.base, at) : Fact{}
        return base.kind == .Halved ? base : .factOf(address.index, at)
    }

    // Returns whether `value` comes from the half of a value that grows by one.
    #[Swag.Inline]
    mtd isHalf(value, at: u32)->bool => value != NoValue and .facts[value].defs != 0 and .factOf(value, at).kind == .Halved

    // Turns the operands of `inst` that come from such a half into vectors: something else than an address needs them.
    mtd computeHalves(inst: *const Inst, at: u32)->bool
    {
        for value in [inst.a, inst.b] where .isHalf(value, at)
        {
            var isDone: bool
            for i in .first until at
            {
                let def = ref .body().insts[i]
                if def.op == .Nop or def.dst != value
                {
                    continue
                }

                isDone = .isHalf(def.a, i) or .isHalf(def.b, i) ? .computeHalves(def, i) and .classify(def, i) : .classifyVector(def, i)
            }

            if not isDone
            {
                return false
            }
        }

        return true
    }

    // Returns the operation that reads an array which two iterations at a time share an element of.
    mtd twiceOp(index: u32, type: IrType, at: u32)->u32
    {
        if .fields > 1 or .mask != NoValue or .way < 0
        {
            return NoValue
        }

        let half = .sourceOf(index, at)
        if not .halves.contains(half.index)
        {
            .halves.add(half.index)

            // An address never goes around, but a number of 32 bits can.
            if .body().values[half.index].type == .I32
            {
                .guards.add(ExtendGuard{half.index, 1, half.isSigned})
            }
        }

        let address = .body().addresses[index]
        let group   = .groupOf(address, 1_u32 << sizeLog2(type))
        let result  = .addOp(VectorOp{shape: .Twice, type: type, from: type})
        .way = 1
        .groups[group].isHalved = true
        .accesses.add(Access{result, group, address.disp - .groups[group].address.disp, false})
        .accesses.backPtr().at[0] = at
        return result
    }
}
