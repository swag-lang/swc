#pragma once
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

enum class MicroOpBits : uint8_t
{
    Zero = 0,
    B8   = 8,
    B16  = 16,
    B32  = 32,
    B64  = 64,
    B128 = 128,
    B256 = 129, // Packed widths above 128 use an encoded tag.
};

constexpr uint32_t K_MICRO_128_BIT_BYTES = static_cast<uint32_t>(MicroOpBits::B128) / 8;

// The byte sizes one general-purpose register moves in a single load or store.
constexpr bool isScalarAccessSize(uint64_t size)
{
    return size == 1 || size == 2 || size == 4 || size == 8;
}

inline MicroOpBits microOpBitsFromChunkSize(uint32_t chunkSize)
{
    switch (chunkSize)
    {
        case 1:
            return MicroOpBits::B8;
        case 2:
            return MicroOpBits::B16;
        case 4:
            return MicroOpBits::B32;
        case 8:
            return MicroOpBits::B64;
        case 16:
            return MicroOpBits::B128;
        case 32:
            return MicroOpBits::B256;
        default:
            SWC_UNREACHABLE();
    }
}

inline MicroOpBits microOpBitsFromBitWidth(uint32_t bitWidth)
{
    switch (bitWidth)
    {
        case 8:
        case 16:
        case 32:
        case 64:
        case 128:
            return static_cast<MicroOpBits>(bitWidth);
        case 256:
            return MicroOpBits::B256;
        default:
            return MicroOpBits::Zero;
    }
}

inline uint64_t getBitsMask(MicroOpBits opBits)
{
    switch (opBits)
    {
        case MicroOpBits::B8:
            return 0xFF;
        case MicroOpBits::B16:
            return 0xFFFF;
        case MicroOpBits::B32:
            return 0xFFFFFFFF;
        case MicroOpBits::B64:
            return 0xFFFFFFFFFFFFFFFF;
        default:
            return 0;
    }
}

inline uint32_t getNumBits(MicroOpBits opBits)
{
    return opBits == MicroOpBits::B256 ? 256u : static_cast<uint32_t>(opBits);
}

inline uint32_t getNumBytes(MicroOpBits opBits)
{
    return getNumBits(opBits) / 8;
}

// The widths a scalar float has, and the ones an integer operation writes a whole register at.
inline bool isDwordOrQword(MicroOpBits opBits)
{
    return opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64;
}

// The scales an [base + index * scale + disp] memory operand can encode.
constexpr bool isAmcScale(uint64_t scale)
{
    return scale == 1 || scale == 2 || scale == 4 || scale == 8;
}

enum class MicroOp : uint8_t
{
    Add,
    And,
    BitScanForward,
    BitScanReverse,
    BitwiseNot,
    ByteSwap,
    Compare,
    CompareExchange,
    ConvertFloatToFloat,
    ConvertFloatToInt,
    ConvertIntToFloat,
    ConvertInt64ToFloat32,
    ConvertInt32ToFloat64,
    ConvertUIntToFloat64,
    DivideSigned,
    DivideUnsigned,
    Exchange,
    FloatAdd,
    FloatAddProduct, // Fused dst + src1 * src2; scalar upper lanes retain dst.
    FloatAnd,
    FloatDivide,
    FloatMax,
    FloatMin,
    FloatMultiply,
    FloatProductAdd,          // Fused dst * src1 + src2; scalar upper lanes retain dst.
    FloatProductSubtractFrom, // Fused src2 - dst * src1; scalar upper lanes retain dst.
    FloatRound,
    FloatSqrt,
    FloatSubtract,
    FloatSubtractProduct, // Fused dst - src1 * src2; scalar upper lanes retain dst.
    FloatXor,
    LeadingZeroCount,
    LoadEffectiveAddress,
    ModuloSigned,
    ModuloUnsigned,
    Move,
    MoveSignExtend,
    MultiplyAdd,
    MultiplyHighSigned,
    MultiplyHighUnsigned,
    MultiplySigned,
    MultiplyUnsigned,
    MultiplyWideSigned,   // Signed multiply with both implicit result halves.
    MultiplyWideUnsigned, // Unsigned multiply with both implicit result halves.
    Negate,
    Or,
    PopCount,
    RotateLeft,
    RotateRight,
    ShiftArithmeticLeft,
    ShiftArithmeticRight,
    ShiftLeft,
    ShiftRight,
    Subtract,
    Test,
    TrailingZeroCount,
    Xor,
    AndNot, // Integer ~src1 & src2 (BMI1 ANDN), three-operand only (OpBinaryRegRegReg).

