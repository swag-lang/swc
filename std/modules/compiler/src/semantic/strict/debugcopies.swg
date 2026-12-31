#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Takes the stores that only a debugger reads out of the code of a program while it is checked: what is strict does not depend on
// `--debug`. Each one keeps its place, so that the marks still show the same instructions.
struct DebugCopies
{
    private stores: Array!{DebugCopy}
}

private struct DebugCopy
{
    function: u32
    at:       u32
    inst:     IrInst
}

impl DebugCopies
{
    mtd hide(program: *Program)
    {
        var isCopy: Array!{bool}
        for ref code, function in program.module.functions where not code.shown.isEmpty()
        {
            isCopy.clear()
            isCopy.resize(code.values.count)
            for ref inst in code.code where inst.op == .SlotAddress and code.slots[inst.a].isCopy
            {
                isCopy[inst.dst] = true
            }

            for i in code.code.count where code.code[i].op == .Store and isCopy[code.code[i].a]
            {
                .stores.add({cast(u32, function), cast(u32, i), code.code[i]})
                code.code[i] = IrInst{op: .Nop, dst: NoValue}
            }
        }
    }

    mtd restore(program: *Program)
    {
        for ref store in .stores
        {
            program.module.functions[store.function].code[store.at] = store.inst
        }

        .stores.clear()
    }
}
