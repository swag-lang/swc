#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag

// Operations of the decoded program.
//
// Every instruction is a run of 32-bit words: the operation, then its operands. An operand
// that names a value is the index of the first word of that value in the invocation memory.
// The comment of each group states the operand layout, with `n` the number of words of the
// operands and `d` the destination.
#[Swag.Incomplete]
enum Ins: u32
{
    Nop

    // Binary operations on `n` words: `[op, d, a, b, n]`.
    IAdd
    ISub
    IMul
    UDiv
    SDiv
    UMod
    SRem
    SMod
    Shl
    ShrL
    ShrA
    Or
    Xor
    And
    FAdd
    FSub
    FMul
    FDiv
    FRem
    FMod
    IEq
    INe
    UGt
    SGt
    UGe
    SGe
    ULt
    SLt
    ULe
    SLe
    FEq
    FNe
    FLt
    FGt
    FLe
    FGe
    FUEq
    FUNe
    FULt
    FUGt
    FULe
    FUGe
    FOrdered
    FUnordered
    IAddCarry
    ISubBorrow
    UMulExt
    SMulExt

    // Unary operations on `n` words: `[op, d, a, n]`.
    SNeg
    FNeg
    Not
    LNot
    FToS
    FToU
    SToF
    UToF
    IsNan
    IsInf
    IsFinite
    IsNormal
    BitCount
    BitRev
    SignBit
    Copy
    AnyOf
    AllOf

    // `[op, d, s]`: copy one word.
    Copy1

    // `[op, d, c, a, b, n, cStep]`: select between `n` words, `cStep` is 1 for a vector condition, 0 for a scalar one.
    Select

    // `[op, d, base, insert, offset, count, n]` and `[op, d, base, offset, count, n]`.
    BitInsert
    BitExtractS
    BitExtractU

    // `[op, d, v, s, n]`: scale `n` words by a scalar.
    VecScalar

    // `[op, d, v, m, cols, rows]`, `[op, d, m, v, cols, rows]`, `[op, d, a, b, aCols, aRows, bCols]`.
    VecMat
    MatVec
    MatMat

    // `[op, d, a, b, rowsA, colsB]`, `[op, d, m, cols, rows]`, `[op, d, a, b, n]`.
    Outer
    Transpose
    Dot

    // `[op, d, v, index, n]` and `[op, d, v, c, index, n]`.
    ExtractDyn
    InsertDyn

    // Memory. `p` is a pointer value of two words.
    // `[op, d, p, words]` compact memory, explicit contiguous memory, descriptors.
    LoadW
    LoadB
    LoadD

    // `[op, d, p, type, context]` explicit memory with a layout that is not contiguous.
    LoadX

    // `[op, p, s, words]`, `[op, p, s, words]`, `[op, p, s, type, context]`.
    StoreW
    StoreB
    StoreX

    // `[op, dstP, srcP, type, context, compactDst, compactSrc]`.
    CopyMem

    // `[op, d, p, offset]`, `[op, d, p, index, stride]`, `[op, d, var, index]`, `[op, d, var, index]`.
    PtrAdd
    PtrMad
    DescBuf
    DescIdx

    // `[op, d, p, offset, stride]`.
    ArrayLen

    // Atomics: `[op, d, p, v]`, `[op, d, p, compare, v]`, `[op, d, p]`, `[op, p, v]`.
    AtomicAdd
    AtomicSub
    AtomicSMin
    AtomicSMax
    AtomicUMin
    AtomicUMax
    AtomicAnd
    AtomicOr
    AtomicXor
    AtomicExch
    AtomicCas
    AtomicLoad
    AtomicStore
    AtomicInc
    AtomicDec

    // `[op, d, glslOp, resultWords, argCount, (slot, words)*]`.
    ExtInst

    // Control flow.
    // `[op, pc, moves]`.
    Br

    // `[op, c, pcTrue, movesTrue, pcFalse, movesFalse, pcMerge]`, `pcMerge` is where the paths meet again.
    BrCond

    // `[op, selector, caseCount, defaultPc, defaultMoves, (value, pc, moves)*, pcMerge]`.
    Switch

    // `[op, entryPc, resultSlot, argCount, (dst, src, words)*]`.
    Call
    Ret

    // `[op, src, words]`.
    RetVal
    Demote
    Terminate

    // Synchronization: every lane that reaches one waits for the others of its group.
    Barrier

    // `[op, d, s, n, kind]`.
    Deriv

    // Instructions of a whole workgroup, see mesh.swg: `[op, x, y, z, payload]`, `[op, vertices, primitives]`.
    MeshTasks
    MeshOutputs

    // An image instruction, see imageops.swg.
    Img

    // 64-bit integers, see int64.swg: `[op, sub, d, a, b, lanes, bStride]` and `[op, kind, d, p, a, b]`.
    Int64
    Atomic64

    // An instruction on a ray query, see rayquery.swg.
    RayQuery

    // Only in a checked program, see checks.swg. A check covers the instruction that follows it.
    // `[op, site]`, `[op, site, index, count]`.
    Check
    CheckIndex

    // `[op, first, words]`: a variable of a function starts without a value.
    Unset

    // 8, 16 and 64-bit types, see typed.swg: `[op, length, family, ...]`.
    Typed

    // A subgroup operation, see subgroups.swg. The lanes of its subgroup execute it together.
    Subgroup

    // `[op, d]`: whether the lane is a helper, see helper.swg.
    IsHelper

    // `[op, d, image, coord, coordWords, sample, type]`: a pointer to a texel, see texelpointer.swg.
    TexelPtr

    // Pointers by device address, see physical.swg.
    Resolve     // `[op, d, address, alignment]`: the pointer to the bytes at an address.
    AddrAdd     // `[op, d, address, bytes]`
    AddrMad     // `[op, d, address, index, stride]`

    // Order of the lanes that run together, see lockstep.swg.
    Meet        // `[op]`: stands for another instruction while some lanes wait there for others.
    InOrder     // `[op]`: what follows runs for one lane at a time.
}

// A decoded typed instruction with a view of its operands in the module's code.
struct TypedInstruction
{
    family:   TypedFamily
    operands: [..] const u32
}

impl Module
{
    // Reads a typed instruction at `at`, with the operands bounded by its decoded length.
    #[Swag.Inline]
    mtd const typedInstruction(at: u32)->TypedInstruction
        where result from .code.buffer
        where never writes
    {
        let code  = .code.toSlice()
        let start = cast(u64, at)
        let words = code[start + 1]
        return {cast(TypedFamily, code[start + 2]), code[start + TypedArgs until start + words]}
    }
}
