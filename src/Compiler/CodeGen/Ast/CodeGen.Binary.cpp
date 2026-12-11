#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenPointerIndex.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenVectorHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    enum class BinaryEncodingKind : uint8_t
    {
        IntLike,
        Float,
        PointerOffset,
        PointerDiff,
        Vector,
    };

    struct BinaryEncodeContext
    {
        const CodeGenNodePayload* leftPayload  = nullptr;
        const CodeGenNodePayload* rightPayload = nullptr;

        TypeRef leftOperandTypeRef  = TypeRef::invalid();
        TypeRef rightOperandTypeRef = TypeRef::invalid();
        TypeRef resultTypeRef       = TypeRef::invalid();
        TypeRef operationTypeRef    = TypeRef::invalid();

        BinaryEncodingKind encodingKind  = BinaryEncodingKind::IntLike;
        uint64_t           pointerStride = 0;
    };

    BinaryEncodingKind resolveBinaryEncodingKind(TokenId tokId, const TypeInfo& leftType, const TypeInfo& rightType)
    {
        switch (tokId)
        {
            case TokenId::SymPlus:
                if ((leftType.isAnyPointer() && rightType.isScalarNumeric()) ||
                    (leftType.isScalarNumeric() && rightType.isAnyPointer()))
                    return BinaryEncodingKind::PointerOffset;
                break;

            case TokenId::SymMinus:
                if (leftType.isAnyPointer() && rightType.isScalarNumeric())
                    return BinaryEncodingKind::PointerOffset;
                if (leftType.isAnyPointer() && rightType.isAnyPointer())
                    return BinaryEncodingKind::PointerDiff;
                break;

            default:
                break;
        }

        if (leftType.isSimd() || rightType.isSimd())
            return BinaryEncodingKind::Vector;

        if (leftType.isFloat())
            return BinaryEncodingKind::Float;

        if (leftType.isIntLike())
            return BinaryEncodingKind::IntLike;

        SWC_UNREACHABLE();
    }

    TypeRef resolveImplicitBinaryOperandSourceTypeRef(CodeGen& codeGen, TypeRef storedSourceTypeRef, TypeRef castResultTypeRef)
    {
        if (!storedSourceTypeRef.isValid())
            return TypeRef::invalid();

        if (castResultTypeRef.isValid() &&
            Cast::indirectValueCastTypeRef(codeGen.sema(), storedSourceTypeRef, castResultTypeRef).isValid())
            return castResultTypeRef;

        return storedSourceTypeRef;
    }

    bool isSubstitutedFloatWideningCast(CodeGen& codeGen, AstNodeRef resolvedOperandRef, const CodeGenNodePayload& operandPayload)
    {
        if (!resolvedOperandRef.isValid())
            return false;

        TypeRef castResultTypeRef = operandPayload.typeRef;
        if (!castResultTypeRef.isValid())
            castResultTypeRef = codeGen.sema().viewStored(resolvedOperandRef, SemaNodeViewPartE::Type).typeRef();
        if (!castResultTypeRef.isValid())
            return false;

        const auto* cast = codeGen.node(resolvedOperandRef).safeCast<AstCastExpr>();
        if (!cast)
            return false;

        const TypeRef storedSourceTypeRef = codeGen.sema().viewStored(cast->nodeExprRef, SemaNodeViewPartE::Type).typeRef();
        if (!storedSourceTypeRef.isValid())
            return false;

        const TypeInfo& sourceType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), storedSourceTypeRef);
        const TypeInfo& resultType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), castResultTypeRef);
        if (!sourceType.isFloat() || !resultType.isFloat())
            return false;

        return sourceType.payloadFloatBits() < resultType.payloadFloatBits();
    }

    SemaNodeView resolveBinaryOperandSemanticView(CodeGen& codeGen, AstNodeRef operandRef)
    {
        const AstNode& operand = codeGen.node(operandRef);
        if (operand.is(AstNodeId::CastExpr) || operand.is(AstNodeId::AsCastExpr))
        {
            const SemaNodeView storedView = codeGen.sema().viewStored(operandRef, SemaNodeViewPartE::Type);
            if (storedView.typeRef().isValid())
                return storedView;
        }

        return codeGen.viewType(operandRef);
    }

    TypeRef resolveBinaryOperandSourceTypeRef(CodeGen& codeGen, AstNodeRef operandRef, const SemaNodeView& operandView, const CodeGenNodePayload& operandPayload)
    {
        const AstNodeRef resolvedOperandRef = codeGen.resolvedNodeRef(operandRef);
        if (resolvedOperandRef.isValid() &&
            resolvedOperandRef != operandRef &&
            isSubstitutedFloatWideningCast(codeGen, resolvedOperandRef, operandPayload))
        {
            if (operandPayload.typeRef.isValid())
                return operandPayload.typeRef;

            const TypeRef storedResolvedTypeRef = codeGen.sema().viewStored(resolvedOperandRef, SemaNodeViewPartE::Type).typeRef();
            if (storedResolvedTypeRef.isValid())
                return storedResolvedTypeRef;

            return operandView.typeRef();
        }

        const AstNode& operand = codeGen.node(operandRef);
        if (operand.is(AstNodeId::CastExpr))
        {
            const auto& castNode = operand.cast<AstCastExpr>();
            if (!castNode.hasFlag(AstCastExprFlagsE::Explicit) && castNode.nodeExprRef.isValid())
            {
                const TypeRef storedSourceTypeRef = codeGen.sema().viewStored(castNode.nodeExprRef, SemaNodeViewPartE::Type).typeRef();
                if (storedSourceTypeRef.isValid())
                    return resolveImplicitBinaryOperandSourceTypeRef(codeGen, storedSourceTypeRef, operandPayload.typeRef);
            }

            if (operandPayload.typeRef.isValid())
                return operandPayload.typeRef;
        }
        else if (operand.is(AstNodeId::AsCastExpr) && operandPayload.typeRef.isValid())
        {
            return operandPayload.typeRef;
        }

        const TypeRef storedTypeRef = codeGen.sema().viewStored(operandRef, SemaNodeViewPartE::Type).typeRef();
        if (storedTypeRef.isValid())
        {
            return storedTypeRef;
        }

        if (operandPayload.typeRef.isValid())
            return operandPayload.typeRef;

        return operandView.typeRef();
    }

    BinaryEncodeContext buildBinaryEncodeContext(CodeGen& codeGen, const AstBinaryExpr& node, TokenId tokId)
    {
        BinaryEncodeContext ctx;
        const TypeManager&  typeMgr = codeGen.typeMgr();

        const SemaNodeView leftView  = resolveBinaryOperandSemanticView(codeGen, node.nodeLeftRef);
        const SemaNodeView rightView = resolveBinaryOperandSemanticView(codeGen, node.nodeRightRef);
        SWC_ASSERT(leftView.type() && rightView.type());

        ctx.leftPayload  = &codeGen.payload(node.nodeLeftRef);
        ctx.rightPayload = &codeGen.payload(node.nodeRightRef);

        ctx.leftOperandTypeRef  = resolveBinaryOperandSourceTypeRef(codeGen, node.nodeLeftRef, leftView, *ctx.leftPayload);
        ctx.rightOperandTypeRef = resolveBinaryOperandSourceTypeRef(codeGen, node.nodeRightRef, rightView, *ctx.rightPayload);
        ctx.leftOperandTypeRef  = typeMgr.unwrapAliasEnum(codeGen.ctx(), ctx.leftOperandTypeRef);
        ctx.rightOperandTypeRef = typeMgr.unwrapAliasEnum(codeGen.ctx(), ctx.rightOperandTypeRef);

        const TypeInfo* resultTypeInfo = codeGen.curViewType().type();
        if (codeGen.resolvedNodeRef(codeGen.curNodeRef()) != codeGen.curNodeRef())
        {
            const TypeInfo* storedResultType = codeGen.sema().viewStored(codeGen.curNodeRef(), SemaNodeViewPartE::Type).type();
            if (storedResultType)
                resultTypeInfo = storedResultType;
        }
        SWC_ASSERT(resultTypeInfo);
        ctx.resultTypeRef = resultTypeInfo->typeRef();

        const TypeInfo& leftSemanticType = SemaHelpers::aliasEnumType(codeGen.sema(), leftView);
        const TypeInfo* operationType    = &leftSemanticType;
        const TypeInfo& resultType       = *resultTypeInfo;
        const bool      resultIsBool     = resultType.isBool();
        if (!resultIsBool && resultType.isScalarNumeric() && leftSemanticType.isScalarNumeric())
        {
            const MicroOpBits resultBits = CodeGenTypeHelpers::numericOrBoolBits(resultType);
            const MicroOpBits opBits     = CodeGenTypeHelpers::numericOrBoolBits(leftSemanticType);
            if (resultType.isFloat() != leftSemanticType.isFloat() || resultBits != opBits)
                operationType = &resultType;
        }

        if (ctx.resultTypeRef.isValid() && resultIsBool)
        {
            const TypeInfo& leftOperandType = typeMgr.get(ctx.leftOperandTypeRef);
            if (leftOperandType.isNumericIntLike())
                operationType = &leftOperandType;
            if (operationType->isNumericIntLike())
                ctx.resultTypeRef = operationType->typeRef();
        }

        ctx.operationTypeRef = operationType->typeRef();
        SWC_ASSERT(ctx.leftOperandTypeRef.isValid());
        SWC_ASSERT(ctx.rightOperandTypeRef.isValid());
        SWC_ASSERT(ctx.resultTypeRef.isValid());
        SWC_ASSERT(ctx.operationTypeRef.isValid());

        const TypeInfo& rightSemanticType = SemaHelpers::aliasEnumType(codeGen.sema(), rightView);
        ctx.encodingKind                  = resolveBinaryEncodingKind(tokId, leftSemanticType, rightSemanticType);
        if (ctx.encodingKind == BinaryEncodingKind::IntLike && operationType->isFloat())
        {
            // Inlined parameters can retain an integer call-site type even when the
            // normalized operation uses floats. Match instructions to that operation type.
            ctx.encodingKind = BinaryEncodingKind::Float;
        }

        // Pointer arithmetic uses element units; reuse the stride for offsets and differences.
        if (ctx.encodingKind == BinaryEncodingKind::PointerOffset)
        {
            const TypeInfo& pointerType = leftSemanticType.isAnyPointer() ? leftSemanticType : rightSemanticType;
            ctx.pointerStride           = CodeGenTypeHelpers::blockPointerStride(codeGen.ctx(), pointerType);
        }
        else if (ctx.encodingKind == BinaryEncodingKind::PointerDiff)
        {
            ctx.pointerStride = CodeGenTypeHelpers::blockPointerStride(codeGen.ctx(), leftSemanticType);
        }

        return ctx;
    }

    using CodeGenMemoryHelpers::loadOperandToRegister;

    TypeRef resolveArithmeticOperandPhysicalTypeRef(CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef sourceTypeRef)
    {
        // BinaryEncodeContext already normalized both operand source types.
        if (!operandPayload.isValue() || !operandPayload.typeRef.isValid() || operandPayload.typeRef == sourceTypeRef)
            return sourceTypeRef;

        const TypeInfo& payloadType    = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), operandPayload.typeRef);
        const TypeRef   payloadTypeRef = payloadType.typeRef();
        if (payloadTypeRef == sourceTypeRef)
            return sourceTypeRef;

        const TypeInfo& sourceType = codeGen.typeMgr().get(sourceTypeRef);
        if (sourceType.isReference() && !payloadType.isReference())
            return payloadTypeRef;
        if (payloadType.isFloat() && operandPayload.reg.isAnyFloat() && !sourceType.isFloat())
            return payloadTypeRef;
        if (payloadType.isNumericIntLike() && operandPayload.reg.isAnyInt() && sourceType.isFloat())
            return payloadTypeRef;

        return sourceTypeRef;
    }

    void convertArithmeticOperand(CodeGen& codeGen, MicroReg& outReg, const TypeInfo& srcType, MicroOpBits srcBits, TypeRef dstTypeRef)
    {
        if (srcType.typeRef() == dstTypeRef)
            return;

        SWC_ASSERT(!srcType.isAliasOrEnum());
        const TypeInfo&   dstType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        const MicroOpBits dstBits = CodeGenTypeHelpers::numericOrBoolBits(dstType);
        dstTypeRef                = dstType.typeRef();
        SWC_ASSERT(srcBits != MicroOpBits::Zero);
        SWC_ASSERT(dstBits != MicroOpBits::Zero);

        MicroBuilder& builder = codeGen.builder();

        if (srcType.isNumericIntLike() && dstType.isNumericIntLike())
        {
            if (srcBits == dstBits)
                return;

            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            if (getNumBits(srcBits) > getNumBits(dstBits))
            {
                builder.emitLoadRegReg(dstReg, outReg, dstBits);
                outReg = dstReg;
                return;
            }

            if (srcType.isBoolOrIntLikeUnsigned())
                builder.emitLoadZeroExtendRegReg(dstReg, outReg, dstBits, srcBits);
            else
                builder.emitLoadSignedExtendRegReg(dstReg, outReg, dstBits, srcBits);

            outReg = dstReg;
            return;
        }

        if (srcType.isNumericIntLike() && dstType.isFloat())
        {
            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            CodeGenMemoryHelpers::emitConvertIntToFloat(codeGen, dstReg, outReg, srcBits, dstBits, srcType.isBoolOrIntLikeUnsigned());
            outReg = dstReg;
            return;
        }

        if (srcType.isFloat() && dstType.isFloat())
        {
            if (srcBits == dstBits)
                return;

            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            builder.emitClearReg(dstReg, dstBits);
            builder.emitOpBinaryRegReg(dstReg, outReg, MicroOp::ConvertFloatToFloat, srcBits);
            outReg = dstReg;
            return;
        }

        if (srcType.isFloat() && dstType.isNumericIntLike())
        {
            const MicroReg dstReg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            CodeGenMemoryHelpers::emitConvertFloatToInt(codeGen, dstReg, outReg, srcType, dstType);
            outReg = dstReg;
            return;
        }

        SWC_UNREACHABLE();
    }

    void materializeArithmeticOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef srcTypeRef, TypeRef dstTypeRef)
    {
        srcTypeRef = resolveArithmeticOperandPhysicalTypeRef(codeGen, operandPayload, srcTypeRef);

        const TypeInfo&   srcType = codeGen.typeMgr().get(srcTypeRef);
        const MicroOpBits srcBits = CodeGenTypeHelpers::numericOrBoolBits(srcType);
        SWC_ASSERT(srcBits != MicroOpBits::Zero);

        loadOperandToRegister(outReg, codeGen, operandPayload, srcTypeRef, srcBits);
        convertArithmeticOperand(codeGen, outReg, srcType, srcBits, dstTypeRef);
    }

    MicroReg materializePointerValue(CodeGen& codeGen, const CodeGenNodePayload& operandPayload)
    {
        if (operandPayload.isValue())
            return operandPayload.reg;

        const MicroReg resultReg = codeGen.nextVirtualIntRegister();
        codeGen.builder().emitLoadRegMem(resultReg, operandPayload.reg, 0, MicroOpBits::B64);
        return resultReg;
    }

    MicroReg materializePointerIndexReg(CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef)
    {
        const TypeInfo&   operandType = codeGen.typeMgr().get(operandTypeRef);
        const MicroOpBits srcBits     = CodeGenTypeHelpers::numericBits(operandType);
        return CodeGenPointerIndex::materialize(codeGen, operandPayload, operandType, srcBits);
    }

    using CodeGenTypeHelpers::floatBinaryMicroOp;
    using CodeGenTypeHelpers::intBinaryMicroOp;

    Result emitBinaryIntLike(CodeGen& codeGen, const BinaryEncodeContext& encodeCtx, TokenId tokId)
    {
        SWC_ASSERT(encodeCtx.leftPayload);
        SWC_ASSERT(encodeCtx.rightPayload);
        SWC_ASSERT(encodeCtx.leftOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.rightOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.resultTypeRef.isValid());
        SWC_ASSERT(encodeCtx.operationTypeRef.isValid());

        const auto&       node          = codeGen.node(codeGen.curNodeRef()).cast<AstBinaryExpr>();
        const TypeInfo&   operationType = codeGen.typeMgr().get(encodeCtx.operationTypeRef);
        const MicroOp     op            = intBinaryMicroOp(tokId, !operationType.isIntLikeUnsigned());
        const MicroOpBits opBits        = CodeGenTypeHelpers::numericBits(operationType);
        const bool        isSigned      = operationType.isIntLike() && !operationType.isIntLikeUnsigned();
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        CodeGenNodePayload& nodePayload = codeGen.setPayloadValue(codeGen.curNodeRef(), encodeCtx.resultTypeRef);
        materializeArithmeticOperand(nodePayload.reg, codeGen, *encodeCtx.leftPayload, encodeCtx.leftOperandTypeRef, encodeCtx.operationTypeRef);

        if (tokId == TokenId::SymLowerLower || tokId == TokenId::SymGreaterGreater)
        {
            const TypeInfo&   countType = codeGen.typeMgr().get(encodeCtx.rightOperandTypeRef);
            const MicroOpBits countBits = CodeGenTypeHelpers::numericBits(countType);
            MicroReg          countReg;
            materializeArithmeticOperand(countReg, codeGen, *encodeCtx.rightPayload, encodeCtx.rightOperandTypeRef, encodeCtx.rightOperandTypeRef);

            CodeGenSafety::ShiftIntLikeContext shiftCtx;
            shiftCtx.countOperandRef = node.nodeRightRef;
            shiftCtx.valueReg        = nodePayload.reg;
            shiftCtx.countReg        = countReg;
            shiftCtx.valueType       = &operationType;
            shiftCtx.countType       = &countType;
            shiftCtx.valueBits       = opBits;
            shiftCtx.countBits       = countBits;
            shiftCtx.op              = tokId;
            SWC_RESULT(CodeGenSafety::emitShiftIntLike(codeGen, node, shiftCtx));
        }
        else
        {
            MicroReg rightReg;
            materializeArithmeticOperand(rightReg, codeGen, *encodeCtx.rightPayload, encodeCtx.rightOperandTypeRef, encodeCtx.operationTypeRef);

            if (tokId == TokenId::SymSlash || tokId == TokenId::SymPercent)
            {
                SWC_RESULT(CodeGenSafety::emitDivOrModIntLike(codeGen, node, nodePayload.reg, rightReg, op, opBits, isSigned, tokId == TokenId::SymPercent));
            }
            else
            {
                codeGen.builder().emitOpBinaryRegReg(nodePayload.reg, rightReg, op, opBits);
                if (CodeGenSafety::hasOverflowRuntimeSafety(codeGen))
                    SWC_RESULT(CodeGenSafety::emitIntArithmeticOverflowCheck(codeGen, node, tokId, isSigned));
            }
        }

        convertArithmeticOperand(codeGen, nodePayload.reg, operationType, opBits, encodeCtx.resultTypeRef);
        return Result::Continue;
    }

    Result emitBinaryFloat(CodeGen& codeGen, const BinaryEncodeContext& encodeCtx, TokenId tokId)
    {
        SWC_ASSERT(encodeCtx.leftPayload);
        SWC_ASSERT(encodeCtx.rightPayload);
        SWC_ASSERT(encodeCtx.leftOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.rightOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.resultTypeRef.isValid());
        SWC_ASSERT(encodeCtx.operationTypeRef.isValid());

        const TypeInfo&   operationType = codeGen.typeMgr().get(encodeCtx.operationTypeRef);
        const MicroOp     op            = floatBinaryMicroOp(tokId);
        const MicroOpBits opBits        = CodeGenTypeHelpers::numericBits(operationType);
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        CodeGenNodePayload& nodePayload = codeGen.setPayloadValue(codeGen.curNodeRef(), encodeCtx.resultTypeRef);
        materializeArithmeticOperand(nodePayload.reg, codeGen, *encodeCtx.leftPayload, encodeCtx.leftOperandTypeRef, encodeCtx.operationTypeRef);

        MicroReg rightReg;
        materializeArithmeticOperand(rightReg, codeGen, *encodeCtx.rightPayload, encodeCtx.rightOperandTypeRef, encodeCtx.operationTypeRef);

        codeGen.builder().emitOpBinaryRegReg(nodePayload.reg, rightReg, op, opBits);
        return Result::Continue;
    }

    struct U32MaskCodeGenPayload
    {
        MicroReg masked;
        MicroReg lowHalfInput;
    };

    bool isU32LaneMask(CodeGen& codeGen, AstNodeRef ref, bool preservesAllLowBits = false)
    {
        const SemaNodeView view = codeGen.viewConstant(ref);
        if (!view.hasConstant() || !view.cst()->isArray())
            return false;

        const std::span<const std::byte> bytes = view.cst()->getArray();
        if (bytes.size() != 16 && bytes.size() != 32)
            return false;

        // Bits beyond each low dword must be absent. Removing a mask entirely
        // also requires every low dword bit to pass through.
        const auto isZero = [](std::byte byte) {
            return byte == std::byte{0};
        };
        const auto isOnes = [](std::byte byte) {
            return byte == std::byte{0xFF};
        };
        for (size_t i = 0; i < bytes.size(); i += 8)
        {
            if (!std::ranges::all_of(bytes.subspan(i + 4, 4), isZero) ||
                (preservesAllLowBits && !std::ranges::all_of(bytes.subspan(i, 4), isOnes)))
                return false;
        }
        return true;
    }

    AstNodeRef findU32MaskedVectorOperand(CodeGen& codeGen, AstNodeRef ref)
    {
        ref = codeGen.resolvedNodeRef(ref);
        while (const auto* paren = codeGen.node(ref).safeCast<AstParenExpr>())
            ref = codeGen.resolvedNodeRef(paren->nodeExprRef);

        const auto* binary = codeGen.node(ref).safeCast<AstBinaryExpr>();
        if (!binary || codeGen.token(binary->codeRef()).id != TokenId::SymAmpersand)
            return AstNodeRef::invalid();

        const auto* specialOp = codeGen.sema().semaPayload<BinarySpecOpPayload>(ref);
        if ((specialOp && specialOp->calledFn) || codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(ref))
            return AstNodeRef::invalid();

        if (isU32LaneMask(codeGen, binary->nodeLeftRef) || isU32LaneMask(codeGen, binary->nodeRightRef))
            return ref;
        return AstNodeRef::invalid();
    }

    MicroReg wideningMultiplyInput(CodeGen& codeGen, AstNodeRef operand, MicroReg masked)
    {
        const auto* source = codeGen.safeNodePayload<U32MaskCodeGenPayload>(operand);
        if (source && source->masked == masked)
            return source->lowHalfInput;
        return masked;
    }

    Result emitBinaryVector(CodeGen& codeGen, const BinaryEncodeContext& encodeCtx, TokenId tokId)
    {
        SWC_ASSERT(encodeCtx.leftPayload);
        SWC_ASSERT(encodeCtx.rightPayload);
        SWC_ASSERT(encodeCtx.resultTypeRef.isValid());

        const TypeManager& typeMgr = codeGen.typeMgr();
        const TypeInfo&    vecType = typeMgr.get(encodeCtx.resultTypeRef);
        SWC_ASSERT(vecType.isSimd());
        const auto      vectorBits = microOpBitsFromChunkSize(static_cast<uint32_t>(vecType.sizeOf(codeGen.ctx())));
        const TypeInfo& laneType   = typeMgr.get(vecType.payloadSimdLaneTypeRef());
        const bool      leftIsVec  = typeMgr.get(encodeCtx.leftOperandTypeRef).isSimd();

        MicroBuilder&       builder     = codeGen.builder();
        CodeGenNodePayload& nodePayload = codeGen.setPayloadValue(codeGen.curNodeRef(), encodeCtx.resultTypeRef);
        nodePayload.reg                 = codeGen.nextVirtualFloatRegister();

        if (tokId == TokenId::SymLowerLower || tokId == TokenId::SymGreaterGreater)
        {
            // Encode constant counts directly. Runtime shifts apply one count to
            // every lane, using the low bits of a vector register.
            const auto&    node   = codeGen.node(codeGen.curNodeRef()).cast<AstBinaryExpr>();
            const MicroReg lhsReg = CodeGenVectorHelpers::loadVectorOperand(codeGen, *encodeCtx.leftPayload);
            nodePayload.reg       = CodeGenVectorHelpers::emitConstantShift(codeGen, tokId, lhsReg, laneType, node.nodeRightRef, vectorBits);
            if (nodePayload.reg.isValid())
                return Result::Continue;

            MicroReg countReg;
            materializeArithmeticOperand(countReg, codeGen, *encodeCtx.rightPayload, encodeCtx.rightOperandTypeRef, codeGen.typeMgr().typeU64());

            const MicroReg countVecReg = codeGen.nextVirtualFloatRegister();
            builder.emitLoadRegReg(countVecReg, countReg, MicroOpBits::B64);
            nodePayload.reg = CodeGenVectorHelpers::emitVariableShift(codeGen, tokId, lhsReg, countVecReg, laneType, vectorBits);
            return Result::Continue;
        }

        if (!laneType.isFloat() && (tokId == TokenId::SymSlash || tokId == TokenId::SymPercent))
        {
            const auto&    node = codeGen.node(codeGen.curNodeRef()).cast<AstBinaryExpr>();
            const MicroReg lhs  = CodeGenVectorHelpers::loadVectorOperand(codeGen, *encodeCtx.leftPayload);
            nodePayload.reg = CodeGenVectorHelpers::emitWordDivision(codeGen, lhs, node.nodeRightRef, laneType, vectorBits, tokId == TokenId::SymPercent);
            return Result::Continue;
        }

        // A scalar operand was already converted to the lane type by sema and
        // broadcasts over the lanes here.
        MicroReg lhsReg;
        if (leftIsVec)
            lhsReg = CodeGenVectorHelpers::loadVectorOperand(codeGen, *encodeCtx.leftPayload);
        else
        {
            MicroReg scalarReg;
            materializeArithmeticOperand(scalarReg, codeGen, *encodeCtx.leftPayload, encodeCtx.leftOperandTypeRef, vecType.payloadSimdLaneTypeRef());
            lhsReg = CodeGenVectorHelpers::splatScalarLane(codeGen, scalarReg, laneType, vectorBits);
        }

        MicroReg rhsReg;
        if (typeMgr.get(encodeCtx.rightOperandTypeRef).isSimd())
            rhsReg = CodeGenVectorHelpers::loadVectorOperand(codeGen, *encodeCtx.rightPayload);
        else
        {
            MicroReg scalarReg;
            materializeArithmeticOperand(scalarReg, codeGen, *encodeCtx.rightPayload, encodeCtx.rightOperandTypeRef, vecType.payloadSimdLaneTypeRef());
            rhsReg = CodeGenVectorHelpers::splatScalarLane(codeGen, scalarReg, laneType, vectorBits);
        }

        if (tokId == TokenId::SymAsterisk && laneType.isInt() && (laneType.payloadIntBits() == 8 || laneType.payloadIntBits() == 64))
        {
            if (laneType.payloadIntBits() == 64)
            {
                const auto&      node  = codeGen.node(codeGen.curNodeRef()).cast<AstBinaryExpr>();
                const AstNodeRef left  = findU32MaskedVectorOperand(codeGen, node.nodeLeftRef);
                const AstNodeRef right = findU32MaskedVectorOperand(codeGen, node.nodeRightRef);
                if (left.isValid() && right.isValid())
                {
                    // The widening product reads only the low half of every lane.
                    const MicroReg leftInput  = wideningMultiplyInput(codeGen, left, lhsReg);
                    const MicroReg rightInput = wideningMultiplyInput(codeGen, right, rhsReg);
                    builder.emitOpBinaryRegRegReg(nodePayload.reg, leftInput, rightInput, MicroOp::VecMulU32Wide, vectorBits);
                    return Result::Continue;
                }
            }

            nodePayload.reg = CodeGenVectorHelpers::emitDecomposedMultiply(codeGen, lhsReg, rhsReg, laneType, vectorBits);
            return Result::Continue;
        }

        if (tokId == TokenId::SymAmpersand && laneType.isInt() && laneType.payloadIntBits() == 64)
        {
            const auto& node      = codeGen.node(codeGen.curNodeRef()).cast<AstBinaryExpr>();
            const bool  leftMask  = isU32LaneMask(codeGen, node.nodeLeftRef, true);
            const bool  rightMask = isU32LaneMask(codeGen, node.nodeRightRef, true);
            if (leftMask || rightMask)
            {
                // Capture the evaluated operand before another expression can change its storage.
                const MicroReg input = codeGen.nextVirtualFloatRegister();
                builder.emitLoadRegReg(input, leftMask ? rhsReg : lhsReg, vectorBits);
                const AstNodeRef resolved = codeGen.resolvedNodeRef(codeGen.curNodeRef());
                codeGen.setNodePayload(resolved, U32MaskCodeGenPayload{nodePayload.reg, input});
            }
        }

        const MicroOp op = CodeGenVectorHelpers::binaryMicroOpForLane(tokId, laneType);
        builder.emitOpBinaryRegRegReg(nodePayload.reg, lhsReg, rhsReg, op, vectorBits);
        return Result::Continue;
    }

    Result emitPointerOffset(CodeGen& codeGen, const BinaryEncodeContext& encodeCtx, TokenId tokId)
    {
        SWC_ASSERT(encodeCtx.leftPayload);
        SWC_ASSERT(encodeCtx.rightPayload);
        SWC_ASSERT(encodeCtx.leftOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.rightOperandTypeRef.isValid());
        SWC_ASSERT(encodeCtx.resultTypeRef.isValid());
        SWC_ASSERT(encodeCtx.pointerStride > 0);

        const TypeInfo& leftType = codeGen.typeMgr().get(encodeCtx.leftOperandTypeRef);
        const bool      leftPtr  = leftType.isAnyPointer();

        const CodeGenNodePayload& pointerPayload = leftPtr ? *encodeCtx.leftPayload : *encodeCtx.rightPayload;
        const CodeGenNodePayload& indexPayload   = leftPtr ? *encodeCtx.rightPayload : *encodeCtx.leftPayload;
        const TypeRef             indexTypeRef   = leftPtr ? encodeCtx.rightOperandTypeRef : encodeCtx.leftOperandTypeRef;

        const MicroReg baseReg  = materializePointerValue(codeGen, pointerPayload);
        const MicroReg indexReg = materializePointerIndexReg(codeGen, indexPayload, indexTypeRef);

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), encodeCtx.resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        builder.emitLoadRegReg(resultPayload.reg, baseReg, MicroOpBits::B64);

        if (encodeCtx.pointerStride == 1)
        {
            const MicroOp op = tokId == TokenId::SymMinus ? MicroOp::Subtract : MicroOp::Add;
            builder.emitOpBinaryRegReg(resultPayload.reg, indexReg, op, MicroOpBits::B64);
            return Result::Continue;
        }

        if (tokId == TokenId::SymMinus)
        {
            const MicroReg negIndexReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(negIndexReg, indexReg, MicroOpBits::B64);
            builder.emitOpUnaryReg(negIndexReg, MicroOp::Negate, MicroOpBits::B64);
            builder.emitLoadAddressAmcRegMem(resultPayload.reg, MicroOpBits::B64, baseReg, negIndexReg, encodeCtx.pointerStride, 0, MicroOpBits::B64);
            return Result::Continue;
        }

        builder.emitLoadAddressAmcRegMem(resultPayload.reg, MicroOpBits::B64, baseReg, indexReg, encodeCtx.pointerStride, 0, MicroOpBits::B64);
        return Result::Continue;
    }

    Result emitPointerDifference(CodeGen& codeGen, const BinaryEncodeContext& encodeCtx)
    {
        SWC_ASSERT(encodeCtx.leftPayload);
        SWC_ASSERT(encodeCtx.rightPayload);
        SWC_ASSERT(encodeCtx.resultTypeRef.isValid());
        SWC_ASSERT(encodeCtx.pointerStride > 0);

        const MicroReg leftReg  = materializePointerValue(codeGen, *encodeCtx.leftPayload);
        const MicroReg rightReg = materializePointerValue(codeGen, *encodeCtx.rightPayload);

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), encodeCtx.resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        builder.emitLoadRegReg(resultPayload.reg, leftReg, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(resultPayload.reg, rightReg, MicroOp::Subtract, MicroOpBits::B64);

        // Convert the byte delta to an element count for the language-level result.
        if (encodeCtx.pointerStride != 1)
            builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(encodeCtx.pointerStride, 64), MicroOp::DivideSigned, MicroOpBits::B64);

        return Result::Continue;
    }
}

