#pragma once
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroTypes.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Sema/Type/TypeInfo.h"

SWC_BEGIN_NAMESPACE();

namespace CodeGenScalarConversion
{
    inline void convertOperand(CodeGen& codeGen, MicroReg& outReg, const TypeInfo& srcType, MicroOpBits srcBits, MicroOpBits dstBits)
    {
        const MicroReg dstReg  = codeGen.nextVirtualIntRegister();
        MicroBuilder&  builder = codeGen.builder();
        if (srcBits == dstBits || getNumBits(srcBits) > getNumBits(dstBits))
        {
            builder.emitLoadRegReg(dstReg, outReg, dstBits);
            outReg = dstReg;
            return;
        }

        if (srcType.isIntSigned())
            builder.emitLoadSignedExtendRegReg(dstReg, outReg, dstBits, srcBits);
        else
            builder.emitLoadZeroExtendRegReg(dstReg, outReg, dstBits, srcBits);

        outReg = dstReg;
    }

    struct ScalarOperand
    {
        const TypeInfo* type = nullptr;
        MicroOpBits     bits = MicroOpBits::Zero;
    };

    // Converts outReg between integer and float scalars, as an operand of type 'src' read as 'dst'.
    // False when the pair is not a scalar conversion, with outReg untouched.
    inline bool tryConvertScalarOperand(CodeGen& codeGen, MicroReg& outReg, const ScalarOperand& src, const ScalarOperand& dst, TypeRef dstTypeRef)
    {
        const TypeInfo&   srcType = *src.type;
        const TypeInfo&   dstType = *dst.type;
        const MicroOpBits srcBits = src.bits;
        const MicroOpBits dstBits = dst.bits;

        MicroBuilder& builder = codeGen.builder();

        if (srcType.isIntLike() && dstType.isIntLike())
        {
            convertOperand(codeGen, outReg, srcType, srcBits, dstBits);
            return true;
        }

        if (srcType.isIntLike() && dstType.isFloat())
        {
            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            CodeGenMemoryHelpers::emitConvertIntToFloat(codeGen, dstReg, outReg, srcBits, dstBits, !srcType.isIntSigned());
            outReg = dstReg;
            return true;
        }

        if (srcType.isFloat() && dstType.isFloat())
        {
            if (srcBits == dstBits)
                return true;

            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            builder.emitClearReg(dstReg, dstBits);
            builder.emitOpBinaryRegReg(dstReg, outReg, MicroOp::ConvertFloatToFloat, srcBits);
            outReg = dstReg;
            return true;
        }

        return false;
    }

    // A fresh register holding the numeric operand 'payload', read as a value of 'type'.
    inline MicroReg loadOperand(CodeGen& codeGen, const CodeGenNodePayload& payload, const TypeInfo& type)
    {
        const MicroReg    result = codeGen.nextVirtualRegisterForType(type.typeRef(), type);
        const MicroOpBits opBits = CodeGenTypeHelpers::numericBits(type);
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroBuilder& builder = codeGen.builder();
        if (payload.isAddress())
            builder.emitLoadRegMem(result, payload.reg, 0, opBits);
        else
            builder.emitLoadRegReg(result, payload.reg, opBits);
        return result;
    }

    // A fresh register holding the numeric operand 'operandRef', converted to 'resultTypeRef'.
    inline MicroReg materializeOperand(CodeGen& codeGen, AstNodeRef operandRef, TypeRef resultTypeRef)
    {
        const CodeGenNodePayload& payload    = codeGen.payload(operandRef);
        const TypeRef             srcTypeRef = CodeGenExprView::payloadTypeRef(codeGen, payload, operandRef);
        const TypeInfo&           srcType    = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), srcTypeRef);
        MicroReg                  result     = loadOperand(codeGen, payload, srcType);
        if (srcTypeRef == resultTypeRef)
            return result;

        const TypeInfo& dstType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), resultTypeRef);
        if (srcType.typeRef() == dstType.typeRef())
            return result;

        const MicroOpBits dstBits = CodeGenTypeHelpers::numericBits(dstType);
        SWC_ASSERT(dstBits != MicroOpBits::Zero);
        if (!tryConvertScalarOperand(codeGen, result, {&srcType, CodeGenTypeHelpers::numericBits(srcType)}, {&dstType, dstBits}, dstType.typeRef()))
            SWC_INTERNAL_ERROR();
        return result;
    }
}

SWC_END_NAMESPACE();
