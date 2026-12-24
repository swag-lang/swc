#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// What the optimizer may do with an instruction.
#[Swag.EnumFlags]
enum OpTraits: u8
{
    Pure            // The result depends on the operands only: a dominating twin can replace it.
    BlockPure       // Like `Pure`, inside of one block without side effects: derivatives, implicit samples.
    Removable       // Nothing is lost when the result is not used.
    Cheap           // Costs little, and can run where the shader did not ask for it.
    Commutative     // The two operands can be exchanged.
    Guarded         // Undefined for some operands: only [[Optimizer.isDefined]] lets it run unasked.
    Free            // Moves values without computing: it does not count as work.
}

private const TraitCount = 404_u32

private const OpTraitTable: [TraitCount] OpTraits = #run buildOpTraits()

private func buildOpTraits()->[TraitCount] OpTraits
{
    const Value: OpTraits = .Pure | .Removable
    const Cheap: OpTraits = .Pure | .Removable | .Cheap
    var result: #returntype

    func mark(table: [*] OpTraits, first, last: SpvOp, traits: OpTraits)
    {
        for op in cast(u32, first) until cast(u32, last) + 1
        {
            table[op] |= traits
        }
    }

    mark(ref result[0], .Undef, .Undef, Cheap | .Free)
    mark(ref result[0], .AccessChain, .InBoundsAccessChain, Cheap | .Guarded)
    mark(ref result[0], .ImageTexelPointer, .ImageTexelPointer, Value | .Guarded)
    mark(ref result[0], .ArrayLength, .ArrayLength, Value | .Guarded)
    mark(ref result[0], .VectorExtractDynamic, .VectorInsertDynamic, Value | .Guarded)
    mark(ref result[0], .VectorShuffle, .CopyObject, Cheap | .Free)
    mark(ref result[0], .Transpose, .Transpose, Value)
    mark(ref result[0], .CopyLogical, .CopyLogical, Value | .Free)

    // Images. A sampled image must stay in the block that uses it.
    mark(ref result[0], .SampledImage, .ImageGather, .BlockPure | .Removable)
    mark(ref result[0], .ImageDrefGather, .ImageRead, .BlockPure | .Removable)
    mark(ref result[0], .ImageSparseSampleImplicitLod, .ImageSparseDrefGather, .BlockPure | .Removable)
    mark(ref result[0], .ImageSparseRead, .ImageSparseRead, .BlockPure | .Removable)
    mark(ref result[0], .ImageSparseTexelsResident, .ImageSparseTexelsResident, Value)
    mark(ref result[0], .Image, .ImageQuerySize, Value)
    mark(ref result[0], .ImageQueryLod, .ImageQueryLod, .BlockPure | .Removable)
    mark(ref result[0], .ImageQueryLevels, .ImageQuerySamples, Value)

    mark(ref result[0], .ImageQuerySizeLod, .ImageQuerySizeLod, .Guarded)

    // Conversions and arithmetic. Divisions by zero, shifts and fields beyond the width, and numbers
    // too large for the integer they become are undefined.
    mark(ref result[0], .ConvertFToU, .Bitcast, Cheap)
    mark(ref result[0], .ConvertFToU, .ConvertFToS, .Guarded)
    mark(ref result[0], .SNegate, .FMul, Cheap)
    mark(ref result[0], .UDiv, .FMod, Value | .Guarded)
    mark(ref result[0], .VectorTimesScalar, .VectorTimesScalar, Cheap)
    mark(ref result[0], .MatrixTimesScalar, .OuterProduct, Value)
    mark(ref result[0], .Dot, .Dot, Cheap)
    mark(ref result[0], .IAddCarry, .SMulExtended, Value)
    mark(ref result[0], .Any, .FUnordGreaterThanEqual, Cheap)
    mark(ref result[0], .ShiftRightLogical, .BitCount, Cheap)
    mark(ref result[0], .ShiftRightLogical, .ShiftLeftLogical, .Guarded)
    mark(ref result[0], .BitFieldInsert, .BitFieldUExtract, .Guarded)
    mark(ref result[0], .DPdx, .FwidthCoarse, .BlockPure | .Removable)

    // Subgroup operations depend on the invocations that run them.
    mark(ref result[0], .GroupNonUniformElect, .GroupNonUniformQuadSwap, .Removable)
    mark(ref result[0], .Load, .Load, .Removable)
    mark(ref result[0], .Phi, .Phi, .Removable | .Free)

    for op in [
        SpvOp.IAdd, .FAdd, .IMul, .FMul, .Dot, .LogicalEqual, .LogicalNotEqual, .LogicalOr, .LogicalAnd,
        .IEqual, .INotEqual, .FOrdEqual, .FUnordEqual, .FOrdNotEqual, .FUnordNotEqual,
        .BitwiseOr, .BitwiseXor, .BitwiseAnd]
    {
        result[cast(u32, op)] |= .Commutative
    }

    return result
}

