#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Faults

using Core

// What the C library expects for one signal.
private struct SignalAction
{
    handler:  maybe *const void
    mask:     [16] u64
    flags:    s32
    padding:  u32
    restorer: maybe *const void
}

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    private func pause()->s32
    private func sigaction(signal: s32, action: maybe *const SignalAction, previous: maybe *SignalAction)->s32
    private func raise(signal: s32)->s32
}

// Start of what the system tells about a signal.
private struct SignalInfo
{
    signal, error, code, padding: s32
    address: u64
}

// Start of the state of the thread, up to its registers.
private struct SignalContext
{
    flags, link, stack, stackFlags, stackSize: u64
    registers: [23] u64
}

// Places of some registers in it.
private const RegisterRdi = 8
private const RegisterRsi = 9
private const RegisterRdx = 12
private const RegisterRax = 13
private const RegisterRsp = 15
private const RegisterRip = 16

private const Signals: [3] s32 = [11, 7, 8]     // SIGSEGV, SIGBUS and SIGFPE
private const DivideSignal     = 8_s32
private const HasInfo          = 4_s32     // SA_SIGINFO
private const UsesOtherStack   = 0x0800_0000_s32     // SA_ONSTACK

private var g_Previous: [3] SignalAction

#[Swag.CallingConvention(.C)]
private alias SignalHandler = func(s32)
#[Swag.CallingConvention(.C)]
private alias InfoHandler   = func(s32, *const SignalInfo, *SignalContext)

func install()
{
    for signal, i in Signals
    {
        discard sigaction(signal, null, ref g_Previous[i])
        var action: SignalAction
        action.handler = cast(*const void, ref onFault)
        action.flags   = HasInfo | UsesOtherStack
        discard sigaction(signal, ref action, null)
    }
}

func uninstall()
{
    for signal, i in Signals
    {
        // A program can have changed the handler since.
        var current: SignalAction
        discard sigaction(signal, null, ref current)
        if current.handler == cast(*const void, ref onFault)
        {
            discard sigaction(signal, ref g_Previous[i], null)
        }
    }
}

// Takes back every signal that a program handles between two addresses, where nothing can run any more.
func takeSignals(first, end: u64)
{
    const LastSignal = 64_s32
    for signal in 1 to LastSignal
    {
        var current: SignalAction
        if sigaction(signal, null, ref current) != 0
        {
            continue
        }

        let handler = cast(u64, current.handler)
        if handler < first or handler >= end
        {
            continue
        }

        var action: SignalAction
        if Slice.contains(Signals, signal)
        {
            action.handler = cast(*const void, ref onFault)
            action.flags   = HasInfo | UsesOtherStack
        }

        discard sigaction(signal, ref action, null)
    }
}

// Sends the thread to the routine that stops its program. The kernel ends the signal first, so that the
// program can report the stop, and catch it, as any other.
#[Swag.CallingConvention(.C)]
private func onFault(signal: s32, info: *const SignalInfo, context: *SignalContext)
{
    // A signal that another process sends has no positive code.
    if info.code > 0
    {
        while isAbandoned(context.registers[RegisterRip])
        {
            discard pause()
        }

        let next = resumptionOf(signal == DivideSignal ? .Divide : .Address, context.registers[RegisterRip], info.address, context.registers[RegisterRsp])
        if next.routine != 0
        {
            context.registers[RegisterRdi] = next.code
            context.registers[RegisterRsi] = next.position
            context.registers[RegisterRdx] = next.site
            context.registers[RegisterRax] = next.site
            context.registers[RegisterRip] = next.routine
            return
        }
    }

    for known, i in Signals where known == signal
    {
        let previous = ref g_Previous[i]
        let handler  = cast(u64, previous.handler)
        if handler == 1 and info.code <= 0
        {
            return
        }

        if handler > 1
        {
            if previous.flags & HasInfo
            {
                cast(InfoHandler, unwrap previous.handler)(signal, info, context)
            }
            else
            {
                cast(SignalHandler, unwrap previous.handler)(signal)
            }

            return
        }

        // The instruction runs again, and ends the process this time. A signal that was sent is sent again.
        var none: SignalAction
        discard sigaction(signal, ref none, null)
        if info.code <= 0
        {
            discard raise(signal)
        }
    }
}
