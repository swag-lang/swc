#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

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

// Returns the machine code of a program, which lasts as long as the program does.
func machineCodeOf(program: *const JitProgram)->[..] const u8 => Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())

// Returns where the machine code of a program first has the four bytes of `mark`, or `Swag.U64.Max`.
func findMark(program: *const JitProgram, mark: u32)->u64
{
    let code = machineCodeOf(program)
    for i in code.count - 3
    {
        var found: u32
        Memory.copy(ref found, ref code[i], 4)
        if found == mark
        {
            return i
        }
    }

    return Swag.U64.Max
}

func holdsMark(program: *const JitProgram, mark: u32)->bool => findMark(program, mark) != Swag.U64.Max

func placeOfMark(program: *const JitProgram, mark: u32)->u64
{
    let result = findMark(program, mark)
    Swag.require(result != Swag.U64.Max, "mark not found")
    return result
}
