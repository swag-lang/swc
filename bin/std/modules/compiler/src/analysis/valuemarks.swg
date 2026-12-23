#global internal

using Core

// Names an operation whose operands the analysis judges before any check of the program.
enum ValueMarkKind: u8
{
    Quotient        // `a` over `b`, signed: the minimum value over -1 has no result
    NotNegative     // `a` is the argument of a function that accepts no negative number
    Unit            // `a` is the argument of a function that accepts a number from -1 to 1
}

// Holds an operation of the source, for what the instructions do not tell.
struct ValueMark
{
    at:       u32     // Index of the instruction that follows it
    kind:     ValueMarkKind
    type:     IrType     // Type of the operands
    a:        IrValue
    b:        IrValue
    position: u32        // Byte offset in the source, as in [[Compiler.IrInst]]
    name:     string     // Name of the function in the source
}

// Holds the static checks asked for from an instruction on.
struct CheckRange
{
    at:     u32     // Index of the first instruction
    checks: Semantic.SafetyChecks
}

// Holds what the source states about the code of one function, and that the IR does not hold.
//
// The code generator writes it beside the instructions, and the analysis is its only reader.
struct FunctionMarks
{
    ranges:     Array!{CheckRange}     // In the order of the instructions; everything is checked before the first one
    values:     Array!{ValueMark}      // In the order of the instructions
    isAnalyzed: bool     // The function was judged, and nothing is left to report
}

impl FunctionMarks
{
    mtd clear()
    {
        .ranges.clear()
        .values.clear()
        .isAnalyzed = false
    }

    // Forgets what follows `count` instructions.
    mtd rewind(count: u64)
    {
        while .ranges.count != 0 and .ranges.back().at >= count
        {
            .ranges.removeBack()
        }

        while .values.count != 0 and .values.back().at >= count
        {
            .values.removeBack()
        }
    }
}
