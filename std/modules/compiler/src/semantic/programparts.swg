#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

// Holds the parts of the compiler that a program for a processor needs and a shader does not.
//
// An application that compiles the texts of its shaders names [[DeviceParts]], so that its executable does not hold the
// code of the others.
struct ProgramParts
{
    report:    maybe func(*Program, u32)     // [[reportMistakes]]
    runNative: maybe func(*Body, Operand, NodeId, *Image, *Interpreter, *CompilerMemory, *ImageExtent)->Operand
    runtime:   func()->[..] const string     // Sources of the runtime, in the order of their names
}

const WholeParts = ProgramParts{report: ref reportMistakes, runNative: ref runNative, runtime: ref plainRuntime}

// The text of a shader needs nothing of the runtime unless it is wrong: the sources are compressed.
const DeviceParts = ProgramParts{report: null, runNative: null, runtime: ref packedRuntime}

// Reports the mistakes that only the whole program shows: those that its values prove, then its views.
private func reportMistakes(program: *Program, workers: u32)
{
    reportValues(program, workers)
    reportViews(program, workers)
}
