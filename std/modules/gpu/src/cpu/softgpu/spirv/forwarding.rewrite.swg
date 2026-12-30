#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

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
        let code  = .mod.code.toSlice()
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
