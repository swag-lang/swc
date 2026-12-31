#global #[Swag.StrictSafety]
#global internal

using Core

// Reads a counter before it grows instead of undoing the step.
//
// ```text
// size += 1                               old  = size
// if p[size - 1] != ']' { ... }           size += 1
//                                         if p[old] != ']' { ... }
// ```
//
// An index that is extended to 64 bits is extended there too, which leaves nothing of the subtraction.
struct StepReader {}

private const MaxDistance = 16_u32     // Between the step and what undoes it

impl StepReader
{
    // Changes `function`, and tells whether it did. The blocks stay the same.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        var hasChanged = false
        for block in function.blocks
        {
            let end = block.first + block.count
            var at  = block.first
            while at + 1 < end
            {
                let step = function.code[at]
                if step.op == .Add and
                   step.dst == step.a and
                   isInteger(step.type) and
                   isAddedTo(function, step.dst, at + 1, Math.min(end, at + MaxDistance))
                {
                    let count = undoStep(function, graph.describeValues(function), at, Math.min(end, at + MaxDistance))
                    if count != 0
                    {
                        // The definitions tell where each instruction was.
                        hasChanged = true
                        graph.forgetValues()
                        graph.build(function)
                        at += count
                    }
                }

                at += 1
            }
        }

        return hasChanged
    }
}

// Tells whether an instruction from `first` until `end` adds something to `value`.
private func isAddedTo(function: *const IrFunction, value, first, end: u32)->bool
{
    for ref inst in function.code.toSlice()[first until end] where inst.op == .Add and inst.a == value
    {
        return true
    }

    return false
}

// Moves before the step at `at` what undoes it until `end`, and returns the number of instructions that moved.
private func undoStep(function: *IrFunction, definitions: *const Definitions, at, end: u32)->u32
{
    let step = function.code[at]
    if not definitions.isConstant[step.b]
    {
        return 0
    }

    let undo = (0 - #wrap function.code[definitions.at[step.b]].imm) & maskOf(step.type)
    for i in at + 1 until end
    {
        let inst = function.code[i]
        if writesValue(ref inst) and inst.dst == step.dst
        {
            return 0
        }

        if inst.op != .Add or
           inst.a != step.dst or
           inst.type != step.type or
           definitions.isVariable[inst.dst] or
           not definitions.isConstant[inst.b] or
           (function.code[definitions.at[inst.b]].imm & maskOf(step.type)) != undo
        {
            continue
        }

        var moved = 1_u32
        moveBefore(function, i, at, IrInst{op: .Copy, type: inst.type, dst: inst.dst, a: step.dst, b: NoValue, position: inst.position})
        for k in i + 1 until end
        {
            let reader = function.code[k]
            if (reader.op == .ExtendS or reader.op == .ExtendU) and
               reader.a == inst.dst and
               not definitions.isVariable[reader.dst]
            {
                var early = reader
                early.a = step.dst
                moveBefore(function, k, at, early)
                moved += 1
            }
        }

        return moved
    }

    return 0
}

// Puts `inst` at `place`, and closes the gap of the one that was at `from`, further.
private func moveBefore(function: *IrFunction, from, place: u32, inst: IrInst)
{
    var i = from
    while i > place
    {
        function.code[i] = function.code[i - 1]
        i -= 1
    }

    function.code[place] = inst
}
