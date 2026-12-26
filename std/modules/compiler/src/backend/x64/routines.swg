#global internal
#global namespace X64

using Core

// Lays out the state that compiled code shares with the host, just before the module data.
struct Context
{
    entry:      u64     // Stack pointer of the innermost call from the host, or zero
    stackLimit: u64     // Lowest stack address the outermost call may use
    stackSize:  u64     // Stack the outermost call may use
    pending:    u32     // Index of the trap that stopped the program plus one, or zero
    running:    u32     // Number of calls that other threads make
    owner:      u64     // Thread that calls the program, or zero
    stackBase:  u64     // Lowest address of the stack of the outermost call, where a nested call can start
    padding:    [16] u8
    threads:    [128] u64     // Stack pointers of the calls that other threads make, or zero
}

#assert(#sizeof(Context) == 64 + ThreadEntries * 8)

// Names the routines every program holds.
enum Routine: u8
{
    Enter      // Calls the function at `rax` for the host, with `r11` stack arguments
    Trap       // Stops with trap `eax`
    Unwind     // Goes back to the innermost call from the host
    Raise      // Tells the program about a trap, whose number, position and site are the arguments, then stops
    Await      // Waits for the function of slot `r11`, and keeps the arguments
    Equal      // Tells by the zero flag whether `rcx` bytes at `rsi` and `rdi` are the same
    Copy       // Copies `rcx` bytes, [[MaxInlineBytes]] or more, from `rsi` to `rdi`
    Clear      // Clears them at `rdi`
    Forget     // Forgets the calls from the host that a jump to an earlier place abandons
}

// Writes the routines that every program holds, and the way from the host to a function and back.
private impl Emitter
{
    // What the host can use past the limit before it calls the program again.
    const StackMargin = 0x1_0000_s32

    func contextMem(offset: s32)->Mem => Mem{fix: .Context, disp: offset}