    // 128-bit packed operations on the float register file. Everything from
    // VecAdd32 to the end of the enum is a packed operation: isVecMicroOp is a
    // range test, so a new scalar operation goes before VecAdd32 and a new
    // packed one after it. The bitwise forms are lane-agnostic; the other
    // forms name their lane width and signedness where the instruction cares.
    // Shifts and rounds take an immediate; VecShuffle32 is the four-lane
    // permute (pshufd).
    VecAdd32,
    VecAnd,
    VecOr,
    VecShiftLeft32,
    VecShiftRight32,
    VecShuffleLow16,
    VecShuffleHigh16,
    VecShuffle32,
    VecSub32,
    VecXor,

    // Packed integer arithmetic, three-operand only (OpBinaryRegRegReg).
    VecAdd8,
    VecAdd16,
    VecAdd64,
    VecSub8,
    VecSub16,
    VecSub64,
    VecMul16,
    VecMul32,
    VecMulHiS16,
    VecMulHiU16,
    VecMulS32Wide,
    VecMulU32Wide,
    VecSatAddS8,
    VecSatAddS16,
    VecSatAddU8,
    VecSatAddU16,
    VecSatSubS8,
    VecSatSubS16,
    VecSatSubU8,
    VecSatSubU16,
    VecAvgU8,
    VecAvgU16,
    VecMaddS16,
    VecMaddUBS16,
    VecSadU8,
    VecAndNot,

    // Packed integer min/max (OpBinaryRegRegReg).
    VecMinS8,
    VecMinS16,
    VecMinS32,
    VecMinU8,
    VecMinU16,
    VecMinU32,
    VecMaxS8,
    VecMaxS16,
    VecMaxS32,
    VecMaxU8,
    VecMaxU16,
    VecMaxU32,

    // Packed integer compares, producing all-ones/all-zeros lanes
    // (OpBinaryRegRegReg). Greater-than exists only in signed form; unsigned
    // compares are synthesized by biasing the sign bit.
    VecCmpEq8,
    VecCmpEq16,
    VecCmpEq32,
    VecCmpEq64,
    VecCmpGtS8,
    VecCmpGtS16,
    VecCmpGtS32,
    VecCmpGtS64,

    // Saturating narrowing packs and lane interleaves (OpBinaryRegRegReg).
    // Pack lane widths name the SOURCE lanes; VecPermB is the dynamic byte
    // table lookup (pshufb), and VecPermute32 names its eight dword indices in
    // the first source, across both halves of a 256-bit register (vpermd).
    VecPackSS16,
    VecPackSS32,
    VecPackUS16,
    VecPackUS32,
    VecUnpackLo8,
    VecUnpackLo16,
    VecUnpackLo32,
    VecUnpackLo64,
    VecUnpackHi8,
    VecUnpackHi16,
    VecUnpackHi32,
    VecUnpackHi64,
    VecPermB,
    VecPermute32,

    // Byte blend through the sign bit of every mask byte (vpblendvb): an
    // OpTernaryRegRegReg whose first register is both the destination and the
    // lanes kept where the mask is clear, the second the lanes taken where it
    // is set, and the third the mask.
    VecBlendVB,

    // Packed float arithmetic (OpBinaryRegRegReg).
    VecAddF32,
    VecAddF64,
    VecSubF32,
    VecSubF64,
    VecMulF32,
    VecMulF64,
    VecDivF32,
    VecDivF64,
    VecMinF32,
    VecMinF64,
    VecMaxF32,
    VecMaxF64,

    // The AES rounds read one state and one round key (OpBinaryRegRegReg).
    VecAesEncryptRound,
    VecAesEncryptLastRound,
    VecAesDecryptRound,
    VecAesDecryptLastRound,

    // Legacy two-operand SHA extensions. Rounds2 also reads XMM0.
    VecSha1NextE,
    VecSha1Schedule1,
    VecSha1Schedule2,
    VecSha256Rounds2,
    VecSha256Schedule1,
    VecSha256Schedule2,
    VecSha1Rounds4Phase0,
    VecSha1Rounds4Phase1,
    VecSha1Rounds4Phase2,
    VecSha1Rounds4Phase3,

