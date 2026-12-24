#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

// Compiles a module for both calling conventions, and calls it with the matching one.
//
// The registers left to the values also vary, down to none, so that every instruction is written
// with its operands in registers and in memory.
struct JitVariant
{
    program: JitProgram
    abi:     X64.AbiKind
}

const VariantCount = 6_u32

#[Swag.CallingConvention(.C)]
{
    alias NativeInt4   = func(u64, u64, u64, u64)->u64
    alias NativeFloat4 = func(f64, f64, f64, f64)->u64
    alias NativeFloat  = func(f64, f64, f64, f64)->f64
}

#[Swag.CallingConvention(.WindowsX64)]
{
    alias WindowsInt4   = func(u64, u64, u64, u64)->u64
    alias WindowsFloat4 = func(f64, f64, f64, f64)->u64
    alias WindowsFloat  = func(f64, f64, f64, f64)->f64
}

func compileVariant(module: *const IrModule, index: u32)->JitVariant
{
    // On Windows, the C convention is the Microsoft one, and the other cannot be called.
    let isWindows         = #os == Swag.TargetOs.Windows or (index & 1) == 1
    let kind: X64.AbiKind = isWindows ? .Windows : .SystemV
    var abi               = X64.abiOf(kind)
    switch index / 2
    {
    case 1:
        abi.reserved = 0xFFFE_FFE6     // rax, rbx, rdi and xmm0 are left

    case 2:
        abi.reserved = 0xFFFF_FFFF
    }

    return JitVariant{expect JitProgram.compileFor(module, {}, abi), kind}
}

impl JitVariant
{
    mtd const call(index: u32, a, b, c, d: u64)->u64
    {
        let address = .program.address(index)
        return .abi == .Windows ? cast(WindowsInt4, address)(a, b, c, d) : cast(NativeInt4, address)(a, b, c, d)
    }

    // Calls a function whose parameters are floats, given by their bits.
    mtd const callFloat(index: u32, a, b, c, d: u64)->u64
    {
        let address = .program.address(index)
        let x       = cast #bit(f64, a)
        let y       = cast #bit(f64, b)
        let z       = cast #bit(f64, c)
        let w       = cast #bit(f64, d)
        return .abi == .Windows ? cast(WindowsFloat4, address)(x, y, z, w) : cast(NativeFloat4, address)(x, y, z, w)
    }
}
