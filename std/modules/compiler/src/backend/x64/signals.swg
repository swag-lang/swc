#global #[Swag.StrictSafety]
#global internal
#global namespace X64

impl Emitter
{
    // Leaves a program whose own handler of a fault has stopped it, on Linux. Returns the place that takes the address of
    // [[Routine.Unwind]], for [[Assembler.bindFar]].
    //
    // Such a handler returns to the system, which runs the refused instruction again, then calls the handler once more.
    // This call gives the system another place to go on: it ends the signal as any other, so the thread has its stack and
    // its signals back. A signal that a process sends is not one of these, and the code that it interrupts goes on.
    //
    // It comes first in the entry of the program: the arguments of the call and `rsp` are those of the caller. On Windows
    // a filter that stops returns zero, and the system then ends the process.
    mtd emitRepeatedFault()->u32
        where ends .asm.fixups
    {
        const FaultSignals: [3] s32 = [11, 7, 8]     // SIGSEGV, SIGBUS and SIGFPE

        // The C library ends a handler with `mov rax, 15; syscall`. These are the first eight bytes.
        const FirstBytes = 0x0FC0_C748_s32
        const NextBytes  = 0x0F00_0000_s32

        // The state that the system saved follows the return address, with `rip` after five words and sixteen registers.
        const SavedRip = 8 + (5 + 16) * 8

        let asm     = ref .asm
        let pending = memOperand(contextMem(cast(s32, #offsetof(Context.pending))))
        let entry   = memOperand(contextMem(cast(s32, #offsetof(Context.entry))))
        asm.need(256)
        asm.compareImm(2, pending, 0)
        let isRunning = asm.farSkipIf(.Equal)

        var isFault: [FaultSignals.count - 1] u32
        for ref place, i in isFault
        {
            asm.compareImm(2, regOperand(Rdi), FaultSignals[i])
            deref place = asm.skipIf(.Equal)
        }

        asm.compareImm(2, regOperand(Rdi), FaultSignals[isFault.count])
        let isAnother = asm.farSkipIf(.NotEqual)
        for place in isFault
        {
            asm.bind(place)
        }

        asm.loadZero(3, R10, Mem{base: Rsp})
        asm.compareImm(2, memOperand(Mem{base: R10}), FirstBytes)
        let isCall = asm.farSkipIf(.NotEqual)
        asm.compareImm(2, memOperand(Mem{base: R10, disp: 4}), NextBytes)
        let isOtherCall = asm.farSkipIf(.NotEqual)

        // The thread must be in the program.
        let isAway = .isOpen ? .skipOtherThread(R10) : 0_u32
        asm.compareImm(3, entry, 0)
        let isOutside = asm.farSkipIf(.Equal)
        var isIdle    = 0_u32
        if .isOpen
        {
            let isOwner = asm.skip()
            asm.bindFar(isAway)
            asm.compareImm(2, memOperand(contextMem(cast(s32, #offsetof(Context.running)))), 0)
            isIdle = asm.farSkipIf(.Equal)
            asm.bind(isOwner)
        }

        // lea r10, [Unwind]
        asm.byte(0x4C)
        asm.byte(0x8D)
        asm.byte(0x15)
        asm.dword(0)
        let result = asm.size()
        asm.store(3, Mem{base: Rsp, disp: SavedRip}, R10)
        asm.ret()

        for place in [isRunning, isAnother, isCall, isOtherCall, isOutside, isIdle] where place != 0
        {
            asm.bindFar(place)
        }

        return result
    }
}
