#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Gives the lanes of an operation another size.
//
// A value goes in the narrowest lanes that can compute the bits that something reads, so that a register holds more
// of them.
private impl Vectorizer
{
    mtd classifyExtension(inst: *const Inst, at: u32)->bool
    {
        let from     = .body().values[inst.a].type
        let isSigned = inst.op == .ExtendS
        if inst.flags & .MemA
        {
            let index = .wideLoadOp(inst.c, from, at)
            if index == NoValue
            {
                return false
            }

            if not .hasOneSize()
            {
                return .setVector(inst.dst, .extendLow(index, from, inst.type, isSigned))
            }

            return .extendLoad(index, inst.type, isSigned) and .setVector(inst.dst, index)
        }

        let fact = .factOf(inst.a, at)
        if fact.kind != .Vector or not .setField(fact.field)
        {
            return false
        }

        if not .hasOneSize()
        {
            return .setVector(inst.dst, fact.isMask ? .numberOf(fact, inst.type) : .extendLow(fact.index, from, inst.type, isSigned))
        }

        // An extension belongs to the load it follows.
        let op = ref .body().vectorOps[fact.index]
        if (op.shape != .Load and op.shape != .Spread) or op.from != from
        {
            return false
        }

        if op.type != op.from
        {
            return op.type == inst.type and op.isSigned == isSigned and .setVector(inst.dst, fact.index)
        }

        if op.isRead
        {
            return false
        }

        return .extendLoad(fact.index, inst.type, isSigned) and .setVector(inst.dst, fact.index)
    }

    // Makes load `index` extend what it reads to `type`, which changes the values its lanes can hold.
    //
    // The other fields that it reads must be extended in the same way.
    mtd extendLoad(index: u32, type: IrType, isSigned: bool)->bool
    {
        let op = ref .body().vectorOps[index]
        if op.shape != .Load and op.shape != .Spread
        {
            return false
        }

        if .field != NoValue and
           (op.fields & ~(1_u32 << .field)) and
           (op.type != type or op.isSigned != isSigned)
        {
            return false
        }

        op.type     = type
        op.isSigned = isSigned
        op.max      = .greatestOf(deref op)
        return true
    }

    // Extends the low bits of `index`, those of type `from`, to type `type`.
    mtd extendLow(index: u32, from, type: IrType, isSigned: bool)->u32
    {
        let size = sizeLog2(.body().vectorOps[index].type)
        if size < sizeLog2(type) or size == sizeLog2(from) or (isSigned and type == .I64)
        {
            return .widen(.resize(index, from), type, isSigned)
        }

        let wide = .resize(index, type)
        if wide == NoValue
        {
            return NoValue
        }

        let most = zeroExtend(from, Swag.U64.Max)
        if .body().vectorOps[wide].max <= (isSigned ? greatestSigned(from) : most)
        {
            return wide
        }

        if not isSigned
        {
            return .binaryOp(.And, type, wide, .constantOp(type, most))
        }

        let unused = (8_u32 << sizeLog2(type)) - (8_u32 << sizeLog2(from))
        return .shiftOp(.ShrS, type, .shiftOp(.Shl, type, wide, unused), unused)
    }

    // Returns an operation that does what `op` does, which is only added when there is none.
    mtd sharedOp(op: VectorOp)->u32
    {
        let twin = .fields == 1 ? .findTwin(op) : NoValue
        return twin != NoValue ? twin : .addOp(op)
    }

    // Returns an operation of the loop with the same shape, type, operands and sign, or `NoValue`.
    mtd findTwin(op: VectorOp)->u32
    {
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let other = ref .body().vectorOps[i]
            if other.shape == op.shape and
               other.a == op.a and
               other.b == op.b and
               other.type == op.type and
               other.offset == op.offset and
               other.isSigned == op.isSigned
            {
                return i
            }
        }

