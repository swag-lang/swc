#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

private const ShiftBytes = 64_u32

// Copies, clears and compares ranges of bytes.
private impl Emitter
{
    // The first copy reads exactly what the second overwrites. Moving a block
    // of each in turn is safe when all three regions are disjoint.
    mtd const canShiftBlocks(at: u32)->bool
    {
        let block = .body.blocks[.codeBlock]
        let code  = .body.insts.toSlice()
        let a     = code[at]
        let b     = code[at + 1]

        // Only pair the first two copies of a run. In particular a third
        // copy must not see the second as the start of another pair.
        if a.op != .MemCopy or
           b.op != .MemCopy or
           a.imm != b.imm or
           (at > block.first and code[at - 1].op == .MemCopy)
        {
            return false
        }

        let x    = .body.addresses[a.c]
        let y    = .body.addresses[a.a]
        let z    = .body.addresses[b.a]
        let size = cast(s64, a.imm)
        let end  = cast(s64, .module.data.count) - size
        return x.kind == .Data and
               y.kind == .Data and
               z.kind == .Data and
               x.index == NoValue and
               y.index == NoValue and
               z.index == NoValue and
               y.isSame(ref .body.addresses[b.c]) and
               x.disp >= 0 and
               y.disp >= 0 and
               z.disp >= 0 and
               x.disp <= end and
               y.disp <= end and
               z.disp <= end and
               fits32(x.disp) and
               fits32(y.disp) and
               fits32(z.disp) and
               (x.disp + size <= y.disp or y.disp + size <= x.disp) and
               (x.disp + size <= z.disp or z.disp + size <= x.disp) and
               (y.disp + size <= z.disp or z.disp + size <= y.disp)
    }