    // Packed unary forms, non-destructive (VecUnaryRegReg). The widen forms
    // extend the low lanes to double width, the To32 ones to four times it; the movemask forms
    // write the lane sign bits into an integer register.
    VecAbsS8,
    VecAbsS16,
    VecAbsS32,
    VecWidenLoS8,
    VecWidenLoS16,
    VecWidenLoS32,
    VecWidenLoU8,
    VecWidenLoU16,
    VecWidenLoU32,
    VecWidenLoS8To32,
    VecWidenLoU8To32,
    VecSqrtF32,
    VecSqrtF64,
    VecTruncF32ToS32,
    VecConvertS32ToF32,
    VecMoveMaskB,
    VecMoveMaskF32,
    VecMoveMaskF64,
    VecAesInverseMixColumns,

    // Packed shifts by immediate (OpBinaryRegRegImm). The byte shifts move
    // whole bytes across the register (pslldq/psrldq); the A forms are
    // arithmetic right shifts, which the hardware has only for 16/32-bit
    // lanes. VecRoundF32/F64 carry the rounding mode in the immediate.
    VecShiftLeft16,
    VecShiftLeft64,
    VecShiftRight16,
    VecShiftRight64,
    VecShiftRightA16,
    VecShiftRightA32,
    VecShiftLeftBytes,
    VecShiftRightBytes,
    VecRoundF32,
    VecRoundF64,

    // Packed forms taking two sources and an immediate
    // (OpTernaryRegRegRegImm): the float compare carries a predicate,
    // VecShufF32 a four-lane control over both sources, VecAlignR a byte
    // offset into their concatenation, the first source above the second, and
    // VecClmul the selector naming which 64-bit half of each source the
    // carry-less multiplication reads.
    VecCmpF32,
    VecCmpF64,
    VecShufF32,
    VecAlignR,
    VecClmul,

    // Packed shifts by a variable count (OpBinaryRegRegReg): every lane
    // shifts by the value in the low 64 bits of the second source.
    VecShiftLeftV16,
    VecShiftLeftV32,
    VecShiftLeftV64,
    VecShiftRightV16,
    VecShiftRightV32,
    VecShiftRightV64,
    VecShiftRightAV16,
    VecShiftRightAV32,

    // Lane inserts from an integer register (OpTernaryRegRegRegImm): the
    // first source with the lane the immediate names replaced by the low
    // bits of the integer second source - vpinsrb, vpinsrw, vpinsrd, vpinsrq.
    VecInsert8,
    VecInsert16,
    VecInsert32,
    VecInsert64,

    // Non-fused packed mulAdd keeps the product's rounding boundary opaque to contraction.
    VecMultiplyAddF32,
    VecMultiplyAddF64,

    VecMultiplyAdd52Low,
    VecMultiplyAdd52High,

    // Packed FMA, with the same operand roles as the scalar forms above.
    // Keep each F32/F64 pair together for fusedFloatElementBits.
    VecAddProductF32,
    VecAddProductF64,
    VecSubtractProductF32,
    VecSubtractProductF64,
    VecProductAddF32,
    VecProductAddF64,
    VecProductSubtractFromF32,
    VecProductSubtractFromF64,
    VecPermD32,
    VecPermute128,
    VecBlend32,
    VecBroadcast32,
    VecBroadcast64,
    VecRotateRight32,
    VecRotateRight64,
    VecMulRoundQ15,
    VecDotAddPairsS16,
    VecShiftRightEach64,
    VecPermQ64,
};

// The two-operand integer operations every scalar width and every memory form has.
inline bool isScalarAluOp(const MicroOp op)
{
    switch (op)
    {
        case MicroOp::Add:
        case MicroOp::Subtract:
        case MicroOp::And:
        case MicroOp::Or:
        case MicroOp::Xor:
            return true;
        default:
            return false;
    }
}

inline bool isScalarShiftOp(const MicroOp op)
{
    switch (op)
    {
        case MicroOp::ShiftLeft:
        case MicroOp::ShiftArithmeticLeft:
        case MicroOp::ShiftRight:
        case MicroOp::ShiftArithmeticRight:
        case MicroOp::RotateLeft:
        case MicroOp::RotateRight:
            return true;
        default:
            return false;
    }
}

// The scalar shifts that drop the bits they push out, so not the rotations.
inline bool isScalarDroppingShiftOp(const MicroOp op)
{
    return op == MicroOp::ShiftLeft || op == MicroOp::ShiftArithmeticLeft || op == MicroOp::ShiftRight || op == MicroOp::ShiftArithmeticRight;
}

// True for the scalar integer operations whose result does not depend on the
// order of their two operands (the low half of a product included).
inline bool isCommutativeIntMicroOp(const MicroOp op)
{
    return op == MicroOp::Add || op == MicroOp::And || op == MicroOp::Or || op == MicroOp::Xor ||
           op == MicroOp::MultiplySigned || op == MicroOp::MultiplyUnsigned;
}

