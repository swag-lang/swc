#global internal

using Core

// Stops the program that runs, and not the process, when its code uses memory that it does not own.
//
// The system reports such a mistake to one function of the process, which sends the thread to the routine that
// leaves the program. It knows one program at a time. What does not come from it goes to the function that the
// process had before.
struct FaultGuard
{
    context: u64     // Address of the [[X64.Context]] of the program, or zero
    start:   u64     // Range of its code
    end:     u64
    unwind:  u64     // Routine that goes back to the host
}

private var g_Guard:  FaultGuard
private var g_IsBusy: Swag.AtomicValue!{u32}

// Highest part of the stack to search for the place of the program that called a function outside of it.
private const SearchSize = 8 * 1024 * 1024_u64

impl FaultGuard
{
    // Watches a program, and returns whether it can.
    func enter(guard: FaultGuard)->bool
    {
        if g_IsBusy.exchange(1) != 0
        {
            return false
        }

        g_Guard = guard
        if not listen()
        {
            g_Guard = {}
            g_IsBusy.store(0)
            return false
        }

        return true
    }

    // Watches the code of the program up to `end`.
    func extend(end: u64)
    {
        g_Guard.end = end
    }

    // Stops watching the program that [[enter]] accepted.
    func leave()
    {
        ignore()
        g_Guard = {}
        g_IsBusy.store(0)
    }

    // Returns where the thread must continue after a mistake at `instruction`, or zero when the program did not make it.
    #[Swag.Safety(.All, false)]
    private func resume(instruction, stack: u64)->u64
    {
        let guard = ref g_Guard
        if guard.context == 0
        {
            return 0
        }

        let context = cast(*X64.Context, guard.context)
        var place   = instruction
        if place < guard.start or place >= guard.end
        {
            place = guard.findCaller(context, stack)
            if place == 0
            {
                return 0
            }
        }

        if context.pending == 0
        {
            context.fault   = cast(u32, place - guard.start)
            context.pending = X64.FaultStop
        }

        return guard.unwind
    }

    // Returns the last byte of the call of the program that led to a function outside of it, or zero.
    #[Swag.Safety(.All, false)]
    private mtd const findCaller(context: *const X64.Context, stack: u64)->u64
    {
        var top = context.entry >= stack ? context.entry : Swag.U64.Max
        for i in X64.ThreadEntries
        {
            let other = context.threads[i]
            if other >= stack and other < top
            {
                top = other
            }
        }

        if top - stack > SearchSize or stack & 7 != 0
        {
            return 0
        }

        var at = stack
        while at < top
        {
            let value = deref cast(*const u64, at)
            if value >= .start + 8 and value < .end and isAfterCall(cast([*] const u8, value - 8))
            {
                return value - 1
            }

            at += 8
        }

        return 0
    }
}

// Returns whether an instruction that calls a function ends after eight bytes.
#[Swag.Safety(.All, false)]
private func isAfterCall(bytes: [*] const u8)->bool
{
    if bytes[3] == 0xE8
    {
        return true
    }

    // The forms through a register or the memory take two to seven bytes.
    for i in 1 to 6 where i != 3
    {
        if bytes[i] == 0xFF and (bytes[i + 1] >> 3) & 7 == 2
        {
            return true
        }
    }

    return false
}

#static if #os == Swag.TargetOs.Windows
{
    #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
    {
        private func AddVectoredExceptionHandler(isFirst: u32, handler: *const void)->maybe *void
        private func RemoveVectoredExceptionHandler(handle: *void)->u32
    }

    private var g_Handle: maybe *void

    private func listen()->bool
    {
        g_Handle = AddVectoredExceptionHandler(1, cast(*const void, ref receive))
        return g_Handle != null
    }

    private func ignore()
    {
        if let handle = g_Handle
        {
            discard RemoveVectoredExceptionHandler(handle)
            g_Handle = null
        }
    }

    // Receives the addresses of the description of the exception and of the registers.
    #[Swag.CallingConvention(.C), Swag.Safety(.All, false)]
    private func receive(exception: [*] const u64)->s32
    {
        const ContinueExecution = -1_s32
        const ContinueSearch    = 0_s32
        const AccessViolation   = 0xC000_0005_u32
        const InPageError       = 0xC000_0006_u32
        const StackAt           = 0x98_u64
        const InstructionAt     = 0xF8_u64
        let code = deref cast(*const u32, exception[0])
        if code != AccessViolation and code != InPageError
        {
            return ContinueSearch
        }

        let registers = exception[1]
        let place     = cast(*u64, registers + InstructionAt)
        let target    = FaultGuard.resume(deref place, deref cast(*const u64, registers + StackAt))
        if target == 0
        {
            return ContinueSearch
        }

        deref place = target
        return ContinueExecution
    }
}
else
{
    // The layout of glibc on x86-64.
    private struct SignalAction
    {
        handler:  u64
        mask:     [16] u64
        flags:    u32
        restorer: u64
    }

    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func sigaction(signal: s32, action: maybe *const SignalAction, previous: maybe *SignalAction)->s32
    }

    private const Signals = [11_s32, 7]     // SIGSEGV and SIGBUS

    private var g_Previous: [2] SignalAction

    private func listen()->bool
    {
        const HasInfo = 4_u32
        const OnStack = 0x0800_0000_u32
        var action: SignalAction
        action.handler = cast(u64, cast(*const void, ref receive))
        action.flags   = HasInfo | OnStack
        if sigaction(Signals[0], ref action, ref g_Previous[0]) != 0
        {
            return false
        }

        if sigaction(Signals[1], ref action, ref g_Previous[1]) != 0
        {
            discard sigaction(Signals[0], ref g_Previous[0], null)
            return false
        }

        return true
    }

    private func ignore()
    {
        for signal, i in Signals
        {
            discard sigaction(signal, ref g_Previous[i], null)
        }
    }

    // Receives a signal with its description and the registers of the thread.
    #[Swag.CallingConvention(.C), Swag.Safety(.All, false)]
    private func receive(signal: s32, info, registers: u64)
    {
        const CodeAt        = 8_u64
        const StackAt       = 160_u64
        const InstructionAt = 168_u64

        // Another process can send the signal, with a code that is not positive.
        let place  = cast(*u64, registers + InstructionAt)
        let target = deref cast(*const s32, info + CodeAt) > 0 ? FaultGuard.resume(deref place, deref cast(*const u64, registers + StackAt)) : 0
        if target != 0
        {
            deref place = target
            return
        }

        // The instruction runs again, and the function that the process had receives the signal.
        let index = signal == Signals[0] ? 0 : 1
        discard sigaction(signal, ref g_Previous[index], null)
    }
}