    // Read and write each block of the middle region together. Both
    // copies already reserve the string registers and the high vector halves.
    mtd shiftBlocks(first, second: *const Inst)
    {
        let asm     = ref .asm
        let scratch = .abi.floatScratch
        asm.lea(true, Rdi, .addressOf(first.c))
        asm.lea(true, Rsi, .addressOf(first.a))
        asm.lea(true, Rcx, .addressOf(second.a))
        asm.movImm(R10, 0)
        let start = asm.size()
        for i in ShiftBytes / VectorBytes
        {
            let disp = cast(s32, i * VectorBytes)
            asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(Mem{base: Rsi, index: R10, disp: disp}))
            asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(Mem{base: Rdi, index: R10, disp: disp}))
            asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(Mem{base: Rcx, index: R10, disp: disp}))
            asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(Mem{base: Rsi, index: R10, disp: disp}))
        }

        asm.aluImm(.Add, true, regOperand(R10), cast(s32, ShiftBytes))
        asm.aluImm(.Cmp, true, regOperand(R10), cast(s32, first.imm))
        asm.repeatIf(.Below, start)
        asm.clearHighVectors()
    }

    mtd emitMemCopy(inst: *const Inst)
    {
        if inst.imm > MaxInlineBytes
        {
            if not .isCopying and
               inst.imm > MaxVectorBytes and
               inst.imm <= 0x7FFF_FFFF and
               not (inst.imm & (ShiftBytes - 1))
            {
                let block = .body.blocks[.codeBlock]
                if .current > block.first and .canShiftBlocks(.current - 1)
                {
                    return
                }

                if .current + 1 < block.end and .canShiftBlocks(.current)
                {
                    .shiftBlocks(inst, ref .body.insts[.current + 1])
                    return
                }
            }

            .emitLargeCopy(inst)
            return
        }

        var offset = 0_u32
        let count  = cast(u32, inst.imm)
        let isWide = .isWideMove(inst)
        for k in (isWide ? 0 : 1) until 6
        {
            let size = 32_u32 >> k
            while offset + size <= count
            {
                .copyPiece(inst, offset, size)
                offset += size
            }

            // An exact tail of at least four bytes uses the same scratch register and costs
            // one load and store. Avoid overlapping stores that would block forwarding.
            let tail = count - offset
            if tail and count >= size and (tail < 4 or not Math.isPowerOf2(tail))
            {
                .copyPiece(inst, count - size, size)
                offset = count
            }
        }

        if isWide
        {
            .endWideMove()
        }
    }

    // Tells whether an instruction works on 32 bytes at a time in place.
    //
    // It is the case for constants and zeros only: what the program has just written comes from narrower stores, which
    // a wide load would wait for.
    mtd const isWideMove(inst: *const Inst)->bool
    {
        return (inst.op == .MemZero or inst.op == .MemCopy and .body.addresses[inst.a].kind == .Data) and
               inst.imm >= VectorBytes and
               inst.imm <= MaxInlineBytes and
               not .body.hasWide and
               .body.vectorLoops.isEmpty()
    }

    // Clears the high half of the registers, unless the next instruction does it.
    mtd endWideMove()
    {
        // The place of an instruction is not known in the copy of a block.
        let end = .isCopying ? 0 : .body.blocks[.codeBlock].end
        for i in .current + 1 until Math.max(end, .current + 1) where .body.insts[i].op != .Nop
        {
            if .isWideMove(ref .body.insts[i])
            {
                return
            }

            break
        }

        .asm.clearHighVectors()
    }

    mtd copyPiece(inst: *const Inst, offset, size: u32)
    {
        let scratch = .abi.floatScratch
        var from    = .addressOf(inst.a)
        from.disp += cast(s32, offset)
        switch size
        {
        case 32: .asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(from))
        case 16: .asm.loadVector(scratch, from)
        case 8:  .asm.movFloat(true, scratch, memOperand(from))
        case 4:  .asm.movFloat(false, scratch, memOperand(from))
        default: .asm.loadZero(size == 2 ? 1 : 0, R10, from)
        }

        // The second address may need the register that holds a small piece.
        let isKept = size <= 2 and .needsBothScratch(inst.c)
        if isKept
        {
            .asm.movToFloat(false, scratch, regOperand(R10))
        }

        var into = .addressOf(inst.c)
        into.disp += cast(s32, offset)
        if isKept
        {
            .asm.movFromFloat(false, regOperand(R10), scratch)
        }

        switch size
        {
        case 32: .asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(into))
        case 16: .asm.storeVector(into, scratch)
        case 8:  .asm.storeFloat(true, into, scratch)
        case 4:  .asm.storeFloat(false, into, scratch)
        default: .asm.store(size == 2 ? 1 : 0, into, R10)
        }
    }

    // Copies or clears 128 bytes or more, 32 at a time: the string instructions take long to start. `Rdi` is the
    // place to write, `Rsi` the one to read, and `Rcx` the number of bytes.
    mtd emitMoveBytes(isCopy: bool)
    {
        let asm     = ref .asm
        let scratch = .abi.floatScratch

        #[Swag.Macro]
        func move(asm: *Assembler, scratch: Reg, isCopy: bool, index: Reg)
        {
            for i in 4
            {
                let disp = cast(s32, i * VectorBytes)
                if isCopy
                {
                    asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(Mem{base: Rsi, index: index, disp: disp}))
                }

                asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(Mem{base: Rdi, index: index, disp: disp}))
            }
        }

        if isCopy
        {
            asm.lea(true, Rsi, Mem{base: Rsi, index: Rcx, disp: -cast(s32, MoveBlockBytes)})
        }
        else
        {
            .clearVector(scratch)
        }

        asm.lea(true, Rdi, Mem{base: Rdi, index: Rcx, disp: -cast(s32, MoveBlockBytes)})
        asm.op(0, 0xF7, 0x48, 3, regOperand(Rcx))
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, MoveBlockBytes))
        let start = asm.size()
        move(asm, scratch, isCopy, Rcx)
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, MoveBlockBytes))
        asm.repeatIf(.Less, start)

        // The last block overlaps what is already done.
        move(asm, scratch, isCopy, NoReg)
        asm.clearHighVectors()
    }

    // Copies or clears `size` bytes, whose places are in the registers of [[emitMoveBytes]].
    mtd emitVectorMove(size: u64, isCopy: bool)
    {
        .asm.movImm(Rcx, size)
        if .isNative
        {
            .asm.callTo(.Label, cast(u8, isCopy ? Routine.Copy : Routine.Clear))
        }
        else
        {
            .emitMoveBytes(isCopy)
        }
    }

    mtd emitLargeCopy(inst: *const Inst)
    {
        let asm     = ref .asm
        let scratch = .abi.floatScratch
        asm.lea(true, R10, .addressOf(inst.c))
        asm.movToFloat(true, scratch, regOperand(R10))
        asm.lea(true, Rsi, .addressOf(inst.a))
        asm.movFromFloat(true, regOperand(Rdi), scratch)
        if inst.imm <= MaxVectorBytes
        {
            .emitVectorMove(inst.imm, true)
            return
        }

        asm.movImm(Rcx, inst.imm / 8)
        asm.byte(0xF3)
        asm.byte(0x48)
        asm.byte(0xA5)

        let rest = cast(s32, inst.imm & 7)
        if rest
        {
            asm.loadZero(3, R10, Mem{base: Rsi, disp: rest - 8})
            asm.store(3, Mem{base: Rdi, disp: rest - 8}, R10)
        }
    }

    // A folded displacement may already be near the upper limit of an address operand.
    mtd comparisonAddress(index: u32, offset: s32)->Mem
    {
        var mem      = .addressOf(index, isLast: true)
        let disp     = cast(s64, mem.disp) + offset
        let absolute = mem.fix == .Data and (mem.base != NoReg or mem.index != NoReg)
        if not fits32(disp) or (absolute and not .isInModule(disp))
        {
            .asm.lea(true, R11, mem)
            return Mem{base: R11, disp: offset}
        }

        mem.disp = cast(s32, disp)
        return mem
    }

    // Compares a fixed number of bytes directly at the two addresses.
    // The last vector may overlap the previous one: a difference only needs to set one bit.
    mtd emitFixedEqual(inst: *const Inst, isCount: bool)
    {
        let asm     = ref .asm
        let size    = cast(s32, inst.imm)
        let wide    = inst.imm >= VectorBytes
        let width   = wide ? 32 : 16
        let first   = .abi.floatScratch
        for var at = 0; at < size; at += width
        {
            let offset = Swag.min(at, size - width)
            let reg    = at ? first + 1 : first
            asm.vex(wide, .None, .Op0F, 0x10, reg, NoReg, memOperand(.comparisonAddress(inst.a, offset)))
            asm.vex(wide, .P66, .Op0F, 0xEF, reg, reg, memOperand(.comparisonAddress(inst.c, offset)))
            if at
            {
                asm.vex(wide, .P66, .Op0F, 0xEB, first, first, regOperand(reg))
            }
        }

        // VPTEST sets the carry when no bit of the second operand lies outside the first.
        // Against zero this lets ADC or SBB count a match or a mismatch directly.
        if isCount
        {
            .clearVector(first + 1)
        }

        asm.vex(wide, .P66, .Op0F38, 0x17, isCount ? first + 1 : first, NoReg, regOperand(first))
    }

    mtd emitMemEqual(inst: *const Inst, at: u32)
    {
        let asm     = ref .asm
        let isKnown = cast(bool, inst.flags & .ImmB)
        let test    = .nextEqualTest(inst, at)
        if comparesVectors(inst)
        {
            .emitFixedEqual(inst, test and test.form == .Count)
        }
        else
        {
            var left  = .registerOf(inst.a, R10)
            var right = .registerOf(inst.b, R11)
            if not isKnown
            {
                // Save an address held in the count register before loading the count.
                if left == Rcx
                {
                    asm.mov(true, R10, left)
                    left = R10
                }

                if right == Rcx
                {
                    asm.mov(true, R11, right)
                    right = R11
                }

                .load(Rcx, inst.c)
            }

            // Equality is symmetric. Keep either address already in a string register.
            if left == Rdi or right == Rsi
            {
                swap(ref left, ref right)
            }

            .moveReg2(Rsi, left, .I64)
            .moveReg2(Rdi, right, .I64)
            if isKnown and inst.imm > 4 * VectorBytes
            {
                let last = cast(s64, inst.imm - VectorBytes)
                asm.movImm(Rcx, cast #bit (u64, -last))
                .addTo(Rsi, last)
                .addTo(Rdi, last)
                .patchHere(.emitEqualVectors())
            }
            else if isKnown and not inst.imm
            {
                asm.alu(.Cmp, true, Rcx, regOperand(Rcx))
            }
            else if isKnown
            {
                var log2 = 3_u8
                while log2 and (1_u64 << log2) > inst.imm
                {
                    log2 -= 1
                }

                let offset = cast(s32, inst.imm) - (1 << log2)
                .emitEqualEnds(log2, Mem{base: Rsi, disp: offset}, Mem{base: Rdi, disp: offset})
            }
            else if .isNative
            {
                asm.callTo(.Label, cast(u8, Routine.Equal))
            }
            else
            {
                .emitEqualBytes()
            }
        }

        if isKnown and inst.imm >= VectorBytes
        {
            asm.clearHighVectors()
        }

        if test
        {
            .equalValue = inst.dst
            if .body.values[inst.dst].uses == 1
            {
                return
            }
        }

        let target = .intTarget(inst.dst)
        asm.setcc(.Equal, target)
        asm.extend(false, 0, false, target, regOperand(target))
        .storePlace(inst.dst, target)
    }

    // Finds the next branch or count that can read the flags left by the memory comparison.
    mtd const nextEqualTest(inst: *const Inst, at: u32)->maybe *const Inst
    {
        // The place of an instruction is not known in the copy of a block.
        if .isCopying or not .allocator.transfers.isEmpty() and .allocator.transferOf[.block] != NoValue
        {
            return null
        }

        var next = at + 1
        while .body.insts[next].op == .Nop and .body.insts[next].flags == .Zero
        {
            next += 1
        }

        let last = ref .body.insts[next]
        if last.flags & .Fused or last.c != inst.dst
        {
            return null
        }

        if last.op == .Select and last.form == .Count and comparesVectors(inst) and .body.values[inst.dst].uses == 1
        {
            return last
        }

        return last.op == .Branch and last.form == .None and last.a != last.b ? last : null
    }

    // Compares `Rcx` bytes at `Rsi` and `Rdi`, and tells by the zero flag whether they are the same.
    mtd emitEqualBytes()
    {
        let asm = ref .asm
        asm.aluImm(.Cmp, true, regOperand(Rcx), cast(s32, VectorBytes))
        let isSmall = asm.skipIf(.Below)
        asm.lea(true, Rsi, Mem{base: Rsi, index: Rcx, disp: -cast(s32, VectorBytes)})
        asm.lea(true, Rdi, Mem{base: Rdi, index: Rcx, disp: -cast(s32, VectorBytes)})
        asm.op(0, 0xF7, 0x48, 3, regOperand(Rcx))
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, VectorBytes))
        .patchHere(.emitEqualVectors())
        asm.clearHighVectors()
        let done = .endEqualRange()
        asm.bind(isSmall)
        var ends: [5] u32
        for k in 5
        {
            let log2 = cast(u8, 4 - k)
            let size = 1_s32 << log2
            asm.aluImm(.Cmp, true, regOperand(Rcx), size)
            let next = asm.skipIf(.Below)
            .emitEqualEnds(log2, Mem{base: Rsi, index: Rcx, disp: -size}, Mem{base: Rdi, index: Rcx, disp: -size})
            ends[k] = .endEqualRange()
            asm.bind(next)
        }

        // Nothing to compare.
        asm.alu(.Cmp, true, Rcx, regOperand(Rcx))
        if not .isNative
        {
            for end in ends
            {
                .patchHere(end)
            }

            .patchHere(done)
        }
    }

    // Only the inline JIT sequence needs to jump over the other cases.
    mtd endEqualRange()->u32
    {
        if .isNative
        {
            .asm.ret()
            return 0
        }

        .asm.byte(0xE9)
        .asm.dword(0)
        return .asm.size()
    }

    mtd patchHere(end: u32) { .patch(end, .asm.size()) }

    mtd addTo(reg: Reg, amount: s64)
    {
        if amount <= Swag.S32.Max
        {
            .asm.aluImm(.Add, true, regOperand(reg), cast(s32, amount))
        }
        else
        {
            .asm.movImm(R10, cast #bit (u64, amount))
            .asm.alu(.Add, true, reg, regOperand(R10))
        }
    }

    // Compares vectors up to the last ones, at `Rsi` and `Rdi`. `Rcx` is the offset of the first ones from
    // them, zero or less. Returns the jump to take when two of them differ; the flags tell it.
    mtd emitEqualVectors()->u32
    {
        let asm   = ref .asm
        let start = asm.size()
        .emitEqualMask(R10, true, 0, Rcx)
        asm.aluImm(.Cmp, false, regOperand(R10), -1)
        asm.byte(0x0F)
        asm.byte(0x80 | cast(u8, Cond.NotEqual))
        asm.dword(0)
        let differs = asm.size()
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, VectorBytes))
        asm.repeatIf(.Less, start)
        .emitEqualMask(R10, true, 0)
        asm.aluImm(.Cmp, false, regOperand(R10), -1)
        return differs
    }

    // Sets one bit of `dst` for each byte that is the same.
    mtd emitEqualMask(dst: Reg, isWide: bool, disp: s32, index: Reg = NoReg)
    {
        .emitEqualMask(dst, isWide, Mem{base: Rsi, index: index, disp: disp}, Mem{base: Rdi, index: index, disp: disp})
    }

    mtd emitEqualMask(dst: Reg, isWide: bool, left, right: Mem)
    {
        let scratch = .abi.floatScratch
        .asm.vex(isWide, .None, .Op0F, 0x10, scratch, NoReg, memOperand(left))
        .asm.vex(isWide, .P66, .Op0F, 0x74, scratch, scratch, memOperand(right))
        .asm.vex(isWide, .P66, .Op0F, 0xD7, dst, NoReg, regOperand(scratch))
    }

    // Compares `1 << log2` bytes at the start of the ranges and at `left` and `right`.
    mtd emitEqualEnds(log2: u8, left, right: Mem)
    {
        let asm = ref .asm
        if log2 == 4
        {
            .emitEqualMask(R10, false, 0)
            .emitEqualMask(R11, false, left, right)
            asm.alu(.And, false, R10, regOperand(R11))
            asm.aluImm(.Cmp, false, regOperand(R10), 0xFFFF)
            return
        }

        asm.loadZero(log2, R10, Mem{base: Rsi})
        if not log2 or (left.index == NoReg and not left.disp)
        {
            // A single chunk covers the entire range.
            asm.update(.Cmp, log2, Mem{base: Rdi}, R10)
            return
        }

        asm.loadZero(log2, R11, left)
        if log2 == 1
        {
            // MOVZX cleared both upper halves. A word XOR preserves them.
            asm.op(0x66, 0x33, 0, R10, memOperand(Mem{base: Rdi}))
            asm.op(0x66, 0x33, 0, R11, memOperand(right))
        }
        else
        {
            asm.alu(.Xor, log2 == 3, R10, memOperand(Mem{base: Rdi}))
            asm.alu(.Xor, log2 == 3, R11, memOperand(right))
        }

        asm.alu(.Or, log2 == 3, R10, regOperand(R11))
    }

    mtd emitMemZero(inst: *const Inst)
    {
        let asm = ref .asm
        var mem = .addressOf(inst.c)
        if inst.imm > MaxInlineBytes and inst.imm <= MaxVectorBytes
        {
            asm.lea(true, Rdi, mem)
            .emitVectorMove(inst.imm, false)
            return
        }

        if inst.imm > MaxInlineBytes
        {
            asm.lea(true, Rdi, mem)
            asm.movImm(Rax, 0)
            asm.movImm(Rcx, inst.imm / 8)
            asm.byte(0xF3)
            asm.byte(0x48)
            asm.byte(0xAB)

            let rest = cast(s32, inst.imm & 7)
            if rest
            {
                asm.store(3, Mem{base: Rdi, disp: rest - 8}, Rax)
            }

            return
        }

        let scratch = .abi.floatScratch
        let first   = mem.disp
        let count   = cast(u32, inst.imm)
        if count >= 16
        {
            asm.clearFloat(scratch)
        }

        func clear(asm: *Assembler, mem: Mem, size: u32, scratch: Reg)
        {
            switch size
            {
            case 32: asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(mem))
            case 16: asm.storeVector(mem, scratch)
            case 8:  asm.storeImm(3, mem, 0)
            case 4:  asm.storeImm(2, mem, 0)
            case 2:  asm.storeImm(1, mem, 0)
            default: asm.storeImm(0, mem, 0)
            }
        }

        var offset = 0_u32
        let isWide = .isWideMove(inst)
        for k in (isWide ? 0 : 1) until 6
        {
            let size = 32_u32 >> k
            while offset + size <= count
            {
                mem.disp = first + cast(s32, offset)
                clear(asm, mem, size, scratch)
                offset += size
            }

            if offset < count and count >= size
            {
                mem.disp = first + cast(s32, count - size)
                clear(asm, mem, size, scratch)
                offset = count
            }
        }

        if isWide
        {
            .endWideMove()
        }
    }
}
