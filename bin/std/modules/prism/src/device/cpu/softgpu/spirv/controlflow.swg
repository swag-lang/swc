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

    // Emits a branch to a label, patching its position once the function is complete.
    mtd emitBranch(target: u32)
    {
        .op(.Br)
        .patches.add({cast(u32, .mod.code.count), target})
        .emit(0)
        .emit(.edge(target))
    }

    // Emits the code of one function.
    mtd emitFunction(at, index: u32) fail
    {
        .curFunction = index
        .analyzeFunction(at, index)
        .curOrd = 0
        .mod.functions[index].entryPc = cast(u32, .mod.code.count)
        .mergeStack.clear()
        .patches.clear()
        .beginLoops(at)

        var pos = at + (.words[at] >> 16)
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                break
            }

            .curAt   = pos
            .curSite = NoValue
            let start = cast(u32, .mod.code.count)
            if .physical
            {
                try .emitAddressed(pos, len, opcode)
            }
            else
            {
                try .emitInstruction(pos, len, opcode)
            }

            if producesValue(cast(u32, opcode)) and .mod.code.count > start
            {
                let first   = cast(Ins, .mod.code[start])
                let defined = ref .ids[.word(pos, 2)]
                if writesDestinationFirst(first)
                {
                    defined.defPos    = start
                    defined.defAt     = pos
                    defined.defCopies = false
                }
                else if first == Ins.Copy1 or first == Ins.Copy
                {
                    defined.defPos    = start
                    defined.defEnd    = cast(u32, .mod.code.count)
                    defined.defAt     = pos
                    defined.defCopies = true
                }
            }

            if opcode != SpvOp.Label
            {
                .curOrd += 1
            }

            pos += len
        }

        for patch in .patches
        {
            .mod.code[patch.at] = .ids[patch.label].index
        }

        try .endLoops()
    }
}