private const GlslTraitCount = 82_u32

private const GlslTraitTable: [GlslTraitCount] OpTraits = #run buildGlslTraits()

private func buildGlslTraits()->[GlslTraitCount] OpTraits
{
    const Cheap: OpTraits = .Pure | .Removable | .Cheap
    var result: #returntype
    for index in GlslTraitCount
    {
        result[index] = .Pure | .Removable
    }

    // These two write through a pointer.
    result[cast(u32, GlslOp.Modf)]  = cast(OpTraits, 0_u8)
    result[cast(u32, GlslOp.Frexp)] = cast(OpTraits, 0_u8)

    for index in cast(u32, GlslOp.InterpolateAtCentroid) until cast(u32, GlslOp.InterpolateAtOffset) + 1
    {
        result[index] = .BlockPure | .Removable
    }

    for index in cast(u32, GlslOp.Round) until cast(u32, GlslOp.Fract) + 1
    {
        result[index] = Cheap
    }

    for index in cast(u32, GlslOp.FMin) until cast(u32, GlslOp.Step) + 1
    {
        result[index] = Cheap
    }

    result[cast(u32, GlslOp.Fma)] = Cheap

    // Undefined outside of a domain, or when the first bound is above the second.
    for op in [
        GlslOp.Asin, .Acos, .Acosh, .Atanh, .Atan2, .Pow, .Log, .Log2, .Sqrt, .InverseSqrt, .MatrixInverse,
        .FClamp, .UClamp, .SClamp, .SmoothStep, .Ldexp, .Normalize, .NClamp]
    {
        result[cast(u32, op)] |= .Guarded
    }

    return result
}

// Returns the traits of the instruction whose words start at `words`.
#[Swag.Inline]
func traitsOf(words: [*] const u32)->OpTraits
{
    let op = words[0] & 0xFFFF
    if op >= TraitCount
    {
        return cast(OpTraits, 0_u8)
    }

    if op == cast(u32, SpvOp.ExtInst)
    {
        let function = words[4]
        return function < GlslTraitCount ? GlslTraitTable[function] : cast(OpTraits, 0_u8)
    }

    return OpTraitTable[op]
}

// Where the ids of an instruction are, in words counted from its first one.
private struct OperandLayout
{
    ids:       u32     // Bit `n` is set when the fixed word `n` is an id the instruction reads.
    tail:      SpvTail
    tailStart: u8
    result:    u8     // The word that holds the result, or zero.
}

private const OperandLayouts: [TraitCount] OperandLayout = #run buildOperandLayouts()

private func buildOperandLayouts()->[TraitCount] OperandLayout
{
    var result: #returntype
    for op in TraitCount
    {
        result[op] = operandLayout(op)
    }

    return result
}

private func operandLayout(op: u32)->OperandLayout
{
    let shape = spvShape(op)
    let start = 1_u32 + (shape.hasType ? 1_u32 : 0) + (shape.hasResult ? 1_u32 : 0)
    return {
        ids: cast(u32, shape.ids) << start,
        tail: shape.tail,
        tailStart: cast(u8, start + shape.count),
        result: shape.hasResult ? cast(u8, start - 1) : 0}
}

// Returns the word of an instruction that holds its result, or zero when it has none.
#[Swag.Inline]
func resultWord(op: u32)->u32
{
    return op < TraitCount ? OperandLayouts[op].result : operandLayout(op).result
}

// Returns a mask of the words of an instruction that are ids it reads, its result type excepted.
//
// Bit `n` stands for word `n`. An instruction of more than 64 words has ids only from there on.
func operandMask(words: [*] const u32)->u64
{
    let op     = words[0] & 0xFFFF
    let count  = words[0] >> 16
    let layout = op < TraitCount ? OperandLayouts[op] : operandLayout(op)
    let all    = count >= 64 ? Swag.U64.Max : (1_u64 << count) - 1
    let start  = cast(u32, layout.tailStart)
    var ids    = cast(u64, layout.ids)
    if count <= start
    {
        return ids & all
    }

    switch layout.tail
    {
    case .Ids:
        ids |= Swag.U64.Max << start

    case .MaskIds:
        ids |= Swag.U64.Max << (start + 1)

    case .MemoryAccess:
        const Aligned = 2_u32
        ids |= Swag.U64.Max << (start + (words[start] & Aligned ? 2_u32 : 1_u32))

    default:
        break
    }

    return ids & all
}

// Calls `code` with the place of each word of an instruction that is an id it reads.
#[Swag.Macro]
func visitOperands(words: [*] const u32, code: #code(place: u32))
{
    var mask = operandMask(words)
    while mask
    {
        let at = cast(u32, Math.trailingZeros(mask))
        mask &= mask - 1
        #inject(code, place = at)
    }

    for at in 64_u32 until words[0] >> 16
    {
        #inject(code, place = at)
    }
}