// True for packed operations: they run on the float register
// file, ignore the CPU flags, and keep their immediate operands verbatim (a
// shift count, a rounding mode, a shuffle control), so scalar rewrites must
// leave them alone. Every operation from VecAdd32 on is packed - see the
// enum's layout comment.
inline bool isVecMicroOp(const MicroOp op)
{
    return op >= MicroOp::VecAdd32;
}

inline bool isShaMicroOp(const MicroOp op)
{
    return op >= MicroOp::VecSha1NextE && op <= MicroOp::VecSha1Rounds4Phase3;
}

// How many times wider than its source lanes a packed extension makes them, or zero for any
// other operation. An extension reads that fraction of its register's bytes from memory.
inline uint32_t vecWidenFactor(const MicroOp op)
{
    switch (op)
    {
        case MicroOp::VecWidenLoS8:
        case MicroOp::VecWidenLoS16:
        case MicroOp::VecWidenLoS32:
        case MicroOp::VecWidenLoU8:
        case MicroOp::VecWidenLoU16:
        case MicroOp::VecWidenLoU32:
            return 2;
        case MicroOp::VecWidenLoS8To32:
        case MicroOp::VecWidenLoU8To32:
            return 4;
        default:
            return 0;
    }
}

inline bool isPackedFloatBinaryMicroOp(const MicroOp op)
{
    return op >= MicroOp::VecAddF32 && op <= MicroOp::VecMaxF64;
}

inline bool isPackedIntegerAddMicroOp(const MicroOp op)
{
    return op == MicroOp::VecAdd8 || op == MicroOp::VecAdd16 ||
           op == MicroOp::VecAdd32 || op == MicroOp::VecAdd64;
}

inline bool isPackedIntegerSubtractMicroOp(const MicroOp op)
{
    return op == MicroOp::VecSub8 || op == MicroOp::VecSub16 ||
           op == MicroOp::VecSub32 || op == MicroOp::VecSub64;
}

// These VEX binary forms accept one unaligned full-width memory operand.
inline bool isPackedBinaryMemoryMicroOp(const MicroOp op)
{
    return isPackedFloatBinaryMicroOp(op) || isPackedIntegerAddMicroOp(op) || isPackedIntegerSubtractMicroOp(op) ||
           op == MicroOp::VecAnd || op == MicroOp::VecOr || op == MicroOp::VecXor || op == MicroOp::VecMaddS16;
}

// Map packed FMA to its scalar operation to share operand-role decisions.
inline MicroOp scalarFusedFloatOp(const MicroOp op)
{
    if (op < MicroOp::VecAddProductF32 || op > MicroOp::VecProductSubtractFromF64)
        return op;

    constexpr MicroOp scalar[] = {MicroOp::FloatAddProduct, MicroOp::FloatSubtractProduct, MicroOp::FloatProductAdd, MicroOp::FloatProductSubtractFrom};
    return scalar[(static_cast<uint8_t>(op) - static_cast<uint8_t>(MicroOp::VecAddProductF32)) / 2];
}

inline bool isFusedFloatMicroOp(const MicroOp op)
{
    const auto scalar = scalarFusedFloatOp(op);
    return scalar == MicroOp::FloatAddProduct || scalar == MicroOp::FloatSubtractProduct ||
           scalar == MicroOp::FloatProductAdd || scalar == MicroOp::FloatProductSubtractFrom;
}

inline MicroOpBits fusedFloatElementBits(const MicroOp op, MicroOpBits bits)
{
    if (!isVecMicroOp(op))
        return bits;

    SWC_ASSERT(isFusedFloatMicroOp(op));
    return (static_cast<uint8_t>(op) - static_cast<uint8_t>(MicroOp::VecAddProductF32)) & 1 ? MicroOpBits::B64 : MicroOpBits::B32;
}

enum class MicroCond : uint8_t
{
    Above,
    AboveOrEqual,
    Below,
    BelowOrEqual,
    Equal,
    EvenParity,
    Greater,
    GreaterOrEqual,
    Less,
    LessOrEqual,
    NotAbove,
    NotEqual,
    NotEvenParity,
    NotOverflow,
    NotParity,
    Overflow,
    Parity,
    Sign,
    Unconditional,
    Zero,
    NotZero,
    NotSign,
};

struct MicroJump
{
    void*       patchOffsetAddr = nullptr;
    uint64_t    offsetStart     = 0;
    MicroOpBits opBits          = MicroOpBits::Zero;
    bool        valid           = false;
};

SWC_END_NAMESPACE();
