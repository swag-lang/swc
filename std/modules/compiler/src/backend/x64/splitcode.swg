#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// A program can start before all of its functions are compiled. An address in its data, null at first, leads to the
// body of each function that comes later. The code of a function that is there but can change looks at it too.

private impl Emitter
{
    // Bytes that the argument registers take on the stack.
    const SavedFloats = 8_u32
    const SavedInts   = [Rcx, Rdx, Rsi, Rdi, R8, R9]
}

impl Emitter
{
    // Writes what comes before the body of the function. Returns whether nothing follows.
    mtd emitLead()->bool
        where ends .asm.fixups
    {
        let split = unwrap .split
        let asm   = ref .asm
        asm.need(256)
        let slot = split.slots[.function]
        if slot == 0
        {
            return false
        }

        let place = Mem{fix: .Data, disp: cast(s32, split.slotData + (slot - 1) * 8)}
        asm.loadZero(3, R11, place)
        asm.testSelf(3, R11)
        let skip = asm.skipIf(.Equal)
        asm.jumpOperand(regOperand(R11))
        asm.bind(skip)
        if not split.isAbsent[.function]
        {
            return false
        }

        asm.movImm(R11, slot - 1)
        asm.callTo(.Label, cast(u8, Routine.Await))
        asm.loadZero(3, R11, place)
        asm.jumpOperand(regOperand(R11))
        return true
    }

    // Writes the routine that calls the host until a function is there, or that stops with the program.
    mtd emitAwait()
        where ends .asm.fixups
    {
        let split  = unwrap .split
        let asm    = ref .asm
        let shadow = cast(s32, .abi.shadow)
        let ints   = shadow + cast(s32, SavedFloats) * 16
        let size   = ints + cast(s32, SavedInts.count) * 8
        asm.need(1024)
        .routines[cast(u8, Routine.Await)] = asm.size()
        asm.push(Rbp)
        asm.mov(true, Rbp, Rsp)
        asm.aluImm(.And, true, regOperand(Rsp), -16)
        asm.aluImm(.Sub, true, regOperand(Rsp), size)
        for i in cast(u8, SavedFloats)
        {
            asm.storeVector(Mem{base: Rsp, disp: shadow + cast(s32, i) * 16}, FirstXmm + i)
        }

        for reg, i in SavedInts
        {
            asm.store(3, Mem{base: Rsp, disp: ints + cast(s32, i) * 8}, reg)
        }

        asm.mov(true, .abi.intArgs[1], R11)
        asm.movImm(.abi.intArgs[0], split.context)
        asm.movImm(Rax, cast(u64, split.await))
        asm.callOperand(regOperand(Rax))
        for i in cast(u8, SavedFloats)
        {
            asm.loadVector(FirstXmm + i, Mem{base: Rsp, disp: shadow + cast(s32, i) * 16})
        }

        for reg, i in SavedInts
        {
            asm.loadZero(3, reg, Mem{base: Rsp, disp: ints + cast(s32, i) * 8})
        }

        asm.mov(true, Rsp, Rbp)
        asm.pop(Rbp)
        asm.compareImm(2, memOperand(contextMem(cast(s32, #offsetof(Context.pending)))), 0)
        let isStopped = asm.skipIf(.NotEqual)
        asm.ret()
        asm.bind(isStopped)
        asm.jumpTo(.Label, cast(u8, Routine.Unwind))
    }
}
