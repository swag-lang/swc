#global namespace SoftGpu.Spirv

using Swag, Core

// Copies that the decoder avoids: a value that only copies words of memory reads them in place, and a
// value that is only stored to a variable computes into it.

// An instruction of a function body that may write memory that a variable designates.
struct Hazard
{
    ord:    u32
    target: u32     // Variable touched, or `NoValue` when unknown.
    write:  bool
    read:   bool
    call:   bool     // A function call, which touches what it can reach.
    direct: bool     // The write of a value that computes into the variable, after it reads its operands.
}

// A store that a value can perform by itself: the instruction that computes the value writes
// the variable directly.
struct StoreSite
{
    value:    u32
    ord:      u32
    variable: u32
}

// The positions of a value that computes into a variable, from its definition to its store.
struct Span
{
    first:    u32
    last:     u32
    variable: u32
}

impl Decoder
{
    // Records how the values of a function are used, so that a value that only copies words of
    // memory can read them in place instead of copying them.
    //
    // A position counts the instructions of the function. A value is forwardable when every
    // mention of it is in its own block, and the words that it reads are not written between its
    // definition and its last mention.
    mtd analyzeFunction(at, index: u32)
        where ends .hazards
        where ends .spans
        where ends .stores
    {
        // Define the values first: a phi may mention a value that comes later.
        .stampValues(at, index)
        .collectMentions(at, index)
        .findRetargets(index)
    }

    // Resets what is known of the values that a function defines.
    mtd stampValues(at, index: u32)
    {
        var pos   = at + (.words[at] >> 16)
        var block = 0_u32
        var ord   = 0_u32
        for
        {
            let opcode = cast(SpvOp, .words[pos] & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                return
            }

            if opcode == SpvOp.Label
            {
                block += 1
            }
            else
            {
                if producesValue(opcode)
                {
                    let id = ref .ids[.word(pos, 2)]
                    id.fnStamp  = index
                    id.defBlock = block
                    id.lastUse  = ord
                    id.uses     = 0
                    id.retarget = false
                    id.defPos   = NoValue
                    id.phi      = opcode == SpvOp.Phi
                    id.escapes  = id.phi
                    id.aliasVar = NoValue
                    id.validOrd = ord
                    id.base     = NoValue
                }

                ord += 1
            }

            pos += .words[pos] >> 16
        }
    }

    // Finds the mentions of the values of a function, the pointers that reach each variable, the reads and
    // the writes.
    mtd collectMentions(at, index: u32)
        where ends .hazards
        where ends .stores
    {
        .hazards.clear()
        .stores.clear()
        var pos   = at + (.words[at] >> 16)
        var block = 0_u32
        var ord   = 0_u32
        for
        {
            let len    = .words[pos] >> 16
            let opcode = cast(SpvOp, .words[pos] & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                return
            }

            if opcode == SpvOp.Label
            {
                block += 1
                pos   += len
                continue
            }

            for i in (producesValue(opcode) ? 3_u32 : 1) until len
            {
                let w = .word(pos, i)
                if w >= .ids.count or .ids[w].fnStamp != index
                {
                    continue
                }

                let id = ref .ids[w]
                if id.defBlock != block or opcode == SpvOp.Phi
                {
                    id.escapes = true
                }
                else
                {
                    id.uses    += 1
                    id.lastUse = Math.max(id.lastUse, ord)
                }
            }

            switch opcode
            {
            case SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
                 SpvOp.PtrAccessChain, SpvOp.CopyObject:
                .ids[.word(pos, 2)].base = .ids[.word(pos, 3)].base

            case SpvOp.Load:
                .hazards.add({ord: ord, target: .ids[.word(pos, 3)].base, read: true})

            case SpvOp.Store:
                let variable = .ids[.word(pos, 1)].base
                .hazards.add({ord: ord, target: variable, write: true})
                .stores.add({.word(pos, 2), ord, variable})

            case SpvOp.CopyMemory:
                .hazards.add({ord: ord, target: .ids[.word(pos, 1)].base, write: true})
                .hazards.add({ord: ord, target: .ids[.word(pos, 2)].base, read: true})

            case SpvOp.FunctionCall:
                .hazards.add({ord: ord, target: NoValue, write: true, read: true, call: true})
                for i in 4 until len
                {
                    let base = .ids[.word(pos, i)].base
                    if base != NoValue
                    {
                        .ids[base].varEscaped = true
                    }
                }

            case SpvOp.DemoteToHelperInvocation:
                let variable = .helperVariable()
                if variable != NoValue
                {
                    .hazards.add({ord: ord, target: variable, write: true})
                }

            case SpvOp.ExtInst:
                let glslOp = .word(pos, 4)
                if glslOp == cast(u32, GlslOp.Modf) or glslOp == cast(u32, GlslOp.Frexp)
                {
                    .hazards.add({ord: ord, target: NoValue, write: true, read: true})
                }

            default:
                if atomicIns(opcode) != Ins.Nop
                {
                    .hazards.add({ord: ord, target: NoValue, write: true, read: true})
                }
            }

            ord += 1
            pos += len
        }
    }

    // Finds the values that can compute into the variable that they are stored to: they have no other
    // mention, and nothing touches the variable between the two.
    mtd findRetargets(index: u32)
        where ends .hazards
        where ends .spans
    {
        .spans.clear()
        for site in .stores
        {
            let id       = ref .ids[site.value]
            let variable = site.variable
            if id.fnStamp != index or id.escapes or id.uses != 1 or variable == NoValue
            {
                continue
            }

            var free = true
            for h in .hazards where h.ord > id.validOrd and h.ord < site.ord
            {
                if h.call ? not .isPrivateTo(variable) : (h.target == NoValue or h.target == variable)
                {
                    free = false
                    break
                }
            }

            for span in .spans where span.variable == variable
            {
                free = free and (id.validOrd >= span.last or span.first >= site.ord)
            }

            if free
            {
                id.retarget = true
                .spans.add({id.validOrd, site.ord, variable})
                .hazards.add({ord: id.validOrd, target: variable, write: true, direct: true})
            }
        }
    }
}
