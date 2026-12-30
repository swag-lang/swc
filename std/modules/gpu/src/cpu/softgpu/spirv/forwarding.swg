#global #[Swag.StrictSafety]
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

// The decoder reuses these buffers for every function in the module.
struct FunctionAnalysis
{
    hazards: Array!{Hazard}
    stores:  Array!{StoreSite}
    spans:   Array!{Span}
}

// The instruction words and tables used by one pass over a function body.
struct FunctionAnalysisInput
{
    words:    [..] const u32
    ids:      [..] IdInfo
    types:    [..] const TypeInfo
    heads:    [..] const u32
    decos:    [..] const Deco
}

// Returns whether only the instructions of the function itself can reach a variable.
#[Swag.Inline]
func isPrivateFunctionVariable(ids: [..] const IdInfo, types: [..] const TypeInfo, variable: u32)->bool
{
    return types[ids[variable].type].storage == .Function and not ids[variable].varEscaped
}

// Resets what is known of the values that a function defines.
func stampValues(words: [..] const u32, ids: [..] IdInfo, at, index: u32)
{
    var pos   = at + (words[at] >> 16)
    var block = 0_u32
    var ord   = 0_u32
    for
    {
        let opcode = cast(SpvOp, words[pos] & 0xFFFF)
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
                let id = ref ids[words[pos + 2]]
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

        pos += words[pos] >> 16
    }
}

impl FunctionAnalysis
{
    // Records how the values of a function are used, so that a value that only copies words of
    // memory can read them in place instead of copying them.
    //
    // A position counts the instructions of the function. A value is forwardable when every
    // mention of it is in its own block, and the words that it reads are not written between its
    // definition and its last mention.
    mtd analyze(input: FunctionAnalysisInput, at, index: u32)
        where ends .hazards
        where ends .spans
        where ends .stores
        where .hazards apart from input
        where .stores apart from input
        where .spans apart from input
    {
        // Define the values first: a phi may mention a value that comes later.
        stampValues(input.words, input.ids, at, index)
        .collectMentions(input, at, index)
        .findRetargets(input.ids, input.types, index)
    }

    // Finds the mentions of the values of a function, the pointers that reach each variable, the reads and
    // the writes.
    private mtd collectMentions(input: FunctionAnalysisInput, at, index: u32)
        where ends .hazards
        where ends .stores
        where .hazards apart from input
        where .stores apart from input
    {
        .hazards.clear()
        .stores.clear()
        let ids   = input.ids
        let words = input.words
        var pos   = at + (words[at] >> 16)
        var block = 0_u32
        var ord   = 0_u32
        for
        {
            let len    = words[pos] >> 16
            let opcode = cast(SpvOp, words[pos] & 0xFFFF)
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
                let w = words[pos + i]
                if w >= ids.count or ids[w].fnStamp != index
                {
                    continue
                }

                let id = ref ids[w]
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
                ids[words[pos + 2]].base = ids[words[pos + 3]].base

            case SpvOp.Load:
                .hazards.add({ord: ord, target: ids[words[pos + 3]].base, read: true})

            case SpvOp.Store:
                let variable = ids[words[pos + 1]].base
                .hazards.add({ord: ord, target: variable, write: true})
                .stores.add({words[pos + 2], ord, variable})

            case SpvOp.CopyMemory:
                .hazards.add({ord: ord, target: ids[words[pos + 1]].base, write: true})
                .hazards.add({ord: ord, target: ids[words[pos + 2]].base, read: true})

            case SpvOp.FunctionCall:
                .hazards.add({ord: ord, target: NoValue, write: true, read: true, call: true})
                for i in 4 until len
                {
                    let base = ids[words[pos + i]].base
                    if base != NoValue
                    {
                        ids[base].varEscaped = true
                    }
                }

            case SpvOp.DemoteToHelperInvocation:
                let variable = findHelperVariable(cast(u32, ids.count), input.heads, input.decos)
                if variable != NoValue
                {
                    .hazards.add({ord: ord, target: variable, write: true})
                }

            case SpvOp.ExtInst:
                let glslOp = words[pos + 4]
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
    private mtd findRetargets(ids: [..] IdInfo, types: [..] const TypeInfo, index: u32)
        where ends .hazards
        where ends .spans
        where .hazards apart from ids, types
        where .spans apart from ids, types
    {
        .spans.clear()
        for site in .stores
        {
            let id       = ref ids[site.value]
            let variable = site.variable
            if id.fnStamp != index or id.escapes or id.uses != 1 or variable == NoValue
            {
                continue
            }

            var free = true
            for h in .hazards where h.ord > id.validOrd and h.ord < site.ord
            {
                if h.call ? not isPrivateFunctionVariable(ids, types, variable) : (h.target == NoValue or h.target == variable)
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
