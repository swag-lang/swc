#global internal

using Core

// A checked write of this many bytes fits in the first two blocks covered by one registry cell.
// This is [[Swag.__ValueBorrowShortLimit]] in the runtime and [[SharedBytes]] in the guard sharer.
private const ShortWriteBytes = 65_u64

private enum EntrySize: u8
{
    Unwritten,
    Small,
    Other,
}

// Retargets only the checks whose constant size proves the short entry's precondition.
// Run after loop questions and guard sharing: a question may cover many writes, not just one.
func specializeSmallWriteGuards(module: *IrModule, workers = 0_u32)
{
    var general, short = NoValue
    for ref function, i in module.functions
    {
        if function.name == "Swag.__guardWrite"
        {
            general = cast(u32, i)
        }
        else if function.name == "Swag.__guardWriteSmall"
        {
            short = cast(u32, i)
        }
    }

    if general == NoValue or short == NoValue
    {
        return
    }

    forEachGroup(module.functions.count, workersFor(module, workers), func|module, general, short|(start, end: u64)
    {
        var shortIn: Array!{u32}
        var entrySize: Array!{EntrySize}
        for i in start until end
        {
            let function = ref module.functions[i]
            var found = false
            for ref inst in function.code where inst.op == .Call and inst.a == general and (inst.detail == GuardCall or inst.detail == LoopGuardCall)
            {
                found = true
                break
            }
            if not found
            {
                continue
            }

            // An unmodified constant defined in the first block reaches every
            // later reachable block. A second write anywhere invalidates it.
            reset(ref entrySize, function.values.count, .Unwritten)
            for ref block, index in function.blocks
            {
                for at in block.first until block.first + block.count
                {
                    let inst = ref function.code[at]
                    if writesValue(inst)
                    {
                        entrySize[inst.dst] = entrySize[inst.dst] == .Unwritten and index == 0 and inst.op == .Const and inst.imm <= ShortWriteBytes ? .Small : .Other
                    }
                }
            }

            reset(ref shortIn, function.values.count, NoValue)
            for ref block, index in function.blocks
            {
                for at in block.first until block.first + block.count
                {
                    let inst = ref function.code[at]
                    if inst.op == .Call and inst.a == general and (inst.detail == GuardCall or inst.detail == LoopGuardCall) and inst.imm == 3
                    {
                        let size = function.arguments[inst.b + 1]
                        if shortIn[size] == index or index != 0 and entrySize[size] == .Small
                        {
                            inst.a = short
                        }
                    }

                    if writesValue(inst)
                    {
                        shortIn[inst.dst] = inst.op == .Const and inst.imm <= ShortWriteBytes ? cast(u32, index) : NoValue
                    }
                }
            }
        }
    })
}
