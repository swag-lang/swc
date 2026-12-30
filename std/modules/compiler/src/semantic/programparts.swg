#global internal
#global namespace Semantic

using Core

// Holds the parts of the compiler that a program for a processor needs and a shader does not.
//
// An application that compiles the texts of its shaders names none of them, so that its executable does not hold their
// code.
struct ProgramParts
{
    report:    func(*Program, u32)     // [[reportMistakes]]
    runNative: func(*Body, Operand, NodeId, *Image, *Interpreter, *CompilerMemory, *ImageExtent)->Operand
}

const WholeParts = ProgramParts{report: ref reportMistakes, runNative: ref runNative}

// Reports the mistakes that only the whole program shows: those that its values prove, then its views.
private func reportMistakes(program: *Program, workers: u32)
{
    reportValues(program, workers)
    reportViews(program, workers)
}
