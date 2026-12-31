#global internal
#global namespace X64

using Core

// Opcodes that put an element of 1, 2, 4 or 8 bytes in every lane.
private const SpreadCodes: [4] u8 = [0x78, 0x79, 0x58, 0x59]

// Writes the loops of vectors that [[Vectorizer]] made: what they start with, a step, and the totals at the end.
private impl Emitter
{
    // Returns whether the only way from the current instruction goes to another vector loop, without a call.
    mtd goesToVectors()->bool
    {
        const MostSteps = 64_u32

        // The place of an instruction is not known in the copy of a block.
        var at = .current + 1
        for _ in MostSteps where not .isCopying and at < .body.insts.count
        {
            let inst = ref .body.insts[at]
            if inst.flags & .Vector and inst.form == .Setup
            {
                return true
            }

            if inst.op == .Jump and inst.form != .Table
            {
                at = .body.blocks[inst.a].first
                continue
            }

            // What has no trait or writes memory can call something.
            let isPlain = inst.op == .Store or
                          (inst.op == .Nop and not (inst.flags & .Vector)) or
                          (traits(inst.op) != .Zero and not (traits(inst.op) & .Writes))
            if not isPlain
            {
                return false
            }

            at += 1
        }

        return false
    }

    // A masked store whose address takes no additional instructions.
    mtd directMask(op: *const VectorOp)->bool
    {
        if op.shape != .Store or
           op.c == NoValue or
           op.level or
           op.imm or
           op.type != op.from or
           op.address == NoValue
        {
            return false
        }

        let place = .body.addresses[op.address]
        return place.kind == .Value and
               fits32(place.disp) and
               .regOf(place.base) != NoReg and
               (place.index == NoValue or .regOf(place.index) != NoReg)
    }

    // Two stores under the same mask can skip the arithmetic between them when
    // it has no other users. At most six instructions fit in the short jump.
    mtd maskPartner(first, end: u32)->u32
    {
        let ops   = .body.vectorOps.storage()
        let store = ref ops[first]
        if not .directMask(store)
        {
            return NoValue
        }

        const MaxWork = 4
        var count = 0
        var last  = 0_u32
        for at in first + 1 until end
        {
            let op = ref ops[at]
            if op.shape.isShared()
            {
                continue
            }

            if op.level
            {
                return NoValue
            }

            if op.shape == .Store
            {
                return op.c == store.c and last <= at and .directMask(op) ? at : NoValue
            }

            last  = Math.max(last, op.last)
            count += 1
            if count > MaxWork or
               (op.shape != .Unary and op.shape != .Binary) or
               (op.shape == .Binary and ops[op.b].isDirect)
            {
                return NoValue
            }
        }

        return NoValue
    }

    mtd emitVector(inst: *const Inst)
    {
        if inst.form == .Pack
        {
            .emitPack(inst)
            return
        }

        let loop  = ref .body.vectorLoops[inst.a]
        let count = loop.end - loop.first
        .asm.need((count + 2) * 8 * MaxVectors * MaxInstruction)
        .foldVectorLoads(loop.first, loop.end)
        switch inst.form
        {
        case .Setup:

            // What goes to the frame passes through a register that nothing uses yet.
            for i in loop.first until loop.end where .body.vectorOps[i].isPooled and
                                                     not .body.vectorOps[i].isDirect and
                                                     .body.vectorOps[i].shape == .Broadcast
            {
                let op  = ref .body.vectorOps[i]
                let reg = cast(u8, Math.trailingZeros(loop.clobbers))
                .broadcast(reg, op.address, op.type)
                .asm.vex(true, .None, .Op0F, 0x11, reg, NoReg, .vectorOperand(i, 0))
            }

            for i in loop.first until loop.end
            {
                .emitVectorSetup(ref .body.vectorOps[i], loop.copies)
            }

        case .Step:

            // Without a copy, work on the low halves. The high ones are cleared, and add nothing to a total.
            //
            // When wide lanes are in order, their first registers hold the first lanes, and are whole.
            let isHalf = inst.position == 0
            .isFewer = isHalf
            for i in loop.first until loop.end where .body.vectorOps[i].isInterleaved
            {
                .isFewer = false
            }

            // Full vectors only. An empty mask writes neither destination.
            var skip    = 0_u32
            var partner = NoValue
            for i in loop.first until loop.end
            {
                let op = ref .body.vectorOps[i]
                if inst.position == 1 and not skip and op.shape == .Store
                {
                    partner = .maskPartner(i, loop.end)
                    if partner != NoValue
                    {
                        let mask = .body.vectorOps[op.c].register(0)
                        .asm.vex(true, .P66, .Op0F38, 0x17, mask, NoReg, regOperand(mask))
                        skip = .asm.skipIf(.Equal)
                    }
                }

                .isHalfStep = isHalf and not (.isFewer and op.level > 0)
                .emitVectorStep(op, Math.max(inst.position, 1))
                if i == partner
                {
                    .asm.bind(skip)
                    skip = 0
                }
            }

            // Everything read the numbers of the iterations. The last step has no other after it.
            let isLast = inst.position != loop.copies
            for i in loop.first until loop.end where not isLast and .body.vectorOps[i].shape == .Index
            {
                let op   = ref .body.vectorOps[i]
                let code = vectorCodeOf(.Add, op.type)
                let step = regOperand(.body.vectorOps[op.b].regs[0])
                for c in op.registers(loop.copies)
                {
                    .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), op.regs[c], op.regs[c], step)
                }
            }

