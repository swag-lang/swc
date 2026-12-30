#global #[Swag.StrictSafety]
#global public

// Names the machine that code is made for.
//
// Everything before a backend asks a [[Compiler.CodeTarget]] what the machine can do, and never which one it is.
enum CodeArch: u8
{
    X86_64     // Processors of 64 bits, in `backend/x64`
    SpirV      // Devices of Vulkan, in `backend/spirv`
}

// Tells what the code for a machine is made of.
struct CodeTarget
{
    // Its value of `Swag.TargetArch`, which `#arch` gives.
    public name: string = ""

    // A device starts the functions with a shader stage attribute, and nothing else: there is no process, no `#main`, no
    // stack that an address can leave, and no function that is not known when the code is made.
    public isDevice: bool

    // A `#simd` of up to four lanes of 32 bits is a value of a type such as [[Compiler.IrType.F32x3]], and the
    // functions on numbers are operations. Without it, vectors are ranges of bytes.
    public hasLanes: bool
}

private const Targets = [CodeTarget{name: "X86_64"}, CodeTarget{name: "SpirV", isDevice: true, hasLanes: true}]

// Returns what the code for `arch` is made of.
func targetFor(arch: CodeArch)->CodeTarget => Targets[cast(u8, arch)]
