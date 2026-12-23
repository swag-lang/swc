#global internal

using Core

// Keeps the first code of the small functions that take part in a call cycle.
//
// Several threads can improve the functions of a cycle at the same time, so none may read another one.
// Those that are worth a copy in their callers are read here instead, as they were at the start.
struct CycleCopies
{
    private
    {
        indices:   Array!{u32}     // Copy of each function, or `NoValue`
        functions: Array!{IrFunction}
    }
}

impl CycleCopies
{
    private const MaxAskedSize = 64_u64     // Instructions of a function that asks to be copied
    private const MaxSize      = 24_u64     // Instructions of the other ones

    // Copies the functions of `module` that `calls`, its direct calls, tells to be in a cycle.
    mtd start(module: *const IrModule, calls: *const CallOrder)
    {
        .indices.clear()
        .functions.clear()
        .indices.resize(module.functions.count)
        .indices.fill(NoValue)
        for ref function, i in module.functions where calls.isRecursive[i] and not calls.callsItself[i]
        {
            if function.isKept or function.code.count > (function.isInlined ? MaxAskedSize : MaxSize)
            {
                continue
            }

            .indices[i] = cast(u32, .functions.count)
            .functions.add(function)
            separateLists(.functions.backPtr())
        }
    }

    // Returns the first code of `function`, or null when it has no copy.
    mtd copyOf(function: u32)->maybe *IrFunction
    {
        let index = .indices[function]
        return index == NoValue ? null : ref .functions[index]
    }
}

// Gives each instruction its own list of arguments.
private func separateLists(function: *IrFunction)
{
    var arguments: Array!{IrValue}
    for ref inst in function.code where traitsOf(inst.op) & .ReadsList
    {
        let first = cast(u32, arguments.count)
        arguments.add(rangeOf(ref function.arguments, inst.b, inst.imm))
        inst.b = first
    }

    function.arguments = #move arguments
}
