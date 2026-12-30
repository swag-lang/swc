#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Kind of an operation whose result a shader may not rely on.
public enum FaultKind
{
    Index          // An index outside its array, vector or matrix, or an access outside its buffer or off its alignment.
    Division       // An integer division by zero or one that overflows, or the remainder of a division by zero.
    Shift          // A shift by the width of the value or more, or a bit field that leaves it.
    Domain         // A math function whose arguments are outside its domain.
    Derivative     // A derivative, or an implicit level of detail, that some lanes of the quad do not reach.
    Unset          // A branch, an address, a write or an output that depends on a variable never set.
    RayQuery       // A ray query used before its initialization, without the intersection it is asked for, or with a ray that is not valid.
    Workgroup      // A task or mesh instruction that some invocations of the workgroup do not reach, or that declares more than the shader may emit.
}

// An undefined operation that a checked [[Gpu.SoftGpu.Spirv.Module]] executed.
//
// The interpreter gives the operation a repeatable result and goes on. A GPU may give another
// result, or a different one each time.
//
// A module keeps one fault for each instruction and kind, with the first invocation that met it.
public struct Fault
{
    public
    {
        kind:       FaultKind     // What the shader did.
        stage:      Stage         // Stage of the entry point that ran.
        operation:  String        // Name of the SPIR-V or GLSL.std.450 instruction.
        detail:     String        // The operands that make it undefined.
        file:       String        // Source file named by the debug information, empty without any.
        line:       u32           // Line in the source file, zero when the module does not give it.
        source:     String        // Text of that line, empty when the module does not hold its source.
        invocation: [3] u32       // Global invocation of a compute, task or mesh shader, vertex and instance of a vertex shader, or pixel of a fragment shader.
        count:      u64           // Number of times the instruction did it.
    }

    site: u32
}

public impl Fault
{
    // Returns the fault on one line: where, which instruction, why, and for which invocation.
    mtd const message()->String
    {
        var text: #returntype
        if .line
        {
            text += Format.toString("%:%: ", .file.isEmpty() ? "line" : .file.toString(), .line)
        }

        text += Format.toString("%: % (", .operation, .detail)
        switch .stage
        {
        case .Vertex:   text += Format.toString("vertex %, instance %", .invocation[0], .invocation[1])
        case .Fragment: text += Format.toString("pixel %, %", .invocation[0], .invocation[1])
        case .Compute, .Task, .Mesh: text += Format.toString("invocation %, %, %", .invocation[0], .invocation[1], .invocation[2])
        }

        if .count > 1
        {
            text += Format.toString(", % times", .count)
        }

        text += ")"
        if not .source.isEmpty()
        {
            text += Format.toString(": %", .source)
        }

        return text
    }
}

// The SPIR-V instruction that a check of a decoded program stands for.
struct Site
{
    opcode: u32
    glslOp: u32     // Instruction of the GLSL.std.450 set when `opcode` is `OpExtInst`.
    line:   u32     // Source line, zero when unknown.
    file:   u32 = NoValue     // Source file in `Module.files`.
}

impl Site
{
    // Returns the name of the instruction.
    mtd const name()->String
    {
        if .opcode == cast(u32, SpvOp.ExtInst)
        {
            return glslOpName(.glslOp)
        }

        return Format.toString("Op%", spvOpName(.opcode))
    }
}

impl Module
{
    // Returns the text of line `line` of the source that the module holds, without its indentation.
    mtd const sourceLine(line: u32)->string
    {
        let text  = .source.toString()
        var start = 0_u64
        for _ in line - 1
        {
            while start < text.count and text[start] != '\n'
            {
                start += 1
            }

            start += 1
        }

        if start >= text.count
        {
            return ""
        }

        var end = start
        while end < text.count and text[end] != '\n'
        {
            end += 1
        }

        return Latin1.trim(text[start until end])
    }
}

// Builds the owned description of a fault before the interpreter adds it to its log.
func makeFault(mod: *const Module, lane: *const Lane, stage: Stage, kind: FaultKind, detail: string, values: ...)->Fault
{
    let site = ref mod.sites[lane.site]
    var fault: #returntype
    fault.kind       = kind
    fault.stage      = stage
    fault.operation  = site.name()
    if values.count != 0
    {
        fault.detail = Format.toString(detail, values)
    }
    else
    {
        fault.detail = detail
    }

    fault.line       = site.line
    fault.invocation = lane.invocation
    fault.count      = 1
    fault.site       = lane.site
    if site.file != NoValue
    {
        fault.file = mod.files[site.file]
    }

    if site.line and site.file == mod.sourceFile
    {
        fault.source = mod.sourceLine(site.line)
    }

    return fault
}