        return NoValue
    }

    // Extends the lanes of operation `index` to integers of type `type`.
    mtd widen(index: u32, type: IrType, isSigned: bool)->u32
    {
        var at = index
        while at != NoValue and sizeLog2(.body().vectorOps[at].type) < sizeLog2(type)
        {
            let from = .body().vectorOps[at]
            if isFloat(from.type)
            {
                return NoValue
            }

            let next = integerOf(sizeLog2(from.type) + 1)
            if from.shape == .Constant
            {
                at = .constantOp(next, isSigned ? cast #bit(u64, signExtend(from.type, from.imm)) : from.max)
                continue
            }

            // The two extensions of a value without a sign are the same.
            let isKept = isSigned and not from.isMask and from.max > greatestSigned(from.type)
            let op     = VectorOp{shape: .Widen, type: next, isSigned: isKept, isMask: from.isMask, a: at}
            at = .sharedOp(op)
        }

        return at
    }

    // Returns the low bits of operation `index` in the first of `types` whose lanes can compute them, or
    // `index` when none can.
    mtd lowOf(index: u32, types: [2] IrType)->u32
    {
        const MostSteps = 64_u32     // An operation read several times is visited as often

        if .hasOneSize()
        {
            return index
        }

        for type in types where not isFloat(type)
        {
            var steps = MostSteps
            let low   = .computeLow(index, type, ref steps)
            if low != NoValue
            {
                return low
            }
        }

        return index
    }

    // Returns the low 16 bits of the shift to the right, by `amount`, of the product `index` of numbers of
    // 16 bits, or `NoValue`. `field` is the one of the shift.
    mtd highProduct(index: u32, amount: u64, field: u32)->u32
    {
        let op   = .body().vectorOps[index]
        let code = vectorCodeOf(.Mul, .I32)
        if op.shape != .Binary or
           op.type != .I32 or
           op.code.opcode != code.opcode or
           op.code.map != code.map or
           amount == 0 or
           amount >= 32
        {
            return NoValue
        }

        for isSigned in [true, false]
        {
            let a = .wordOf(op.a, isSigned)
            let b = a == NoValue ? NoValue : .wordOf(op.b, isSigned)
            if b == NoValue
            {
                continue
            }

            let form = VectorCode{.P66, .Op0F, isSigned ? 0xE5_u16 : 0xE4}
            let high = .addOp(VectorOp{shape: .Binary, type: .I16, code: form, a: a, b: b})
            if amount >= 16
            {
                return .shiftOp(field == 4 ? .ShrS : .ShrU, .I16, high, amount - 16)
            }

            // The other bits come from the low half.
            let low = .shiftOp(.ShrU, .I16, .binaryOp(.Mul, .I16, a, b), amount)
            return .binaryOp(.Or, .I16, .shiftOp(.Shl, .I16, high, 16 - amount), low)
        }

        return NoValue
    }

    // Returns the lanes of 16 bits that operation `index` extends, with their sign or with zeros, or
    // `NoValue`.
    mtd wordOf(index: u32, isSigned: bool)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Constant
        {
            let isWord = isSigned ? op.max <= 0x7FFF or op.max >= 0xFFFF_8000 : op.max <= 0xFFFF
            return isWord ? .constantOp(.I16, op.imm) : NoValue
        }

        if op.shape != .Widen
        {
            return NoValue
        }

        let from = .body().vectorOps[op.a]
        if from.type == .I8 and (not op.isSigned or isSigned)
        {
            return .widen(op.a, .I16, op.isSigned)
        }

        return from.type == .I16 and (op.isSigned == isSigned or from.max <= 0x7FFF) ? op.a : NoValue
    }

    // Does what operation `index` does on lanes of type `type`, not larger than its own. Returns
    // `NoValue` when the low bits depend on others, or when that takes more than `steps` operations.
    mtd computeLow(index: u32, type: IrType, steps: *u32)->u32
    {
        let op = .body().vectorOps[index]
        if sizeLog2(op.type) <= sizeLog2(type)
        {
            return sizeLog2(op.type) == sizeLog2(type) ? index : NoValue
        }

        if not deref steps or isFloat(op.type)
        {
            return NoValue
        }

        deref steps -= 1
        switch op.shape
        {
        case .Constant:
            return .constantOp(type, op.imm)

        case .Pick:

            // Packing what was picked is cheap.
            let next = integerOf(sizeLog2(op.type) - 1)
            let half = VectorOp{shape: .Narrow, type: next, a: index}
            let twin = .findTwin(half)
            return .computeLow(twin != NoValue ? twin : .addOp(half), type, steps)

        case .Widen:
            if sizeLog2(.body().vectorOps[op.a].type) < sizeLog2(type)
            {
                return .widen(op.a, type, op.isSigned)
            }

            return .computeLow(op.a, type, steps)

        case .Shift:

            // A right shift must keep the high bits that can enter the result.
            let isLeft = op.b == 6
            let high   = isLeft or type != .I16 ? NoValue : .highProduct(op.a, op.imm, op.b)
            if high != NoValue
            {
                return high
            }

            let most = zeroExtend(type, Swag.U64.Max) >> (op.b == 4 ? 1_u32 : 0)
            if op.imm >= 8_u32 << sizeLog2(type) or
               (not isLeft and .body().vectorOps[op.a].max > most)
            {
                return NoValue
            }

            let a = .computeLow(op.a, type, steps)
            return a == NoValue ? NoValue : .shiftOp(isLeft ? .Shl : .ShrU, type, a, op.imm)

        case .Binary:
            for known in [IrOp.Add, .Sub, .Mul, .And, .Or, .Xor]
            {
                let code = vectorCodeOf(known, op.type)
                if code.opcode != op.code.opcode or code.map != op.code.map
                {
                    continue
                }

                let a = .computeLow(op.a, type, steps)
                let b = a == NoValue ? NoValue : .computeLow(op.b, type, steps)
                if b == NoValue
                {
                    return NoValue
                }

                return known == .Mul and type == .I8 ? .byteProduct(a, b) : .binaryOp(known, type, a, b)
            }

            return NoValue

        default:
            return NoValue
        }
    }

    // Returns the low bits of the lanes of operation `index`, in lanes of the size of `type`, which is
    // not larger. A mask can become larger too.
    mtd resize(index: u32, type: IrType)->u32
    {
        let size = sizeLog2(type)
        var at   = index
        if at != NoValue and sizeLog2(.body().vectorOps[at].type) > size
        {
            at = .lowOf(at, [type, type])
        }

        while at != NoValue and sizeLog2(.body().vectorOps[at].type) > size
        {
            let from = .body().vectorOps[at]
            if .hasOneSize() or isFloat(from.type)
            {
                return NoValue
            }

            let next = integerOf(sizeLog2(from.type) - 1)
            if from.shape == .Widen
            {
                at = from.a
                continue
            }

            if from.shape == .Constant
            {
                at = .constantOp(next, from.imm)
                continue
            }

            let op = VectorOp{shape: .Narrow, type: next, isMask: from.isMask, a: at}
            at = .sharedOp(op)
        }

        if at == NoValue or sizeLog2(.body().vectorOps[at].type) == size
        {
            return at
        }

        return .fields == 1 and .body().vectorOps[at].isMask ? .widen(at, integerOf(size), true) : NoValue
    }
}