    // Sets the limit for the call from the host whose stack pointer is in `stack`. A handler of signals can run on a
    // stack of its own, which has no limit: the one of the outermost call says nothing about it. Changes `rbx` and `r12`,
    // which the entry has already saved.
    mtd emitStackLimit(stack: Reg)
    {
        let asm = ref .asm
        if not .checkStack
        {
            return
        }

        let base  = contextMem(cast(s32, #offsetof(Context.stackBase)))
        let limit = contextMem(cast(s32, #offsetof(Context.stackLimit)))
        asm.mov(true, R12, stack)
        asm.alu(.Sub, true, R12, memOperand(base))
        asm.loadZero(3, Rbx, contextMem(cast(s32, #offsetof(Context.stackSize))))
        asm.aluImm(.Add, true, regOperand(Rbx), StackMargin)
        asm.alu(.Cmp, true, R12, regOperand(Rbx))
        asm.movImm(Rbx, Swag.U64.Max)     // The sum below is then under any stack
        let isOther = asm.skipIf(.Above)
        asm.loadZero(3, Rbx, base)
        asm.bind(isOther)
        asm.aluImm(.Add, true, regOperand(Rbx), StackMargin)
        asm.store(3, limit, Rbx)
    }

    mtd emitRoutines()
    {
        const EntryAt   = cast(s32, #offsetof(Context.entry))
        const BaseAt    = cast(s32, #offsetof(Context.stackBase))
        const SizeAt    = cast(s32, #offsetof(Context.stackSize))
        const PendingAt = cast(s32, #offsetof(Context.pending))

        let asm         = ref .asm
        let savedInts   = .abi.calleeSaved & 0xFFFF
        let savedFloats = .abi.calleeSaved >> 16
        let vectorBytes = cast(s32, Math.countOnes(savedFloats)) * 16
        asm.need(3072)

        // Save what the host expects to find unchanged, and link this call to the enclosing one.
        .routines[cast(u8, Routine.Enter)] = asm.size()
        let resumption = .abi.shadow ? 0_u32 : .emitRepeatedFault()
        for i in 16 where savedInts & (1_u32 << i)
        {
            asm.push(cast(u8, i))
        }

        if Math.countOnes(savedInts) & 1
        {
            asm.push(Rax)
        }

        asm.loadZero(3, R10, contextMem(EntryAt))
        asm.push(R10)
        let isOther = .isOpen ? .skipUnlessOwner() : 0_u32
        if .isOpen
        {
            asm.loadZero(3, R10, contextMem(EntryAt))
        }

        asm.testSelf(3, R10)
        let nested = asm.skipIf(.NotEqual)
        asm.mov(true, R10, Rsp)
        asm.alu(.Sub, true, R10, memOperand(contextMem(SizeAt)))
        asm.aluImm(.Sub, true, regOperand(R10), StackMargin)
        asm.store(3, contextMem(BaseAt), R10)
        asm.storeImm(2, contextMem(PendingAt), 0)
        asm.bind(nested)
        .emitStackLimit(Rsp)
        .moveVectors(savedFloats, vectorBytes, true)
        asm.store(3, contextMem(EntryAt), Rsp)
        let saves = cast(s32, Math.countOnes(savedInts) + (Math.countOnes(savedInts) & 1)) * 8
        .emitEnterCall(vectorBytes, saves)

        let leave = asm.size()
        asm.loadZero(3, Rsp, contextMem(EntryAt))
        .moveVectors(savedFloats, vectorBytes, false)
        asm.pop(R10)
        asm.store(3, contextMem(EntryAt), R10)
        .emitStackLimit(R10)
        if .isOpen
        {
            .emitRelease()
        }

        .emitRestore()

        var leaveThread = 0_u32
        if .isOpen
        {
            asm.bindFar(isOther)
            .emitThreadEntry(savedFloats, vectorBytes, saves)
            leaveThread = asm.size()
            .emitThreadExit(savedFloats, vectorBytes)
        }

        if .module.trapped != NoValue
        {
            // The function that stops does not go on: its registers are free.
            asm.need(64)
            .routines[cast(u8, Routine.Raise)] = asm.size()
            asm.mov(true, Rbx, .abi.intArgs[2])
            asm.aluImm(.And, true, regOperand(Rsp), -16)
            if .abi.shadow
            {
                asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
            }

            asm.callTo(.Function, .module.trapped)
            asm.mov(true, Rax, Rbx)
        }

        // The first trap is the one to report.
        .routines[cast(u8, Routine.Trap)] = asm.size()
        asm.compareImm(2, memOperand(contextMem(PendingAt)), 0)
        let known = asm.skipIf(.NotEqual)
        asm.store(2, contextMem(PendingAt), Rax)
        asm.bind(known)
        .routines[cast(u8, Routine.Unwind)] = asm.size()
        if resumption != 0
        {
            asm.bindFar(resumption)
        }

        let isAway = .isOpen ? .skipOtherThread(R10) : 0_u32
        asm.movImm(Rax, 0)
        asm.clearFloat(Xmm0)
        asm.byte(0xE9)
        asm.dword(leave - #wrap (asm.size() + 4))
        .emitForget(vectorBytes)
        if .split != null
        {
            .emitAwait()
        }

        if not .isOpen
        {
            return
        }

        asm.bindFar(isAway)
        .emitFindEntry()
        asm.movImm(Rax, 0)
        asm.clearFloat(Xmm0)
        asm.byte(0xE9)
        asm.dword(leaveThread - #wrap (asm.size() + 4))
    }

    // Passes the stack arguments again, the last one first, and calls the function in `rax`.
    mtd emitEnterCall(vectorBytes, saves: s32)
    {
        let asm = ref .asm
        asm.testSelf(2, R11)
        let noStack = asm.skipIf(.Equal)
        asm.mov(true, R10, Rsp)
        asm.op(0, 0xF6, 0, 0, regOperand(R11), 1)
        asm.byte(1)
        let isEven = asm.skipIf(.Equal)
        asm.push(Rax)
        asm.bind(isEven)
        let loop = asm.size()
        asm.rm(0, 0xFF, 0, 6, Mem{base: R10, index: R11, scale: 3, disp: vectorBytes + 8 + saves + 8 + cast(s32, .abi.shadow) - 8})
        asm.aluImm(.Sub, false, regOperand(R11), 1)
        asm.byte(0x75)
        asm.byte(cast #wrap(u8, loop - #wrap (asm.size() + 1)))
        asm.bind(noStack)
        if .abi.shadow
        {
            asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
        }

        asm.callOperand(regOperand(Rax))
    }

    // Gives back the registers of the host and returns to it.
    mtd emitRestore()
    {
        let asm       = ref .asm
        let savedInts = .abi.calleeSaved & 0xFFFF
        if Math.countOnes(savedInts) & 1
        {
            asm.pop(R10)
        }

        for i in 16
        {
            let reg = cast(u8, 15 - i)
            if savedInts & (1_u32 << reg)
            {
                asm.pop(reg)
            }
        }

        asm.ret()
    }

    mtd moveVectors(mask: u32, bytes: s32, isSave: bool)
    {
        if not mask
        {
            return
        }

        if isSave
        {
            .asm.aluImm(.Sub, true, regOperand(Rsp), bytes)
        }

        var disp = 0_s32
        for i in 16 where mask & (1_u32 << i)
        {
            let mem = Mem{base: Rsp, disp: disp}
            let reg = FirstXmm + cast(u8, i)
            if isSave
            {
                .asm.storeVector(mem, reg)
            }
            else
            {
                .asm.loadVector(reg, mem)
            }

            disp += 16
        }

        if not isSave
        {
            .asm.aluImm(.Add, true, regOperand(Rsp), bytes)
        }
    }

    // Writes the call of the trap function of native code, with the code, the position and the function
    // of the trap in the first three integer arguments.
    mtd emitNativeTrap()
    {
        let asm = ref .asm
        asm.need(64)
        .routines[cast(u8, Routine.Trap)] = asm.size()

        // It is called, and keeps the frame of the function that stops for whoever looks at the stack.
        asm.push(Rbp)
        .noteFrame(16, saved: Rbp)
        asm.mov(true, Rbp, Rsp)
        .noteFrame(16, base: Rbp)
        asm.aluImm(.And, true, regOperand(Rsp), -16)
        if .abi.shadow
        {
            asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
        }

        if .module.trapped != NoValue
        {
            // This one can go elsewhere, and what comes next never returns.
            asm.mov(true, Rbx, .abi.intArgs[0])
            asm.mov(true, R12, .abi.intArgs[1])
            asm.mov(true, R13, .abi.intArgs[2])
            asm.callTo(.Function, .module.trapped)
            asm.mov(true, .abi.intArgs[0], Rbx)
            asm.mov(true, .abi.intArgs[1], R12)
            asm.mov(true, .abi.intArgs[2], R13)
        }

        asm.callTo(.Function, .trap)
        asm.undefined()
    }

    // Writes the routines that native functions share to work on many bytes. They use the registers that the
    // instruction gives to them, and no stack. Only the ones that the module can need are there.
    mtd emitByteRoutines()
    {
        func isMove(inst: *const IrInst)->bool => inst.imm > MaxInlineBytes and inst.imm <= MaxVectorBytes

        var isUsed: [8] bool
        for ref function in .module.functions
        {
            // Most programs use all of them in their first functions.
            if isUsed[cast(u8, Routine.Equal)] and
               isUsed[cast(u8, Routine.Copy)] and
               isUsed[cast(u8, Routine.Clear)]
            {
                break
            }

            for ref inst in function.code
            {
                switch inst.op
                {
                case .MemEqual: isUsed[cast(u8, Routine.Equal)] = true
                case .MemCopy:  isUsed[cast(u8, Routine.Copy)] = isUsed[cast(u8, Routine.Copy)] or isMove(inst)
                case .MemZero:  isUsed[cast(u8, Routine.Clear)] = isUsed[cast(u8, Routine.Clear)] or isMove(inst)
                default:        break
                }
            }
        }

        let asm = ref .asm
        asm.need(1024)
        for routine in [Routine.Equal, .Copy, .Clear] where isUsed[cast(u8, routine)]
        {
            asm.alignCode()
            .routines[cast(u8, routine)] = asm.size()
            if routine == .Equal
            {
                .emitEqualBytes()
            }
            else
            {
                .emitMoveBytes(routine == .Copy)
            }

            asm.ret()
        }
    }

    // Writes the entry of the function for the host, which ends where the body starts.
    mtd emitStub()
    {
        if .isNative
        {
            .alignFunction(.codeAlign)
            return
        }

        let function = ref .module.functions[.function]
        let abi      = .ownAbi()
        var cursor: ArgumentCursor
        for i in function.paramCount
        {
            discard cursor.next(ref abi, function.values[i])
        }

        // The bytes that the caller reserves are below its arguments.
        let isOther = cursor.stack != 0 and abi.kind != .abi.kind
        cursor.stack += isOther ? abi.shadow / 8 : 0

        .alignFunction(.codeAlign)

        // lea rax, [body]; mov r11d, count; jmp Enter
        .asm.byte(0x48)
        .asm.byte(0x8D)
        .asm.byte(0x05)
        .asm.dword(StubSize - 7)
        .asm.byte(0x41)
        .asm.byte(0xBB)
        .asm.dword(cursor.stack)
        .asm.jumpTo(.Label, cast(u8, Routine.Enter))
    }
}
