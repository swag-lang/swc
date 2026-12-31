#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Functions, their blocks, and the values that a branch gives to the phis of its target.

// An OpPhi, waiting for the branches that feed it.
struct PhiInfo
{
    block: u32     // Label id of the block that holds the phi.
    slot:  u32
    words: u32
    first: u32     // First pair in the phi operand table.
    count: u32
}

// A word of the code that gets the position of a label once the function is complete.
struct Patch
{
    at:    u32
    label: u32
}

// A call whose entry position is not known yet.
struct CallPatch
{
    at:       u32
    function: u32
}

impl Decoder
{
    // Returns the index of the moves that an edge to `target` applies, or zero when no phi needs one.
    mtd edge(target: u32)->u32
        where ends any Module.moves
    {
        var entries: Array!{u32}
        for phi in .phis where phi.block == target
        {
            for pair in phi.count
            {
                if .phiOps[phi.first + pair * 2 + 1] != .curLabel
                {
                    continue
                }

                let source = .phiOps[phi.first + pair * 2]
                entries.add(phi.slot)
                entries.add(.slotOf(source))
                entries.add(phi.words)
            }
        }

        if entries.count == 0
        {
            return 0
        }

        let count   = entries.count / 3
        var overlap = false
        for i in count
        {
            for j in count where i != j
            {
                let dst = entries[i * 3]
                let dw  = entries[i * 3 + 2]
                let src = entries[j * 3 + 1]
                let sw  = entries[j * 3 + 2]
                if dst < src + sw and src < dst + dw
                {
                    overlap = true
                }
            }
        }

        let index = cast(u32, .mod.moves.count)
        .mod.moves.add(cast(u32, count))
        .mod.moves.add(overlap ? 1 : 0)
        if overlap
        {
            var words = 0_u32
            for i in count
            {
                words += entries[i * 3 + 2]
            }

            .mod.scratchWords = Math.max(.mod.scratchWords, words)
        }

        for value in entries
        {
            .mod.moves.add(value)
        }

        return index
    }

    // Emits the position of a label, and the moves of the edge to it.
    mtd emitTarget(label: u32)
        where ends .patches
        where ends any Module.code
        where ends any Module.moves
    {
        .patches.add({cast(u32, .mod.code.count), label})
        .emit(0)
        .emit(.edge(label))
    }

    // Starts the block at `at`.
    mtd enterBlock(at: u32)
        where ends .mergeStack
        where ends any Module.code
        where ends any Module.loops
        where ends any Module.sites
    {
        let label = .word(at, 1)
        .ids[label].index = cast(u32, .mod.code.count)
        .curLabel         = label
        .curLine          = 0     // A line covers the rest of its block.
        while .mergeStack.count > 0 and .mergeStack.back() == label
        {
            .mergeStack.removeBack()
        }

        if .mod.tangled
        {
            .enterLoopBlock(at)
        }
    }

    // Emits `OpSwitch`.
    mtd emitSwitch(at, len: u32)
        where ends .patches
        where ends any Module.code
        where ends any Module.moves
        where ends any Module.sites
    {
        let cases = (len - 3) / 2
        .emitIns(.Switch, [.operand(at, 1), cases])
        .emitTarget(.word(at, 2))
        for i in cases
        {
            .emit(.registerWord(.ids[.word(at, 1)].type, .word(at, 3 + i * 2)))
            .emitTarget(.word(at, 4 + i * 2))
        }

        .emitMerge()
    }

    // Emits `OpFunctionCall`.
    mtd emitCall(at, len: u32)
        where ends .callPatches
        where ends any Module.code
        where ends any Module.sites
    {
        let callee = .ids[.word(at, 3)].index
        let info   = ref .mod.functions[callee]
        let res    = .word(at, 2)
        .op(.Call)
        .callPatches.add({cast(u32, .mod.code.count), callee})
        .emit(0)
        .emit(.typeOf(info.returnType).kind == .Void ? NoValue : .slotOf(res))
        .emit(len - 4)
        for i in len - 4
        {
            .emit(info.params[i])
            .emit(.operand(at, 4 + i))
            .emit(info.paramWords[i])
        }
    }

    // Emits `OpKill` or `OpTerminateInvocation`. The lane goes on as a helper to the end of the
    // construct around it, where the derivatives of the others still find it.
    mtd emitKill()
        where ends .patches
        where ends any Module.code
        where ends any Module.moves
        where ends any Module.sites
    {
        .usesDiscard = true
        if .mergeStack.count == 0
        {
            .op(.Terminate)
            return
        }

        .op(.Demote)
        .op(.Br)
        .emitTarget(.mergeStack.back())
    }
}
