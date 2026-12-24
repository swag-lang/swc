#global internal
#global namespace X64

using Core

// Compiled code runs on the thread of the host that calls it, which the [[Context]] keeps. The
// program can also give the address of a function to the system, which calls it on another thread. Such a
// call has an entry of its own in the context, and no limit for its stack.

// Number of calls from other threads that can be in progress. One more waits for the end of another.
const ThreadEntries = 128_u32

// Registers that the host expects to find unchanged, which the entry has already saved.
private const Kept  = Rbx
private const Index = R12

impl Emitter
{
    // Writes in `target` what the system uses to tell threads apart: the address of its own record.
    mtd loadThread(target: Reg)
    {
        // The prefix selects `gs` or `fs`. The address has no base, so it is absolute.
        let isWindows = .abi.shadow != 0
        let asm       = ref .asm
        asm.byte(isWindows ? 0x65_u8 : 0x64)
        asm.byte(target >= R8 ? 0x4C_u8 : 0x48)
        asm.byte(0x8B)
        asm.byte(4 | (target & 7) << 3)
        asm.byte(0x25)
        asm.dword(isWindows ? 0x30_u32 : 0)
    }

    // Jumps, to the returned place, when the running thread is not the one that called the program.
    // Changes `scratch`.
    mtd skipOtherThread(scratch: Reg)->u32
        where ends .asm.fixups
    {
        .loadThread(scratch)
        .asm.alu(.Cmp, true, scratch, memOperand(contextMem(cast(s32, #offsetof(Context.owner)))))
        return .asm.farSkipIf(.NotEqual)
    }

    // Jumps, to the returned place, unless the running thread is the one that called the program or
    // becomes it now that no other is. Changes `r10`.
    mtd skipUnlessOwner()->u32
        where ends .asm.fixups
    {
        const OwnerAt = cast(s32, #offsetof(Context.owner))

        let asm = ref .asm
        .loadThread(R10)
        asm.alu(.Cmp, true, R10, memOperand(contextMem(OwnerAt)))
        let isKnown = asm.skipIf(.Equal)
        asm.mov(true, Kept, Rax)
        asm.movImm(Rax, 0)
        asm.locked(3, 0x1B1, contextMem(OwnerAt), R10)
        asm.mov(true, Rax, Kept)
        let isOther = asm.farSkipIf(.NotEqual)
        asm.bind(isKnown)
        return isOther
    }

    // Lets any thread call the program once the outermost call has ended, whose link is in `r10`, unless
    // it stopped or another thread is still running it.
    mtd emitRelease()
        where ends .asm.fixups
    {
        let asm = ref .asm
        asm.testSelf(3, R10)
        let isNested = asm.skipIf(.NotEqual)
        asm.loadZero(2, R10, contextMem(cast(s32, #offsetof(Context.pending))))
        asm.alu(.Or, false, R10, memOperand(contextMem(cast(s32, #offsetof(Context.running)))))
        let isShared = asm.skipIf(.NotEqual)
        asm.storeImm(3, contextMem(cast(s32, #offsetof(Context.owner))), 0)
        asm.bind(isNested)
        asm.bind(isShared)
    }

    // Writes the entry of a call from another thread, whose function is in `rax`. The registers of the
    // host are saved, and `finish` writes what gives them back.
    mtd emitThreadEntry(savedFloats: u32, vectorBytes, saves: s32)
        where ends .asm.fixups
    {
        let asm = ref .asm
        .moveVectors(savedFloats, vectorBytes, true)
        .countThread(1)

        // Take a free entry.
        asm.mov(true, Kept, Rax)
        asm.movImm(Index, 0)
        asm.lea(true, R10, contextMem(cast(s32, #offsetof(Context.threads))))
        let again = asm.size()
        asm.aluImm(.Add, false, regOperand(Index), 1)
        asm.aluImm(.And, false, regOperand(Index), cast(s32, ThreadEntries - 1))
        asm.movImm(Rax, 0)
        asm.locked(3, 0x1B1, Mem{base: R10, index: Index, scale: 3}, Rsp)
        asm.jumpBack(.NotEqual, again)

        asm.mov(true, Rax, Kept)
        .emitEnterCall(vectorBytes, saves)
    }

    // Writes the end of a call from another thread, whose entry is number `r12`.
    mtd emitThreadExit(savedFloats: u32, vectorBytes: s32)
        where ends .asm.fixups
    {
        let asm = ref .asm
        asm.lea(true, R10, contextMem(cast(s32, #offsetof(Context.threads))))
        let entry = Mem{base: R10, index: Index, scale: 3}
        asm.loadZero(3, Rsp, entry)
        asm.storeImm(3, entry, 0)
        .moveVectors(savedFloats, vectorBytes, false)
        asm.pop(R10)
        .countThread(-1)
        .emitRestore()
    }

    // Adds `change` to the number of calls from other threads.
    private mtd countThread(change: s32)
    {
        .asm.movImm(R10, cast(u64, cast #bit (u32, change)))
        .asm.locked(2, 0x01, contextMem(cast(s32, #offsetof(Context.running))), R10)
    }

    // Finds the innermost call from the host on this thread, which has the lowest stack pointer above the
    // current one, and leaves its number in `r12`.
    mtd emitFindEntry()
        where ends .asm.fixups
    {
        let asm = ref .asm
        asm.lea(true, R10, contextMem(cast(s32, #offsetof(Context.threads))))
        asm.movImm(R11, Swag.U64.Max)
        asm.movImm(Rcx, ThreadEntries - 1)
        let again = asm.size()
        asm.loadZero(3, Rdx, Mem{base: R10, index: Rcx, scale: 3})
        asm.alu(.Cmp, true, Rdx, regOperand(Rsp))
        let isOther = asm.skipIf(.Below)
        asm.alu(.Cmp, true, Rdx, regOperand(R11))
        let isOuter = asm.skipIf(.AboveEqual)
        asm.mov(true, R11, Rdx)
        asm.mov(true, Index, Rcx)
        asm.bind(isOther)
        asm.bind(isOuter)
        asm.aluImm(.Sub, true, regOperand(Rcx), 1)
        asm.jumpBack(.AboveEqual, again)
    }

    // Goes back to `resume`, after the test of the stack, when the stack is the one of another thread.
    mtd emitThreadTest(resume: u32)
        where ends .asm.fixups
    {
        .asm.need(64)
        .loadThread(R11)
        .asm.alu(.Cmp, true, R11, memOperand(contextMem(cast(s32, #offsetof(Context.owner)))))
        .asm.jumpBack(.NotEqual, resume)
    }
}

impl Assembler
{
    // Jumps over more than 127 bytes, up to [[bindFar]].
    mtd farSkipIf(cond: Cond)->u32
    {
        .byte(0x0F)
        .byte(0x80 | cast(u8, cond))
        .dword(0)
        return .size()
    }

    mtd bindFar(from: u32)
    {
        let field = cast(*u32, .code.storage() + from - 4)
        deref field = .size() - from
    }

    // Jumps to `target`, which is already written, when `cond` holds.
    mtd jumpBack(cond: Cond, target: u32)
    {
        .byte(0x0F)
        .byte(0x80 | cast(u8, cond))
        .dword(target - #wrap (.size() + 4))
    }
}
