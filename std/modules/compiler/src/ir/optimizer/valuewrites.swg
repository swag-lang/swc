#global #[Swag.StrictSafety]
#global internal

using Core

// Counts the instructions that write each value, and finds the last of them.
//
// Unlike [[Compiler.Definitions]], it needs no [[Compiler.FlowGraph]], and says nothing of the order of a write and of a read.
struct ValueWrites
{
    counts: Array!{u32}     // Instructions that write each value, a parameter having one
    last:   Array!{u32}     // Index of the last one, `NoValue` for a parameter
}

impl ValueWrites
{
    // Forgets everything, before the first instruction of `function` is added.
    mtd start(function: *const IrFunction)
        where ends .counts
        where ends .last
    {
        reset(ref .counts, function.values.count, 0_u32)
        reset(ref .last, function.values.count, NoValue)
        for i in function.paramCount
        {
            .counts[i] = 1
        }
    }

    // Takes note that the instruction at `at` writes `value`.
    #[Swag.Inline]
    mtd add(value, at: u32)
    {
        .counts[value] += 1
        .last[value]   = at
    }

    // Reads all of `code`, which is that of `function`.
    mtd find(function: *const IrFunction, code: [..] const IrInst)
        where ends .counts
        where ends .last
    {
        .start(function)
        for ref inst, i in code where writesValue(inst)
        {
            .add(inst.dst, cast(u32, i))
        }
    }

    // Returns the place in the code of the only instruction that writes `value`, or `NoValue`.
    #[Swag.Inline]
    mtd const homeOf(value: u32)->u32 => .counts[value] == 1 ? .last[value] : NoValue

    // Tells whether the only instruction that writes `value` is a constant.
    #[Swag.Inline]
    mtd const isConstant(code: [..] const IrInst, value: u32)->bool
    {
        let at = .homeOf(value)
        return at != NoValue and code[at].op == .Const
    }
}

// Counts the instructions that read each value of `function`.
func countReads(function: *IrFunction, reads: *Array!{u32})
    where ends reads
{
    reset(reads, function.values.count, 0)
    for ref inst in function.code
    {
        visitReads(function, inst)
        {
            reads[deref operand] += 1
        }
    }
}

// Counts the instructions that write each value of `function`, a parameter having one.
func countWrites(function: *const IrFunction, writes: *Array!{u32})
    where ends writes
{
    reset(writes, function.values.count, 0_u32)
    for i in function.paramCount
    {
        writes[i] = 1
    }

    for ref inst in function.code where writesValue(inst)
    {
        writes[inst.dst] += 1
    }
}

// Does what [[Compiler.countReads]] and [[Compiler.countWrites]] do.
func countUses(function: *IrFunction, reads, writes: *Array!{u32})
    where ends reads
    where ends writes
{
    reset(reads, function.values.count, 0_u32)
    reset(writes, function.values.count, 0_u32)
    for i in function.paramCount
    {
        writes[i] = 1
    }

    for ref inst in function.code
    {
        visitReads(function, inst)
        {
            reads[deref operand] += 1
        }

        if writesValue(inst)
        {
            writes[inst.dst] += 1
        }
    }
}
