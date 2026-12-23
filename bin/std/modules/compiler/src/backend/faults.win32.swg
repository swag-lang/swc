#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Faults

using Core

#[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
{
    private func AddVectoredExceptionHandler(isFirst: u32, handler: *const void)->maybe *void
    private func RemoveVectoredExceptionHandler(handle: *void)->u32
}

// Places of some registers in the state of a thread, in words.
private const RegisterRax = 15
private const RegisterRcx = 16
private const RegisterRdx = 17
private const RegisterRsp = 19
private const RegisterR8  = 23
private const RegisterRip = 31

private var g_Handle: maybe *void

func install()
{
    g_Handle = AddVectoredExceptionHandler(1, cast(*const void, ref onFault))
}

func uninstall()
{
    if let handle = g_Handle
    {
        discard RemoveVectoredExceptionHandler(handle)
        g_Handle = null
    }
}

// Sends the thread to the routine that stops its program. The parts are the addresses of the description of the
// exception, and of the state of the thread. Everything else is left to the next handler.
#[Swag.CallingConvention(.C), Swag.Safety(.All, false)]
private func onFault(parts: [*] const u64)->s32
{
    const ContinueExecution = -1_s32
    const ContinueSearch    = 0_s32
    const AccessViolation   = 0xC000_0005_u32
    const InPageError       = 0xC000_0006_u32
    const DivideByZero      = 0xC000_0094_u32
    const DivideOverflow    = 0xC000_0095_u32
    const AddressAt         = 5     // Second detail of the first two exceptions, in words

    let info      = cast([*] const u64, parts[0])
    let registers = cast([*] u64, parts[1])
    let code      = cast #wrap(u32, info[0])
    let isDivide  = code == DivideByZero or code == DivideOverflow
    if not isDivide and code != AccessViolation and code != InPageError
    {
        return ContinueSearch
    }

    let next = resumptionOf(isDivide ? .Divide : .Address, registers[RegisterRip], isDivide ? 0_u64 : info[AddressAt], registers[RegisterRsp])
    if next.routine == 0
    {
        return ContinueSearch
    }

    registers[RegisterRcx] = next.code
    registers[RegisterRdx] = next.position
    registers[RegisterR8]  = next.site
    registers[RegisterRax] = next.site
    registers[RegisterRip] = next.routine
    return ContinueExecution
}
