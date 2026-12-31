#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Names a calling convention.
enum AbiKind: u8
{
    SystemV     // Linux and the other Unix systems
    Windows     // Microsoft x64
}

// Describes a calling convention.
//
// Register sets are masks over the numbers of [[Reg]]. The two general scratch registers are r10
// and r11 in both conventions, and no value ever lives in them.
struct Abi
{
    kind:          AbiKind
    intArgs:       [6] Reg     // Registers of the integer arguments
    intArgCount:   u32
    floatArgCount: u32
    shadow:        u32     // Bytes the caller reserves below its stack arguments
    callerSaved:   u32
    calleeSaved:   u32
    reserved:      u32          // Registers no value may live in
    intOrder:      [13] Reg     // Registers a value can live in, the preferred ones first
    floatOrder:    [14] Reg
    floatScratch:  Reg      // The other one is the next register
    isSplit:       bool     // A direct call may wait for its target or reach code from another compilation
}

private func maskOf(regs: [..] const Reg)->u32
{
    var mask = 0_u32
    for reg in regs
    {
        mask |= 1_u32 << reg
    }

    return mask
}

private func systemV()->Abi
{
    var abi: Abi
    abi.kind          = .SystemV
    abi.intArgs       = [Rdi, Rsi, Rdx, Rcx, R8, R9]
    abi.intArgCount   = 6
    abi.floatArgCount = 8
    abi.callerSaved   = maskOf([Rax, Rcx, Rdx, Rsi, Rdi, R8, R9]) | 0xFFFF0000
    abi.calleeSaved   = maskOf([Rbx, Rbp, R12, R13, R14, R15])
    abi.intOrder      = [Rax, Rcx, Rdx, Rsi, Rdi, R8, R9, Rbx, Rbp, R12, R13, R14, R15]
    abi.floatScratch  = FirstXmm + 14
    for i in 14
    {
        abi.floatOrder[i] = FirstXmm + cast(u8, i)
    }

    return abi
}

private func windows()->Abi
{
    var abi: Abi
    abi.kind          = .Windows
    abi.intArgs       = [Rcx, Rdx, R8, R9, NoReg, NoReg]
    abi.intArgCount   = 4
    abi.floatArgCount = 4
    abi.shadow        = 32
    abi.callerSaved   = maskOf([Rax, Rcx, Rdx, R8, R9]) | 0x003F0000
    abi.calleeSaved   = maskOf([Rbx, Rbp, Rsi, Rdi, R12, R13, R14, R15]) | 0xFFC00000
    abi.intOrder      = [Rax, Rcx, Rdx, R8, R9, Rbx, Rbp, Rsi, Rdi, R12, R13, R14, R15]
    abi.floatScratch  = FirstXmm + 4
    for i in 14
    {
        abi.floatOrder[i] = FirstXmm + cast(u8, i < 4 ? i : i + 2)
    }

    return abi
}

private const Conventions: [2] Abi = #run {
    var table: [2] Abi
    table[0] = systemV()
    table[1] = windows()
    return table
}

func abiOf(kind: AbiKind)->Abi => Conventions[cast(u8, kind)]

// Registers of [[Compiler.IrFunction.carried]]. The calls keep them in both conventions, and none is the one of a frame.
const CarriedRegs: [MaxCarried] Reg = [Rbx, R12, R13, R14, R15]

// Gives each argument of a call its place, in order.
struct ArgumentCursor
{
    carried: [MaxCarried] u8     // That of the function which is called
    count:   u32     // Number of arguments so far
    ints:    u32
    floats:  u32
    stack:   u32     // Number of arguments on the stack so far
}

impl ArgumentCursor
{
    // Starts a call to `function`, or a call to code that follows the convention only.
    mtd start(function: maybe *const IrFunction)
    {
        deref me = {}
        if function
        {
            .carried = function.carried
        }
    }

    // Returns the register of the next argument, or `NoReg` when it is stack argument `stack - 1`.
    mtd next(abi: *const Abi, type: IrType)->Reg
    {
        .count += 1
        for parameter, i in .carried where parameter == .count
        {
            return CarriedRegs[i]
        }

        // The Microsoft convention numbers both kinds together.
        let float = isFloat(type)
        let index = float ? .floats : .ints
        if float or abi.kind == .Windows
        {
            .floats += 1
        }

        if not float or abi.kind == .Windows
        {
            .ints += 1
        }

        if index < (float ? abi.floatArgCount : abi.intArgCount)
        {
            return float ? FirstXmm + cast(u8, index) : abi.intArgs[index]
        }

        .stack += 1
        return NoReg
    }
}