        case .Total:
            let op = ref .body.vectorOps[inst.position]
            if op.b != NoValue
            {
                .emitSearchTotal(loop, op, inst.dst)
            }
            else
            {
                .emitVectorTotal(op, loop.copies, inst.dst)
            }

        case .Found:

            // The code of the element ends with the iteration in this register.
            let target = .intTarget(inst.dst)
            .asm.vex(false, .P66, .Op0F, 0x7E, loop.spares[1], NoReg, regOperand(target))
            .storePlace(inst.dst, target)

        case .Leave:
            if not .goesToVectors()
            {
                .asm.clearHighVectors()
            }

        default:
            break
        }
    }

    // Fills the registers of an operation whose result lives through the loop.
    mtd emitVectorSetup(op: *const VectorOp, copies: u32)
    {
        let asm = ref .asm
        let dst = op.regs[0]
        switch op.shape
        {
        case .Constant:
            if op.isPooled
            {
                return
            }

            if op.imm == Swag.U64.Max
            {
                asm.vex(true, .P66, .Op0F, 0x76, dst, dst, regOperand(dst))
            }
            else if op.imm
            {
                asm.vex(true, .P66, .Op0F38, 0x59, dst, NoReg, memOperand(.poolMem(op.imm)))
            }
            else
            {
                .clearVector(dst)
            }

        case .ByteTable:
            let high = op.imm + repeatLane(.I8, op.offset)
            asm.vex(true, .None, .Op0F, 0x10, dst, NoReg, memOperand(.poolVector([op.imm, high, op.imm, high])))

        case .Broadcast:
            if not op.isPooled
            {
                .broadcast(dst, op.address, op.type)
            }

        case .Index:

            // Load the scaled lanes, or widen the bytes 0, 1, 2 and so on for a unit step.
            let lanes = VectorBytes >> sizeLog2(op.type)
            for c in op.registers(copies)
            {
                if op.imm
                {
                    var indices: [4] u64
                    for i in 4_u64
                    {
                        if op.type == .I64
                        {
                            indices[i] = (c * lanes + i) * #wrap op.imm
                        }
                        else
                        {
                            let low = (c * lanes + 2 * i) * #wrap op.imm
                            indices[i] = (low & 0xFFFF_FFFF) | ((low + #wrap op.imm) << 32)
                        }
                    }

                    asm.vex(true, .None, .Op0F, 0x10, op.regs[c], NoReg, memOperand(.poolVector(indices)))
                }
                else
                {
                    let bytes = 0x0706_0504_0302_0100_u64 + #wrap repeatLane(.I8, c * lanes)
                    asm.vex(true, .P66, .Op0F38, op.type == .I64 ? 0x32 : 0x31, op.regs[c], NoReg, memOperand(.poolMem(bytes)))
                }

                if op.a != NoValue
                {
                    let code = vectorCodeOf(.Add, op.type)
                    asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), op.regs[c], op.regs[c], .vectorOperand(op.a, 0))
                }
            }

        case .Accumulator:
            for c in op.registers(copies)
            {
                let reg = op.regs[c]
                if op.scalar == NoValue
                {
                    if op.isSplit
                    {
                        .clearVector(reg)
                    }
                    else
                    {
                        asm.vex(true, .P66, .Op0F, 0x76, reg, reg, regOperand(reg))
                    }
                }
                else if not op.isSplit
                {
                    if c
                    {
                        asm.vex(true, .None, .Op0F, 0x28, reg, NoReg, regOperand(dst))
                    }
                    else
                    {
                        .broadcast(reg, op.address, op.type)
                    }
                }
                else if c
                {
                    .clearVector(reg)
                }
                else
                {
                    let isWide = op.type == .I64
                    .loadExtended(R10, op.address, false)
                    asm.vex(false, .P66, .Op0F, 0x6E, reg, NoReg, regOperand(R10), w: isWide)
                }
            }

        default:
            break
        }
    }

    mtd clearVector(reg: Reg)
    {
        .asm.vex(false, .None, .Op0F, 0x57, reg, reg, regOperand(reg))
    }

    // Puts scalar `value` in every lane of `dst`.
    mtd broadcast(dst: Reg, value: u32, type: IrType)
    {
        let size = sizeLog2(type)
        var from = .source(value, R10)
        if from.reg != NoReg and not isXmm(from.reg)
        {
            .asm.vex(false, .P66, .Op0F, 0x6E, dst, NoReg, from, w: size == 3)
            from = regOperand(dst)
        }

        .asm.vex(true, .P66, .Op0F38, SpreadCodes[size], dst, NoReg, from)
    }

    // Returns part `c` of the result of operation `index`, or the memory that holds what is the same through the loop.
    mtd vectorOperand(index, c: u32)->Operand
    {
        let op = ref .body.vectorOps[index]
        if op.isFolded
        {
            var mem = .addressOf(op.address)
            mem.disp += cast(s32, c * VectorBytes)
            return memOperand(mem)
        }

        if op.isPooled and op.shape == .Broadcast
        {
            return memOperand(Mem{base: Rsp, disp: .homeBase + cast(s32, op.imm) * VectorBytes})
        }

        return op.isPooled ? memOperand(.poolVector([op.imm, op.imm, op.imm, op.imm])) : regOperand(op.register(c))
    }

    // Lets an operation read a loaded vector from memory when nothing else reads it and no store lies
    // between the load and the operation. Only one operand of an operation can be in memory.
    mtd foldVectorLoads(first, end: u32)
    {
        let ops = .body.vectorOps.storage()
        for i in first until end
        {
            let op = ref ops[i]
            if op.shape != .Binary and op.shape != .MulAdd
            {
                continue
            }

            var isMet = false
            for operand in operandsOf(op) where operand != NoValue
            {
                isMet = isMet or ops[operand].isPooled or ops[operand].isFolded
            }

            if isMet or (op.shape == .Binary and ops[op.b].isDirect)
            {
                continue
            }

            if op.shape == .Binary
            {
                if .canFold(op.b, i, first, end)
                {
                    ops[op.b].isFolded = true
                }
                else if isCommutative(op.code, op.type) and .canFold(op.a, i, first, end)
                {
                    exchange(ref op.a, ref op.b)
                    ops[op.b].isFolded = true
                }

                continue
            }

            // A factor first: the sum then stays in the register that receives the result.
            for operand in [op.b, op.a, op.c] where .canFold(operand, i, first, end)
            {
                ops[operand].isFolded = true
                break
            }
        }
    }

    // Tells whether operation `reader` can take the lanes of operation `index` from memory.
    mtd const canFold(index, reader, first, end: u32)->bool
    {
        let ops  = .body.vectorOps.storage()
        let load = ref ops[index]
        if load.shape != .Load or
           load.type != load.from or
           load.c != NoValue or
           load.isSplit or
           load.address == NoValue or
           load.level != ops[reader].level
        {
            return false
        }

        for i in index + 1 until reader where ops[i].shape == .Store
        {
            return false
        }

        var uses = 0
        for i in first until end
        {
            for operand in operandsOf(ref ops[i]) where operand == index
            {
                uses += 1
            }
        }

        return uses == 1
    }

    // A running minimum or maximum tends to change fewer lanes on each pass. Testing the
    // mask avoids a memory transaction even when the processor would issue an empty store.
    mtd updatesExtreme(op: *const VectorOp)->bool
    {
        let ops  = .body.vectorOps.storage()
        let test = ref ops[op.c]
        if test.shape != .Binary or test.code.opcode != vectorCodeOf(.LtS, op.type).opcode
        {
            return false
        }

        let other = test.a == op.a ? test.b : test.b == op.a ? test.a : NoValue
        if other == NoValue or ops[other].shape != .Load or ops[other].address == NoValue
        {
            return false
        }

        return .body.addresses[op.address].isSame(ref .body.addresses[ops[other].address])
    }

    mtd emitVectorStep(op: *const VectorOp, copies: u32)
    {
        let asm = ref .asm
        let ops = .body.vectorOps.storage()
        var mem: Mem
        if op.shape == .Load or
           op.shape == .Twice or
           op.shape == .Spread or
           op.shape == .Fetch or
           op.shape == .Store or
           (op.shape == .Pick and op.a == NoValue)
        {
            // Nothing uses it any more.
            if op.address == NoValue
            {
                return
            }

            mem = .addressOf(op.address)
        }

        let registers = op.registers(copies) >> (.isFewer and op.level ? 1_u32 : 0)
        if op.shape == .Store and op.from != op.type
        {
            .emitNarrowStore(op, registers, mem)
            return
        }

        // Skip the pair when neither mask changes any lane.
        var empty = 0_u32
        if registers == 2 and
           op.shape == .Store and
           op.c != NoValue and
           not op.imm and
           .updatesExtreme(op)
        {
            let first  = ops[op.c].register(0)
            let second = ops[op.c].register(1)
            if isXmm(op.temp)
            {
                asm.vex(true, .P66, .Op0F, 0xEB, op.temp, first, regOperand(second))
                asm.vex(true, .P66, .Op0F38, 0x17, op.temp, NoReg, regOperand(op.temp))
                empty = asm.skipIf(.Equal)
            }
            else
            {
                asm.vex(true, .P66, .Op0F38, 0x17, first, NoReg, regOperand(first))
                let active = asm.skipIf(.NotEqual)
                asm.vex(true, .P66, .Op0F38, 0x17, second, NoReg, regOperand(second))
                empty = asm.skipIf(.Equal)
                asm.bind(active)
            }
        }

        for c in registers
        {
            let dst = op.regs[c]
            let a   = op.a == NoValue or op.shape.changesWidth() ? NoReg : ops[op.a].register(c)
            switch op.shape
            {
            case .Constant, .ByteTable, .Broadcast, .Accumulator, .Index:
                return

            case .Widen, .ToDouble:
                if not (c & 1)
                {
                    .emitWiden(op, c)
                }

            case .Narrow, .FromDouble:
                .emitNarrow(op, c)

            case .Accumulate:

                // The operand can have fewer registers than the total, or the other way round.
                let total = ref ops[op.a]
                let into  = total.regs[c]
                asm.vex(true, op.code.prefix, op.code.map, cast(u8, op.code.opcode), into, into, regOperand(ops[op.b].register(c)))

            case .Keep:
                let into = ops[op.a].regs[c]
                let new  = ops[op.b].register(c)
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x4C, into, op.isSigned ? new : into, regOperand(op.isSigned ? into : new))
                asm.byte((ops[op.c].register(c) - FirstXmm) << 4)

            case .Load:
                if op.isFolded
                {
                    // Its reader takes it from memory.
                }
                else if op.c != NoValue
                {
                    let mask = ops[op.c].register(c)
                    asm.vex(true, .P66, .Op0F38, 0x8C, dst, mask, memOperand(mem), w: sizeLog2(op.type) == 3)
                }
                else
                {
                    .emitVectorLoad(op, dst, mem)
                }

                mem.disp += cast(s32, VectorBytes >> (sizeLog2(op.type) - sizeLog2(op.from)))

            case .Twice:
                .emitTwice(op, dst, mem)
                mem.disp += cast(s32, (VectorBytes / 2) >> (sizeLog2(op.type) - sizeLog2(op.from)))

            case .Spread:

                // The high lanes of a half would change a total.
                asm.vex(not .isHalfStep, .P66, .Op0F38, SpreadCodes[sizeLog2(op.from)], dst, NoReg, memOperand(mem))
                if op.type != op.from
                {
                    .emitExtension(op, dst, regOperand(dst))
                }

            case .Pick:
                if op.a == NoValue
                {
                    .emitFetch(op, c, op.registers(copies), mem)
                }

                if sizeLog2(op.from) < 3
                {
                    .emitPick(op, c, op.registers(copies), op.a == NoValue ? dst : a)
                }

            case .Fetch:
                .emitFetch(op, c, op.registers(copies), mem)

            case .Store:
                if op.imm
                {
                    .emitTripleStore(op, a, c + 1 == registers, mem)
                    mem.disp += cast(s32, VectorBytes / 4 * 3)
                    continue
                }

                if op.c != NoValue
                {
                    let mask = ops[op.c].register(c)
                    asm.vex(true, .P66, .Op0F38, 0x8E, a, mask, memOperand(mem), w: sizeLog2(op.type) == 3)
                    if empty and c == 1
                    {
                        asm.bind(empty)
                    }
                }
                else
                {
                    asm.vex(not .isHalfStep, .None, .Op0F, 0x11, a, NoReg, memOperand(mem))
                }

                mem.disp += cast(s32, VectorBytes)

            case .Unary:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, NoReg, regOperand(a))
                if op.code.map == .Op0F3A
                {
                    asm.byte(cast(u8, op.imm))
                }

            case .Binary:
                var right: Operand
                if ops[op.b].isDirect
                {
                    .broadcast(dst, ops[op.b].address, ops[op.b].type)
                    right = regOperand(dst)
                }
                else
                {
                    right = .vectorOperand(op.b, c)
                }

                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, a, right)

            case .MulHigh:

                // The products of the even lanes, then of the odd ones.
                let multiply = wideProductCode(op.isSigned)
                let factor   = regOperand(ops[op.b].register(c))
                asm.vex(not .isHalfStep, multiply.prefix, multiply.map, cast(u8, multiply.opcode), op.temp, a, factor)
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x73, 2, dst, regOperand(a))
                asm.byte(32)
                asm.vex(not .isHalfStep, multiply.prefix, multiply.map, cast(u8, multiply.opcode), dst, dst, factor)
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x73, 2, op.temp, regOperand(op.temp))
                asm.byte(32)
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x02, dst, dst, regOperand(op.temp))
                asm.byte(0x55)

            case .MulAdd:
                .emitVectorMulAdd(op, dst, c)

            case .Compare:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, a, .vectorOperand(op.b, c), trail: 1)
                asm.byte(cast(u8, op.imm))

            case .Shift:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), cast(u8, op.b), dst, regOperand(a))
                asm.byte(cast(u8, op.imm))

            case .Blend:
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x4C, dst, ops[op.b].register(c), .vectorOperand(op.a, c), trail: 1)
                asm.byte((ops[op.c].register(c) - FirstXmm) << 4)
            }
        }
    }

    // Stores the three low bytes of each lane of `a`. What follows them in memory can change unless
    // `isLast`.
    mtd emitTripleStore(op: *const VectorOp, a: Reg, isLast: bool, mem: Mem)
    {
        const Together = [0x0908_0605_0402_0100_u64, 0x8080_8080_0E0D_0C0A, 0x0908_0605_0402_0100, 0x8080_8080_0E0D_0C0A]

        let asm = ref .asm
        let dst = op.regs[0]
        var end = mem
        end.disp += 12
        asm.vex(true, .P66, .Op0F38, 0x00, dst, a, memOperand(.poolVector(Together)))
        asm.vex(false, .None, .Op0F, 0x11, dst, NoReg, memOperand(mem))
        if not isLast
        {
            asm.vex(true, .P66, .Op0F3A, 0x39, dst, NoReg, memOperand(end))
            asm.byte(1)
            return
        }

        .takeHighHalf(dst, dst)
        asm.vex(false, .P66, .Op0F, 0xD6, dst, NoReg, memOperand(end))
        end.disp += 8
        asm.vex(false, .P66, .Op0F3A, 0x16, dst, NoReg, memOperand(end))
        asm.byte(2)
    }

    // Stores the low bits of each lane, two vectors at a time.
    mtd emitNarrowStore(op: *const VectorOp, copies: u32, mem: Mem)
    {
        const InOrder = 0xD8_u8     // Swaps the two middle quarters, since a vector packs each half apart

        let asm    = ref .asm
        let ops    = .body.vectorOps.storage()
        let first  = op.regs[0]
        let second = op.regs[1]
        let isLong = op.type == .I64
        let isPair = op.type == .I32 and op.from == .I8     // Packed twice
        var into   = mem
        var c      = 0_u32
        while c < copies
        {
            let isWide = c + 1 < copies
            var a      = ops[op.a].register(c)
            var b      = isWide ? ops[op.a].register(c + 1) : second
            if op.b != NoValue
            {
                let mask = .vectorOperand(op.b, 0)
                asm.vex(true, .P66, .Op0F, 0xDB, first, a, mask)
                a = first
                if isWide
                {
                    asm.vex(true, .P66, .Op0F, 0xDB, second, b, mask)
                    b = second
                }
            }

            if not isWide
            {
                .takeHighHalf(second, a)
            }

            if isLong
            {
                asm.vex(isWide, .None, .Op0F, 0xC6, first, a, regOperand(b))
                asm.byte(0x88)
            }
            else if op.type == .I32
            {
                asm.vex(isWide, .P66, .Op0F38, 0x2B, first, a, regOperand(b))
            }
            else
            {
                asm.vex(isWide, .P66, .Op0F, 0x67, first, a, regOperand(b))
            }

            if isWide
            {
                asm.vex(true, .P66, .Op0F3A, 0x00, first, NoReg, regOperand(first), w: true)
                asm.byte(InOrder)
            }

            if isPair
            {
                if isWide
                {
                    .takeHighHalf(second, first)
                }

                asm.vex(false, .P66, .Op0F, 0x67, first, first, regOperand(isWide ? second : first))
            }

            if isPair and not isWide
            {
                asm.vex(false, .P66, .Op0F, 0xD6, first, NoReg, memOperand(into))
            }
            else
            {
                asm.vex(isWide and not isPair, .None, .Op0F, 0x11, first, NoReg, memOperand(into))
            }

            into.disp += cast(s32, (VectorBytes * (isWide ? 2_u32 : 1)) >> (sizeLog2(op.type) - sizeLog2(op.from)))
            c         += 2
        }
    }

    // Reads elements that each fill two lanes of `dst`.
    mtd emitTwice(op: *const VectorOp, dst: Reg, mem: Mem)
    {
        // Both halves get all of them, then each lane takes the bytes of its own, and zeros.
        let bytes = (VectorBytes / 2) >> (sizeLog2(op.type) - sizeLog2(op.from))
        let code  = bytes == 16 ? 0x5A_u8 : SpreadCodes[Math.trailingZeros(bytes)]
        var shuffle: [4] u64
        for i in 32_u32
        {
            let byte   = i & ((1_u32 << sizeLog2(op.type)) - 1)
            let start  = (i >> (sizeLog2(op.type) + 1)) << sizeLog2(op.from)
            let number = byte < 1_u32 << sizeLog2(op.from) ? start + byte : 0x80
            shuffle[i / 8] |= cast(u64, number) << ((i & 7) * 8)
        }

        .asm.vex(true, .P66, .Op0F38, code, dst, NoReg, memOperand(mem))
        .asm.vex(true, .P66, .Op0F38, 0x00, dst, dst, memOperand(.poolVector(shuffle)))
    }

    // Reads the bytes of register `c` of `registers`. Each half takes its elements from 16 bytes.
    mtd emitFetch(op: *const VectorOp, c, registers: u32, mem: Mem)
    {
        let asm    = ref .asm
        let dst    = op.regs[c]
        let stride = cast(u32, op.imm) << sizeLog2(op.from)
        let count  = 16_u32 >> sizeLog2(op.type)     // Elements in half a register

        // Find which halves the register holds. Packing joins the low halves of two registers.
        let group     = op.isInterleaved ? 1_u32 << op.level : 1
        let first     = (c & ~(group - 1)) * 2 + (c & (group - 1))
        var low, high = mem
        low.disp  += cast(s32, first * count * stride)
        high.disp += cast(s32, (first + group) * count * stride)
        if sizeLog2(op.from) == 3
        {
            // Read two pairs from each vector, ending the second read at the last requested quadword.
            // VSHUFPD selects the even lanes of the first and odd lanes of the second, then VPERMQ
            // puts the middle two quadwords in order.
            high.disp -= 8
            asm.vex(true, .None, .Op0F, 0x10, dst, NoReg, memOperand(low))
            asm.vex(true, .P66, .Op0F, 0xC6, dst, dst, memOperand(high))
            asm.byte(0x0A)
            asm.vex(true, .P66, .Op0F3A, 0x00, dst, NoReg, regOperand(dst), w: true)
            asm.byte(0xD8)
            return
        }

        if first + group == registers * 2 - 1
        {
            high.disp -= cast(s32, spareBytes(op, op.shape == .Fetch ? op.offset : 0))
        }

        asm.vex(false, .None, .Op0F, 0x10, dst, NoReg, memOperand(low))
        asm.vex(true, .P66, .Op0F3A, 0x38, dst, dst, memOperand(high))
        asm.byte(1)
    }

    // Returns how much sooner the last 16 bytes start, to end with the last element at `offset`, since
    // the memory can end there too.
    func spareBytes(op: *const VectorOp, offset: u8)->u32
    {
        let count = 16_u32 >> sizeLog2(op.type)
        return 16 - offset - ((count - 1) * cast(u32, op.imm) + 1) * (1_u32 << sizeLog2(op.from))
    }

    // Takes the elements of register `c` of `registers` from the bytes in `from`.
    mtd emitPick(op: *const VectorOp, c, registers: u32, from: Reg)
    {
        let size    = 1_u32 << sizeLog2(op.from)
        let stride  = cast(u32, op.imm) * size
        let group   = op.isInterleaved ? 1_u32 << op.level : 1
        let first   = (c & ~(group - 1)) * 2 + (c & (group - 1))
        let isLast  = first + group == registers * 2 - 1
        let farther = op.a == NoValue ? 0_u8 : .body.vectorOps[op.a].offset

        // Each lane takes the bytes of one element, then zeros, whose number has its high bit set.
        var shuffle: [4] u64
        for i in 32_u32
        {
            let lane   = (i & 15) >> sizeLog2(op.type)
            let byte   = i & ((1_u32 << sizeLog2(op.type)) - 1)
            let start  = lane * stride + op.offset + (isLast and i >= 16 ? spareBytes(op, farther) : 0)
            let number = byte < size ? start + byte : 0x80
            shuffle[i / 8] |= cast(u64, number) << ((i & 7) * 8)
        }

        .asm.vex(true, .P66, .Op0F38, 0x00, op.regs[c], from, memOperand(.poolVector(shuffle)))
    }

    // Extends one register to two, `c` and the next one.
    mtd emitWiden(op: *const VectorOp, c: u32)
    {
        let asm  = ref .asm
        let from = ref .body.vectorOps[op.a]
        let a    = from.regs[c / 2]
        let size = sizeLog2(from.type)
        if op.isInterleaved
        {
            let high = .vectorOperand(op.b, c / 2)
            asm.vex(not .isHalfStep, .P66, .Op0F, 0x60 + size, op.regs[c], a, high)
            asm.vex(not .isHalfStep, .P66, .Op0F, 0x68 + size, op.regs[c + 1], a, high)
            return
        }

        let code = extensionCode(op, from.type)
        let high = op.regs[c + 1]
        if not .isFewer or op.level > 1
        {
            .takeHighHalf(high, a)
            asm.vex(not .isHalfStep, code.prefix, code.map, cast(u8, code.opcode), high, NoReg, regOperand(high))
        }

        asm.vex(not .isHalfStep, code.prefix, code.map, cast(u8, code.opcode), op.regs[c], NoReg, regOperand(a))
    }

    // Packs two registers in register `c`. Masks keep their sign, and other lanes fit without one.
    mtd emitNarrow(op: *const VectorOp, c: u32)
    {
        const InOrder = 0xD8_u8     // Swaps the two middle quarters, since a vector packs each half apart

        let asm    = ref .asm
        let dst    = op.regs[c]
        let from   = ref .body.vectorOps[op.a]
        let first  = from.regs[c * 2]
        let second = regOperand(from.regs[c * 2 + 1])
        let isOne  = .isFewer and not op.level     // The second register has nothing
        if op.shape == .FromDouble
        {
            let opcode = op.type == .F32 ? 0x5A_u8 : 0xE6

            // Conversion gives four lanes from each register of doubles. Take the
            // high input first since the result can occupy either of the two.
            if not isOne
            {
                asm.vex(not .isHalfStep, .P66, .Op0F, opcode, op.temp, NoReg, second)
            }

            asm.vex(not .isHalfStep, .P66, .Op0F, opcode, dst, NoReg, regOperand(first))
            if not isOne
            {
                if .isHalfStep
                {
                    asm.vex(false, .None, .Op0F, 0x16, dst, dst, regOperand(op.temp))
                }
                else
                {
                    asm.vex(true, .P66, .Op0F3A, 0x18, dst, dst, regOperand(op.temp))
                    asm.byte(1)
                }
            }

            return
        }

        if isOne
        {
            .takeHighHalf(from.regs[1], first)
        }

        switch op.type
        {
        case .I32:
            asm.vex(not .isHalfStep, .None, .Op0F, 0xC6, dst, first, second)
            asm.byte(op.offset ? 0xDD : 0x88)

        case .I16:
            if op.isSigned
            {
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x6B, dst, first, second)
            }
            else
            {
                asm.vex(not .isHalfStep, .P66, .Op0F38, 0x2B, dst, first, second)
            }

        default:
            asm.vex(not .isHalfStep, .P66, .Op0F, op.isSigned ? 0x63 : 0x67, dst, first, second)
        }

        if not op.isInterleaved and not isOne
        {
            asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x00, dst, NoReg, regOperand(dst), w: true)
            asm.byte(InOrder)
        }
    }

    mtd takeHighHalf(dst, source: Reg)
    {
        .asm.vex(true, .P66, .Op0F3A, 0x39, source, NoReg, regOperand(dst))
        .asm.byte(1)
    }

    // Computes `a * b + c`, in place of one of them when `dst` holds it.
    // Writes part `k` of `op`. One of the operands can be in memory.
    mtd emitVectorMulAdd(op: *const VectorOp, dst: Reg, k: u32)
    {
        let asm    = ref .asm
        let ops    = .body.vectorOps.storage()
        let opcode = cast(u8, op.code.opcode)
        let double = op.type == .F64
        let a      = ops[op.a].isPooled or ops[op.a].isFolded ? NoReg : ops[op.a].register(k)
        let b      = ops[op.b].isPooled or ops[op.b].isFolded ? NoReg : ops[op.b].register(k)
        let c      = ops[op.c].isPooled or ops[op.c].isFolded ? NoReg : ops[op.c].register(k)
        let moves  = dst != a and dst != b and dst != c
        if c == NoReg or (dst != c and not moves)
        {
            // `dst` takes one of the factors, and the other one is in a register too unless the sum is.
            if moves
            {
                asm.vex(not .isHalfStep, .None, .Op0F, 0x28, dst, NoReg, regOperand(a))
            }

            let other = dst == b ? op.a : op.b
            if ops[other].isPooled or ops[other].isFolded
            {
                asm.vex(not .isHalfStep, .P66, .Op0F38, opcode - 0x10, dst, c, .vectorOperand(other, k), w: double)
                return
            }

            asm.vex(not .isHalfStep, .P66, .Op0F38, opcode, dst, ops[other].register(k), .vectorOperand(op.c, k), w: double)
            return
        }

        if moves
        {
            asm.vex(not .isHalfStep, .None, .Op0F, 0x28, dst, NoReg, regOperand(c))
        }

        let isSwapped = a == NoReg
        asm.vex(not .isHalfStep, .P66, .Op0F38, opcode + 0x10, dst, isSwapped ? b : a, .vectorOperand(isSwapped ? op.a : op.b, k), w: double)
    }

    mtd emitVectorLoad(op: *const VectorOp, dst: Reg, mem: Mem)
    {
        if op.type == op.from
        {
            let isSplit = op.isSplit and not .isHalfStep
            .asm.vex(not isSplit and not .isHalfStep, .None, .Op0F, 0x10, dst, NoReg, memOperand(mem))
            if isSplit
            {
                var high = mem
                high.disp += VectorBytes / 2
                .asm.vex(true, .P66, .Op0F3A, 0x38, dst, dst, memOperand(high))
                .asm.byte(1)
            }

            return
        }

        .emitExtension(op, dst, memOperand(mem))
    }

    // Extends the elements of `source` to the lanes of `op`.
    mtd emitExtension(op: *const VectorOp, dst: Reg, source: Operand)
    {
        let code = extensionCode(op, op.from)
        .asm.vex(not .isHalfStep, code.prefix, code.map, cast(u8, code.opcode), dst, NoReg, source)
    }

    func extensionCode(op: *const VectorOp, source: IrType)->VectorCode
    {
        if op.type == .F64
        {
            return op.from == .F32 ? VectorCode{.None, .Op0F, 0x5A} : VectorCode{.PF3, .Op0F, 0xE6}
        }

        // 0x20 to 0x25: a byte to 2, 4 and 8 bytes, two bytes to 4 and 8, four bytes to 8.
        const Starts: [3] u8 = [0x20, 0x23, 0x25]

        let from   = sizeLog2(source)
        let signed = op.isSigned or (op.shape == .Widen and op.isMask)
        let opcode = Starts[from] + (sizeLog2(op.type) - from - 1) + (signed ? 0_u8 : 0x10)
        return VectorCode{.P66, .Op0F38, opcode}
    }

    // Merges the partial results of accumulator `op` in `value`.
    mtd emitVectorTotal(op: *const VectorOp, copies, value: u32)
    {
        let asm  = ref .asm
        let dst  = op.regs[0]
        let code = op.code
        // Independent pairs halve the number of partial integer totals at each step.
        var count = op.registers(copies)
        while count > 1
        {
            let half = (count + 1) / 2
            for c in count - half
            {
                let into = op.regs[c]
                asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), into, into, regOperand(op.regs[c + half]))
            }

            count = half
        }

        // Fold the vector in two until one lane is left.
        let other = op.regs[1]
        asm.vex(true, .P66, .Op0F3A, 0x39, dst, NoReg, regOperand(other))
        asm.byte(1)
        asm.vex(false, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
        var bytes = 8_u8
        while bytes >= (1_u8 << sizeLog2(op.type))
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, other, regOperand(dst))
            asm.byte(bytes)
            asm.vex(false, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
            bytes >>= 1
        }

        let target = .intTarget(value)
        asm.vex(false, .P66, .Op0F, 0x7E, dst, NoReg, regOperand(target), w: op.type == .I64)
        .storePlace(value, target)
    }

    // Ends a search, whose lanes each hold their best element and its iteration. Puts the element of all in
    // `value`, and leaves its iteration in a register for `Found`.
    mtd emitSearchTotal(loop: *const VectorLoop, best: *const VectorOp, value: u32)
    {
        const Quarters: [2] u8 = [8, 4]

        let asm      = ref .asm
        let index    = ref .body.vectorOps[best.b]
        let size     = sizeLog2(best.type)
        let count    = best.registers(loop.copies)
        let folds    = size == 3 ? 1_u32 : 2
        let greatest = loop.spares[0]
        let at       = loop.spares[1]
        let lanes    = loop.spares[2]
        let other    = loop.spares[3]

        // Find the best element of all, and put it in every lane.
        asm.vex(true, .None, .Op0F, 0x28, greatest, NoReg, regOperand(best.regs[0]))
        for c in 1 until count
        {
            .emitBest(best, greatest, best.regs[c], lanes)
        }

        .takeHighHalf(other, greatest)
        .emitBest(best, greatest, other, lanes)
        for k in folds
        {
            asm.vex(true, .P66, .Op0F, 0x73, 3, other, regOperand(greatest))
            asm.byte(Quarters[k])
            .emitBest(best, greatest, other, lanes)
        }

        asm.vex(true, .P66, .Op0F38, 0x56 + size, greatest, NoReg, regOperand(greatest))

        // Among the lanes that hold it, find the first iteration or the last one. The others count as
        // minus one, which no other number hides. All numbers fit the low half of 64-bit lanes.
        let pick = best.isLast ? 0x3D_u8 : 0x3B
        for c in count
        {
            .emitEqualLanes(best.type, lanes, best.regs[c], greatest)
            asm.vex(true, .P66, .Op0F, 0x76, other, other, regOperand(other))
            asm.vex(true, .P66, .Op0F, 0xDF, lanes, lanes, regOperand(other))
            asm.vex(true, .P66, .Op0F, 0xEB, lanes, lanes, regOperand(index.regs[c]))
            if c
            {
                asm.vex(true, .P66, .Op0F38, pick, at, at, regOperand(lanes))
            }
            else
            {
                asm.vex(true, .None, .Op0F, 0x28, at, NoReg, regOperand(lanes))
            }
        }

        .takeHighHalf(lanes, at)
        asm.vex(false, .P66, .Op0F38, pick, at, at, regOperand(lanes))
        for k in folds
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, lanes, regOperand(at))
            asm.byte(Quarters[k])
            asm.vex(false, .P66, .Op0F38, pick, at, at, regOperand(lanes))
        }

        // Take the element of this iteration, since two zeros can be equal and differ.
        asm.vex(true, .P66, .Op0F38, 0x56 + size, at, NoReg, regOperand(at))
        .clearVector(greatest)
        for c in count
        {
            .emitEqualLanes(index.type, lanes, index.regs[c], at)
            asm.vex(true, .P66, .Op0F, 0xDB, lanes, lanes, regOperand(best.regs[c]))
            asm.vex(true, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(lanes))
        }

        .takeHighHalf(other, greatest)
        asm.vex(false, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(other))
        for k in folds
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, other, regOperand(greatest))
            asm.byte(Quarters[k])
            asm.vex(false, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(other))
        }

        if isFloat(best.type)
        {
            // Older encodings are slow until the high halves are forgotten.
            let place = .allocator.places[value]
            if place < 32
            {
                asm.vex(false, .None, .Op0F, 0x28, cast(u8, place), NoReg, regOperand(greatest))
            }
            else if place != NoPlace
            {
                asm.vex(false, size == 3 ? .PF2 : .PF3, .Op0F, 0x11, greatest, NoReg, memOperand(.homeOf(place)))
            }

            return
        }

        let target = .intTarget(value)
        asm.vex(false, .P66, .Op0F, 0x7E, greatest, NoReg, regOperand(target), w: size == 3)
        .storePlace(value, target)
    }

    // Keeps in `dst` the better lanes of `dst` and `other`.
    mtd emitBest(best: *const VectorOp, dst, other, scratch: Reg)
    {
        let code = best.code
        if code.opcode
        {
            .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
            return
        }

        // Signed 64-bit integers have a comparison only.
        let first  = best.isMax ? other : dst
        let second = best.isMax ? dst : other
        .asm.vex(true, .P66, .Op0F38, 0x37, scratch, first, regOperand(second))
        .asm.vex(true, .P66, .Op0F3A, 0x4C, dst, dst, regOperand(other))
        .asm.byte((scratch - FirstXmm) << 4)
    }

    // Finds the lanes of `a` and `b` that are equal.
    mtd emitEqualLanes(type: IrType, dst, a, b: Reg)
    {
        if isFloat(type)
        {
            .asm.vex(true, type == .F64 ? .P66 : .None, .Op0F, 0xC2, dst, a, regOperand(b))
            .asm.byte(0)
            return
        }

        let code = vectorCodeOf(.Eq, type)
        .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), dst, a, regOperand(b))
    }
}
