#global #[Swag.StrictSafety]
#global internal

using Core

// What an operation of the decoded form reads and writes.
#[Swag.EnumFlags]
private enum ByteTraits: u16
{
    Zero = 0
    ReadsA         // `a` is a register
    ReadsB         // `b` is a register
    ReadsD         // `d` is a register it reads
    ReadsExtra     // `extra` is a register
    ReadsNext      // The `a` of the next word is a register
    ReadsList      // Reads the arguments of a call at `b`
    Writes         // Writes register `d`
    Pure           // Does nothing else than writing `d`
}

private func buildByteTraits()->[#typeof(ByteOp).values.count] ByteTraits
{
    const Unary  = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.Pure
    const Binary = Unary | ByteTraits.ReadsB

    var table: #returntype
    for op in ByteOp
    {
        var traits = ByteTraits.Zero
        switch op
        {
        case .Const, .SlotAddress:                                           traits = ByteTraits.Writes | ByteTraits.Pure
        case .LoadSlot8, .LoadSlot16, .LoadSlot32, .LoadSlot64:              traits = ByteTraits.Writes | ByteTraits.Pure
        case .Move, .Zext8, .Zext16, .Zext32, .Sext8, .Sext16, .Sext32:      traits = Unary
        case .Add64I, .Add32I, .Mul64I, .Mul32I, .AndI, .OrI, .XorI:         traits = Unary
        case .Shl64I, .Shl32I, .ShrU64I, .ShrU32I, .ShrS64I, .ShrS32I:       traits = Unary
        case .EqI, .NeI, .LtUI, .LeUI, .LtS64I, .LeS64I, .LtS32I, .LeS32I:   traits = Unary
        case .Neg64, .Neg32, .NegF32, .SqrtF32, .NegF64, .SqrtF64:           traits = Unary
        case .FloorF32, .CeilF32, .TruncF32, .RoundF32:                      traits = Unary
        case .FloorF64, .CeilF64, .TruncF64, .RoundF64:                      traits = Unary
        case .CountOnes, .LeadingZeros64, .LeadingZeros32:                   traits = Unary
        case .TrailingZeros64, .TrailingZeros32, .SwapBytes64, .SwapBytes32: traits = Unary
        case .SignedToF32, .SignedToF64, .UnsignedToF32, .UnsignedToF64:     traits = Unary
        case .F32ToF64, .F64ToF32, .F32ToInt, .F64ToInt:                     traits = Unary
        case .Add64, .Add32, .Sub64, .Sub32, .Mul64, .Mul32:                 traits = Binary
        case .MulHigh, .And, .Or, .Xor, .Shl64, .Shl32:                      traits = Binary
        case .ShrU64, .ShrU32, .ShrS64, .ShrS32, .AddShifted:                traits = Binary
        case .Eq, .Ne, .LtU, .LeU, .LtS64, .LeS64, .LtS32, .LeS32:           traits = Binary
        case .AddF32, .SubF32, .MulF32, .DivF32, .EqF32, .NeF32:             traits = Binary
        case .LtF32, .LeF32, .AddF64, .SubF64, .MulF64, .DivF64:             traits = Binary
        case .EqF64, .NeF64, .LtF64, .LeF64:                                 traits = Binary
        case .AddAdd, .AddLtU, .OrLtU:                                       traits = Binary | ByteTraits.ReadsExtra
        case .DivS, .RemS, .DivU, .RemU, .Device:                            traits = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.ReadsB
        case .MulAddF32, .MulAddF64, .Select:                                traits = Binary | ByteTraits.ReadsNext
        case .Load8, .Load16, .Load32, .Load64:                              traits = ByteTraits.Writes | ByteTraits.ReadsA
        case .LoadAt8, .LoadAt16, .LoadAt32, .LoadAt64:                      traits = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.ReadsB
        case .LoadScaled16, .LoadScaled32, .LoadScaled64:                    traits = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.ReadsB
        case .Store8, .Store16, .Store32, .Store64:                          traits = ByteTraits.ReadsA | ByteTraits.ReadsB
        case .StoreAt8, .StoreAt16, .StoreAt32, .StoreAt64:                  traits = ByteTraits.ReadsA | ByteTraits.ReadsB | ByteTraits.ReadsD
        case .StoreScaled16, .StoreScaled32, .StoreScaled64:                 traits = ByteTraits.ReadsA | ByteTraits.ReadsB | ByteTraits.ReadsD
        case .StoreSlot8, .StoreSlot16, .StoreSlot32, .StoreSlot64:          traits = ByteTraits.ReadsB
        case .ZeroSlot, .ZeroSlot64:                                         traits = .Zero
        case .MemCopy:                                                       traits = ByteTraits.ReadsA | ByteTraits.ReadsB
        case .MemZero:                                                       traits = ByteTraits.ReadsA
        case .MemEqual, .Atomic:                                             traits = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.ReadsB | ByteTraits.ReadsNext
        case .Vector:                                                        traits = ByteTraits.ReadsA | ByteTraits.ReadsB | ByteTraits.ReadsNext
        case .Call, .CallHost, .MulWide:                                     traits = ByteTraits.Writes | ByteTraits.ReadsList
        case .CallIndirect:                                                  traits = ByteTraits.Writes | ByteTraits.ReadsA | ByteTraits.ReadsList
        case .Return, .JumpIf, .JumpIfNot:                                   traits = .ReadsA
        case .JumpEqI, .JumpNeI, .JumpLtUI, .JumpGeUI:                       traits = .ReadsA
        case .JumpLtS64I, .JumpGeS64I, .JumpLtS32I, .JumpGeS32I:             traits = .ReadsA
        case .StepJumpLtUI32, .StepJumpLtUI64:                               traits = .ReadsA
        case .JumpEq, .JumpNe, .JumpLtU, .JumpLeU:                           traits = ByteTraits.ReadsA | ByteTraits.ReadsB
        case .JumpLtS64, .JumpLeS64, .JumpLtS32, .JumpLeS32:                 traits = ByteTraits.ReadsA | ByteTraits.ReadsB
        case .StepJumpLtU32, .StepJumpLtU64:                                 traits = ByteTraits.ReadsA | ByteTraits.ReadsB
        case .Nop, .Next, .Jump, .Trap, .Stop, .Decode:                      traits = .Zero
        }

        table[cast(u8, op)] = traits
    }

    return table
}

private const Traits: [#typeof(ByteOp).values.count] ByteTraits = #run buildByteTraits()

#[Swag.Inline]
private func byteTraitsOf(op: ByteOp)->ByteTraits => Traits[cast(u8, op)]

// Holds what is known of a register while its function is read in order. The places are in the decoded
// code, where no function starts at zero.
private struct RegisterUse
{
    reads:   u32     // Reads of the whole function that are left
    written: u32     // Last write so far
    read:    u32     // Last read so far
}

// Makes one instruction of several ones of a decoded function, and removes what nothing reads any more.
//
// It only looks inside of a block: an instruction takes the place of the operands it reads when what they
// come from did not change in between.
struct ByteFuser
{
    #[Swag.View]
    code:      *Array!{ByteInst}
    #[Swag.View]
    positions: *Array!{u32}
    #[Swag.View]
    lists:     *Array!{u32}
    #[Swag.View]
    fixups:    *Array!{u32}     // Jumps whose `d` is a block index, in order
    #[Swag.View]
    starts:    *Array!{u32}     // First instruction of each block

    private
    {
        uses:  Array!{RegisterUse}
        block: u32     // First instruction of the current block
    }
}

impl ByteFuser
{
    // Works on the function that starts at `first` and ends the code.
    mtd run(first, registers: u32)
        where ends any Array!{ByteInst}.buffer
        where ends any Array!{u32}.buffer
    {
        .uses.clear()
        .uses.resize(registers)
        let end = cast(u32, .code.count)
        for at in first until end
        {
            .visitReads(at)
            {
                .uses[deref operand].reads += 1
            }
        }

        var number = 0_u64
        for at in first until end
        {
            while number < .starts.count and .starts[number] <= at
            {
                .block = at
                number += 1
            }

            .visitReads(at)
            {
                .followCopy(operand)
            }

            .fuse(at)
            .visitReads(at)
            {
                .uses[deref operand].read = at
            }

            let inst = ref .code[at]
            if byteTraitsOf(inst.op) & .Writes
            {
                .uses[inst.d].written = at
            }
        }

        .dropUnread(first)
        .compact(first)
    }
}

private impl ByteFuser
{
    // Visits the registers that the instruction at `at` reads. `operand` points to each one.
    #[Swag.Macro]
    mtd visitReads(at: u32, stmt: #code(operand: *u32))
    {
        let inst   = ref .code[at]
        let traits = byteTraitsOf(inst.op)
        if traits & .ReadsA
        {
            #inject(stmt, operand = ref inst.a)
        }

        if traits & .ReadsB
        {
            #inject(stmt, operand = ref inst.b)
        }

        if traits & .ReadsD
        {
            #inject(stmt, operand = ref inst.d)
        }

        if traits & .ReadsNext
        {
            #inject(stmt, operand = ref .code[at + 1].a)
        }

        if traits & .ReadsExtra
        {
            var third = cast(u32, inst.extra)
            #inject(stmt, operand = ref third)
        }

        if traits & .ReadsList
        {
            // An indirect call has its signature first.
            let start = inst.op == .CallIndirect ? inst.b + 1 : inst.b
            for index in start until start + inst.extra
            {
                #inject(stmt, operand = ref .lists[index])
            }
        }
    }

    // Returns the instruction of the block that wrote `register`, when `op` did and when what it read of
    // the registers `a` and `b` is still there.
    mtd sourceOf(register: u32, op: ByteOp)->maybe *ByteInst
    {
        let written = .uses[register].written
        if written < .block
        {
            return null
        }

        let inst = ref .code[written]
        if inst.op != op or inst.d != register
        {
            return null
        }

        let traits = byteTraitsOf(op)
        if traits & .ReadsA and .uses[inst.a].written >= written or traits & .ReadsB and .uses[inst.b].written >= written
        {
            return null
        }

        return inst
    }

    // Reads the source of a copy instead of the copy.
    mtd followCopy(operand: *u32)
    {
        let register = deref operand
        if let copy = .sourceOf(register, .Move)
        {
            .replaceRead(register, copy.a)
            deref operand = copy.a
        }
    }

    // Counts a read of `added` instead of one of `removed`.
    mtd replaceRead(removed, added: u32)
    {
        .uses[removed].reads -= 1
        .uses[added].reads   += 1
    }

    mtd fuse(at: u32)
    {
        let inst = ref .code[at]
        switch inst.op
        {
        case .Move:     .fuseMove(inst)
        case .Add64:    .fuseAdd(inst)
        case .Or:       discard .fuseLess(inst, .OrLtU)
        case .Load8:    .fuseLoad(inst, .LoadAt8, .Nop, 0)
        case .Load16:   .fuseLoad(inst, .LoadAt16, .LoadScaled16, 1)
        case .Load32:   .fuseLoad(inst, .LoadAt32, .LoadScaled32, 2)
        case .Load64:   .fuseLoad(inst, .LoadAt64, .LoadScaled64, 3)
        case .Store8:   .fuseStore(inst, .StoreAt8, .Nop, 0)
        case .Store16:  .fuseStore(inst, .StoreAt16, .StoreScaled16, 1)
        case .Store32:  .fuseStore(inst, .StoreAt32, .StoreScaled32, 2)
        case .Store64:  .fuseStore(inst, .StoreAt64, .StoreScaled64, 3)
        case .JumpLtUI: .fuseStep(inst, .StepJumpLtUI32, .StepJumpLtUI64)
        case .JumpLtU where inst.a != inst.b: .fuseStep(inst, .StepJumpLtU32, .StepJumpLtU64)
        default:        break
        }
    }

    // Writes at once in the target of a copy, when only the copy reads the source.
    mtd fuseMove(inst: *ByteInst)
    {
        let source = ref .uses[inst.a]
        let target = ref .uses[inst.d]
        if source.reads != 1 or
           source.written < .block or
           target.written >= source.written or
           target.read > source.written
        {
            return
        }

        let from = ref .code[source.written]
        if from.d == inst.a and byteTraitsOf(from.op) & .Writes
        {
            from.d         = inst.d
            target.written = source.written
            source.reads   = 0
            inst.op        = .Nop
        }
    }

    mtd fuseAdd(inst: *ByteInst)
    {
        // The address of an element: a base and an index times a size.
        for swaps in 2
        {
            let index = swaps == 0 ? inst.b : inst.a
            if let shift = .sourceOf(index, .Shl64I)
            {
                .replaceRead(index, shift.a)
                inst.op   = .AddShifted
                inst.size = cast(u8, shift.b & 63)
                inst.a    = swaps == 0 ? inst.a : inst.b
                inst.b    = shift.a
                return
            }
        }

        if not .fuseLess(inst, .AddLtU)
        {
            discard .fuseThree(inst, .Add64, .AddAdd)
        }
    }

    // Computes the comparison that `inst` reads with it: a carry.
    mtd fuseLess(inst: *ByteInst, fused: ByteOp)->bool => .fuseThree(inst, .LtU, fused)

    // Gives to `inst` the two operands of one of its own, that `op` wrote, and keeps the other in `extra`.
    mtd fuseThree(inst: *ByteInst, op, fused: ByteOp)->bool
    {
        for swaps in 2
        {
            let inner = swaps == 0 ? inst.b : inst.a
            let other = swaps == 0 ? inst.a : inst.b
            if .uses[inner].reads != 1 or other > Swag.U16.Max
            {
                continue
            }

            if let from = .sourceOf(inner, op)
            {
                .uses[inner].reads  = 0
                .uses[from.a].reads += 1
                .uses[from.b].reads += 1
                inst.op             = fused
                inst.a              = from.a
                inst.b              = from.b
                inst.extra          = cast(u16, other)
                return true
            }
        }

        return false
    }

    // Finds the sum that is the address `address`, whose index is scaled by `1 << shift` when `scales`.
    mtd findSum(address, offset, shift: u32)->struct {sum: maybe *ByteInst, scales: bool}
    {
        if offset > Swag.U16.Max
        {
            return {null, false}
        }

        if let sum = .sourceOf(address, .Add64)
        {
            return {sum, false}
        }

        let sum = .sourceOf(address, .AddShifted)
        return {shift != 0 and sum != null and sum.size == shift ? sum : null, true}
    }

    mtd fuseLoad(inst: *ByteInst, plain, scaled: ByteOp, shift: u32) { .fuseAccess(inst, ref inst.b, plain, scaled, shift) }
    mtd fuseStore(inst: *ByteInst, plain, scaled: ByteOp, shift: u32) { .fuseAccess(inst, ref inst.d, plain, scaled, shift) }

    // Reads or writes at a sum at once. `place` holds the distance from the address, then the second part of the sum.
    mtd fuseAccess(inst: *ByteInst, place: *u32, plain, scaled: ByteOp, shift: u32)
    {
        let found = .findSum(inst.a, deref place, shift)
        if let sum = found.sum
        {
            .replaceRead(inst.a, sum.a)
            .uses[sum.b].reads += 1
            inst.op            = found.scales ? scaled : plain
            inst.extra         = cast(u16, deref place)
            inst.a             = sum.a
            deref place        = sum.b
        }
    }

    // Counts and tests at once at the end of a loop.
    mtd fuseStep(inst: *ByteInst, narrow, wide: ByteOp)
    {
        let counter = ref .uses[inst.a]
        if counter.written < .block or counter.read > counter.written
        {
            return
        }

        let step = ref .code[counter.written]
        if (step.op != .Add32I and step.op != .Add64I) or
           step.d != inst.a or
           step.a != inst.a or
           step.b > Swag.U16.Max
        {
            return
        }

        inst.op       = step.op == .Add32I ? narrow : wide
        inst.extra    = cast(u16, step.b)
        step.op       = .Nop
        counter.reads -= 1
    }

    // Removes what writes a register that nothing reads, from the end since it can be all that reads others.
    mtd dropUnread(first: u32)
    {
        var at = cast(u32, .code.count)
        while at > first
        {
            at -= 1
            let inst = ref .code[at]
            if byteTraitsOf(inst.op) & .Pure and .uses[inst.d].reads == 0
            {
                .visitReads(at)
                {
                    .uses[deref operand].reads -= 1
                }

                inst.op = .Nop
                if at + 1 < .code.count and .code[at + 1].op == .Next
                {
                    .code[at + 1].op = .Nop
                }
            }
        }
    }

    // Closes the gaps, with the places that depend on them.
    mtd compact(first: u32)
    {
        var place  = first
        var number = 0_u64
        var fixup  = 0_u64
        for at in first until cast(u32, .code.count)
        {
            while number < .starts.count and .starts[number] == at
            {
                .starts[number] = place
                number += 1
            }

            if fixup < .fixups.count and .fixups[fixup] == at
            {
                .fixups[fixup] = place
                fixup += 1
            }

            if .code[at].op != .Nop
            {
                if place != at
                {
                    .code[place]      = .code[at]
                    .positions[place] = .positions[at]
                }

                place += 1
            }
        }

        .code.resize(place)
        .positions.resize(place)
    }
}