Result AstBinaryExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const auto* binaryPayload = codeGen.sema().semaPayload<BinarySpecOpPayload>(codeGen.curNodeRef());
    if (binaryPayload && binaryPayload->calledFn != nullptr)
    {
        if (binaryPayload->calledFn->specOpKind() == SpecOpKind::OpBinary || binaryPayload->calledFn->specOpKind() == SpecOpKind::OpBinaryRight)
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), binaryPayload->calledFn);
    }

    if (codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(codeGen.curNodeRef()))
    {
        const SemaNodeView specialOpView = codeGen.curViewSymbol();
        if (specialOpView.sym() && specialOpView.sym()->isFunction())
        {
            const auto& calledFn = specialOpView.sym()->cast<SymbolFunction>();
            if (calledFn.specOpKind() == SpecOpKind::OpBinary || calledFn.specOpKind() == SpecOpKind::OpBinaryRight)
                return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid());
        }
    }

    const TokenId             tokId     = Token::canonicalBinary(codeGen.token(codeRef()).id);
    const BinaryEncodeContext encodeCtx = buildBinaryEncodeContext(codeGen, *this, tokId);

    switch (encodeCtx.encodingKind)
    {
        case BinaryEncodingKind::IntLike:
            return emitBinaryIntLike(codeGen, encodeCtx, tokId);
        case BinaryEncodingKind::Float:
            return emitBinaryFloat(codeGen, encodeCtx, tokId);
        case BinaryEncodingKind::PointerOffset:
            return emitPointerOffset(codeGen, encodeCtx, tokId);
        case BinaryEncodingKind::PointerDiff:
            return emitPointerDifference(codeGen, encodeCtx);
        case BinaryEncodingKind::Vector:
            return emitBinaryVector(codeGen, encodeCtx, tokId);
    }

    SWC_UNREACHABLE();
}

SWC_END_NAMESPACE();
