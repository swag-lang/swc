#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGenVectorHelpers.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Support/Math/DivisionMagic.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    uint32_t laneBitsOf(const TypeInfo& laneType)
    {
        return laneType.isFloat() ? laneType.payloadFloatBits() : laneType.payloadIntBits();
    }

    MicroReg upperHalf(CodeGen& codeGen, MicroReg value)
    {
        const MicroReg result = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpTernaryRegRegRegImm(result, value, value, 0x01, MicroOp::VecPermute128, MicroOpBits::B256);
        return result;
    }

    MicroReg combineHalves(CodeGen& codeGen, MicroReg low, MicroReg high)
    {
        const MicroReg result = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpTernaryRegRegRegImm(result, low, high, 0x20, MicroOp::VecPermute128, MicroOpBits::B256);
        return result;
    }

    MicroReg fillQwordShiftSign(CodeGen& codeGen, MicroReg logical, MicroReg preserved, MicroReg sign, MicroOpBits vectorBits)
    {
        const MicroReg fill = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegReg(fill, preserved, sign, MicroOp::VecAndNot, vectorBits);
        const MicroReg result = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegReg(result, logical, fill, MicroOp::VecOr, vectorBits);
        return result;
    }
}

MicroReg CodeGenVectorHelpers::extractUpperHalf(CodeGen& codeGen, MicroReg value)
{
    return upperHalf(codeGen, value);
}

MicroReg CodeGenVectorHelpers::joinHalves(CodeGen& codeGen, MicroReg low, MicroReg high)
{
    return combineHalves(codeGen, low, high);
}

MicroReg CodeGenVectorHelpers::loadVectorOperand(CodeGen& codeGen, const CodeGenNodePayload& payload)
{
    if (!payload.isAddress())
        return payload.reg;

    auto bits = MicroOpBits::B128;
    if (payload.typeRef.isValid())
    {
        const TypeInfo& type = codeGen.typeMgr().get(payload.typeRef).unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (type.isSimd())
            bits = microOpBitsFromChunkSize(static_cast<uint32_t>(type.sizeOf(codeGen.ctx())));
    }
    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    codeGen.builder().emitLoadVecRegMem(resultReg, payload.reg, 0, bits);
    return resultReg;
}

MicroReg CodeGenVectorHelpers::splatScalarLane(CodeGen& codeGen, MicroReg scalarReg, const TypeInfo& laneType)
{
    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);
    const MicroReg dstReg   = codeGen.nextVirtualFloatRegister();

    // Floats already occupy lane zero; one shuffle broadcasts them.
    if (laneType.isFloat())
    {
        builder.emitVecShuffleRegRegImm(dstReg, scalarReg, laneBits == 32 ? 0x00 : 0x44, MicroOpBits::B128);
        return dstReg;
    }

    // Replicate narrow integers into 32 scalar bits before movd. This avoids
    // a self-interleave chain whose first result can be coalesced away.
    MicroReg packedScalarReg = scalarReg;
    if (laneBits == 8 || laneBits == 16)
    {
        packedScalarReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(packedScalarReg, scalarReg, MicroOpBits::B32);

        const uint64_t laneMask   = laneBits == 8 ? 0xFF : 0xFFFF;
        const uint64_t multiplier = laneBits == 8 ? 0x01010101 : 0x00010001;
        builder.emitOpBinaryRegImm(packedScalarReg, ApInt(laneMask, 64), MicroOp::And, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(packedScalarReg, ApInt(multiplier, 64), MicroOp::MultiplySigned, MicroOpBits::B32);
    }

    const MicroReg seedReg = codeGen.nextVirtualFloatRegister();
    builder.emitLoadRegReg(seedReg, packedScalarReg, laneBits == 64 ? MicroOpBits::B64 : MicroOpBits::B32);

    if (laneBits == 64)
    {
        builder.emitVecShuffleRegRegImm(dstReg, seedReg, 0x44, MicroOpBits::B128);
        return dstReg;
    }

    builder.emitVecShuffleRegRegImm(dstReg, seedReg, 0x00, MicroOpBits::B128);
    return dstReg;
}

MicroReg CodeGenVectorHelpers::splatScalarLane(CodeGen& codeGen, MicroReg scalarReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B128)
        return splatScalarLane(codeGen, scalarReg, laneType);

    const uint32_t laneBits = laneBitsOf(laneType);
    SWC_ASSERT(vectorBits == MicroOpBits::B256);
    if (laneBits == 8 || laneBits == 16)
    {
        const MicroReg half = splatScalarLane(codeGen, scalarReg, laneType);
        return combineHalves(codeGen, half, half);
    }

    SWC_ASSERT(laneBits == 32 || laneBits == 64);
    // A float scalar already sits in lane zero of a vector register; an integer one moves
    // there first.
    MicroBuilder&  builder = codeGen.builder();
    const MicroReg result  = codeGen.nextVirtualFloatRegister();
    MicroReg       seed    = scalarReg;
    if (!laneType.isFloat())
    {
        seed = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegReg(seed, scalarReg, laneBits == 64 ? MicroOpBits::B64 : MicroOpBits::B32);
    }
    builder.emitVecUnaryRegReg(result, seed, laneBits == 64 ? MicroOp::VecBroadcast64 : MicroOp::VecBroadcast32, vectorBits);
    return result;
}

MicroReg CodeGenVectorHelpers::loadVectorConstant(CodeGen& codeGen, TypeRef typeRef, std::span<const std::byte> bytes)
{
    SWC_ASSERT(bytes.size() == 16 || bytes.size() == 32);
    const ConstantRef cstRef = CodeGenConstantHelpers::materializeStaticPayloadConstant(codeGen, typeRef, bytes);
    SWC_ASSERT(cstRef.isValid());

    MicroBuilder&        builder = codeGen.builder();
    const ConstantValue& cst     = codeGen.cstMgr().get(cstRef);
    const MicroReg       addrReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegPtrReloc(addrReg, reinterpret_cast<uint64_t>(cst.getArray().data()), cstRef);

    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    builder.emitLoadVecRegMem(resultReg, addrReg, 0, microOpBitsFromChunkSize(static_cast<uint32_t>(bytes.size())));
    return resultReg;
}

namespace
{
    // An all-ones vector, built without a constant from any live register.
    MicroReg allOnes(CodeGen& codeGen, MicroReg anyVecReg)
    {
        // Bitwise self-equality fills every lane, including those carrying NaN bits.
        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegReg(resultReg, anyVecReg, anyVecReg, MicroOp::VecCmpEq32, MicroOpBits::B128);
        return resultReg;
    }
}

MicroReg CodeGenVectorHelpers::bitwiseNot(CodeGen& codeGen, MicroReg srcReg)
{
    const MicroReg onesReg   = allOnes(codeGen, srcReg);
    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    codeGen.builder().emitOpBinaryRegRegReg(resultReg, srcReg, onesReg, MicroOp::VecXor, MicroOpBits::B128);
    return resultReg;
}

MicroReg CodeGenVectorHelpers::bitwiseNot(CodeGen& codeGen, MicroReg srcReg, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B128)
        return bitwiseNot(codeGen, srcReg);

    SWC_ASSERT(vectorBits == MicroOpBits::B256);
    MicroBuilder&  builder = codeGen.builder();
    const MicroReg ones    = codeGen.nextVirtualFloatRegister();
    const MicroReg result  = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(ones, srcReg, srcReg, MicroOp::VecCmpEq32, vectorBits);
    builder.emitOpBinaryRegRegReg(result, srcReg, ones, MicroOp::VecXor, vectorBits);
    return result;
}

MicroOp CodeGenVectorHelpers::binaryMicroOpForLane(TokenId tokId, const TypeInfo& laneType)
{
    const uint32_t laneBits = laneBitsOf(laneType);
    if (laneType.isFloat())
    {
        switch (tokId)
        {
            case TokenId::SymPlus:
                return laneBits == 32 ? MicroOp::VecAddF32 : MicroOp::VecAddF64;
            case TokenId::SymMinus:
                return laneBits == 32 ? MicroOp::VecSubF32 : MicroOp::VecSubF64;
            case TokenId::SymAsterisk:
                return laneBits == 32 ? MicroOp::VecMulF32 : MicroOp::VecMulF64;
            case TokenId::SymSlash:
                return laneBits == 32 ? MicroOp::VecDivF32 : MicroOp::VecDivF64;
            default:
                SWC_UNREACHABLE();
        }
    }

    switch (tokId)
    {
        case TokenId::SymPlus:
            switch (laneBits)
            {
                case 8: return MicroOp::VecAdd8;
                case 16: return MicroOp::VecAdd16;
                case 32: return MicroOp::VecAdd32;
                default: return MicroOp::VecAdd64;
            }

        case TokenId::SymMinus:
            switch (laneBits)
            {
                case 8: return MicroOp::VecSub8;
                case 16: return MicroOp::VecSub16;
                case 32: return MicroOp::VecSub32;
                default: return MicroOp::VecSub64;
            }

        case TokenId::SymAsterisk:
            return laneBits == 16 ? MicroOp::VecMul16 : MicroOp::VecMul32;
        case TokenId::SymAmpersand:
            return MicroOp::VecAnd;
        case TokenId::SymPipe:
            return MicroOp::VecOr;
        case TokenId::SymCircumflex:
            return MicroOp::VecXor;
        default:
            SWC_UNREACHABLE();
    }
}

