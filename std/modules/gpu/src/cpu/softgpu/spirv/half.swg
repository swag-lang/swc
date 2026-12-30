#global namespace SoftGpu.Spirv
#global #[Swag.StrictFloat, Swag.StrictSafety]

using Swag, Core

// Instructions on 16-bit floats.
//
// A 16-bit float keeps its bits in the low half of its word. An instruction computes with 32-bit
// floats: its operands widen, which loses nothing, the instruction runs as it does on 32 bits, and its
// result rounds once to the nearest 16-bit float, ties to even. A NaN result is `QuietNaN16`.
//
// Rounding to 32 bits then to 16 gives the correctly rounded result of `+`, `-`, `*`, `/` and `sqrt`:
// 24 bits of precision are at least twice 11 plus two, so the first rounding never lands on a tie
// that the exact result was not on. A fused multiply-add has no such margin, and goes through 64 bits
// and [[Gpu.SoftGpu.Spirv.doubleToHalf]]. A function of several steps, such as a dot product, a
// matrix product or a length, keeps 32 bits until its end, which is closer than rounding each step.

impl Decoder
{
    // Emits an instruction whose first operand has 16-bit floats, by computing it with 32-bit ones.
    mtd emitHalf(at, len: u32, opcode: SpvOp) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let res      = .word(at, 2)
        let function = opcode == SpvOp.ExtInst
        let glslOp   = function ? cast(GlslOp, .word(at, 4)) : cast(GlslOp, 0)
        let first    = function ? 5_u32 : 3_u32
        let d        = .slotOf(res)
        if glslOp == GlslOp.Fma
        {
            .emitTyped(.HalfFma, [d, .operand(at, 5), .operand(at, 6), .operand(at, 7), .wordsOfValue(res)])
            return
        }

        if glslOp == GlslOp.Modf or glslOp == GlslOp.Frexp
        {
            try .emitHalfSplit(at, glslOp)
            return
        }

        if glslOp == GlslOp.Ldexp and scalarBits(.valueKind(.word(at, 6))) != 32
        {
            try .unsupportedWidth(.valueKind(.word(at, 6)), opcode)
        }

        // The operands move to words of their own while the instruction is emitted.
        var slots: Array!{u32}
        slots.reserve(len)
        for i in first until len
        {
            let id = .word(at, i)
            slots.add(.valueKind(id) == .F16 ? .slotOf(id) : NoValue)
        }

        for i in first until len
        {
            let id   = .word(at, i)
            let slot = slots[i - first]
            if slot != NoValue and .slotOf(id) == slot
            {
                let words = .wordsOfValue(id)
                let wide  = .alloc(words)
                .emitConvert(.F16, .F32, wide, slot, words)
                .ids[id].slot = wide
            }
        }

        // The fraction and the whole part, or the fraction and an exponent that is an integer.
        var words = .valueKind(res) == .F16 ? .wordsOfValue(res) : 0
        if glslOp == GlslOp.ModfStruct
        {
            words = .wordsOfValue(res)
        }
        else if glslOp == GlslOp.FrexpStruct
        {
            words = .wordsOfValue(res) / 2
        }

        let wide = words != 0 ? .alloc(.wordsOfValue(res)) : d
        .ids[res].slot = wide
        .widened       = true
        try .emitInstruction(at, len, opcode)
        .widened       = false
        .ids[res].slot = d
        for i in first until len where slots[i - first] != NoValue
        {
            .ids[.word(at, i)].slot = slots[i - first]
        }

        if words != 0
        {
            .emitConvert(.F32, .F16, d, wide, words)
            if glslOp == GlslOp.FrexpStruct
            {
                .emitCopy(d + words, wide + words, words)
            }
        }
    }

    // Emits `Modf` or `Frexp`, whose second result goes through a pointer.
    mtd emitHalfSplit(at: u32, glslOp: GlslOp) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let res   = .word(at, 2)
        let a     = .word(at, 5)
        let words = .wordsOfValue(res)
        let from  = .alloc(words)
        let both  = .alloc(words * 2)
        .emitConvert(.F16, .F32, from, .slotOf(a), words)
        .emitIns(.ExtInst, [both, cast(u32, glslOp == GlslOp.Modf ? GlslOp.ModfStruct : GlslOp.FrexpStruct), words * 2,
                            1, from, words])
        .emitConvert(.F32, .F16, .slotOf(res), both, words)
        var second = both + words
        if glslOp == GlslOp.Modf
        {
            second = .alloc(words)
            .emitConvert(.F32, .F16, second, both + words, words)
        }

        try .emitSecondResult(res, .word(at, 6), second)
    }

    // Stores the words at `slot`, the second result of the instruction that defines `res`, through a pointer.
    mtd emitSecondResult(res, ptrId, slot: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let type = .ids[res].type
        let d    = .ids[res].slot
        .ids[res].type = .typeOf(.ids[ptrId].type).elem
        .ids[res].slot = slot
        try .emitStore(ptrId, res)
        .ids[res].type = type
        .ids[res].slot = d
    }
}

// Executes a fused multiply-add of 16-bit floats from its operands.
//
// The product is exact in 64 bits. The sum rounds there only when the product lies below the last bit
// of a sum that needs 11 of the 53 bits, too far from a tie of 16 bits to move the result.
// The result of a NaN operation rounds to `QuietNaN16`.
#[Swag.Safety(.NaN, false)]
func execHalfFma(mem: [..] u32, args: [..] const u32)
{
    for i in args[4]
    {
        let a = readFloat(mem, args[1], .F16, i)
        let b = readFloat(mem, args[2], .F16, i)
        let c = readFloat(mem, args[3], .F16, i)
        mem[args[0] + i] = doubleToHalf(Math.mulAdd(a, b, c))
    }
}

// Writes the unset bits of a fused multiply-add of 16-bit floats.
func checkHalfFma(unset: [..] u32, args: [..] const u32)
{
    for i in args[4]
    {
        unset[args[0] + i] = spread(unset[args[1] + i] | unset[args[2] + i] | unset[args[3] + i])
    }
}
