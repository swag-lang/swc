#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Holds the use of the address of a table, written after the function too.
struct TableUse
{
    end:   u32     // Offset just past the displacement
    table: u32
}

// Jumps where a table tells, and writes the tables after the function.
private impl Emitter
{
    // Writes the distance from each table to its targets, after the code of the function.
    mtd emitTables()
    {
        .tableAt.clear()
        for table in .body.tables
        {
            .asm.need(table.entryCount * 4 + 4)
            while .asm.size() & 3
            {
                .asm.byte(0xCC)
            }

            let start = .asm.size()
            .tableAt.add(start)
            for k in table.entryCount
            {
                let target = .labels[.body.tableEntries[table.firstEntry + k]]
                Swag.assert(target != NoLabel)
                if .asm.isFixed
                {
                    .asm.fixups.add(Fixup{.asm.size(), 0, 0, .FixedCode})
                }

                .asm.dword(.asm.isFixed ? target : target - #wrap start)
            }
        }

        for use in .tableUses
        {
            .patch(use.end, .tableAt[use.table] + #wrap (.asm.isFixed ? use.end : 0))
        }
    }

    // Writes in place the few instructions that lead from `target` to a jump through a table in a loop,
    // and tells whether it did.
    //
    // An interpreter goes from one operation to the next without a jump between them, and the
    // processor predicts the operation that follows each one apart.
    mtd copyDispatch(target, at: u32)->bool
    {
        const MaxBlocks = 3_u64
        const MaxInsts  = 16_u32
        const MaxCopies = 64_u64

        if not .body.tables.count or .tableUses.count >= MaxCopies
        {
            return false
        }

        var chain: [MaxBlocks] u32
        var count = 0_u64
        var insts = 0_u32
        var block = target
        for
        {
            if count == MaxBlocks or not .body.blocks[block].depth
            {
                return false
            }

            let info = .body.blocks[block]
            chain[count] = block
            count        += 1
            insts        += .codeCount(ref info, MaxInsts)
            if insts > MaxInsts
            {
                return false
            }

            for i in info.first until info.end where isCall(.body.insts[i].op) or .body.insts[i].op == .MemCopy
            {
                return false
            }

            let last = ref .body.insts[info.end - 1]
            if last.op == .Jump
            {
                if last.form == .Table
                {
                    break
                }

                block = last.a
            }
            else if last.op == .Branch
            {
                // The way that goes on in the loop is the one that ends it.
                block = .body.blocks[last.a].depth > .body.blocks[last.b].depth ? last.a : last.b
            }
            else
            {
                return false
            }
        }

        // Each block of the copy falls into the next one.
        .isCopying = true
        for i in count
        {
            let info = .body.blocks[chain[i]]
            .fallsInto = i + 1 < count ? chain[i + 1] : NoValue
            for k in info.first until info.end
            {
                .emitInst(ref .body.insts[k], at)
            }
        }

        .fallsInto = NoValue
        .isCopying = false
        return true
    }

    // Jumps where a table tells for an integer.
    mtd emitTableJump(inst: *const Inst, at: u32)
    {
        let asm   = ref .asm
        let table = .body.tables[inst.b]
        let size  = sizeLog2(inst.type)
        asm.need(128)
        let value = .registerOf(inst.c, R10)
        if table.first
        {
            asm.lea(size == 3, R10, Mem{base: value, disp: cast(s32, 0 - #wrap signExtend(inst.type, table.first))})
        }

        // The register can hold anything above the type.
        var index = table.first ? R10 : value
        if table.first or .body.values[inst.c].dirty
        {
            if size < 2
            {
                asm.extend(false, size, false, R10, regOperand(index))
            }
            else if index != R10
            {
                asm.mov(size == 3, R10, index)
            }

            index = R10
        }

        asm.aluImm(.Cmp, size == 3, regOperand(index), cast(s32, table.entryCount))
        .jumpIf(.AboveEqual, inst.a, at)

        // Where the table is will be known at the end of the function.
        if asm.isFixed
        {
            asm.loadZero(2, R10, Mem{index: index, scale: 2, fix: .FixedCode})
            .tableUses.add({asm.size(), inst.b})
            asm.rr(0, 0xFF, 0, 4, R10)
            return
        }

        asm.lea(true, R11, Mem{fix: .Label})
        discard asm.fixups.popBack()
        .tableUses.add({asm.size(), inst.b})
        asm.extendDword(R10, memOperand(Mem{base: R11, index: index, scale: 2}))
        asm.alu(.Add, true, R10, regOperand(R11))
        asm.rr(0, 0xFF, 0, 4, R10)
    }
}
