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

// Holds a value given away by its variable, which no longer has one.
struct MoveMark
{
    at:             u32         // Index of the instruction that follows the copy
    source, target: IrValue     // Addresses it is copied from and to
    sourceOffset:   u64
    targetOffset:   u64
    size:           u32        // Bytes that are abandoned
    position:       u32        // Byte offset in the source, as in [[Compiler.IrInst]]
    name:           string     // Name of the variable, or nothing
}

// Holds a variable that can point to another one.
struct ViewMark
{
    value:    IrValue
    position: u32     // Where it takes its value first
    name:     string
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
    moves:      Array!{MoveMark}       // In the order of the instructions
    views:      Array!{ViewMark}
    isAnalyzed: bool     // The function was judged, and nothing is left to report
}

impl FunctionMarks
{
    mtd clear()
    {
        .ranges.clear()
        .values.clear()
        .moves.clear()
        .views.clear()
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

        while .moves.count != 0 and .moves.back().at >= count
        {
            .moves.removeBack()
        }
    }
}
