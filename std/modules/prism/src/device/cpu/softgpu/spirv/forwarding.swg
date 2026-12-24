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

// Returns whether an instruction writes its result at its first operand, from words that are
// not the result, so that its destination can be changed to another variable.
func writesDestinationFirst(ins: Ins)->bool
{
    return (ins >= Ins.IAdd and ins <= Ins.SignBit) or
           (ins >= Ins.AnyOf and ins <= Ins.AllOf) or
           (ins >= Ins.Select and ins <= Ins.InsertDyn) or
           ins == Ins.LoadB or
           ins == Ins.LoadD or
           ins == Ins.LoadX or
           ins == Ins.ExtInst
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
        while true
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
        while true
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

    // Returns whether a value can read the words of memory in place of holding a copy of them.
    //
    // `variable` is the variable whose words are read, or `NoValue` for words that never change.
    // They must keep their value until the last mention of the value, from position `from`.
    // A checked module copies every value, so that a check finds it at its own place.
    mtd canForward(value, variable, from: u32)->bool
    {
        if .mod.checked
        {
            return false
        }

        let id = ref .ids[value]
        if id.fnStamp != .curFunction or id.escapes
        {
            return false
        }

        if variable == NoValue
        {
            return true
        }

        let local = .isPrivateTo(variable)
        for h in .hazards
        {
            if h.ord <= from or h.ord > id.lastUse or not h.write
            {
                continue
            }

            if h.direct and h.ord == id.lastUse and h.target == variable
            {
                // The instruction reads the words before it writes them: checked when it is retargeted.
                continue
            }

            if h.call
            {
                if not local
                {
                    return false
                }
            }
            else if h.target == NoValue or h.target == variable
            {
                return false
            }
        }

        return true
    }

    // Returns whether only the instructions of the function itself can reach a variable.
    mtd isPrivateTo(variable: u32)->bool
    {
        return .typeOf(.ids[variable].type).storage == .Function and not .ids[variable].varEscaped
    }

    // Makes `value` read the words of a variable at `slot` instead of copying them, and returns whether it can.
    mtd forwardLoad(value, variable, slot: u32)->bool
    {
        if variable == NoValue or not .canForward(value, variable, .ids[value].validOrd)
        {
            return false
        }

        .applyForward(value, variable, .ids[value].validOrd, slot)
        return true
    }

    // Makes `value` read `offset` words into the words of `source` instead of copying them, and returns whether it can.
    mtd forwardValue(value, source, offset: u32)->bool
    {
        let src      = ref .ids[source]
        var variable = NoValue
        var from     = .ids[value].validOrd
        if src.fnStamp == .curFunction
        {
            if src.phi
            {
                return false
            }

            if src.aliasVar != NoValue
            {
                if src.defBlock != .ids[value].defBlock
                {
                    return false
                }

                variable = src.aliasVar
                from     = src.validOrd
            }
        }

        if not .canForward(value, variable, from)
        {
            return false
        }

        .applyForward(value, variable, from, src.slot + offset)
        return true
    }

    // Makes `value` read the words at `slot`, which it could from position `from`.
    mtd applyForward(value, variable, from, slot: u32)
    {
        let id = ref .ids[value]
        id.slot     = slot
        id.aliasVar = variable
        id.validOrd = from
    }

    // Makes the instructions that define a value write `words` words at `dst` instead of its own
    // slot, and returns whether it can: nothing that they read may be overwritten before it is read.
    mtd retargetDefinition(valueId, dst, words: u32)->bool
    {
        let value = ref .ids[valueId]
        let code  = .mod.code.storage()
        if not value.defCopies
        {
            // One instruction. It may read the words that it writes when it handles them one at a
            // time, from the same position.
            let opcode      = cast(SpvOp, .words[value.defAt] & 0xFFFF)
            let len         = .words[value.defAt] >> 16
            let binary      = binaryIns(opcode)
            let unary       = unaryIns(opcode)
            var elementwise = 0_u32
            if binary >= Ins.IAdd and binary <= Ins.FUnordered
            {
                elementwise = 2
            }
            else if unary >= Ins.SNeg and unary <= Ins.SignBit
            {
                elementwise = 1
            }
            else if opcode == SpvOp.VectorTimesScalar or opcode == SpvOp.MatrixTimesScalar
            {
                elementwise = 1
            }

            for i in 3 until len
            {
                let w = .words[value.defAt + i]
                if w >= .ids.count or
                   .ids[w].kind != .Value or
                   .ids[w].slot == NoValue or
                   .typeOf(.ids[w].type).words == 0
                {
                    continue
                }

                let first = .ids[w].slot
                let count = .typeOf(.ids[w].type).words
                if first < dst + words and dst < first + count
                {
                    if i - 3 >= elementwise or first != dst or count != words
                    {
                        return false
                    }
                }
            }

            code[value.defPos + 1] = dst
            return true
        }

        // Copies: a source that overlaps the destination must be the word it is copied to.
        let slot = .ids[valueId].slot
        var at   = value.defPos
        while at < value.defEnd
        {
            let isOne = code[at] == cast(u32, Ins.Copy1)
            let n     = isOne ? 1 : code[at + 3]
            let d     = code[at + 1] - slot + dst
            let src   = code[at + 2]
            if src < dst + words and dst < src + n and src != d
            {
                return false
            }

            at += isOne ? 3 : 4
        }

        at = value.defPos
        while at < value.defEnd
        {
            code[at + 1] = code[at + 1] - slot + dst
            at += code[at] == cast(u32, Ins.Copy1) ? 3 : 4
        }

        return true
    }
}