MicroReg CodeGenVectorHelpers::emitDecomposedMultiply(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);
    SWC_ASSERT(!laneType.isFloat() && (laneBits == 8 || laneBits == 64));

    if (laneBits == 8)
    {
        if (vectorBits == MicroOpBits::B256)
        {
            const MicroReg leftHigh  = upperHalf(codeGen, leftReg);
            const MicroReg rightHigh = upperHalf(codeGen, rightReg);
            const MicroReg low       = emitDecomposedMultiply(codeGen, leftReg, rightReg, laneType, MicroOpBits::B128);
            const MicroReg high      = emitDecomposedMultiply(codeGen, leftHigh, rightHigh, laneType, MicroOpBits::B128);
            return combineHalves(codeGen, low, high);
        }

        // Unsigned widening is sufficient even for signed lanes: only the low
        // eight product bits survive, so both interpretations are identical.
        const MicroReg leftHighBytesReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightHighBytesReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegImm(leftHighBytesReg, leftReg, ApInt(8, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
        builder.emitOpBinaryRegRegImm(rightHighBytesReg, rightReg, ApInt(8, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128);

        const MicroReg leftLowWideReg   = codeGen.nextVirtualFloatRegister();
        const MicroReg leftHighWideReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightLowWideReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightHighWideReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecUnaryRegReg(leftLowWideReg, leftReg, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(leftHighWideReg, leftHighBytesReg, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(rightLowWideReg, rightReg, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(rightHighWideReg, rightHighBytesReg, MicroOp::VecWidenLoU8, MicroOpBits::B128);

        const MicroReg lowProductReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg highProductReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(lowProductReg, leftLowWideReg, rightLowWideReg, MicroOp::VecMul16, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(highProductReg, leftHighWideReg, rightHighWideReg, MicroOp::VecMul16, MicroOpBits::B128);

        const MicroReg onesReg     = allOnes(codeGen, leftReg);
        const MicroReg byteMaskReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegImm(byteMaskReg, onesReg, ApInt(8, 8), MicroOp::VecShiftRight16, MicroOpBits::B128);

        const MicroReg maskedLowReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg maskedHighReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(maskedLowReg, lowProductReg, byteMaskReg, MicroOp::VecAnd, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(maskedHighReg, highProductReg, byteMaskReg, MicroOp::VecAnd, MicroOpBits::B128);

        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(resultReg, maskedLowReg, maskedHighReg, MicroOp::VecPackUS16, MicroOpBits::B128);
        return resultReg;
    }

    // For each qword, keep low*low and the low 32 bits of both cross
    // products. The omitted high*high term starts above bit 63.
    const MicroReg leftHighReg  = codeGen.nextVirtualFloatRegister();
    const MicroReg rightHighReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegImm(leftHighReg, leftReg, ApInt(32, 8), MicroOp::VecShiftRight64, vectorBits);
    builder.emitOpBinaryRegRegImm(rightHighReg, rightReg, ApInt(32, 8), MicroOp::VecShiftRight64, vectorBits);

    const MicroReg lowProductReg = codeGen.nextVirtualFloatRegister();
    const MicroReg cross1Reg     = codeGen.nextVirtualFloatRegister();
    const MicroReg cross2Reg     = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(lowProductReg, leftReg, rightReg, MicroOp::VecMulU32Wide, vectorBits);
    builder.emitOpBinaryRegRegReg(cross1Reg, leftHighReg, rightReg, MicroOp::VecMulU32Wide, vectorBits);
    builder.emitOpBinaryRegRegReg(cross2Reg, leftReg, rightHighReg, MicroOp::VecMulU32Wide, vectorBits);

    const MicroReg crossSumReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(crossSumReg, cross1Reg, cross2Reg, MicroOp::VecAdd64, vectorBits);

    const MicroReg shiftedCrossReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegImm(shiftedCrossReg, crossSumReg, ApInt(32, 8), MicroOp::VecShiftLeft64, vectorBits);

    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(resultReg, lowProductReg, shiftedCrossReg, MicroOp::VecAdd64, vectorBits);
    return resultReg;
}

MicroReg CodeGenVectorHelpers::emitVariableShift(CodeGen& codeGen, TokenId tokId, MicroReg valueReg, MicroReg countVecReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    MicroBuilder&  builder   = codeGen.builder();
    const uint32_t laneBits  = laneBitsOf(laneType);
    const bool     shiftLeft = tokId == TokenId::SymLowerLower;
    SWC_ASSERT(shiftLeft || tokId == TokenId::SymGreaterGreater);
    if (laneBits == 8)
    {
        if (vectorBits == MicroOpBits::B256)
        {
            const MicroReg upper = upperHalf(codeGen, valueReg);
            const MicroReg low   = emitVariableShift(codeGen, tokId, valueReg, countVecReg, laneType, MicroOpBits::B128);
            const MicroReg high  = emitVariableShift(codeGen, tokId, upper, countVecReg, laneType, MicroOpBits::B128);
            return combineHalves(codeGen, low, high);
        }

        // Shift byte halves as words, then pack them back. Mask left-shift results
        // to eight bits before packing to preserve wrapping semantics.
        const bool    arithmeticRight = !shiftLeft && laneType.isIntSigned();
        const MicroOp widenOp         = arithmeticRight ? MicroOp::VecWidenLoS8 : MicroOp::VecWidenLoU8;
        const MicroOp shiftOp         = shiftLeft ? MicroOp::VecShiftLeftV16 : arithmeticRight ? MicroOp::VecShiftRightAV16
                                                                                               : MicroOp::VecShiftRightV16;

        const MicroReg highBytesReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegImm(highBytesReg, valueReg, ApInt(8, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128);

        const MicroReg lowWideReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg highWideReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecUnaryRegReg(lowWideReg, valueReg, widenOp, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(highWideReg, highBytesReg, widenOp, MicroOpBits::B128);

        MicroReg lowShiftReg  = codeGen.nextVirtualFloatRegister();
        MicroReg highShiftReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(lowShiftReg, lowWideReg, countVecReg, shiftOp, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(highShiftReg, highWideReg, countVecReg, shiftOp, MicroOpBits::B128);

        if (shiftLeft)
        {
            const MicroReg onesReg     = allOnes(codeGen, valueReg);
            const MicroReg byteMaskReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegImm(byteMaskReg, onesReg, ApInt(8, 8), MicroOp::VecShiftRight16, MicroOpBits::B128);

            const MicroReg maskedLowReg  = codeGen.nextVirtualFloatRegister();
            const MicroReg maskedHighReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(maskedLowReg, lowShiftReg, byteMaskReg, MicroOp::VecAnd, MicroOpBits::B128);
            builder.emitOpBinaryRegRegReg(maskedHighReg, highShiftReg, byteMaskReg, MicroOp::VecAnd, MicroOpBits::B128);
            lowShiftReg  = maskedLowReg;
            highShiftReg = maskedHighReg;
        }

        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(resultReg, lowShiftReg, highShiftReg, arithmeticRight ? MicroOp::VecPackSS16 : MicroOp::VecPackUS16, MicroOpBits::B128);
        return resultReg;
    }

    if (!shiftLeft && laneBits == 64 && laneType.isIntSigned())
    {
        // Add sign fill to a logical shift. Shifting all-ones also gives complete
        // sign fill for counts >= 64, as required by the language.
        const MicroReg logicalReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(logicalReg, valueReg, countVecReg, MicroOp::VecShiftRightV64, vectorBits);

        const MicroReg zeroReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(zeroReg, valueReg, valueReg, MicroOp::VecXor, vectorBits);
        const MicroReg signReg = emitCompare(codeGen, TokenId::SymGreater, zeroReg, valueReg, laneType, vectorBits);

        const MicroReg onesReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(onesReg, valueReg, valueReg, MicroOp::VecCmpEq32, vectorBits);
        const MicroReg preservedReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(preservedReg, onesReg, countVecReg, MicroOp::VecShiftRightV64, vectorBits);

        return fillQwordShiftSign(codeGen, logicalReg, preservedReg, signReg, vectorBits);
    }

    MicroOp op;
    if (tokId == TokenId::SymLowerLower)
    {
        switch (laneBits)
        {
            case 16: op = MicroOp::VecShiftLeftV16; break;
            case 32: op = MicroOp::VecShiftLeftV32; break;
            default: op = MicroOp::VecShiftLeftV64; break;
        }
    }
    else if (laneType.isIntSigned())
        op = laneBits == 16 ? MicroOp::VecShiftRightAV16 : MicroOp::VecShiftRightAV32;
    else
    {
        switch (laneBits)
        {
            case 16: op = MicroOp::VecShiftRightV16; break;
            case 32: op = MicroOp::VecShiftRightV32; break;
            default: op = MicroOp::VecShiftRightV64; break;
        }
    }

    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(resultReg, valueReg, countVecReg, op, vectorBits);
    return resultReg;
}

MicroReg CodeGenVectorHelpers::emitCompare(CodeGen& codeGen, TokenId tokId, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType)
{
    return emitCompare(codeGen, tokId, leftReg, rightReg, laneType, MicroOpBits::B128);
}

MicroReg CodeGenVectorHelpers::emitCompare(CodeGen& codeGen, TokenId tokId, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);

    if (laneType.isFloat())
    {
        const MicroOp cmpOp = laneBits == 32 ? MicroOp::VecCmpF32 : MicroOp::VecCmpF64;

        // The hardware predicates cover EQ/LT/LE/NEQ; the greater forms swap
        // their operands.
        uint8_t  predicate = 0;
        MicroReg lhs       = leftReg;
        MicroReg rhs       = rightReg;
        switch (tokId)
        {
            case TokenId::SymEqualEqual:
                predicate = 0;
                break;
            case TokenId::SymBangEqual:
                predicate = 4;
                break;
            case TokenId::SymLess:
                predicate = 1;
                break;
            case TokenId::SymLessEqual:
                predicate = 2;
                break;
            case TokenId::SymGreater:
                predicate = 1;
                std::swap(lhs, rhs);
                break;
            case TokenId::SymGreaterEqual:
                predicate = 2;
                std::swap(lhs, rhs);
                break;
            default:
                SWC_UNREACHABLE();
        }

        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpTernaryRegRegRegImm(resultReg, lhs, rhs, predicate, cmpOp, vectorBits);
        return resultReg;
    }

    MicroOp eqOp = MicroOp::VecCmpEq32;
    MicroOp gtOp = MicroOp::VecCmpGtS32;
    switch (laneBits)
    {
        case 8:
            eqOp = MicroOp::VecCmpEq8;
            gtOp = MicroOp::VecCmpGtS8;
            break;
        case 16:
            eqOp = MicroOp::VecCmpEq16;
            gtOp = MicroOp::VecCmpGtS16;
            break;
        case 32:
            break;
        default:
            eqOp = MicroOp::VecCmpEq64;
            gtOp = MicroOp::VecCmpGtS64;
            break;
    }

    if (tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual)
    {
        const MicroReg eqReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(eqReg, leftReg, rightReg, eqOp, vectorBits);
        return tokId == TokenId::SymEqualEqual ? eqReg : bitwiseNot(codeGen, eqReg, vectorBits);
    }

    // An or-equal compare is an equality with the lane bound: `l >= r` exactly where
    // `max(l, r) == l`. Two instructions for 8-, 16- and 32-bit lanes, signed or unsigned,
    // where the strict compare needs a complement, and an unsigned one a sign bias as well.
    // The range tests of text scanners (`c >= 'a' and c <= 'z'`) are made of these.
    if ((tokId == TokenId::SymGreaterEqual || tokId == TokenId::SymLessEqual) && laneBits <= 32 && vectorBits == MicroOpBits::B128)
    {
        const MicroReg boundReg  = emitMinMax(codeGen, leftReg, rightReg, laneType, tokId == TokenId::SymLessEqual);
        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(resultReg, boundReg, leftReg, eqOp, vectorBits);
        return resultReg;
    }

    // Unsigned lanes have no greater-than: bias both sides by the lane sign
    // bit and compare signed.
    MicroReg lhs = leftReg;
    MicroReg rhs = rightReg;
    if (laneType.isIntUnsigned())
    {
        std::array<std::byte, 32> bias{};
        const uint32_t            laneBytes   = laneBits / 8;
        const uint32_t            vectorBytes = getNumBytes(vectorBits);
        for (uint32_t byteIndex = 0; byteIndex < vectorBytes; ++byteIndex)
            bias[byteIndex] = (byteIndex % laneBytes == laneBytes - 1) ? std::byte{0x80} : std::byte{0};

        const TypeRef  biasTypeRef = codeGen.typeMgr().addType(TypeInfo::makeSimd(laneType.typeRef(), vectorBytes / laneBytes));
        const MicroReg biasReg     = loadVectorConstant(codeGen, biasTypeRef, {bias.data(), vectorBytes});

        const MicroReg biasedLhs = codeGen.nextVirtualFloatRegister();
        const MicroReg biasedRhs = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(biasedLhs, leftReg, biasReg, MicroOp::VecXor, vectorBits);
        builder.emitOpBinaryRegRegReg(biasedRhs, rightReg, biasReg, MicroOp::VecXor, vectorBits);

        lhs = biasedLhs;
        rhs = biasedRhs;
    }

    // gt(l, r) answers '>' directly and '<' swapped; the or-equal forms
    // complement the swapped strict compare.
    const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
    switch (tokId)
    {
        case TokenId::SymGreater:
            builder.emitOpBinaryRegRegReg(resultReg, lhs, rhs, gtOp, vectorBits);
            return resultReg;
        case TokenId::SymLess:
            builder.emitOpBinaryRegRegReg(resultReg, rhs, lhs, gtOp, vectorBits);
            return resultReg;
        case TokenId::SymGreaterEqual:
            builder.emitOpBinaryRegRegReg(resultReg, rhs, lhs, gtOp, vectorBits);
            return bitwiseNot(codeGen, resultReg, vectorBits);
        case TokenId::SymLessEqual:
            builder.emitOpBinaryRegRegReg(resultReg, lhs, rhs, gtOp, vectorBits);
            return bitwiseNot(codeGen, resultReg, vectorBits);
        default:
            SWC_UNREACHABLE();
    }
}

namespace
{
    // Repeat a little-endian pattern across 16 or 32 bytes. The constant segment
    // deduplicates the lane masks and small tables that share each pattern.
    MicroReg repeatedConstant(CodeGen& codeGen, uint32_t patternBytes, uint64_t pattern, MicroOpBits vectorBits = MicroOpBits::B128)
    {
        SWC_ASSERT(isScalarAccessSize(patternBytes));

        const uint32_t            vectorBytes = getNumBytes(vectorBits);
        std::array<std::byte, 32> bytes{};
        for (uint32_t index = 0; index < vectorBytes; ++index)
            bytes[index] = static_cast<std::byte>((pattern >> (8 * (index % patternBytes))) & 0xFF);

        const TypeManager& typeMgr     = codeGen.typeMgr();
        TypeRef            laneTypeRef = typeMgr.typeU8();
        if (patternBytes == 2)
            laneTypeRef = typeMgr.typeU16();
        else if (patternBytes == 4)
            laneTypeRef = typeMgr.typeU32();
        else if (patternBytes == 8)
            laneTypeRef = typeMgr.typeU64();

        const TypeRef vecTypeRef = codeGen.typeMgr().addType(TypeInfo::makeSimd(laneTypeRef, vectorBytes / patternBytes));
        return CodeGenVectorHelpers::loadVectorConstant(codeGen, vecTypeRef, {bytes.data(), vectorBytes});
    }

    // A 16-byte table, repeated in both halves of a 32-byte vector: the byte permute reads
    // each half through its own copy.
    MicroReg byteTableConstant(CodeGen& codeGen, const std::array<uint8_t, 16>& tableBytes, MicroOpBits vectorBits = MicroOpBits::B128)
    {
        const uint32_t          vectorBytes = getNumBytes(vectorBits);
        std::array<uint8_t, 32> bytes{};
        for (uint32_t index = 0; index < vectorBytes; ++index)
            bytes[index] = tableBytes[index % 16];

        const TypeRef vecTypeRef = codeGen.typeMgr().addType(TypeInfo::makeSimd(codeGen.typeMgr().typeU8(), vectorBytes));
        return CodeGenVectorHelpers::loadVectorConstant(codeGen, vecTypeRef, std::as_bytes(std::span{bytes.data(), vectorBytes}));
    }

    MicroReg emitVecBinary(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, MicroOp op, MicroOpBits vectorBits = MicroOpBits::B128)
    {
        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegReg(resultReg, leftReg, rightReg, op, vectorBits);
        return resultReg;
    }

    MicroReg emitVecBinaryImm(CodeGen& codeGen, MicroReg srcReg, uint32_t immediate, MicroOp op, MicroOpBits vectorBits = MicroOpBits::B128)
    {
        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegImm(resultReg, srcReg, ApInt(immediate, 8), op, vectorBits);
        return resultReg;
    }

    // Applies a 16-byte lowering to each half of a 32-byte vector and joins the results.
    template<typename Lowering>
    MicroReg perHalf(CodeGen& codeGen, MicroReg valueReg, Lowering&& lowering)
    {
        const MicroReg low  = lowering(valueReg);
        const MicroReg high = lowering(upperHalf(codeGen, valueReg));
        return combineHalves(codeGen, low, high);
    }

    template<typename Lowering>
    MicroReg perHalf(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, Lowering&& lowering)
    {
        const MicroReg low  = lowering(leftReg, rightReg);
        const MicroReg high = lowering(upperHalf(codeGen, leftReg), upperHalf(codeGen, rightReg));
        return combineHalves(codeGen, low, high);
    }

    // Packed popcounts start with a lookup for each low and high nibble.
    MicroReg emitBytePopCount(CodeGen& codeGen, MicroReg valueReg)
    {
        constexpr std::array<uint8_t, 16> NibbleCounts = {0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4};

        const MicroReg tableReg   = byteTableConstant(codeGen, NibbleCounts);
        const MicroReg lowMaskReg = repeatedConstant(codeGen, 1, 0x0F);

        // Mask off the neighbouring byte's bits dragged in by the word shift.
        const MicroReg lowReg     = emitVecBinary(codeGen, valueReg, lowMaskReg, MicroOp::VecAnd);
        const MicroReg shiftedReg = emitVecBinaryImm(codeGen, valueReg, 4, MicroOp::VecShiftRight16);
        const MicroReg highReg    = emitVecBinary(codeGen, shiftedReg, lowMaskReg, MicroOp::VecAnd);

        const MicroReg lowCountReg  = emitVecBinary(codeGen, tableReg, lowReg, MicroOp::VecPermB);
        const MicroReg highCountReg = emitVecBinary(codeGen, tableReg, highReg, MicroOp::VecPermB);
        return emitVecBinary(codeGen, lowCountReg, highCountReg, MicroOp::VecAdd8);
    }
}

namespace
{
    MicroReg emitConstantQwordDivision(CodeGen& codeGen, MicroReg dividend, uint64_t bits, bool signedLanes, MicroOpBits vectorBits, bool remainder)
    {
        const bool     negative  = signedLanes && std::bit_cast<int64_t>(bits) < 0;
        const uint64_t magnitude = negative ? uint64_t{0} - bits : bits;
        SWC_ASSERT(Math::isPowerOfTwo(magnitude));

        if (magnitude == 1)
        {
            if (remainder)
                return emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
            if (!negative)
                return dividend;
            const MicroReg zero = emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
            return emitVecBinary(codeGen, zero, dividend, MicroOp::VecSub64, vectorBits);
        }

        const uint32_t shift = std::countr_zero(magnitude);
        if (!signedLanes)
        {
            if (!remainder)
                return emitVecBinaryImm(codeGen, dividend, shift, MicroOp::VecShiftRight64, vectorBits);
            const MicroReg mask = repeatedConstant(codeGen, 8, magnitude - 1, vectorBits);
            return emitVecBinary(codeGen, dividend, mask, MicroOp::VecAnd, vectorBits);
        }

        const MicroReg zero = emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
        if (shift == 63)
        {
            // Only the minimum dividend has a nonzero quotient and a cleared
            // remainder when the divisor is the signed minimum.
            const MicroReg minimum = repeatedConstant(codeGen, 8, magnitude, vectorBits);
            const MicroReg equal   = emitVecBinary(codeGen, dividend, minimum, MicroOp::VecCmpEq64, vectorBits);
            return remainder ? emitVecBinary(codeGen, equal, dividend, MicroOp::VecAndNot, vectorBits)
                             : emitVecBinary(codeGen, zero, equal, MicroOp::VecSub64, vectorBits);
        }

        // Adding the bias to negative lanes makes an arithmetic shift round
        // toward zero. The residue is the low bits of that sum minus the bias.
        const MicroReg mask   = repeatedConstant(codeGen, 8, magnitude - 1, vectorBits);
        const MicroReg sign   = emitVecBinary(codeGen, zero, dividend, MicroOp::VecCmpGtS64, vectorBits);
        const MicroReg bias   = emitVecBinary(codeGen, sign, mask, MicroOp::VecAnd, vectorBits);
        const MicroReg biased = emitVecBinary(codeGen, dividend, bias, MicroOp::VecAdd64, vectorBits);
        if (remainder)
        {
            const MicroReg low = emitVecBinary(codeGen, biased, mask, MicroOp::VecAnd, vectorBits);
            return emitVecBinary(codeGen, low, bias, MicroOp::VecSub64, vectorBits);
        }

        const MicroReg logical   = emitVecBinaryImm(codeGen, biased, shift, MicroOp::VecShiftRight64, vectorBits);
        const MicroReg preserved = repeatedConstant(codeGen, 8, std::numeric_limits<uint64_t>::max() >> shift, vectorBits);
        const MicroReg sumSign   = emitVecBinary(codeGen, zero, biased, MicroOp::VecCmpGtS64, vectorBits);
        const MicroReg quotient  = fillQwordShiftSign(codeGen, logical, preserved, sumSign, vectorBits);
        return negative ? emitVecBinary(codeGen, zero, quotient, MicroOp::VecSub64, vectorBits) : quotient;
    }

    MicroReg emitConstantLaneQwordDivision(CodeGen& codeGen, MicroReg dividend, std::span<const std::byte> bytes, bool signedLanes, MicroOpBits vectorBits, bool remainder)
    {
        std::array<uint64_t, 4> divisorBits{};
        SWC_ASSERT(bytes.size() == getNumBytes(vectorBits) && bytes.size() <= sizeof(divisorBits));
        std::memcpy(divisorBits.data(), bytes.data(), bytes.size());
        const auto      laneCount = static_cast<uint32_t>(bytes.size() / sizeof(uint64_t));
        const std::span divisors{divisorBits.data(), laneCount};
        const uint64_t  first = divisors.front();
        if (std::ranges::all_of(divisors, [first](uint64_t divisor) { return divisor == first; }))
            return emitConstantQwordDivision(codeGen, dividend, first, signedLanes, vectorBits, remainder);

        std::array<uint64_t, 4> countsOrMasks{};
        std::array<uint64_t, 4> divisorSigns{};
        bool                    hasNegativeDivisor = false;
        for (uint32_t index = 0; index < laneCount; ++index)
        {
            const uint64_t bits      = divisors[index];
            const bool     negative  = signedLanes && std::bit_cast<int64_t>(bits) < 0;
            const uint64_t magnitude = negative ? uint64_t{0} - bits : bits;
            SWC_ASSERT(Math::isPowerOfTwo(magnitude));
            countsOrMasks[index] = remainder ? magnitude - 1 : static_cast<uint64_t>(std::countr_zero(magnitude));
            divisorSigns[index]  = negative ? std::numeric_limits<uint64_t>::max() : 0;
            hasNegativeDivisor |= negative;
        }

        const TypeRef  vecType   = codeGen.typeMgr().addType(TypeInfo::makeSimd(codeGen.typeMgr().typeU64(), laneCount));
        const MicroReg constants = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(std::span{countsOrMasks.data(), laneCount}));
        if (!signedLanes)
            return emitVecBinary(codeGen, dividend, constants, remainder ? MicroOp::VecAnd : MicroOp::VecShiftRightEach64, vectorBits);

        const MicroReg zero = emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
        const MicroReg sign = emitVecBinary(codeGen, zero, dividend, MicroOp::VecCmpGtS64, vectorBits);
        if (remainder)
        {
            // The divisor sign cancels. Bias the low bits so a negative
            // dividend leaves a zero or negative remainder.
            const MicroReg bias   = emitVecBinary(codeGen, sign, constants, MicroOp::VecAnd, vectorBits);
            const MicroReg biased = emitVecBinary(codeGen, dividend, bias, MicroOp::VecAdd64, vectorBits);
            const MicroReg low    = emitVecBinary(codeGen, biased, constants, MicroOp::VecAnd, vectorBits);
            return emitVecBinary(codeGen, low, bias, MicroOp::VecSub64, vectorBits);
        }

        // Work on unsigned magnitudes so Min is representable. Applying the
        // sign with wrapping operations also handles Min / -1.
        const MicroReg flipped    = emitVecBinary(codeGen, dividend, sign, MicroOp::VecXor, vectorBits);
        const MicroReg magnitude  = emitVecBinary(codeGen, flipped, sign, MicroOp::VecSub64, vectorBits);
        const MicroReg quotient   = emitVecBinary(codeGen, magnitude, constants, MicroOp::VecShiftRightEach64, vectorBits);
        MicroReg       resultSign = sign;
        if (hasNegativeDivisor)
        {
            const MicroReg signs = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(std::span{divisorSigns.data(), laneCount}));
            resultSign           = emitVecBinary(codeGen, sign, signs, MicroOp::VecXor, vectorBits);
        }

        const MicroReg signedBits = emitVecBinary(codeGen, quotient, resultSign, MicroOp::VecXor, vectorBits);
        return emitVecBinary(codeGen, signedBits, resultSign, MicroOp::VecSub64, vectorBits);
    }

    template<uint32_t LaneBits, bool Signed>
    MicroReg emitDivisionMultiplyHigh(CodeGen& codeGen, MicroReg dividend, MicroReg multiplier, MicroOpBits vectorBits, MicroReg oddMultiplier = MicroReg::invalid())
    {
        if constexpr (LaneBits == 16)
        {
            return emitVecBinary(codeGen, dividend, multiplier, Signed ? MicroOp::VecMulHiS16 : MicroOp::VecMulHiU16, vectorBits);
        }
        else
        {
            // VPMULDQ and VPMULUDQ widen the even dwords. Move the odd
            // inputs down for a second product and select each high half.
            constexpr MicroOp multiply    = Signed ? MicroOp::VecMulS32Wide : MicroOp::VecMulU32Wide;
            const MicroReg    evenProduct = emitVecBinary(codeGen, dividend, multiplier, multiply, vectorBits);
            const MicroReg    oddDividend = emitVecBinaryImm(codeGen, dividend, 32, MicroOp::VecShiftRight64, vectorBits);
            const MicroReg    oddProduct  = emitVecBinary(codeGen, oddDividend, oddMultiplier.isValid() ? oddMultiplier : multiplier, multiply, vectorBits);
            const MicroReg    evenHigh    = emitVecBinaryImm(codeGen, evenProduct, 32, MicroOp::VecShiftRight64, vectorBits);
            const MicroReg    result      = codeGen.nextVirtualFloatRegister();
            codeGen.builder().emitOpTernaryRegRegRegImm(result, evenHigh, oddProduct, 0xAA, MicroOp::VecBlend32, vectorBits);
            return result;
        }
    }

    template<uint32_t LaneBits>
    MicroReg emitConstantUnsignedDivision(CodeGen& codeGen, MicroReg dividend, uint64_t divisor, MicroOpBits vectorBits, bool remainder)
    {
        constexpr MicroOp add        = LaneBits == 16 ? MicroOp::VecAdd16 : MicroOp::VecAdd32;
        constexpr MicroOp subtract   = LaneBits == 16 ? MicroOp::VecSub16 : MicroOp::VecSub32;
        constexpr MicroOp multiply   = LaneBits == 16 ? MicroOp::VecMul16 : MicroOp::VecMul32;
        constexpr MicroOp shiftRight = LaneBits == 16 ? MicroOp::VecShiftRight16 : MicroOp::VecShiftRight32;

        if (Math::isPowerOfTwo(divisor))
        {
            if (remainder)
            {
                if (divisor == 1)
                    return emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
                return emitVecBinary(codeGen, dividend, repeatedConstant(codeGen, LaneBits / 8, divisor - 1, vectorBits), MicroOp::VecAnd, vectorBits);
            }
            if (divisor == 1)
                return dividend;
            return emitVecBinaryImm(codeGen, dividend, std::countr_zero(divisor), shiftRight, vectorBits);
        }

        const Math::UnsignedDivisionMagic magic           = Math::computeUnsignedDivisionMagic(divisor, LaneBits);
        const MicroReg                    reducedDividend = magic.preShift ? emitVecBinaryImm(codeGen, dividend, magic.preShift, shiftRight, vectorBits) : dividend;
        const MicroReg                    multiplier      = repeatedConstant(codeGen, LaneBits / 8, magic.multiplier, vectorBits);
        MicroReg                          quotient        = emitDivisionMultiplyHigh<LaneBits, false>(codeGen, reducedDividend, multiplier, vectorBits);
        uint32_t                          shift           = magic.shift;
        if (magic.addFixup)
        {
            SWC_ASSERT(shift >= 1);
            const MicroReg difference = emitVecBinary(codeGen, reducedDividend, quotient, subtract, vectorBits);
            const MicroReg half       = emitVecBinaryImm(codeGen, difference, 1, shiftRight, vectorBits);
            quotient                  = emitVecBinary(codeGen, quotient, half, add, vectorBits);
            --shift;
        }
        if (shift)
            quotient = emitVecBinaryImm(codeGen, quotient, shift, shiftRight, vectorBits);

        if (!remainder)
            return quotient;

        const MicroReg divisorVec = repeatedConstant(codeGen, LaneBits / 8, divisor, vectorBits);
        const MicroReg product    = emitVecBinary(codeGen, quotient, divisorVec, multiply, vectorBits);
        return emitVecBinary(codeGen, dividend, product, subtract, vectorBits);
    }

    template<uint32_t LaneBits>
    MicroReg emitConstantSignedDivision(CodeGen& codeGen, MicroReg dividend, int64_t divisor, MicroOpBits vectorBits, bool remainder)
    {
        constexpr MicroOp add                  = LaneBits == 16 ? MicroOp::VecAdd16 : MicroOp::VecAdd32;
        constexpr MicroOp subtract             = LaneBits == 16 ? MicroOp::VecSub16 : MicroOp::VecSub32;
        constexpr MicroOp multiply             = LaneBits == 16 ? MicroOp::VecMul16 : MicroOp::VecMul32;
        constexpr MicroOp shiftRight           = LaneBits == 16 ? MicroOp::VecShiftRight16 : MicroOp::VecShiftRight32;
        constexpr MicroOp shiftArithmeticRight = LaneBits == 16 ? MicroOp::VecShiftRightA16 : MicroOp::VecShiftRightA32;

        const auto magnitude = static_cast<uint64_t>(divisor < 0 ? -divisor : divisor);
        if (magnitude == 1)
        {
            if (remainder)
                return emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
            if (divisor > 0)
                return dividend;
            const MicroReg zero = emitVecBinary(codeGen, dividend, dividend, MicroOp::VecXor, vectorBits);
            return emitVecBinary(codeGen, zero, dividend, subtract, vectorBits);
        }

        MicroReg quotient;
        if (Math::isPowerOfTwo(magnitude))
        {
            const uint32_t shift = std::countr_zero(magnitude);
            const MicroReg sign  = emitVecBinaryImm(codeGen, dividend, LaneBits - 1, shiftArithmeticRight, vectorBits);
            const MicroReg bias  = emitVecBinaryImm(codeGen, sign, LaneBits - shift, shiftRight, vectorBits);
            const MicroReg sum   = emitVecBinary(codeGen, dividend, bias, add, vectorBits);
            quotient             = emitVecBinaryImm(codeGen, sum, shift, shiftArithmeticRight, vectorBits);
        }
        else
        {
            const auto     magic      = Math::computeSignedDivisionMagic(magnitude, LaneBits);
            const MicroReg multiplier = repeatedConstant(codeGen, LaneBits / 8, magic.multiplier, vectorBits);
            quotient                  = emitDivisionMultiplyHigh<LaneBits, true>(codeGen, dividend, multiplier, vectorBits);
            if (magic.multiplier & (1ull << (LaneBits - 1)))
                quotient = emitVecBinary(codeGen, quotient, dividend, add, vectorBits);
            if (magic.shift)
                quotient = emitVecBinaryImm(codeGen, quotient, magic.shift, shiftArithmeticRight, vectorBits);
            const MicroReg adjust = emitVecBinaryImm(codeGen, quotient, LaneBits - 1, shiftRight, vectorBits);
            quotient              = emitVecBinary(codeGen, quotient, adjust, add, vectorBits);
        }

        // The divisor sign cancels in n - (n / divisor) * divisor.
        if (remainder)
        {
            const MicroReg divisorVec = repeatedConstant(codeGen, LaneBits / 8, magnitude, vectorBits);
            const MicroReg product    = emitVecBinary(codeGen, quotient, divisorVec, multiply, vectorBits);
            return emitVecBinary(codeGen, dividend, product, subtract, vectorBits);
        }
        if (divisor > 0)
            return quotient;
        const MicroReg zero = emitVecBinary(codeGen, quotient, quotient, MicroOp::VecXor, vectorBits);
        return emitVecBinary(codeGen, zero, quotient, subtract, vectorBits);
    }

    template<uint32_t LaneBits>
    MicroReg emitReciprocalDivision(CodeGen& codeGen, MicroReg dividend, MicroReg divisor, MicroReg reciprocal, MicroOpBits vectorBits, bool remainder, MicroReg oddReciprocal = MicroReg::invalid())
    {
        constexpr MicroOp multiply = LaneBits == 16 ? MicroOp::VecMul16 : MicroOp::VecMul32;
        constexpr MicroOp subtract = LaneBits == 16 ? MicroOp::VecSub16 : MicroOp::VecSub32;
        constexpr MicroOp minimum  = LaneBits == 16 ? MicroOp::VecMinU16 : MicroOp::VecMinU32;
        constexpr MicroOp equals   = LaneBits == 16 ? MicroOp::VecCmpEq16 : MicroOp::VecCmpEq32;

        const MicroReg quotient   = emitDivisionMultiplyHigh<LaneBits, false>(codeGen, dividend, reciprocal, vectorBits, oddReciprocal);
        const MicroReg product    = emitVecBinary(codeGen, quotient, divisor, multiply, vectorBits);
        const MicroReg residual   = emitVecBinary(codeGen, dividend, product, subtract, vectorBits);
        const MicroReg limited    = emitVecBinary(codeGen, residual, divisor, minimum, vectorBits);
        const MicroReg correction = emitVecBinary(codeGen, limited, divisor, equals, vectorBits);
        if (!remainder)
            return emitVecBinary(codeGen, quotient, correction, subtract, vectorBits);

        const MicroReg correctionValue = emitVecBinary(codeGen, divisor, correction, MicroOp::VecAnd, vectorBits);
        return emitVecBinary(codeGen, residual, correctionValue, subtract, vectorBits);
    }

    template<uint32_t LaneBits>
    MicroReg emitSignedDivisionResult(CodeGen& codeGen, MicroReg magnitude, MicroReg dividend, MicroReg divisorSign, MicroOpBits vectorBits)
    {
        constexpr MicroOp shiftSign = LaneBits == 16 ? MicroOp::VecShiftRightA16 : MicroOp::VecShiftRightA32;
        constexpr MicroOp subtract  = LaneBits == 16 ? MicroOp::VecSub16 : MicroOp::VecSub32;

        MicroReg sign = emitVecBinaryImm(codeGen, dividend, LaneBits - 1, shiftSign, vectorBits);
        if (divisorSign.isValid())
            sign = emitVecBinary(codeGen, sign, divisorSign, MicroOp::VecXor, vectorBits);
        const MicroReg flipped = emitVecBinary(codeGen, magnitude, sign, MicroOp::VecXor, vectorBits);
        return emitVecBinary(codeGen, flipped, sign, subtract, vectorBits);
    }

    template<typename Lane>
    MicroReg emitConstantLaneDivision(CodeGen& codeGen, MicroReg dividend, std::span<const std::byte> bytes, bool signedLanes, MicroOpBits vectorBits, bool remainder)
    {
        constexpr uint32_t LaneBits     = sizeof(Lane) * 8;
        constexpr size_t   maxLaneCount = 32 / sizeof(Lane);
        constexpr Lane     maxLane      = std::numeric_limits<Lane>::max();
        using SignedLane                = std::make_signed_t<Lane>;

        std::array<Lane, maxLaneCount> divisorBits{};
        SWC_ASSERT(bytes.size() == getNumBytes(vectorBits) && bytes.size() <= sizeof(divisorBits));
        std::memcpy(divisorBits.data(), bytes.data(), bytes.size());
        const size_t    laneCount = bytes.size() / sizeof(Lane);
        const std::span divisors{divisorBits.data(), laneCount};

        // Uniform vectors can use the cheaper scalar-constant lowering.
        const Lane first = divisors.front();
        if (std::ranges::all_of(divisors, [first](Lane divisor) { return divisor == first; }))
            return signedLanes ? emitConstantSignedDivision<LaneBits>(codeGen, dividend, static_cast<SignedLane>(first), vectorBits, remainder)
                               : emitConstantUnsignedDivision<LaneBits>(codeGen, dividend, first, vectorBits, remainder);

        std::array<Lane, maxLaneCount> reciprocals{};
        std::array<Lane, maxLaneCount> signs{};
        bool                           hasNegativeDivisor = false;
        for (size_t index = 0; index < laneCount; ++index)
        {
            const int64_t divisor   = signedLanes ? static_cast<int64_t>(static_cast<SignedLane>(divisors[index])) : divisors[index];
            const Lane    magnitude = static_cast<Lane>(divisor < 0 ? -divisor : divisor);
            SWC_ASSERT(magnitude != 0);
            divisors[index]    = magnitude;
            reciprocals[index] = static_cast<Lane>(maxLane / magnitude);
            signs[index]       = divisor < 0 ? maxLane : 0;
            hasNegativeDivisor |= divisor < 0;
        }

        const TypeRef  laneType      = LaneBits == 16 ? codeGen.typeMgr().typeU16() : codeGen.typeMgr().typeU32();
        const TypeRef  vecType       = codeGen.typeMgr().addType(TypeInfo::makeSimd(laneType, static_cast<uint32_t>(laneCount)));
        const MicroReg divisorVec    = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(divisors));
        const MicroReg reciprocalVec = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(std::span{reciprocals.data(), laneCount}));
        MicroReg       oddReciprocal = MicroReg::invalid();
        if constexpr (LaneBits == 32)
        {
            // The widening multiply reads only even dwords. Place the odd
            // reciprocals there at compile time for the second product.
            std::array<Lane, maxLaneCount> oddReciprocals{};
            for (size_t index = 0; index < laneCount; index += 2)
                oddReciprocals[index] = reciprocals[index + 1];
            oddReciprocal = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(std::span{oddReciprocals.data(), laneCount}));
        }

        MicroReg magnitude = dividend;
        if (signedLanes)
        {
            magnitude = codeGen.nextVirtualFloatRegister();
            codeGen.builder().emitVecUnaryRegReg(magnitude, dividend, LaneBits == 16 ? MicroOp::VecAbsS16 : MicroOp::VecAbsS32, vectorBits);
        }

        const MicroReg quotientOrRemainder = emitReciprocalDivision<LaneBits>(codeGen, magnitude, divisorVec, reciprocalVec, vectorBits, remainder, oddReciprocal);
        if (!signedLanes)
            return quotientOrRemainder;

        MicroReg divisorSign = MicroReg::invalid();
        if (hasNegativeDivisor && !remainder)
            divisorSign = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecType, std::as_bytes(std::span{signs.data(), laneCount}));
        return emitSignedDivisionResult<LaneBits>(codeGen, quotientOrRemainder, dividend, divisorSign, vectorBits);
    }

    template<uint32_t LaneBits>
    Result emitVariableDivision(MicroReg& result, CodeGen& codeGen, MicroReg dividend, AstNodeRef divisorRef, const TypeInfo& laneType, MicroOpBits vectorBits, bool remainder)
    {
        constexpr MicroOp abs    = LaneBits == 16 ? MicroOp::VecAbsS16 : MicroOp::VecAbsS32;
        constexpr MicroOp equals = LaneBits == 16 ? MicroOp::VecCmpEq16 : MicroOp::VecCmpEq32;

        const bool     signedLanes   = laneType.isIntSigned();
        const TypeRef  laneRef       = codeGen.typeMgr().typeInt(LaneBits, laneType.payloadIntSign());
        const TypeRef  scalarType    = codeGen.viewType(divisorRef).typeRef();
        const MicroReg scalarDivisor = CodeGenMemoryHelpers::materializeScalarPayloadForStore(codeGen, codeGen.payload(divisorRef), scalarType, laneRef);
        MicroBuilder&  builder       = codeGen.builder();
        MicroReg       magnitude     = scalarDivisor;
        MicroReg       divisorSign   = MicroReg::invalid();
        MicroReg       source        = dividend;
        if (signedLanes)
        {
            magnitude = codeGen.nextVirtualIntRegister();
            if constexpr (LaneBits == 16)
                builder.emitLoadSignedExtendRegReg(magnitude, scalarDivisor, MicroOpBits::B32, MicroOpBits::B16);
            else
                builder.emitLoadRegReg(magnitude, scalarDivisor, MicroOpBits::B32);
            divisorSign = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(divisorSign, magnitude, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(divisorSign, ApInt(31, 32), MicroOp::ShiftArithmeticRight, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(magnitude, divisorSign, MicroOp::Xor, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(magnitude, divisorSign, MicroOp::Subtract, MicroOpBits::B32);
            source = codeGen.nextVirtualFloatRegister();
            builder.emitVecUnaryRegReg(source, dividend, abs, vectorBits);
        }
        else if constexpr (LaneBits == 16)
        {
            magnitude = codeGen.nextVirtualIntRegister();
            builder.emitLoadZeroExtendRegReg(magnitude, scalarDivisor, MicroOpBits::B32, MicroOpBits::B16);
        }

        // For B = 2^LaneBits, floor((B - 1) / d) differs from B / d
        // by at most one. After multiplying by n / B < 1 and taking
        // the floor, the estimate is exact or one below. Using B - 1
        // keeps the reciprocal in a lane even for d == 1.
        const MicroReg reciprocal = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(reciprocal, ApInt((uint64_t{1} << LaneBits) - 1, 32), MicroOpBits::B32);
        const AstNode& node = codeGen.node(codeGen.curNodeRef());
        SWC_RESULT(CodeGenSafety::emitDivOrModIntLike(codeGen, node, reciprocal, magnitude, MicroOp::DivideUnsigned, MicroOpBits::B32, false, false));

        const MicroReg divisorVec    = CodeGenVectorHelpers::splatScalarLane(codeGen, magnitude, laneType, vectorBits);
        const MicroReg reciprocalVec = CodeGenVectorHelpers::splatScalarLane(codeGen, reciprocal, laneType, vectorBits);
        result                       = emitReciprocalDivision<LaneBits>(codeGen, source, divisorVec, reciprocalVec, vectorBits, remainder);

        if (signedLanes)
        {
            const MicroReg divisorSignVec = remainder ? MicroReg::invalid() : CodeGenVectorHelpers::splatScalarLane(codeGen, divisorSign, laneType, vectorBits);
            result                        = emitSignedDivisionResult<LaneBits>(codeGen, result, dividend, divisorSignVec, vectorBits);
        }

        // A recovery hook can return after reporting division by zero. Match
        // the scalar path's cleared result rather than using the estimate.
        if (CodeGenSafety::hasMathRuntimeSafety(codeGen))
        {
            const MicroReg zero = emitVecBinary(codeGen, divisorVec, divisorVec, MicroOp::VecXor, vectorBits);
            const MicroReg mask = emitVecBinary(codeGen, zero, divisorVec, equals, vectorBits);
            result              = emitVecBinary(codeGen, mask, result, MicroOp::VecAndNot, vectorBits);
        }
        return Result::Continue;
    }
}

Result CodeGenVectorHelpers::emitPackedIntegerDivision(MicroReg& result, CodeGen& codeGen, MicroReg dividend, AstNodeRef divisorRef, const TypeInfo& laneType, MicroOpBits vectorBits, bool remainder)
{
    const SemaNodeView divisorView = codeGen.viewConstant(divisorRef);
    SWC_ASSERT(laneType.isInt());
    const uint32_t laneBits = laneType.payloadIntBits();
    if (laneBits == 64)
    {
        SWC_ASSERT(divisorView.hasConstant());
        if (divisorView.cst()->isArray())
        {
            result = emitConstantLaneQwordDivision(codeGen, dividend, divisorView.cst()->getArray(), laneType.isIntSigned(), vectorBits, remainder);
            return Result::Continue;
        }

        const ApsInt&  divisor  = divisorView.cst()->getIntLike();
        const bool     negative = laneType.isIntSigned() && !divisor.isUnsigned() && divisor.isNegative();
        const uint64_t bits     = negative ? static_cast<uint64_t>(divisor.asI64()) : divisor.as64();
        result                  = emitConstantQwordDivision(codeGen, dividend, bits, laneType.isIntSigned(), vectorBits, remainder);
        return Result::Continue;
    }

    SWC_ASSERT(laneBits == 16 || laneBits == 32);
    if (!divisorView.hasConstant())
        return laneBits == 16 ? emitVariableDivision<16>(result, codeGen, dividend, divisorRef, laneType, vectorBits, remainder)
                              : emitVariableDivision<32>(result, codeGen, dividend, divisorRef, laneType, vectorBits, remainder);
    const ConstantValue& constantDivisor = *divisorView.cst();
    if (constantDivisor.isArray())
    {
        const auto bytes = constantDivisor.getArray();
        result           = laneBits == 16 ? emitConstantLaneDivision<uint16_t>(codeGen, dividend, bytes, laneType.isIntSigned(), vectorBits, remainder)
                                          : emitConstantLaneDivision<uint32_t>(codeGen, dividend, bytes, laneType.isIntSigned(), vectorBits, remainder);
        return Result::Continue;
    }

    const ApsInt& constant = constantDivisor.getIntLike();
    SWC_ASSERT(constant.fits64() && !constant.isZero());
    if (laneType.isIntSigned())
    {
        const int64_t divisor = constant.asI64();
        SWC_ASSERT(divisor >= -(1ll << (laneBits - 1)) && divisor < (1ll << (laneBits - 1)));
        result = laneBits == 16 ? emitConstantSignedDivision<16>(codeGen, dividend, divisor, vectorBits, remainder)
                                : emitConstantSignedDivision<32>(codeGen, dividend, divisor, vectorBits, remainder);
        return Result::Continue;
    }

    SWC_ASSERT((constant.isUnsigned() || !constant.isNegative()) && constant.as64() < (1ull << laneBits));
    result = laneBits == 16 ? emitConstantUnsignedDivision<16>(codeGen, dividend, constant.as64(), vectorBits, remainder)
                            : emitConstantUnsignedDivision<32>(codeGen, dividend, constant.as64(), vectorBits, remainder);
    return Result::Continue;
}

namespace
{
    // Shift by an immediate count. Byte lanes use word shifts and masks
    // to remove bits that crossed lane boundaries.
    MicroReg emitLaneShiftImm(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, uint32_t count, bool shiftLeft)
    {
        const uint32_t laneBits = laneBitsOf(laneType);
        SWC_ASSERT(count < laneBits);
        if (!count)
            return valueReg;

        // Byte lanes have no packed shift: they shift as words, and the mask drops
        // the bits that crossed into the neighbouring byte.
        const uint32_t shiftBits = laneBits == 8 ? 16 : laneBits;

        MicroOp op;
        switch (shiftBits)
        {
            case 16:
                op = shiftLeft ? MicroOp::VecShiftLeft16 : MicroOp::VecShiftRight16;
                break;
            case 32:
                op = shiftLeft ? MicroOp::VecShiftLeft32 : MicroOp::VecShiftRight32;
                break;
            default:
                op = shiftLeft ? MicroOp::VecShiftLeft64 : MicroOp::VecShiftRight64;
                break;
        }

        const MicroReg shiftedReg = emitVecBinaryImm(codeGen, valueReg, count, op);
        if (laneBits != 8)
            return shiftedReg;

        const uint64_t keep = shiftLeft ? (0xFFull << count) & 0xFFull : 0xFFull >> count;
        return emitVecBinary(codeGen, shiftedReg, repeatedConstant(codeGen, 1, keep), MicroOp::VecAnd);
    }
}

MicroReg CodeGenVectorHelpers::emitConstantShift(CodeGen& codeGen, TokenId tokId, MicroReg valueReg, const TypeInfo& laneType, AstNodeRef countOperandRef, MicroOpBits vectorBits)
{
    const bool shiftLeft = tokId == TokenId::SymLowerLower;
    SWC_ASSERT(shiftLeft || tokId == TokenId::SymGreaterGreater);
    if (!countOperandRef.isValid())
        return MicroReg::invalid();

    const SemaNodeView countView = codeGen.viewConstant(countOperandRef);
    if (!countView.hasConstant())
        return MicroReg::invalid();

    const ConstantValue& countConst = *countView.cst();
    if (!countConst.isInt())
        return MicroReg::invalid();

    // Keep zero and out-of-range counts on the vector-register path, which
    // implements their language-defined behavior.
    const ApsInt&  amount   = countConst.getInt();
    const uint32_t laneBits = laneBitsOf(laneType);
    if (amount.isNegative() || !amount.fits64() || amount.as64() == 0 || amount.as64() >= laneBits)
        return MicroReg::invalid();

    const auto count = static_cast<uint32_t>(amount.as64());
    if (vectorBits == MicroOpBits::B256)
    {
        if (laneBits == 8)
        {
            if (!shiftLeft && laneType.isIntSigned())
                return MicroReg::invalid();

            const MicroReg upper = upperHalf(codeGen, valueReg);
            const MicroReg low   = emitLaneShiftImm(codeGen, valueReg, laneType, count, shiftLeft);
            const MicroReg high  = emitLaneShiftImm(codeGen, upper, laneType, count, shiftLeft);
            return combineHalves(codeGen, low, high);
        }

        const bool signedRight = !shiftLeft && laneType.isIntSigned();
        if (signedRight && laneBits == 64)
            return MicroReg::invalid();

        MicroOp op;
        switch (laneBits)
        {
            case 16:
                op = shiftLeft ? MicroOp::VecShiftLeft16 : signedRight ? MicroOp::VecShiftRightA16
                                                                       : MicroOp::VecShiftRight16;
                break;
            case 32:
                op = shiftLeft ? MicroOp::VecShiftLeft32 : signedRight ? MicroOp::VecShiftRightA32
                                                                       : MicroOp::VecShiftRight32;
                break;
            default: op = shiftLeft ? MicroOp::VecShiftLeft64 : MicroOp::VecShiftRight64; break;
        }
        const MicroReg result = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpBinaryRegRegImm(result, valueReg, ApInt(count, 8), op, vectorBits);
        return result;
    }

    if (shiftLeft || !laneType.isIntSigned())
        return emitLaneShiftImm(codeGen, valueReg, laneType, count, shiftLeft);

    // Only word and dword lanes have an immediate arithmetic right shift.
    switch (laneBits)
    {
        case 16: return emitVecBinaryImm(codeGen, valueReg, count, MicroOp::VecShiftRightA16);
        case 32: return emitVecBinaryImm(codeGen, valueReg, count, MicroOp::VecShiftRightA32);
        default: return MicroReg::invalid();
    }
}

MicroReg CodeGenVectorHelpers::emitRotateImm(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, uint32_t count, bool rotateLeft, MicroOpBits vectorBits)
{
    const uint32_t laneBits  = laneBitsOf(laneType);
    const uint32_t reduced   = count % laneBits;
    const uint32_t leftCount = rotateLeft ? reduced : (laneBits - reduced) % laneBits;
    if (!leftCount)
    {
        // Even a zero rotation publishes a result register separate from the input.
        const MicroReg copyReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitLoadRegReg(copyReg, valueReg, vectorBits);
        return copyReg;
    }

    if (vectorBits == MicroOpBits::B256 && laneBits < 32)
        return perHalf(codeGen, valueReg, [&](MicroReg half) { return emitRotateImm(codeGen, half, laneType, count, rotateLeft); });

    if (vectorBits == MicroOpBits::B256)
    {
        auto&          builder = codeGen.builder();
        const MicroReg result  = codeGen.nextVirtualFloatRegister();
        if (laneBits == 64 && leftCount == 32)
        {
            builder.emitVecShuffleRegRegImm(result, valueReg, 0xB1, vectorBits);
            return result;
        }
        if (leftCount % 8 == 0)
        {
            std::array<uint8_t, 32> bytes{};
            for (uint32_t i = 0; i < bytes.size(); ++i)
            {
                const uint32_t withinHalf = i % 16;
                const uint32_t laneBytes  = laneBits / 8;
                const uint32_t lane       = withinHalf - withinHalf % laneBytes;
                bytes[i]                  = static_cast<uint8_t>(lane + ((withinHalf + laneBytes - leftCount / 8) % laneBytes));
            }
            const auto type  = codeGen.typeMgr().addType(TypeInfo::makeSimd(codeGen.typeMgr().typeU32(), 8));
            const auto table = loadVectorConstant(codeGen, type, std::as_bytes(std::span{bytes}));
            builder.emitOpBinaryRegRegReg(result, valueReg, table, MicroOp::VecPermB, vectorBits);
            return result;
        }
        const MicroReg left  = codeGen.nextVirtualFloatRegister();
        const MicroReg right = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegImm(left, valueReg, ApInt(leftCount, 8), laneBits == 32 ? MicroOp::VecShiftLeft32 : MicroOp::VecShiftLeft64, vectorBits);
        builder.emitOpBinaryRegRegImm(right, valueReg, ApInt(laneBits - leftCount, 8), laneBits == 32 ? MicroOp::VecShiftRight32 : MicroOp::VecShiftRight64, vectorBits);
        builder.emitOpBinaryRegRegReg(result, left, right, MicroOp::VecOr, vectorBits);
        return result;
    }

    if (laneBits == 64 && leftCount == 32)
    {
        // Exchange the dwords inside each qword without a constant table.
        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitVecShuffleRegRegImm(resultReg, valueReg, 0xB1, MicroOpBits::B128);
        return resultReg;
    }

    if (laneBits == 32 && leftCount == 16)
    {
        // The low and high word shuffles each leave the other half intact.
        const MicroReg lowReg = emitVecBinaryImm(codeGen, valueReg, 0xB1, MicroOp::VecShuffleLow16);
        return emitVecBinaryImm(codeGen, lowReg, 0xB1, MicroOp::VecShuffleHigh16);
    }

    if (leftCount % 8 == 0)
    {
        const uint32_t laneBytes  = laneBits / 8;
        const uint32_t shiftBytes = leftCount / 8;

        std::array<uint8_t, 16> indices{};
        for (uint32_t index = 0; index < 16; ++index)
        {
            const uint32_t lane = index / laneBytes;
            indices[index]      = static_cast<uint8_t>(lane * laneBytes + (index % laneBytes + laneBytes - shiftBytes) % laneBytes);
        }

        return emitVecBinary(codeGen, valueReg, byteTableConstant(codeGen, indices), MicroOp::VecPermB);
    }

    const MicroReg leftReg  = emitLaneShiftImm(codeGen, valueReg, laneType, leftCount, true);
    const MicroReg rightReg = emitLaneShiftImm(codeGen, valueReg, laneType, laneBits - leftCount, false);
    return emitVecBinary(codeGen, leftReg, rightReg, MicroOp::VecOr);
}

MicroReg CodeGenVectorHelpers::emitRotateVar(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroReg countReg, bool rotateLeft, MicroOpBits vectorBits)
{
    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);

    // Reducing both counts modulo the lane width is what lets a zero count
    // return the value: the complementary shift would otherwise empty the lane.
    const MicroReg forwardReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(forwardReg, countReg, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(forwardReg, ApInt(laneBits - 1, 32), MicroOp::And, MicroOpBits::B32);

    const MicroReg backwardReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(backwardReg, ApInt(laneBits, 32), MicroOpBits::B32);
    builder.emitOpBinaryRegReg(backwardReg, forwardReg, MicroOp::Subtract, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(backwardReg, ApInt(laneBits - 1, 32), MicroOp::And, MicroOpBits::B32);

    const MicroReg forwardVecReg  = codeGen.nextVirtualFloatRegister();
    const MicroReg backwardVecReg = codeGen.nextVirtualFloatRegister();
    builder.emitLoadRegReg(forwardVecReg, forwardReg, MicroOpBits::B32);
    builder.emitLoadRegReg(backwardVecReg, backwardReg, MicroOpBits::B32);

    const MicroReg leftCountReg  = rotateLeft ? forwardVecReg : backwardVecReg;
    const MicroReg rightCountReg = rotateLeft ? backwardVecReg : forwardVecReg;
    const MicroReg leftPartReg   = emitVariableShift(codeGen, TokenId::SymLowerLower, valueReg, leftCountReg, laneType, vectorBits);
    const MicroReg rightPartReg  = emitVariableShift(codeGen, TokenId::SymGreaterGreater, valueReg, rightCountReg, laneType, vectorBits);
    const MicroReg result        = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(result, leftPartReg, rightPartReg, MicroOp::VecOr, vectorBits);
    return result;
}

MicroReg CodeGenVectorHelpers::emitPopCount(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, valueReg, [&](MicroReg half) { return emitPopCount(codeGen, half, laneType); });

    const uint32_t laneBits = laneBitsOf(laneType);
    const MicroReg bytesReg = emitBytePopCount(codeGen, valueReg);
    if (laneBits == 8)
        return bytesReg;

    // Eight bytes of counts never exceed 64, so the sum of absolute
    // differences against zero is the whole qword reduction.
    if (laneBits == 64)
    {
        const MicroReg zeroReg = emitVecBinary(codeGen, valueReg, valueReg, MicroOp::VecXor);
        return emitVecBinary(codeGen, bytesReg, zeroReg, MicroOp::VecSadU8);
    }

    const MicroReg lowBytesReg  = emitVecBinary(codeGen, bytesReg, repeatedConstant(codeGen, 2, 0x00FF), MicroOp::VecAnd);
    const MicroReg highBytesReg = emitVecBinaryImm(codeGen, bytesReg, 8, MicroOp::VecShiftRight16);
    const MicroReg wordsReg     = emitVecBinary(codeGen, lowBytesReg, highBytesReg, MicroOp::VecAdd16);
    if (laneBits == 16)
        return wordsReg;

    const MicroReg lowWordsReg  = emitVecBinary(codeGen, wordsReg, repeatedConstant(codeGen, 4, 0x0000FFFF), MicroOp::VecAnd);
    const MicroReg highWordsReg = emitVecBinaryImm(codeGen, wordsReg, 16, MicroOp::VecShiftRight32);
    return emitVecBinary(codeGen, lowWordsReg, highWordsReg, MicroOp::VecAdd32);
}

MicroReg CodeGenVectorHelpers::emitCountTrailingZeros(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, valueReg, [&](MicroReg half) { return emitCountTrailingZeros(codeGen, half, laneType); });

    const uint32_t laneBits = laneBitsOf(laneType);
    const MicroOp  subOp    = laneBits == 8 ? MicroOp::VecSub8 : laneBits == 16 ? MicroOp::VecSub16
                                                             : laneBits == 32   ? MicroOp::VecSub32
                                                                                : MicroOp::VecSub64;

    // popcount((x & -x) - 1) counts bits below the lowest set bit. For zero,
    // subtraction yields all-ones and therefore the full lane width.
    const MicroReg zeroReg    = emitVecBinary(codeGen, valueReg, valueReg, MicroOp::VecXor);
    const MicroReg negatedReg = emitVecBinary(codeGen, zeroReg, valueReg, subOp);
    const MicroReg lowestReg  = emitVecBinary(codeGen, valueReg, negatedReg, MicroOp::VecAnd);
    const MicroReg belowReg   = emitVecBinary(codeGen, lowestReg, repeatedConstant(codeGen, laneBits / 8, 1), subOp);
    return emitPopCount(codeGen, belowReg, laneType);
}

MicroReg CodeGenVectorHelpers::emitCountLeadingZeros(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, valueReg, [&](MicroReg half) { return emitCountLeadingZeros(codeGen, half, laneType); });

    const uint32_t laneBits = laneBitsOf(laneType);

    // Smearing the highest set bit down turns the count into a population
    // count, and an empty lane smears to zero, whose complement is the width.
    MicroReg smearedReg = valueReg;
    for (uint32_t distance = 1; distance < laneBits; distance *= 2)
    {
        const MicroReg shiftedReg = emitLaneShiftImm(codeGen, smearedReg, laneType, distance, false);
        smearedReg                = emitVecBinary(codeGen, smearedReg, shiftedReg, MicroOp::VecOr);
    }

    return emitPopCount(codeGen, bitwiseNot(codeGen, smearedReg), laneType);
}

MicroReg CodeGenVectorHelpers::emitByteSwap(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    const uint32_t laneBytes = laneBitsOf(laneType) / 8;
    SWC_ASSERT(laneBytes == 2 || laneBytes == 4 || laneBytes == 8);

    std::array<uint8_t, 16> indices{};
    for (uint32_t index = 0; index < 16; ++index)
    {
        const uint32_t lane = index / laneBytes;
        indices[index]      = static_cast<uint8_t>(lane * laneBytes + (laneBytes - 1 - index % laneBytes));
    }

    return emitVecBinary(codeGen, valueReg, byteTableConstant(codeGen, indices, vectorBits), MicroOp::VecPermB, vectorBits);
}

MicroReg CodeGenVectorHelpers::emitFloatAbs(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    const uint32_t laneBits = laneBitsOf(laneType);
    SWC_ASSERT(laneBits == 32 || laneBits == 64);

    // Clearing the sign bit leaves everything else alone, so a NaN keeps its
    // payload and a negative zero becomes a positive one.
    const uint64_t magnitude = laneBits == 32 ? 0x7FFFFFFFull : 0x7FFFFFFFFFFFFFFFull;
    return emitVecBinary(codeGen, valueReg, repeatedConstant(codeGen, laneBits / 8, magnitude, vectorBits), MicroOp::VecAnd, vectorBits);
}

MicroReg CodeGenVectorHelpers::emitMinMax(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType, bool wantMin, MicroOpBits vectorBits)
{
    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);
    const bool     isSigned = laneType.isIntSigned();

    if (!laneType.isFloat() && laneBits == 64)
    {
        // Build 64-bit integer min/max with a comparison mask and byte blend.
        // Seed the destination with right; set mask bytes select left.
        const TokenId  cmpTokId = wantMin ? TokenId::SymLess : TokenId::SymGreater;
        const MicroReg maskReg  = emitCompare(codeGen, cmpTokId, leftReg, rightReg, laneType, vectorBits);
        const MicroReg dstReg   = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegReg(dstReg, rightReg, vectorBits);
        builder.emitOpTernaryRegRegReg(dstReg, leftReg, maskReg, MicroOp::VecBlendVB, vectorBits);
        return dstReg;
    }

    MicroOp op;
    if (laneType.isFloat())
        op = wantMin ? (laneBits == 32 ? MicroOp::VecMinF32 : MicroOp::VecMinF64) : (laneBits == 32 ? MicroOp::VecMaxF32 : MicroOp::VecMaxF64);
    else if (laneBits == 8)
        op = wantMin ? (isSigned ? MicroOp::VecMinS8 : MicroOp::VecMinU8) : (isSigned ? MicroOp::VecMaxS8 : MicroOp::VecMaxU8);
    else if (laneBits == 16)
        op = wantMin ? (isSigned ? MicroOp::VecMinS16 : MicroOp::VecMinU16) : (isSigned ? MicroOp::VecMaxS16 : MicroOp::VecMaxU16);
    else
        op = wantMin ? (isSigned ? MicroOp::VecMinS32 : MicroOp::VecMinU32) : (isSigned ? MicroOp::VecMaxS32 : MicroOp::VecMaxU32);

    const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(dstReg, leftReg, rightReg, op, vectorBits);
    return dstReg;
}

MicroReg CodeGenVectorHelpers::emitLaneReduction(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, LaneReduceKind kind)
{
    MicroBuilder&  builder   = codeGen.builder();
    const uint32_t laneBytes = laneBitsOf(laneType) / 8;

    // Fold upper halves into lower halves with byte shifts and lane operations.
    // This keeps the balanced reduction tree entirely in registers.
    MicroReg accReg = valueReg;
    for (uint32_t distance = 8; distance >= laneBytes; distance /= 2)
    {
        const MicroReg upperReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegImm(upperReg, accReg, ApInt(distance, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128);

        if (kind == LaneReduceKind::Min || kind == LaneReduceKind::Max)
        {
            accReg = emitMinMax(codeGen, accReg, upperReg, laneType, kind == LaneReduceKind::Min);
            continue;
        }

        TokenId opTokId = TokenId::SymPlus;
        if (kind == LaneReduceKind::And)
            opTokId = TokenId::SymAmpersand;
        else if (kind == LaneReduceKind::Or)
            opTokId = TokenId::SymPipe;
        else if (kind == LaneReduceKind::Xor)
            opTokId = TokenId::SymCircumflex;

        const MicroReg stepReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(stepReg, accReg, upperReg, binaryMicroOpForLane(opTokId, laneType), MicroOpBits::B128);
        accReg = stepReg;
    }

    return accReg;
}

MicroReg CodeGenVectorHelpers::emitExtractLaneZero(CodeGen& codeGen, MicroReg vectorReg, const TypeInfo& laneType)
{
    // A scalar float already lives in the low lane of a vector register, so
    // the reduction result is the value.
    if (laneType.isFloat())
        return vectorReg;

    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t laneBits = laneBitsOf(laneType);
    const bool     isSigned = laneType.isIntSigned();

    // The move out of the float register file reads 32 bits. Widen narrower
    // lanes first so bits from neighbouring lanes cannot ride along.
    MicroReg srcReg = vectorReg;
    if (laneBits == 8)
    {
        const MicroReg wideReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecUnaryRegReg(wideReg, srcReg, isSigned ? MicroOp::VecWidenLoS8 : MicroOp::VecWidenLoU8, MicroOpBits::B128);
        srcReg = wideReg;
    }

    if (laneBits <= 16)
    {
        const MicroReg wideReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecUnaryRegReg(wideReg, srcReg, isSigned ? MicroOp::VecWidenLoS16 : MicroOp::VecWidenLoU16, MicroOpBits::B128);
        srcReg = wideReg;
    }

    const MicroReg dstReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(dstReg, srcReg, laneBits == 64 ? MicroOpBits::B64 : MicroOpBits::B32);
    return dstReg;
}

MicroReg CodeGenVectorHelpers::emitSumAbsoluteDifferences(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, leftReg, rightReg, [&](MicroReg left, MicroReg right) { return emitSumAbsoluteDifferences(codeGen, left, right, laneType); });

    MicroBuilder& builder = codeGen.builder();

    // Signed bytes reach the unsigned instruction by biasing both sides: the
    // difference of two values shifted by the same amount is unchanged.
    MicroReg left  = leftReg;
    MicroReg right = rightReg;
    if (laneType.isIntSigned())
    {
        const MicroReg biasReg        = repeatedConstant(codeGen, 1, 0x80);
        const MicroReg leftBiasedReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightBiasedReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(leftBiasedReg, leftReg, biasReg, MicroOp::VecXor, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(rightBiasedReg, rightReg, biasReg, MicroOp::VecXor, MicroOpBits::B128);
        left  = leftBiasedReg;
        right = rightBiasedReg;
    }

    const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpBinaryRegRegReg(dstReg, left, right, MicroOp::VecSadU8, MicroOpBits::B128);
    return dstReg;
}

namespace
{
    void fillLaneByteTable(std::array<uint8_t, 16>& outTable, std::span<const uint8_t> laneIndices, uint32_t laneBytes)
    {
        for (uint32_t lane = 0; lane < laneIndices.size(); ++lane)
        {
            for (uint32_t byteIndex = 0; byteIndex < laneBytes; ++byteIndex)
                outTable[lane * laneBytes + byteIndex] = static_cast<uint8_t>(laneIndices[lane] * laneBytes + byteIndex);
        }
    }

    // One pshufd suffices when the byte table permutes whole 32-bit lanes.
    bool tryFourLaneControl(std::span<const uint8_t> table, uint8_t& outControl)
    {
        uint8_t control = 0;
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const uint32_t first = table[lane * 4];
            if (first % 4 != 0 || first >= 16)
                return false;

            for (uint32_t byteIndex = 1; byteIndex < 4; ++byteIndex)
            {
                if (table[lane * 4 + byteIndex] != first + byteIndex)
                    return false;
            }

            control = static_cast<uint8_t>(control | ((first / 4) << (lane * 2)));
        }

        outControl = control;
        return true;
    }

    // Map lane indices to source bytes: mask to range, scale by lane size,
    // spread each lane's low byte, then add its internal byte offsets.
    MicroReg emitLaneIndexByteTable(CodeGen& codeGen, MicroReg patternReg, const TypeInfo& laneType, uint32_t laneCountMask)
    {
        const uint32_t laneBytes = laneBitsOf(laneType) / 8;
        const MicroReg maskedReg = emitVecBinary(codeGen, patternReg, repeatedConstant(codeGen, laneBytes, laneCountMask), MicroOp::VecAnd);
        if (laneBytes == 1)
            return maskedReg;

        const uint32_t shift    = laneBytes == 2 ? 1 : laneBytes == 4 ? 2
                                                                      : 3;
        const MicroReg scaleReg = emitLaneShiftImm(codeGen, maskedReg, laneType, shift, true);

        std::array<uint8_t, 16> spread{};
        std::array<uint8_t, 16> offsets{};
        for (uint32_t byteIndex = 0; byteIndex < 16; ++byteIndex)
        {
            spread[byteIndex]  = static_cast<uint8_t>((byteIndex / laneBytes) * laneBytes);
            offsets[byteIndex] = static_cast<uint8_t>(byteIndex % laneBytes);
        }

        const MicroReg spreadReg = emitVecBinary(codeGen, scaleReg, byteTableConstant(codeGen, spread), MicroOp::VecPermB);
        return emitVecBinary(codeGen, spreadReg, byteTableConstant(codeGen, offsets), MicroOp::VecAdd8);
    }

    // Select from the first vector for indices < 16 and the second for < 32.
    // Larger indices produce zero.
    MicroReg emitTwoSourceByteSelect(CodeGen& codeGen, MicroReg firstReg, MicroReg secondReg, MicroReg tableReg, const TypeInfo& byteLaneType)
    {
        const MicroReg signBitReg = repeatedConstant(codeGen, 1, 0x80);
        const MicroReg lowLimit   = repeatedConstant(codeGen, 1, 15);
        const MicroReg highLimit  = repeatedConstant(codeGen, 1, 31);

        const MicroReg fromSecondReg = CodeGenVectorHelpers::emitCompare(codeGen, TokenId::SymGreater, tableReg, lowLimit, byteLaneType);
        const MicroReg outOfRangeReg = CodeGenVectorHelpers::emitCompare(codeGen, TokenId::SymGreater, tableReg, highLimit, byteLaneType);

        const MicroReg firstTableReg = emitVecBinary(codeGen, tableReg, emitVecBinary(codeGen, fromSecondReg, signBitReg, MicroOp::VecAnd), MicroOp::VecOr);

        const MicroReg loweredReg       = emitVecBinary(codeGen, tableReg, repeatedConstant(codeGen, 1, 16), MicroOp::VecSub8);
        const MicroReg fromFirstReg     = emitVecBinary(codeGen, fromSecondReg, signBitReg, MicroOp::VecAndNot);
        const MicroReg outOfRangeBitReg = emitVecBinary(codeGen, outOfRangeReg, signBitReg, MicroOp::VecAnd);
        const MicroReg secondTableReg   = emitVecBinary(codeGen, emitVecBinary(codeGen, loweredReg, fromFirstReg, MicroOp::VecOr), outOfRangeBitReg, MicroOp::VecOr);

        const MicroReg firstPartReg  = emitVecBinary(codeGen, firstReg, firstTableReg, MicroOp::VecPermB);
        const MicroReg secondPartReg = emitVecBinary(codeGen, secondReg, secondTableReg, MicroOp::VecPermB);
        return emitVecBinary(codeGen, firstPartReg, secondPartReg, MicroOp::VecOr);
    }
}

MicroReg CodeGenVectorHelpers::emitConstantShuffle(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& laneType, std::span<const uint8_t> laneIndices)
{
    const uint32_t          laneBytes = laneBitsOf(laneType) / 8;
    std::array<uint8_t, 16> table{};
    fillLaneByteTable(table, laneIndices, laneBytes);

    // A permutation of 32-bit lanes is one immediate instruction; anything
    // else is one dynamic permute against a constant table.
    uint8_t control = 0;
    if (tryFourLaneControl(table, control))
    {
        const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitVecShuffleRegRegImm(dstReg, valueReg, control, MicroOpBits::B128);
        return dstReg;
    }

    return emitVecBinary(codeGen, valueReg, byteTableConstant(codeGen, table), MicroOp::VecPermB);
}

MicroReg CodeGenVectorHelpers::emitDynamicShuffle(CodeGen& codeGen, MicroReg valueReg, MicroReg patternReg, const TypeInfo& laneType)
{
    const uint32_t laneCount = 16 / (laneBitsOf(laneType) / 8);
    const MicroReg tableReg  = emitLaneIndexByteTable(codeGen, patternReg, laneType, laneCount - 1);
    return emitVecBinary(codeGen, valueReg, tableReg, MicroOp::VecPermB);
}

MicroReg CodeGenVectorHelpers::emitConstantShuffle2(CodeGen& codeGen, MicroReg firstReg, MicroReg secondReg, const TypeInfo& laneType, std::span<const uint8_t> laneIndices)
{
    const uint32_t laneBytes = laneBitsOf(laneType) / 8;
    const uint32_t laneCount = 16 / laneBytes;

    // A pattern confined to one source needs only that source's permutation.
    bool usesFirst  = false;
    bool usesSecond = false;
    for (uint32_t lane = 0; lane < laneCount; ++lane)
    {
        if (laneIndices[lane] < laneCount)
            usesFirst = true;
        else
            usesSecond = true;
    }

    if (!usesSecond)
        return emitConstantShuffle(codeGen, firstReg, laneType, laneIndices);

    std::array<uint8_t, 16> lowered{};
    for (uint32_t lane = 0; lane < laneCount; ++lane)
        lowered[lane] = static_cast<uint8_t>(laneIndices[lane] - laneCount);
    if (!usesFirst)
        return emitConstantShuffle(codeGen, secondReg, laneType, {lowered.data(), laneCount});

    // shufps fills the result's low half from the first source and high half from the second.
    if (laneBytes == 4 && laneIndices[0] < 4 && laneIndices[1] < 4 && laneIndices[2] >= 4 && laneIndices[3] >= 4)
    {
        const uint8_t  control = static_cast<uint8_t>(laneIndices[0] | (laneIndices[1] << 2) | ((laneIndices[2] - 4) << 4) | ((laneIndices[3] - 4) << 6));
        const MicroReg dstReg  = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitOpTernaryRegRegRegImm(dstReg, firstReg, secondReg, control, MicroOp::VecShufF32, MicroOpBits::B128);
        return dstReg;
    }

    // Otherwise both sources are permuted against a constant table whose
    // out-of-range bytes select nothing, and the halves merge.
    std::array<uint8_t, 16> firstTable{};
    std::array<uint8_t, 16> secondTable{};
    for (uint32_t lane = 0; lane < laneCount; ++lane)
    {
        const bool fromFirst = laneIndices[lane] < laneCount;
        for (uint32_t byteIndex = 0; byteIndex < laneBytes; ++byteIndex)
        {
            const uint32_t position = lane * laneBytes + byteIndex;
            firstTable[position]    = fromFirst ? static_cast<uint8_t>(laneIndices[lane] * laneBytes + byteIndex) : 0x80;
            secondTable[position]   = fromFirst ? 0x80 : static_cast<uint8_t>(lowered[lane] * laneBytes + byteIndex);
        }
    }

    const MicroReg firstPartReg  = emitVecBinary(codeGen, firstReg, byteTableConstant(codeGen, firstTable), MicroOp::VecPermB);
    const MicroReg secondPartReg = emitVecBinary(codeGen, secondReg, byteTableConstant(codeGen, secondTable), MicroOp::VecPermB);
    return emitVecBinary(codeGen, firstPartReg, secondPartReg, MicroOp::VecOr);
}

MicroReg CodeGenVectorHelpers::emitDynamicShuffle2(CodeGen& codeGen, MicroReg firstReg, MicroReg secondReg, MicroReg patternReg, const TypeInfo& laneType, const TypeInfo& byteLaneType)
{
    const uint32_t laneCount = 16 / (laneBitsOf(laneType) / 8);
    const MicroReg tableReg  = emitLaneIndexByteTable(codeGen, patternReg, laneType, laneCount * 2 - 1);
    return emitTwoSourceByteSelect(codeGen, firstReg, secondReg, tableReg, byteLaneType);
}

MicroReg CodeGenVectorHelpers::emitConstantAlign(CodeGen& codeGen, MicroReg lowReg, MicroReg highReg, uint32_t count, MicroOpBits vectorBits)
{
    MicroBuilder& builder = codeGen.builder();
    if (!count)
    {
        const MicroReg copyReg = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegReg(copyReg, lowReg, vectorBits);
        return copyReg;
    }

    if (count >= 32)
    {
        const MicroReg zeroReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpBinaryRegRegReg(zeroReg, lowReg, lowReg, MicroOp::VecXor, vectorBits);
        return zeroReg;
    }

    // palignr places the first source above the second and slides the window down; the
    // 256-bit form does the same in each 128-bit half.
    const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
    builder.emitOpTernaryRegRegRegImm(dstReg, highReg, lowReg, static_cast<uint8_t>(count), MicroOp::VecAlignR, vectorBits);
    return dstReg;
}

MicroReg CodeGenVectorHelpers::emitDynamicAlign(CodeGen& codeGen, MicroReg lowReg, MicroReg highReg, MicroReg countReg, const TypeInfo& byteLaneType, MicroOpBits vectorBits)
{
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, lowReg, highReg, [&](MicroReg low, MicroReg high) { return emitDynamicAlign(codeGen, low, high, countReg, byteLaneType); });

    // Number 16 bytes starting at count. Saturating addition keeps large counts
    // out of range instead of wrapping them back into the window.
    const MicroReg countVecReg = splatScalarLane(codeGen, countReg, byteLaneType);

    std::array<uint8_t, 16> offsets{};
    for (uint32_t byteIndex = 0; byteIndex < 16; ++byteIndex)
        offsets[byteIndex] = static_cast<uint8_t>(byteIndex);

    const MicroReg tableReg = emitVecBinary(codeGen, countVecReg, byteTableConstant(codeGen, offsets), MicroOp::VecSatAddU8);
    return emitTwoSourceByteSelect(codeGen, lowReg, highReg, tableReg, byteLaneType);
}

namespace
{
    // Widen both byte halves to exact 16-bit products, then retain their high
    // bytes. Those shifted lanes fit in 0..255, so packing cannot saturate.
    MicroReg emitMultiplyHigh8(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, bool isSigned)
    {
        MicroBuilder& builder = codeGen.builder();
        const MicroOp widenOp = isSigned ? MicroOp::VecWidenLoS8 : MicroOp::VecWidenLoU8;

        const MicroReg leftHighBytesReg  = emitVecBinaryImm(codeGen, leftReg, 8, MicroOp::VecShiftRightBytes);
        const MicroReg rightHighBytesReg = emitVecBinaryImm(codeGen, rightReg, 8, MicroOp::VecShiftRightBytes);

        const MicroReg leftLowWideReg   = codeGen.nextVirtualFloatRegister();
        const MicroReg leftHighWideReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightLowWideReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightHighWideReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecUnaryRegReg(leftLowWideReg, leftReg, widenOp, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(leftHighWideReg, leftHighBytesReg, widenOp, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(rightLowWideReg, rightReg, widenOp, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(rightHighWideReg, rightHighBytesReg, widenOp, MicroOpBits::B128);

        const MicroReg lowProductReg  = emitVecBinary(codeGen, leftLowWideReg, rightLowWideReg, MicroOp::VecMul16);
        const MicroReg highProductReg = emitVecBinary(codeGen, leftHighWideReg, rightHighWideReg, MicroOp::VecMul16);

        const MicroReg lowShiftedReg  = emitVecBinaryImm(codeGen, lowProductReg, 8, MicroOp::VecShiftRight16);
        const MicroReg highShiftedReg = emitVecBinaryImm(codeGen, highProductReg, 8, MicroOp::VecShiftRight16);
        return emitVecBinary(codeGen, lowShiftedReg, highShiftedReg, MicroOp::VecPackUS16);
    }

    // Widening multiplication covers even lanes only; shift operands for the
    // odd products. Their high halves occupy odd 32-bit lanes, so gather and
    // reorder those halves to restore the original lane order.
    MicroReg emitMultiplyHigh32(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, bool isSigned)
    {
        MicroBuilder& builder = codeGen.builder();
        const MicroOp wideOp  = isSigned ? MicroOp::VecMulS32Wide : MicroOp::VecMulU32Wide;

        const MicroReg evenReg     = emitVecBinary(codeGen, leftReg, rightReg, wideOp);
        const MicroReg leftOddReg  = emitVecBinaryImm(codeGen, leftReg, 32, MicroOp::VecShiftRight64);
        const MicroReg rightOddReg = emitVecBinaryImm(codeGen, rightReg, 32, MicroOp::VecShiftRight64);
        const MicroReg oddReg      = emitVecBinary(codeGen, leftOddReg, rightOddReg, wideOp);

        const MicroReg gatheredReg = codeGen.nextVirtualFloatRegister();
        builder.emitOpTernaryRegRegRegImm(gatheredReg, evenReg, oddReg, 0xDD, MicroOp::VecShufF32, MicroOpBits::B128);

        const MicroReg resultReg = codeGen.nextVirtualFloatRegister();
        builder.emitVecShuffleRegRegImm(resultReg, gatheredReg, 0xD8, MicroOpBits::B128);
        return resultReg;
    }

    // Assemble high 64-bit products from four 32x32 partial products. Sum the
    // middle column separately to preserve its carry out of bit 63.
    MicroReg emitMultiplyHigh64(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, bool isSigned)
    {
        const MicroReg leftHighReg  = emitVecBinaryImm(codeGen, leftReg, 32, MicroOp::VecShiftRight64);
        const MicroReg rightHighReg = emitVecBinaryImm(codeGen, rightReg, 32, MicroOp::VecShiftRight64);

        // The widening product reads the low 32 bits of every lane, so the two
        // halves of each operand need no masking of their own.
        const MicroReg lowLowReg   = emitVecBinary(codeGen, leftReg, rightReg, MicroOp::VecMulU32Wide);
        const MicroReg lowHighReg  = emitVecBinary(codeGen, leftReg, rightHighReg, MicroOp::VecMulU32Wide);
        const MicroReg highLowReg  = emitVecBinary(codeGen, leftHighReg, rightReg, MicroOp::VecMulU32Wide);
        const MicroReg highHighReg = emitVecBinary(codeGen, leftHighReg, rightHighReg, MicroOp::VecMulU32Wide);

        const MicroReg lowMaskReg    = repeatedConstant(codeGen, 8, 0xFFFFFFFF);
        const MicroReg lowLowHighReg = emitVecBinaryImm(codeGen, lowLowReg, 32, MicroOp::VecShiftRight64);
        const MicroReg lowHighLowReg = emitVecBinary(codeGen, lowHighReg, lowMaskReg, MicroOp::VecAnd);
        const MicroReg highLowLowReg = emitVecBinary(codeGen, highLowReg, lowMaskReg, MicroOp::VecAnd);
        const MicroReg middlePartReg = emitVecBinary(codeGen, lowLowHighReg, lowHighLowReg, MicroOp::VecAdd64);
        const MicroReg middleReg     = emitVecBinary(codeGen, middlePartReg, highLowLowReg, MicroOp::VecAdd64);

        const MicroReg lowHighHighReg = emitVecBinaryImm(codeGen, lowHighReg, 32, MicroOp::VecShiftRight64);
        const MicroReg highLowHighReg = emitVecBinaryImm(codeGen, highLowReg, 32, MicroOp::VecShiftRight64);
        const MicroReg middleCarryReg = emitVecBinaryImm(codeGen, middleReg, 32, MicroOp::VecShiftRight64);

        MicroReg resultReg = emitVecBinary(codeGen, highHighReg, lowHighHighReg, MicroOp::VecAdd64);
        resultReg          = emitVecBinary(codeGen, resultReg, highLowHighReg, MicroOp::VecAdd64);
        resultReg          = emitVecBinary(codeGen, resultReg, middleCarryReg, MicroOp::VecAdd64);
        if (!isSigned)
            return resultReg;

        // Unsigned interpretation adds 2^64 to each negative operand. Correct the
        // high half by subtracting the other operand for each negative input.
        const MicroReg zeroReg      = emitVecBinary(codeGen, leftReg, leftReg, MicroOp::VecXor);
        const MicroReg leftSignReg  = emitVecBinary(codeGen, zeroReg, leftReg, MicroOp::VecCmpGtS64);
        const MicroReg rightSignReg = emitVecBinary(codeGen, zeroReg, rightReg, MicroOp::VecCmpGtS64);

        resultReg = emitVecBinary(codeGen, resultReg, emitVecBinary(codeGen, leftSignReg, rightReg, MicroOp::VecAnd), MicroOp::VecSub64);
        resultReg = emitVecBinary(codeGen, resultReg, emitVecBinary(codeGen, rightSignReg, leftReg, MicroOp::VecAnd), MicroOp::VecSub64);
        return resultReg;
    }
}

MicroReg CodeGenVectorHelpers::emitMultiplyHigh(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, const TypeInfo& laneType, MicroOpBits vectorBits)
{
    const uint32_t laneBits = laneBitsOf(laneType);
    const bool     isSigned = laneType.isIntSigned();
    SWC_ASSERT(!laneType.isFloat());
    if (laneBits == 16)
        return emitVecBinary(codeGen, leftReg, rightReg, isSigned ? MicroOp::VecMulHiS16 : MicroOp::VecMulHiU16, vectorBits);
    if (vectorBits == MicroOpBits::B256)
        return perHalf(codeGen, leftReg, rightReg, [&](MicroReg left, MicroReg right) { return emitMultiplyHigh(codeGen, left, right, laneType); });

    switch (laneBits)
    {
        case 8:
            return emitMultiplyHigh8(codeGen, leftReg, rightReg, isSigned);
        case 16:
            return emitVecBinary(codeGen, leftReg, rightReg, isSigned ? MicroOp::VecMulHiS16 : MicroOp::VecMulHiU16);
        case 32:
            return emitMultiplyHigh32(codeGen, leftReg, rightReg, isSigned);
        default:
            return emitMultiplyHigh64(codeGen, leftReg, rightReg, isSigned);
    }
}

SWC_END_NAMESPACE();
