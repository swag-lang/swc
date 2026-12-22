#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenBinaryValueCall.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenIntegerConversion.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenStructHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenVectorHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Sema attaches the comparison helper only where the operands really carry content: an
    // operand compared against 'null' is a null test and must stay a plain register compare.
    SymbolFunction* preparedRuntimeContentCompare(const CodeGen& codeGen)
    {
        const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
        return payload ? payload->runtimeFunctionSymbol : nullptr;
    }

    SymbolFunction* preparedRuntimeCompareFunction(CodeGen& codeGen, IdentifierManager::PredefinedName fallbackName)
    {
        const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
        if (payload && payload->runtimeFunctionSymbol != nullptr)
            return payload->runtimeFunctionSymbol;

        const IdentifierRef idRef = codeGen.idMgr().predefined(fallbackName);
        return idRef.isValid() ? codeGen.compiler().runtimeFunctionSymbol(idRef) : nullptr;
    }

    TypeRef normalizeScalarReferenceOperand(CodeGen& codeGen, CodeGenNodePayload& ioPayload, TypeRef& ioTypeRef)
    {
        if (!ioTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& normalizedType    = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), ioTypeRef);
        const TypeRef   normalizedTypeRef = normalizedType.typeRef();
        if (!normalizedType.isReference())
        {
            ioTypeRef = normalizedTypeRef;
            return normalizedTypeRef;
        }

        const TypeRef payloadTypeRef = normalizedType.payloadTypeRef();
        if (!codeGen.typeMgr().get(payloadTypeRef).isScalarNumeric())
            return normalizedTypeRef;

        ioTypeRef         = payloadTypeRef;
        ioPayload.typeRef = payloadTypeRef;
        if (ioPayload.isValue())
        {
            ioPayload.setIsAddress();
            return payloadTypeRef;
        }

        const MicroReg referenceSlotReg = ioPayload.reg;
        ioPayload.reg                   = codeGen.nextVirtualIntRegister();

        MicroBuilder&           builder = codeGen.builder();
        const ScopedDebugSource debugSource(builder, ioPayload);
        builder.emitLoadRegMem(ioPayload.reg, referenceSlotReg, 0, MicroOpBits::B64);
        ioPayload.setIsAddress();
        return payloadTypeRef;
    }

    TypeRef resolveRelationalOperandTypeRef(CodeGen& codeGen, AstNodeRef operandRef, const CodeGenNodePayload& operandPayload)
    {
        if (operandPayload.typeRef.isValid())
            return operandPayload.typeRef;

        const TypeRef storedTypeRef = codeGen.sema().viewStored(operandRef, SemaNodeViewPartE::Type).typeRef();
        if (storedTypeRef.isValid())
            return storedTypeRef;

        const AstNodeRef resolvedOperandRef = codeGen.resolvedNodeRef(operandRef);
        if (resolvedOperandRef != operandRef && resolvedOperandRef.isValid())
        {
            const TypeRef storedResolvedTypeRef = codeGen.sema().viewStored(resolvedOperandRef, SemaNodeViewPartE::Type).typeRef();
            if (storedResolvedTypeRef.isValid())
                return storedResolvedTypeRef;
        }

        return codeGen.viewType(operandRef).typeRef();
    }

    TypeRef resolveCompareTypeRef(CodeGen& codeGen, TypeRef leftTypeRef, TypeRef rightTypeRef)
    {
        const TypeInfo& leftType  = codeGen.typeMgr().get(leftTypeRef);
        const TypeInfo& rightType = codeGen.typeMgr().get(rightTypeRef);
        if (leftType.isScalarNumeric() && rightType.isScalarNumeric())
        {
            const TypeRef promotedTypeRef = codeGen.typeMgr().promote(leftTypeRef, rightTypeRef, false);
            if (!promotedTypeRef.isValid())
                return promotedTypeRef;

            // Integer compares read only the low promoted-width bits, so upper
            // register bits need no sign/zero extension. Two f32 values also
            // compare directly: exact widening to f64 would not change NaN results.
            // Mixed integer/f32 operands still meet at f64, which represents
            // every int32 and uint32 exactly.
            const TypeInfo& promotedType = codeGen.typeMgr().get(promotedTypeRef);
            if (promotedType.isFloat() && promotedType.payloadFloatBitsOr(64) == 32 && (!leftType.isFloat() || !rightType.isFloat()))
                return codeGen.typeMgr().typeF64();

            return promotedTypeRef;
        }

        return leftTypeRef;
    }

    void loadCompareOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef)
    {
        const TypeInfo& operandType = codeGen.typeMgr().get(operandTypeRef);
        outReg                      = codeGen.nextVirtualRegisterForType(operandTypeRef, operandType);

        const MicroOpBits opBits               = CodeGenTypeHelpers::compareBits(operandType, codeGen.ctx());
        const bool        isAddressBackedValue = operandType.sizeOf(codeGen.ctx()) > sizeof(uint64_t);

        MicroBuilder& builder = codeGen.builder();
        if (operandPayload.isAddress() || (operandPayload.isValue() && isAddressBackedValue))
        {
            const ScopedDebugSource debugSource(builder, operandPayload);
            builder.emitLoadRegMem(outReg, operandPayload.reg, 0, opBits);
        }
        else
            builder.emitLoadRegReg(outReg, operandPayload.reg, opBits);
    }

    void convertCompareOperand(MicroReg& outReg, CodeGen& codeGen, TypeRef srcTypeRef, TypeRef dstTypeRef)
    {
        if (srcTypeRef == dstTypeRef)
            return;

        const TypeInfo&   srcType = codeGen.typeMgr().get(srcTypeRef);
        const TypeInfo&   dstType = codeGen.typeMgr().get(dstTypeRef);
        const MicroOpBits srcBits = CodeGenTypeHelpers::compareBits(srcType, codeGen.ctx());
        const MicroOpBits dstBits = CodeGenTypeHelpers::compareBits(dstType, codeGen.ctx());

        CodeGenIntegerConversion::tryConvertScalarOperand(codeGen, outReg, {&srcType, srcBits}, {&dstType, dstBits}, dstTypeRef);
    }

    void materializeCompareOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef, TypeRef compareTypeRef)
    {
        loadCompareOperand(outReg, codeGen, operandPayload, operandTypeRef);
        convertCompareOperand(outReg, codeGen, operandTypeRef, compareTypeRef);
    }

    void loadTypeInfoComparePtr(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& payload, TypeRef operandTypeRef, TypeRef compareTypeRef)
    {
        const TypeInfo& operandType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), operandTypeRef);
        if (operandType.isAny())
        {
            outReg = codeGen.nextVirtualIntRegister();

            MicroBuilder&           builder = codeGen.builder();
            const ScopedDebugSource debugSource(builder, payload);
            builder.emitLoadRegMem(outReg, payload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);
            return;
        }

        materializeCompareOperand(outReg, codeGen, payload, operandTypeRef, compareTypeRef);
    }

    // Turns the 'true when equal' answer of a comparison helper into the boolean the operator
    // yields, so '!=' costs the same as '=='.
    void emitContentCompareResult(CodeGen& codeGen, TokenId tokId, const CodeGenNodePayload& resultPayload)
    {
        MicroBuilder&   builder = codeGen.builder();
        const MicroCond cond    = tokId == TokenId::SymEqualEqual ? MicroCond::NotEqual : MicroCond::Equal;
        builder.emitCmpRegImm(resultPayload.reg, ApInt(0, 64), MicroOpBits::B8);
        builder.emitSetCondReg(resultPayload.reg, cond);
        builder.emitLoadZeroExtendRegReg(resultPayload.reg, resultPayload.reg, MicroOpBits::B32, MicroOpBits::B8);
    }

    // Compare the lengths and the bytes of slices whose elements compare as
    // bytes. A scalar pointer comparison would confuse equal
    // content in different storage with different views of one buffer.
    Result emitSliceCompareBool(CodeGen& codeGen, const SymbolFunction& sliceCmpFunction, TypeRef resultTypeRef, TokenId tokId, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const TypeInfo& sliceType)
    {
        const uint64_t elementSize = codeGen.typeMgr().get(sliceType.payloadTypeRef()).sizeOf(codeGen.ctx());

        MicroBuilder& builder = codeGen.builder();

        const MicroReg leftDataReg   = codeGen.nextVirtualIntRegister();
        const MicroReg rightDataReg  = codeGen.nextVirtualIntRegister();
        const MicroReg leftCountReg  = codeGen.nextVirtualIntRegister();
        const MicroReg rightCountReg = codeGen.nextVirtualIntRegister();
        const MicroReg sizeReg       = codeGen.nextVirtualIntRegister();

        constexpr uint32_t dataOffset  = offsetof(Runtime::Slice<std::byte>, ptr);
        constexpr uint32_t countOffset = offsetof(Runtime::Slice<std::byte>, count);
        builder.emitLoadRegMem(leftDataReg, leftPayload.reg, dataOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(leftCountReg, leftPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightDataReg, rightPayload.reg, dataOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightCountReg, rightPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitLoadRegImm(sizeReg, ApInt(elementSize, 64), MicroOpBits::B64);

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        const MicroReg            argRegs[]     = {leftDataReg, rightDataReg, leftCountReg, rightCountReg, sizeReg};
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, sliceCmpFunction, argRegs, resultPayload.reg));

        emitContentCompareResult(codeGen, tokId, resultPayload);
        return Result::Continue;
    }

    bool tryEmitKnownStringCompare(CodeGen& codeGen, TypeRef resultTypeRef, TokenId tokId, const AstRelationalExpr& node, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload)
    {
        auto     text      = CodeGenCompareHelpers::knownStringText(codeGen, node.nodeRightRef);
        MicroReg stringReg = leftPayload.reg;
        if (!text.has_value())
        {
            text      = CodeGenCompareHelpers::knownStringText(codeGen, node.nodeLeftRef);
            stringReg = rightPayload.reg;
        }
        if (!text.has_value() || text->size() > CodeGenCompareHelpers::K_MAX_INLINE_STRING_COMPARE_LENGTH || !stringReg.isValid())
            return false;

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg result  = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef).reg;
        const MicroReg length  = codeGen.nextVirtualIntRegister();
        const bool     equal   = tokId == TokenId::SymEqualEqual;

        builder.emitLoadRegMem(length, stringReg, offsetof(Runtime::String, length), MicroOpBits::B64);
        if (text->empty())
        {
            builder.emitCmpRegImm(length, ApInt(0, 64), MicroOpBits::B64);
            builder.emitSetCondReg(result, equal ? MicroCond::Equal : MicroCond::NotEqual);
            builder.emitLoadZeroExtendRegReg(result, result, MicroOpBits::B32, MicroOpBits::B8);
            return true;
        }

        const MicroLabelRef done = builder.createLabel();
        builder.emitLoadRegImm(result, ApInt(equal ? 0 : 1, 32), MicroOpBits::B32);
        builder.emitCmpRegImm(length, ApInt(text->size(), 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, done);

        // Match the runtime's null-data check and read only the proven length.
        const MicroReg data = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(data, stringReg, offsetof(Runtime::String, ptr), MicroOpBits::B64);
        builder.emitCmpRegImm(data, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        CodeGenCompareHelpers::emitKnownStringBytesMismatchJump(codeGen, data, *text, done);

        builder.emitLoadRegImm(result, ApInt(equal ? 1 : 0, 32), MicroOpBits::B32);
        builder.placeLabel(done);
        return true;
    }

    Result emitStringCompareBool(CodeGen& codeGen, SymbolFunction& stringCmpFunction, TypeRef resultTypeRef, TokenId tokId, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload)
    {
        const auto    callInfo = CodeGenBinaryValueCall::emit(codeGen, stringCmpFunction, leftPayload, rightPayload);
        MicroBuilder& builder  = codeGen.builder();

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), *callInfo.callConv, codeGen.typeMgr().get(stringCmpFunction.returnTypeRef()), ABITypeNormalize::Usage::Return);
        SWC_ASSERT(!normalizedRet.isVoid);
        SWC_ASSERT(!normalizedRet.isIndirect);
        SWC_ASSERT(normalizedRet.numBits == 8);
        ABICall::materializeReturnToReg(builder, resultPayload.reg, callInfo.callConvKind, normalizedRet);

        emitContentCompareResult(codeGen, tokId, resultPayload);
        return Result::Continue;
    }

    Result emitTypeInfoCompareBool(CodeGen& codeGen, TypeRef resultTypeRef, TokenId tokId, const CodeGenNodePayload& leftPayload, TypeRef leftOperandTypeRef, const CodeGenNodePayload& rightPayload, TypeRef rightOperandTypeRef, TypeRef compareTypeRef)
    {
        MicroReg leftPtrReg, rightPtrReg;
        loadTypeInfoComparePtr(leftPtrReg, codeGen, leftPayload, leftOperandTypeRef, compareTypeRef);
        loadTypeInfoComparePtr(rightPtrReg, codeGen, rightPayload, rightOperandTypeRef, compareTypeRef);

        MicroBuilder& builder = codeGen.builder();

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualIntRegister();

        const MicroLabelRef sameTypeLabel  = builder.createLabel();
        const MicroLabelRef otherTypeLabel = builder.createLabel();
        const MicroLabelRef doneLabel      = builder.createLabel();

        CodeGenCompareHelpers::emitTypeInfoEqualJump(codeGen, leftPtrReg, rightPtrReg, sameTypeLabel, otherTypeLabel);

        const bool wantEqual = tokId == TokenId::SymEqualEqual;

        builder.placeLabel(sameTypeLabel);
        builder.emitLoadRegImm(resultPayload.reg, ApInt(wantEqual ? 1 : 0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(otherTypeLabel);
        builder.emitLoadRegImm(resultPayload.reg, ApInt(wantEqual ? 0 : 1, 32), MicroOpBits::B32);

        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    CodeGenCompareHelpers::CompareCondition buildCompareCondition(TokenId tokId, const TypeInfo& compareType)
    {
        using FloatUnorderedMode          = CodeGenCompareHelpers::FloatUnorderedMode;
        const bool unsignedOrFloatCompare = compareType.usesUnsignedConditions();

        switch (tokId)
        {
            case TokenId::SymLess:
                return {.primaryCond        = CodeGenCompareHelpers::lessCond(unsignedOrFloatCompare),
                        .floatUnorderedMode = compareType.isFloat() ? FloatUnorderedMode::RequireOrdered : FloatUnorderedMode::ExcludedByPrimary};

            case TokenId::SymLessEqual:
                return {.primaryCond        = CodeGenCompareHelpers::lessEqualCond(unsignedOrFloatCompare),
                        .floatUnorderedMode = compareType.isFloat() ? FloatUnorderedMode::RequireOrdered : FloatUnorderedMode::ExcludedByPrimary};

            case TokenId::SymGreater:
                return {.primaryCond = CodeGenCompareHelpers::greaterCond(unsignedOrFloatCompare)};

            case TokenId::SymGreaterEqual:
                return {.primaryCond = CodeGenCompareHelpers::greaterEqualCond(unsignedOrFloatCompare)};

            case TokenId::SymEqualEqual:
                return {.primaryCond        = MicroCond::Equal,
                        .floatUnorderedMode = compareType.isFloat() ? FloatUnorderedMode::RequireOrdered : FloatUnorderedMode::ExcludedByPrimary};

            case TokenId::SymBangEqual:
                return {.primaryCond        = MicroCond::NotEqual,
                        .floatUnorderedMode = compareType.isFloat() ? FloatUnorderedMode::AcceptUnordered : FloatUnorderedMode::ExcludedByPrimary};

            default:
                SWC_UNREACHABLE();
        }
    }

    Result emitSpecialCallResult(CodeGen& codeGen, const RelationalSpecOpPayload& relationalPayload)
    {
        const AstNodeRef callRef     = codeGen.curNodeRef();
        AstNodeRef       resolvedRef = codeGen.resolvedNodeRef(callRef);
        if ((resolvedRef.isInvalid() || resolvedRef == callRef) && relationalPayload.inlineSubstituteRef.isValid())
            resolvedRef = relationalPayload.inlineSubstituteRef;

        if (resolvedRef.isValid() && resolvedRef != callRef)
        {
            SWC_RESULT(codeGen.emitNodeNow(resolvedRef));
            codeGen.inheritPayload(callRef, resolvedRef);
            return Result::Continue;
        }

        return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), relationalPayload.calledFn);
    }

    CodeGenNodePayload& materializeSpecialResultPayload(CodeGen& codeGen, TypeRef resultTypeRef, MicroOpBits opBits)
    {
        const CodeGenNodePayload callPayload   = codeGen.payload(codeGen.curNodeRef());
        CodeGenNodePayload&      resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        if (callPayload.isAddress())
            CodeGenMemoryHelpers::loadOperandToRegister(resultPayload.reg, codeGen, callPayload, callPayload.typeRef, opBits);
        else
            codeGen.builder().emitLoadRegReg(resultPayload.reg, callPayload.reg, opBits);

        return resultPayload;
    }

    // 'opEquals' answers a bool byte: '==' keeps it with NotEqual against zero, '!=' inverts it with Equal.
    Result emitSpecialEquals(CodeGen& codeGen, TypeRef resultTypeRef, const RelationalSpecOpPayload& relationalPayload, MicroCond resultCond)
    {
        SWC_RESULT(emitSpecialCallResult(codeGen, relationalPayload));

        const CodeGenNodePayload& resultPayload = materializeSpecialResultPayload(codeGen, resultTypeRef, MicroOpBits::B8);
        MicroBuilder&             builder       = codeGen.builder();
        builder.emitCmpRegImm(resultPayload.reg, ApInt(0, 64), MicroOpBits::B8);
        builder.emitSetCondReg(resultPayload.reg, resultCond);
        builder.emitLoadZeroExtendRegReg(resultPayload.reg, resultPayload.reg, MicroOpBits::B32, MicroOpBits::B8);
        return Result::Continue;
    }

    Result emitSpecialCmpBool(CodeGen& codeGen, TokenId tokId, TypeRef resultTypeRef, const RelationalSpecOpPayload& relationalPayload)
    {
        SWC_RESULT(emitSpecialCallResult(codeGen, relationalPayload));

        if (relationalPayload.reversed)
        {
            switch (tokId)
            {
                case TokenId::SymLess: tokId = TokenId::SymGreater; break;
                case TokenId::SymLessEqual: tokId = TokenId::SymGreaterEqual; break;
                case TokenId::SymGreater: tokId = TokenId::SymLess; break;
                case TokenId::SymGreaterEqual: tokId = TokenId::SymLessEqual; break;
                default: SWC_UNREACHABLE();
            }
        }

        auto cond = MicroCond::Equal;
        switch (tokId)
        {
            case TokenId::SymLess:
                cond = MicroCond::Less;
                break;
            case TokenId::SymLessEqual:
                cond = MicroCond::LessOrEqual;
                break;
            case TokenId::SymGreater:
                cond = MicroCond::Greater;
                break;
            case TokenId::SymGreaterEqual:
                cond = MicroCond::GreaterOrEqual;
                break;
            default:
                SWC_UNREACHABLE();
        }

        const CodeGenNodePayload& resultPayload = materializeSpecialResultPayload(codeGen, resultTypeRef, MicroOpBits::B32);
        MicroBuilder&             builder       = codeGen.builder();
        builder.emitCmpRegImm(resultPayload.reg, ApInt(0, 64), MicroOpBits::B32);
        builder.emitSetCondReg(resultPayload.reg, cond);
        builder.emitLoadZeroExtendRegReg(resultPayload.reg, resultPayload.reg, MicroOpBits::B32, MicroOpBits::B8);
        return Result::Continue;
    }

    Result emitSpecialCmpValue(CodeGen& codeGen, TypeRef resultTypeRef, const RelationalSpecOpPayload& relationalPayload)
    {
        SWC_RESULT(emitSpecialCallResult(codeGen, relationalPayload));
        CodeGenNodePayload& resultPayload = materializeSpecialResultPayload(codeGen, resultTypeRef, MicroOpBits::B32);
        if (relationalPayload.reversed)
            codeGen.builder().emitOpUnaryReg(resultPayload.reg, MicroOp::Negate, MicroOpBits::B32);
        return Result::Continue;
    }

    Result emitSpecialRelational(CodeGen& codeGen, TokenId tokId, const SymbolFunction& calledFn, TypeRef resultTypeRef, const RelationalSpecOpPayload& relationalPayload)
    {
        switch (calledFn.specOpKind())
        {
            case SpecOpKind::OpEquals:
                if (tokId == TokenId::SymEqualEqual)
                    return emitSpecialEquals(codeGen, resultTypeRef, relationalPayload, MicroCond::NotEqual);
                if (tokId == TokenId::SymBangEqual)
                    return emitSpecialEquals(codeGen, resultTypeRef, relationalPayload, MicroCond::Equal);
                break;

            case SpecOpKind::OpCompare:
                if (tokId == TokenId::SymLessEqualGreater)
                    return emitSpecialCmpValue(codeGen, resultTypeRef, relationalPayload);
                if (tokId == TokenId::SymLess || tokId == TokenId::SymLessEqual || tokId == TokenId::SymGreater || tokId == TokenId::SymGreaterEqual)
                    return emitSpecialCmpBool(codeGen, tokId, resultTypeRef, relationalPayload);
                break;

            default:
                break;
        }

        SWC_UNREACHABLE();
    }

    // Aggregate comparisons combine byte runs with content or opEquals calls
    // for members that define equality, including each array element.
    struct ComparePart
    {
        enum class Kind : uint8_t
        {
            Bytes,   // 'size' bytes that must be identical
            Float,   // one floating-point field, with ordered numeric equality
            Content, // a view of 'size'-wide elements, compared through '__sliceCmp'
            SpecOp,  // a struct, compared through the 'opEquals' it owns
            Fields,  // corresponding record fields at independent offsets
            Array,   // 'count' elements 'size' bytes apart, each compared through 'elemParts'
            Slice,   // a view of elements 'size' bytes apart, each compared through 'elemParts'
        };

        Kind            kind        = Kind::Bytes;
        uint64_t        offset      = 0;
        uint64_t        rightOffset = 0;
        uint64_t        size        = 0;
        uint64_t        count       = 0;
        SymbolFunction* equalsFn    = nullptr;

        std::vector<ComparePart> elemParts;
    };

    // Bound code size when array elements require repeated helper calls or
    // string comparisons: compare larger arrays in a loop.
    constexpr uint64_t K_COMPARE_UNROLLED_ELEMENTS = 4;

    // Past this many sixteen-byte chunks, a byte run is compared in a loop.
    constexpr uint64_t K_COMPARE_UNROLLED_CHUNKS = 8;

    void appendCompareBytes(SmallVector<ComparePart>& out, uint64_t offset, uint64_t size)
    {
        if (!size)
            return;

        // Offset-ordered members let adjacent byte runs share one compare.
        if (!out.empty() && out.back().kind == ComparePart::Kind::Bytes && out.back().offset + out.back().size == offset)
        {
            out.back().size += size;
            return;
        }

        out.push_back({.kind = ComparePart::Kind::Bytes, .offset = offset, .size = size});
    }

    // A byte-only element with no padding makes any sequence of them one byte run.
    bool elementComparesAsBytes(std::span<const ComparePart> elemParts, uint64_t elemSize)
    {
        if (!elemSize)
            return true;
        return elemParts.size() == 1 && elemParts[0].kind == ComparePart::Kind::Bytes && elemParts[0].offset == 0 && elemParts[0].size == elemSize;
    }

    // Ignore struct padding: equal members must compare equal even if padding
    // bytes differ. Unions share their storage, so compare the whole region.
    void appendCompareParts(CodeGen& codeGen, SmallVector<ComparePart>& out, const TypeInfo& declaredType, uint64_t base)
    {
        TaskContext&    ctx  = codeGen.ctx();
        const TypeInfo& type = declaredType.unwrapAliasEnumTypeOrSelf(ctx);
        const uint64_t  size = type.sizeOf(ctx);

        if (type.isFloat())
        {
            out.push_back({.kind = ComparePart::Kind::Float, .offset = base, .size = size});
            return;
        }

        if (type.isString())
        {
            out.push_back({.kind = ComparePart::Kind::Content, .offset = base, .size = 1});
            return;
        }

        if (type.isSlice())
        {
            const TypeInfo&          elemType = ctx.typeMgr().get(type.payloadTypeRef());
            const uint64_t           elemSize = elemType.sizeOf(ctx);
            SmallVector<ComparePart> elemParts;
            appendCompareParts(codeGen, elemParts, elemType, 0);
            if (elementComparesAsBytes(elemParts.span(), elemSize))
            {
                out.push_back({.kind = ComparePart::Kind::Content, .offset = base, .size = elemSize});
                return;
            }

            ComparePart& slicePart = out.emplace_back();
            slicePart.kind         = ComparePart::Kind::Slice;
            slicePart.offset       = base;
            slicePart.size         = elemSize;
            slicePart.elemParts.assign(std::make_move_iterator(elemParts.begin()), std::make_move_iterator(elemParts.end()));
            return;
        }

        if (type.isStruct())
        {
            const SymbolStruct& ownerStruct = type.payloadSymStruct();
            if (SymbolFunction* equalsFn = ownerStruct.selfEqualsFunction(ctx))
            {
                out.push_back({.kind = ComparePart::Kind::SpecOp, .offset = base, .size = size, .equalsFn = equalsFn});
                return;
            }

            if (ownerStruct.isUnion() || ownerStruct.fields().empty())
            {
                appendCompareBytes(out, base, size);
                return;
            }

            for (const SymbolVariable* field : ownerStruct.fields())
            {
                if (field)
                    appendCompareParts(codeGen, out, ctx.typeMgr().get(field->typeRef()), base + field->offset());
            }

            return;
        }

        if (type.isAggregate())
        {
            CodeGenStructHelpers::StructLikeFieldLayoutCursor cursor;
            for (size_t i = 0; i < type.payloadAggregate().types.size(); ++i)
            {
                const auto layout = CodeGenStructHelpers::structLikeFieldLayout(codeGen, cursor, type, i);
                appendCompareParts(codeGen, out, ctx.typeMgr().get(layout.typeRef), base + layout.offset);
            }
            return;
        }

        if (type.isArray())
        {
            const TypeInfo& elemType = ctx.typeMgr().get(type.payloadArrayElemTypeRef());
            const uint64_t  elemSize = elemType.sizeOf(ctx);
            if (!elemSize)
                return;

            SmallVector<ComparePart> elemParts;
            appendCompareParts(codeGen, elemParts, elemType, 0);

            if (elementComparesAsBytes(elemParts.span(), elemSize))
            {
                appendCompareBytes(out, base, size);
                return;
            }

            const uint64_t count = size / elemSize;
            if (count > K_COMPARE_UNROLLED_ELEMENTS)
            {
                ComparePart& arrayPart = out.emplace_back();
                arrayPart.kind         = ComparePart::Kind::Array;
                arrayPart.offset       = base;
                arrayPart.size         = elemSize;
                arrayPart.count        = count;
                arrayPart.elemParts.assign(std::make_move_iterator(elemParts.begin()), std::make_move_iterator(elemParts.end()));
                return;
            }

            for (uint64_t elem = 0; elem < count; ++elem)
            {
                for (const ComparePart& part : elemParts)
                {
                    const uint64_t offset = base + elem * elemSize + part.offset;
                    if (part.kind == ComparePart::Kind::Bytes)
                        appendCompareBytes(out, offset, part.size);
                    else
                        out.emplace_back(part).offset = offset;
                }
            }

            return;
        }

        appendCompareBytes(out, base, size);
    }

    void appendRecordOrTupleCompareParts(CodeGen& codeGen, SmallVector<ComparePart>& out, TypeRef leftTypeRef, TypeRef rightTypeRef)
    {
        if (leftTypeRef == rightTypeRef)
        {
            appendCompareParts(codeGen, out, codeGen.typeMgr().get(leftTypeRef), 0);
            return;
        }
        SmallVector<SemaHelpers::RecordOrTupleField> leftFields;
        SmallVector<SemaHelpers::RecordOrTupleField> rightFields;
        const bool                                   leftRecord  = SemaHelpers::collectRecordOrTupleFields(codeGen.ctx(), leftFields, leftTypeRef);
        const bool                                   rightRecord = SemaHelpers::collectRecordOrTupleFields(codeGen.ctx(), rightFields, rightTypeRef);
        SWC_ASSERT(leftRecord && rightRecord);
        const bool sameFieldOrder = leftFields.size() >= 8 &&
                                    std::ranges::equal(leftFields, rightFields, {}, &SemaHelpers::RecordOrTupleField::nameRef,
                                                       &SemaHelpers::RecordOrTupleField::nameRef);
        for (size_t i = 0; i < leftFields.size(); ++i)
        {
            const auto&              leftField  = leftFields[i];
            const auto&              rightField = !sameFieldOrder && leftField.nameRef.isValid()
                                                      ? *std::ranges::find(rightFields, leftField.nameRef, &SemaHelpers::RecordOrTupleField::nameRef)
                                                      : rightFields[i];
            SmallVector<ComparePart> fieldParts;
            appendRecordOrTupleCompareParts(codeGen, fieldParts, leftField.typeRef, rightField.typeRef);
            ComparePart& part = out.emplace_back();
            part.kind         = ComparePart::Kind::Fields;
            part.offset       = leftField.offset;
            part.rightOffset  = rightField.offset;
            part.elemParts.assign(std::make_move_iterator(fieldParts.begin()), std::make_move_iterator(fieldParts.end()));
        }
    }

    // Packed equality plus a move-mask reduces sixteen byte results to one
    // branch, halving the branches needed by eight-byte scalar chunks.
    void emitCompareBytesVectorChunk(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, uint64_t offset, MicroLabelRef notEqualLabel)
    {
        MicroBuilder&  builder     = codeGen.builder();
        const MicroReg leftVecReg  = codeGen.nextVirtualFloatRegister();
        const MicroReg rightVecReg = codeGen.nextVirtualFloatRegister();
        const MicroReg equalVecReg = codeGen.nextVirtualFloatRegister();
        const MicroReg maskReg     = codeGen.nextVirtualIntRegister();

        builder.emitLoadRegMem(leftVecReg, leftPayload.reg, offset, MicroOpBits::B128);
        builder.emitLoadRegMem(rightVecReg, rightPayload.reg, offset, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(equalVecReg, leftVecReg, rightVecReg, MicroOp::VecCmpEq8, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(maskReg, equalVecReg, MicroOp::VecMoveMaskB, MicroOpBits::B128);
        builder.emitCmpRegImm(maskReg, ApInt(0xFFFF, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, notEqualLabel);
    }

    void emitCompareBytesPart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        MicroBuilder& builder = codeGen.builder();

        uint64_t offset = part.offset;
        if (codeGen.buildCfgBackend().optimizes())
        {
            // Loop over long runs to keep large structs from generating hundreds
            // of unrolled comparison blocks.
            const uint64_t chunkCount = part.size / 16;
            if (chunkCount > K_COMPARE_UNROLLED_CHUNKS)
            {
                CodeGenNodePayload leftCursor  = leftPayload;
                CodeGenNodePayload rightCursor = rightPayload;
                leftCursor.reg                 = codeGen.nextVirtualIntRegister();
                rightCursor.reg                = codeGen.nextVirtualIntRegister();

                const MicroReg counterReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadAddressRegMem(leftCursor.reg, leftPayload.reg, offset, MicroOpBits::B64);
                builder.emitLoadAddressRegMem(rightCursor.reg, rightPayload.reg, offset, MicroOpBits::B64);
                builder.emitLoadRegImm(counterReg, ApInt(chunkCount, 64), MicroOpBits::B64);

                const MicroLabelRef loopLabel = builder.createLabel();
                builder.placeLabel(loopLabel);
                emitCompareBytesVectorChunk(codeGen, leftCursor, rightCursor, 0, notEqualLabel);

                builder.emitOpBinaryRegImm(leftCursor.reg, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(rightCursor.reg, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(counterReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitCmpRegImm(counterReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loopLabel);

                offset += chunkCount * 16;
            }

            while (part.offset + part.size - offset >= 16)
            {
                emitCompareBytesVectorChunk(codeGen, leftPayload, rightPayload, offset, notEqualLabel);
                offset += 16;
            }
        }

        while (offset < part.offset + part.size)
        {
            const uint64_t remain = part.offset + part.size - offset;

            MicroOpBits chunkBits;
            uint64_t    chunkSize;
            if (remain >= 8)
            {
                chunkBits = MicroOpBits::B64;
                chunkSize = 8;
            }
            else if (remain >= 4)
            {
                chunkBits = MicroOpBits::B32;
                chunkSize = 4;
            }
            else if (remain >= 2)
            {
                chunkBits = MicroOpBits::B16;
                chunkSize = 2;
            }
            else
            {
                chunkBits = MicroOpBits::B8;
                chunkSize = 1;
            }

            const MicroReg leftChunk  = codeGen.nextVirtualIntRegister();
            const MicroReg rightChunk = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(leftChunk, leftPayload.reg, static_cast<uint32_t>(offset), chunkBits);
            builder.emitLoadRegMem(rightChunk, rightPayload.reg, static_cast<uint32_t>(offset), chunkBits);
            builder.emitCmpRegReg(leftChunk, rightChunk, chunkBits);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, notEqualLabel);

            offset += chunkSize;
        }
    }

    // A helper answering 'true when equal' leaves the aggregate on its equal path.
    void emitJumpWhenPartAnsweredNotEqual(CodeGen& codeGen, MicroReg resultReg, MicroLabelRef notEqualLabel)
    {
        MicroBuilder& builder = codeGen.builder();
        builder.emitCmpRegImm(resultReg, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, notEqualLabel);
    }

    // A 'string' and a slice share one layout, so both ask '__sliceCmp' the same question; a
    // string is a view of single bytes.
    Result emitCompareContentPart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        const SymbolFunction* sliceCmpSymbol = preparedRuntimeCompareFunction(codeGen, IdentifierManager::PredefinedName::RuntimeSliceCmp);
        SWC_ASSERT(sliceCmpSymbol != nullptr);
        if (!sliceCmpSymbol)
            return Result::Error;

        MicroBuilder&  builder       = codeGen.builder();
        const MicroReg leftDataReg   = codeGen.nextVirtualIntRegister();
        const MicroReg rightDataReg  = codeGen.nextVirtualIntRegister();
        const MicroReg leftCountReg  = codeGen.nextVirtualIntRegister();
        const MicroReg rightCountReg = codeGen.nextVirtualIntRegister();
        const MicroReg sizeReg       = codeGen.nextVirtualIntRegister();
        const MicroReg resultReg     = codeGen.nextVirtualIntRegister();

        const auto dataOffset  = static_cast<uint32_t>(part.offset + offsetof(Runtime::Slice<std::byte>, ptr));
        const auto countOffset = static_cast<uint32_t>(part.offset + offsetof(Runtime::Slice<std::byte>, count));
        builder.emitLoadRegMem(leftDataReg, leftPayload.reg, dataOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(leftCountReg, leftPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightDataReg, rightPayload.reg, dataOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightCountReg, rightPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitLoadRegImm(sizeReg, ApInt(part.size, 64), MicroOpBits::B64);

        const MicroReg argRegs[] = {leftDataReg, rightDataReg, leftCountReg, rightCountReg, sizeReg};
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, *sliceCmpSymbol, argRegs, resultReg));

        emitJumpWhenPartAnsweredNotEqual(codeGen, resultReg, notEqualLabel);
        return Result::Continue;
    }

    Result emitCompareSpecOpPart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        SymbolFunction&    equalsFn     = *part.equalsFn;
        const CallConvKind callConvKind = equalsFn.callConvKind();
        const CallConv&    callConv     = CallConv::get(callConvKind);
        const auto&        params       = equalsFn.parameters();
        SWC_ASSERT(params.size() >= 2);

        MicroBuilder&  builder      = codeGen.builder();
        const MicroReg leftAddrReg  = codeGen.nextVirtualIntRegister();
        const MicroReg rightAddrReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadAddressRegMem(leftAddrReg, leftPayload.reg, part.offset, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(rightAddrReg, rightPayload.reg, part.offset, MicroOpBits::B64);

        CodeGenNodePayload otherPayload;
        otherPayload.reg = rightAddrReg;
        otherPayload.setIsAddress();

        SmallVector<ABICall::PreparedArg> preparedArgs;
        preparedArgs.reserve(2);
        CodeGenCallHelpers::appendDirectPreparedArg(preparedArgs, codeGen, callConv, params[0]->typeRef(), leftAddrReg);
        CodeGenCallHelpers::appendPreparedValueArg(preparedArgs, codeGen, callConv, otherPayload, params[1]->typeRef());

        CodeGenCallHelpers::emitPreparedCall(codeGen, equalsFn, callConv, preparedArgs);
        codeGen.function().addCallDependency(&equalsFn);

        const MicroReg                         resultReg     = codeGen.nextVirtualIntRegister();
        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(equalsFn.returnTypeRef()), ABITypeNormalize::Usage::Return);
        SWC_ASSERT(!normalizedRet.isVoid && !normalizedRet.isIndirect);
        ABICall::materializeReturnToReg(builder, resultReg, callConvKind, normalizedRet);

        emitJumpWhenPartAnsweredNotEqual(codeGen, resultReg, notEqualLabel);
        return Result::Continue;
    }

    Result emitComparePart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel);

    // Walk both sequences together; comparing parts at each cursor keeps code
    // size independent of the element count, which 'counterReg' holds and is never zero.
    Result emitCompareElementLoop(CodeGen& codeGen, const CodeGenNodePayload& leftCursor, const CodeGenNodePayload& rightCursor, MicroReg counterReg, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        MicroBuilder&       builder   = codeGen.builder();
        const MicroLabelRef loopLabel = builder.createLabel();
        builder.placeLabel(loopLabel);

        for (const ComparePart& elemPart : part.elemParts)
            SWC_RESULT(emitComparePart(codeGen, leftCursor, rightCursor, elemPart, notEqualLabel));

        builder.emitOpBinaryRegImm(leftCursor.reg, ApInt(part.size, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rightCursor.reg, ApInt(part.size, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counterReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(counterReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loopLabel);
        return Result::Continue;
    }

    Result emitCompareSlicePart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        MicroBuilder&      builder     = codeGen.builder();
        CodeGenNodePayload leftCursor  = leftPayload;
        CodeGenNodePayload rightCursor = rightPayload;
        leftCursor.reg                 = codeGen.nextVirtualIntRegister();
        rightCursor.reg                = codeGen.nextVirtualIntRegister();

        const MicroReg      counterReg    = codeGen.nextVirtualIntRegister();
        const MicroReg      rightCountReg = codeGen.nextVirtualIntRegister();
        const MicroLabelRef doneLabel     = builder.createLabel();
        const uint64_t      dataOffset    = part.offset + offsetof(Runtime::Slice<std::byte>, ptr);
        const uint64_t      countOffset   = part.offset + offsetof(Runtime::Slice<std::byte>, count);

        builder.emitLoadRegMem(counterReg, leftPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightCountReg, rightPayload.reg, countOffset, MicroOpBits::B64);
        builder.emitCmpRegReg(counterReg, rightCountReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, notEqualLabel);
        builder.emitCmpRegImm(counterReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);

        builder.emitLoadRegMem(leftCursor.reg, leftPayload.reg, dataOffset, MicroOpBits::B64);
        builder.emitLoadRegMem(rightCursor.reg, rightPayload.reg, dataOffset, MicroOpBits::B64);
        SWC_RESULT(emitCompareElementLoop(codeGen, leftCursor, rightCursor, counterReg, part, notEqualLabel));
        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result emitCompareArrayPart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        MicroBuilder&      builder     = codeGen.builder();
        CodeGenNodePayload leftCursor  = leftPayload;
        CodeGenNodePayload rightCursor = rightPayload;
        leftCursor.reg                 = codeGen.nextVirtualIntRegister();
        rightCursor.reg                = codeGen.nextVirtualIntRegister();

        const MicroReg counterReg = codeGen.nextVirtualIntRegister();

        builder.emitLoadAddressRegMem(leftCursor.reg, leftPayload.reg, part.offset, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(rightCursor.reg, rightPayload.reg, part.offset, MicroOpBits::B64);
        builder.emitLoadRegImm(counterReg, ApInt(part.count, 64), MicroOpBits::B64);
        return emitCompareElementLoop(codeGen, leftCursor, rightCursor, counterReg, part, notEqualLabel);
    }

    Result emitComparePart(CodeGen& codeGen, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, const ComparePart& part, MicroLabelRef notEqualLabel)
    {
        switch (part.kind)
        {
            case ComparePart::Kind::Fields:
            {
                CodeGenNodePayload left  = leftPayload;
                CodeGenNodePayload right = rightPayload;
                left.reg                 = codeGen.nextVirtualIntRegister();
                right.reg                = codeGen.nextVirtualIntRegister();
                codeGen.builder().emitLoadAddressRegMem(left.reg, leftPayload.reg, part.offset, MicroOpBits::B64);
                codeGen.builder().emitLoadAddressRegMem(right.reg, rightPayload.reg, part.rightOffset, MicroOpBits::B64);
                for (const ComparePart& fieldPart : part.elemParts)
                    SWC_RESULT(emitComparePart(codeGen, left, right, fieldPart, notEqualLabel));
                return Result::Continue;
            }
            case ComparePart::Kind::Float:
            {
                MicroBuilder&     builder = codeGen.builder();
                const MicroOpBits bits    = CodeGenTypeHelpers::bitsFromStorageSize(part.size);
                const MicroReg    left    = codeGen.nextVirtualFloatRegister();
                const MicroReg    right   = codeGen.nextVirtualFloatRegister();
                builder.emitLoadRegMem(left, leftPayload.reg, part.offset, bits);
                builder.emitLoadRegMem(right, rightPayload.reg, part.offset, bits);
                builder.emitCmpRegReg(left, right, bits);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, notEqualLabel);
                builder.emitJumpToLabel(MicroCond::Parity, MicroOpBits::B32, notEqualLabel);
                return Result::Continue;
            }
            case ComparePart::Kind::Content:
                return emitCompareContentPart(codeGen, leftPayload, rightPayload, part, notEqualLabel);
            case ComparePart::Kind::SpecOp:
                return emitCompareSpecOpPart(codeGen, leftPayload, rightPayload, part, notEqualLabel);
            case ComparePart::Kind::Array:
                return emitCompareArrayPart(codeGen, leftPayload, rightPayload, part, notEqualLabel);
            case ComparePart::Kind::Slice:
                return emitCompareSlicePart(codeGen, leftPayload, rightPayload, part, notEqualLabel);
            default:
                emitCompareBytesPart(codeGen, leftPayload, rightPayload, part, notEqualLabel);
                return Result::Continue;
        }
    }

    // Any part beyond a plain byte run needs the aggregate path at any size;
    // the scalar path can only compare storage bytes.
    bool hasOwnAnswerPart(std::span<const ComparePart> parts)
    {
        return std::ranges::any_of(parts, [](const ComparePart& part) { return part.kind != ComparePart::Kind::Bytes; });
    }

    // Walk every part of address-backed aggregates. A single register-sized
    // load would miss fields beyond the first machine word.
    Result emitAggregateEqualsBool(CodeGen& codeGen, TypeRef resultTypeRef, TokenId tokId, const CodeGenNodePayload& leftPayload, const CodeGenNodePayload& rightPayload, std::span<const ComparePart> parts)
    {
        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualIntRegister();

        const bool          isEqual       = tokId == TokenId::SymEqualEqual;
        const MicroLabelRef notEqualLabel = builder.createLabel();
        const MicroLabelRef doneLabel     = builder.createLabel();

        for (const ComparePart& part : parts)
            SWC_RESULT(emitComparePart(codeGen, leftPayload, rightPayload, part, notEqualLabel));

        builder.emitLoadRegImm(resultPayload.reg, ApInt(isEqual ? 1 : 0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(notEqualLabel);
        builder.emitLoadRegImm(resultPayload.reg, ApInt(isEqual ? 0 : 1, 32), MicroOpBits::B32);

        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    struct RelationalOperand
    {
        CodeGenNodePayload payload;        // The operand to compare: a scalar behind a reference is already looked through.
        TypeRef            typeRef;        // The type 'payload' holds.
        TypeRef            compareTypeRef; // The type the comparison is resolved with.
    };

    RelationalOperand prepareRelationalOperand(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        RelationalOperand result;
        result.payload = codeGen.payload(nodeRef);
        result.typeRef = resolveRelationalOperandTypeRef(codeGen, nodeRef, result.payload);
        SWC_ASSERT(result.typeRef.isValid());
        result.compareTypeRef = normalizeScalarReferenceOperand(codeGen, result.payload, result.typeRef);
        return result;
    }

    Result emitRelationalBool(CodeGen& codeGen, TypeRef resultTypeRef, const AstRelationalExpr& node, TokenId tokId)
    {
        const CodeGenNodePayload& leftPayload  = codeGen.payload(node.nodeLeftRef);
        const CodeGenNodePayload& rightPayload = codeGen.payload(node.nodeRightRef);
        RelationalOperand         left         = prepareRelationalOperand(codeGen, node.nodeLeftRef);
        RelationalOperand         right        = prepareRelationalOperand(codeGen, node.nodeRightRef);

        const TypeRef   compareTypeRef = resolveCompareTypeRef(codeGen, left.compareTypeRef, right.compareTypeRef);
        const TypeInfo& compareType    = codeGen.typeMgr().get(compareTypeRef);
        if ((tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual) && compareType.isString())
        {
            if (SymbolFunction* compareFunction = preparedRuntimeContentCompare(codeGen))
            {
                if (tryEmitKnownStringCompare(codeGen, resultTypeRef, tokId, node, leftPayload, rightPayload))
                    return Result::Continue;
                return emitStringCompareBool(codeGen, *compareFunction, resultTypeRef, tokId, leftPayload, rightPayload);
            }
        }

        if ((tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual) && compareType.isSlice())
        {
            if (const SymbolFunction* compareFunction = preparedRuntimeContentCompare(codeGen))
            {
                SmallVector<ComparePart> parts;
                appendCompareParts(codeGen, parts, compareType, 0);
                if (parts.front().kind == ComparePart::Kind::Slice)
                    return emitAggregateEqualsBool(codeGen, resultTypeRef, tokId, left.payload, right.payload, parts.span());
                return emitSliceCompareBool(codeGen, *compareFunction, resultTypeRef, tokId, left.payload, right.payload, compareType);
            }
        }

        if ((tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual) && compareType.isAnyTypeInfo(codeGen.ctx()))
            return emitTypeInfoCompareBool(codeGen, resultTypeRef, tokId, leftPayload, left.typeRef, rightPayload, right.typeRef, compareTypeRef);

        if ((tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual) &&
            codeGen.typeMgr().isRuntimeTypeInfoPointer(codeGen.ctx(), left.typeRef) &&
            codeGen.typeMgr().isRuntimeTypeInfoPointer(codeGen.ctx(), right.typeRef))
            return emitTypeInfoCompareBool(codeGen, resultTypeRef, tokId, leftPayload, left.typeRef, rightPayload, right.typeRef, codeGen.typeMgr().typeTypeInfo());

        // Compare wide aggregates over their full content, interfaces over both
        // receiver and method table, and members with custom equality at any size.
        // A scalar load would miss later fields and bypass those member comparisons.
        if ((tokId == TokenId::SymEqualEqual || tokId == TokenId::SymBangEqual) &&
            (SemaHelpers::isByValueAggregateType(compareType) || compareType.isInterface()))
        {
            SmallVector<ComparePart> parts;
            if (left.compareTypeRef != right.compareTypeRef && SemaHelpers::sameRecordOrTupleShape(codeGen.ctx(), left.compareTypeRef, right.compareTypeRef))
                appendRecordOrTupleCompareParts(codeGen, parts, left.compareTypeRef, right.compareTypeRef);
            else
                appendCompareParts(codeGen, parts, compareType, 0);

            const uint64_t size = compareType.sizeOf(codeGen.ctx());
            // A scalar comparison must cover exactly one native integer width.
            // Rounding a small aggregate up would read and compare its neighbours.
            const bool hasRegisterSize = size <= sizeof(uint64_t) && std::has_single_bit(size);
            const bool hasPadding      = parts.size() != 1 || parts.front().offset != 0 || parts.front().size != size;
            if (!hasRegisterSize || hasOwnAnswerPart(parts.span()) || hasPadding)
            {
                auto materializeAddress = [&](CodeGenNodePayload& payload, AstNodeRef operandRef, TypeRef operandTypeRef) {
                    if (payload.isAddress())
                        return;
                    const uint64_t size = codeGen.typeMgr().get(operandTypeRef).sizeOf(codeGen.ctx());
                    // Aggregates without a native register width already carry an ABI
                    // address, including typed null constants.
                    if (size > sizeof(uint64_t) || !std::has_single_bit(size))
                    {
                        payload.setIsAddress();
                        return;
                    }
                    const MicroReg address = codeGen.runtimeStorageAddressReg(operandRef);
                    codeGen.builder().emitLoadMemReg(address, 0, payload.reg, CodeGenTypeHelpers::bitsFromStorageSize(size));
                    payload.reg = address;
                    payload.setIsAddress();
                };
                materializeAddress(left.payload, node.nodeLeftRef, left.typeRef);
                materializeAddress(right.payload, node.nodeRightRef, right.typeRef);
                return emitAggregateEqualsBool(codeGen, resultTypeRef, tokId, left.payload, right.payload, parts.span());
            }
        }

        const MicroOpBits opBits = CodeGenTypeHelpers::compareBits(compareType, codeGen.ctx());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroReg leftReg, rightReg;
        materializeCompareOperand(leftReg, codeGen, left.payload, left.typeRef, compareTypeRef);
        materializeCompareOperand(rightReg, codeGen, right.payload, right.typeRef, compareTypeRef);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualIntRegister();

        MicroBuilder& builder = codeGen.builder();
        builder.emitCmpRegReg(leftReg, rightReg, opBits);

        const CodeGenCompareHelpers::CompareCondition condition = buildCompareCondition(tokId, compareType);
        CodeGenCompareHelpers::emitConditionBool(codeGen, resultPayload.reg, compareType, condition);
        return Result::Continue;
    }

    Result emitThreeWayCompare(CodeGen& codeGen, TypeRef resultTypeRef, const AstRelationalExpr& node)
    {
        const RelationalOperand left  = prepareRelationalOperand(codeGen, node.nodeLeftRef);
        const RelationalOperand right = prepareRelationalOperand(codeGen, node.nodeRightRef);

        const TypeRef     compareTypeRef = resolveCompareTypeRef(codeGen, left.compareTypeRef, right.compareTypeRef);
        const TypeInfo&   compareType    = codeGen.typeMgr().get(compareTypeRef);
        const MicroOpBits opBits         = CodeGenTypeHelpers::compareBits(compareType, codeGen.ctx());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroReg leftReg, rightReg;
        materializeCompareOperand(leftReg, codeGen, left.payload, left.typeRef, compareTypeRef);
        materializeCompareOperand(rightReg, codeGen, right.payload, right.typeRef, compareTypeRef);

        MicroBuilder& builder = codeGen.builder();

        const CodeGenCompareHelpers::CompareCondition lessCond  = buildCompareCondition(TokenId::SymLess, compareType);
        const CodeGenCompareHelpers::CompareCondition greatCond = buildCompareCondition(TokenId::SymGreater, compareType);

        const MicroReg lessReg  = codeGen.nextVirtualIntRegister();
        const MicroReg greatReg = codeGen.nextVirtualIntRegister();
        builder.emitCmpRegReg(leftReg, rightReg, opBits);
        builder.emitSetCondReg(lessReg, lessCond.primaryCond);
        builder.emitLoadZeroExtendRegReg(lessReg, lessReg, MicroOpBits::B32, MicroOpBits::B8);

        builder.emitSetCondReg(greatReg, greatCond.primaryCond);
        builder.emitLoadZeroExtendRegReg(greatReg, greatReg, MicroOpBits::B32, MicroOpBits::B8);

        if (CodeGenCompareHelpers::needsFloatUnorderedHandling(compareType, lessCond))
        {
            const MicroReg orderedReg = codeGen.nextVirtualIntRegister();
            builder.emitSetCondReg(orderedReg, MicroCond::NotParity);
            builder.emitLoadZeroExtendRegReg(orderedReg, orderedReg, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitOpBinaryRegReg(lessReg, orderedReg, MicroOp::And, MicroOpBits::B32);
        }

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);

        // `<=>` is reconstructed from two predicates: `left > right` minus `left < right` yields
        // {+1, 0, -1} without needing a dedicated three-way compare opcode.
        builder.emitLoadRegReg(resultPayload.reg, greatReg, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(resultPayload.reg, lessReg, MicroOp::Subtract, MicroOpBits::B32);
        return Result::Continue;
    }

    // `(x <=> y) op 0` orders x and y exactly as `x op y` does when they are
    // integers: the sign is -1, 0 or 1 by the same order. Returns the three-way
    // node whose operands the relation can compare directly, so no sign is
    // built and tested; its own code is left unread. A float three-way gives 0
    // for an unordered pair, which `x == y` does not, so it keeps its sign.
    const AstRelationalExpr* threeWayComparedWithZero(CodeGen& codeGen, const AstRelationalExpr& node, TokenId tokId)
    {
        if (tokId != TokenId::SymLess && tokId != TokenId::SymLessEqual && tokId != TokenId::SymGreater && tokId != TokenId::SymGreaterEqual &&
            tokId != TokenId::SymEqualEqual && tokId != TokenId::SymBangEqual)
            return nullptr;

        const SemaNodeView zeroView = codeGen.viewConstant(node.nodeRightRef);
        if (!zeroView.hasConstant() || !zeroView.cst()->isInt() || !zeroView.cst()->getInt().isZero())
            return nullptr;

        AstNodeRef threeWayRef = node.nodeLeftRef;
        while (threeWayRef.isValid() && codeGen.node(threeWayRef).is(AstNodeId::ParenExpr))
            threeWayRef = codeGen.node(threeWayRef).cast<AstParenExpr>().nodeExprRef;
        if (threeWayRef.isInvalid())
            return nullptr;
        const auto* threeWay = codeGen.node(threeWayRef).safeCast<AstRelationalExpr>();
        if (!threeWay || codeGen.token(threeWay->codeRef()).id != TokenId::SymLessEqualGreater)
            return nullptr;
        const auto* specOp = codeGen.sema().semaPayload<RelationalSpecOpPayload>(threeWayRef);
        if (specOp && specOp->calledFn != nullptr)
            return nullptr;

        for (const AstNodeRef operandRef : {threeWay->nodeLeftRef, threeWay->nodeRightRef})
        {
            const TypeInfo* type = codeGen.viewType(operandRef).type();
            if (!type || !type->unwrapAliasEnumTypeOrSelf(codeGen.ctx()).isIntLike())
                return nullptr;
        }
        return threeWay;
    }

    // Element-wise simd compare: the result is a mask vector, not a bool.
    Result emitRelationalVector(CodeGen& codeGen, TypeRef resultTypeRef, const AstRelationalExpr& node, TokenId tokId)
    {
        const SemaNodeView leftView = codeGen.viewType(node.nodeLeftRef);
        const TypeInfo&    vecType  = SemaHelpers::aliasEnumType(codeGen.sema(), leftView);
        SWC_ASSERT(vecType.isSimd());

        const TypeInfo& laneType = codeGen.typeMgr().get(vecType.payloadSimdLaneTypeRef());

        const MicroReg    lhsReg     = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(node.nodeLeftRef));
        const MicroReg    rhsReg     = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(node.nodeRightRef));
        const MicroOpBits vectorBits = CodeGenTypeHelpers::scalarStoreBits(vecType, codeGen.ctx());
        const MicroReg    maskReg    = CodeGenVectorHelpers::emitCompare(codeGen, tokId, lhsReg, rhsReg, laneType, vectorBits);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = maskReg;
        return Result::Continue;
    }
}

Result AstRelationalExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const Token& tok               = codeGen.token(codeRef());
    const auto*  relationalPayload = codeGen.sema().semaPayload<RelationalSpecOpPayload>(codeGen.curNodeRef());
    if (relationalPayload && relationalPayload->calledFn != nullptr)
    {
        const TypeRef resultTypeRef = codeGen.viewType(codeGen.curNodeRef()).typeRef();
        SWC_ASSERT(resultTypeRef.isValid());

        const auto& calledFn = *relationalPayload->calledFn;
        if (calledFn.specOpKind() == SpecOpKind::OpEquals || calledFn.specOpKind() == SpecOpKind::OpCompare)
            return emitSpecialRelational(codeGen, tok.id, calledFn, resultTypeRef, *relationalPayload);
    }

    const SemaNodeView resultView    = codeGen.curViewType();
    const TypeRef      resultTypeRef = resultView.typeRef();
    if (resultView.type() && resultView.type()->isSimd())
        return emitRelationalVector(codeGen, resultTypeRef, *this, tok.id);

    if (tok.id == TokenId::SymLessEqualGreater)
        return emitThreeWayCompare(codeGen, resultTypeRef, *this);

    SWC_INTERNAL_CHECK(Token::isOpRelational(tok.id));
    if (const AstRelationalExpr* threeWay = threeWayComparedWithZero(codeGen, *this, tok.id))
        return emitRelationalBool(codeGen, resultTypeRef, *threeWay, tok.id);
    return emitRelationalBool(codeGen, resultTypeRef, *this, tok.id);
}

SWC_END_NAMESPACE();
