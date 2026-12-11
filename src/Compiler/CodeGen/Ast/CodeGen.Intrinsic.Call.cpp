#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/RuntimeContext.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenIntegerConversion.h"
#include "Compiler/CodeGen/Core/CodeGenInterfaceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenReferenceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenTaggedHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenVectorHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/Fold.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t K_RUNTIME_EXCEPTION_KIND_ASSERT = 3;
    constexpr uint64_t K_RUNTIME_EXCEPTION_KIND_CHECK  = 5;

    bool isVerdictIntrinsic(TokenId id)
    {
        return id == TokenId::IntrinsicRequire || id == TokenId::IntrinsicCheck;
    }

    bool isAssertLikeIntrinsic(TokenId id)
    {
        return id == TokenId::IntrinsicAssert || isVerdictIntrinsic(id);
    }

    // The source of the condition, from the token after the opening parenthesis to the first
    // comma or closing parenthesis at the call's own depth. A verdict without a message reports it.
    std::string_view verdictConditionText(const CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        if (!node.srcViewRef().isValid() || !node.tokRef().isValid())
            return {};

        const SourceView&         srcView = codeGen.srcView(node.srcViewRef());
        const std::vector<Token>& tokens  = srcView.tokens();
        uint32_t                  index   = node.tokRef().get() + 1;
        if (index >= tokens.size() || tokens[index].id != TokenId::SymLeftParen)
            return {};

        const uint32_t first = ++index;
        uint32_t       depth = 0;
        for (; index < tokens.size(); ++index)
        {
            const TokenId id = tokens[index].id;
            if (id == TokenId::SymLeftParen || id == TokenId::SymLeftBracket || id == TokenId::SymLeftCurly)
                ++depth;
            else if (id == TokenId::SymRightParen || id == TokenId::SymRightBracket || id == TokenId::SymRightCurly)
            {
                if (!depth)
                    break;
                --depth;
            }
            else if (id == TokenId::SymComma && !depth)
                break;
        }

        if (index == first || index >= tokens.size())
            return {};

        const uint32_t start = srcView.tokenByteStart(tokens[first]);
        const uint32_t end   = srcView.tokenByteEnd(tokens[index - 1]);
        return Utf8Helper::trim(srcView.codeView(start, end - start));
    }

    ConstantRef makeZeroStructConstant(CodeGen& codeGen, TypeRef typeRef)
    {
        const ConstantRef cstRef = codeGen.cstMgr().addZeroPayloadConstant(codeGen.ctx(), typeRef);
        SWC_ASSERT(cstRef.isValid());
        return cstRef;
    }

    enum class BitCountKind
    {
        Nz,
        Tz,
        Lz,
    };

    enum class FloatRoundKind : uint8_t
    {
        Floor = 1,
        Ceil  = 2,
        Trunc = 3,
    };

    using CodeGenInterfaceHelpers::InterfaceCastInfo;

    struct InterfaceMakeRuntimeCandidate
    {
        TypeRef           objectTypeRef = TypeRef::invalid();
        InterfaceCastInfo castInfo;
    };

    struct InterfaceTableRuntimeCandidate
    {
        TypeRef           objectTypeRef    = TypeRef::invalid();
        TypeRef           interfaceTypeRef = TypeRef::invalid();
        InterfaceCastInfo castInfo;
    };

    struct PreparedInterfaceMakeRuntimeCandidate
    {
        ConstantRef       objectTypeCstRef     = ConstantRef::invalid();
        ConstantRef       interfaceTableCstRef = ConstantRef::invalid();
        InterfaceCastInfo castInfo;
    };

    struct PreparedInterfaceTableRuntimeCandidate
    {
        ConstantRef objectTypeCstRef     = ConstantRef::invalid();
        ConstantRef interfaceTypeCstRef  = ConstantRef::invalid();
        ConstantRef interfaceTableCstRef = ConstantRef::invalid();
    };

    void collectRuntimeInterfaceSymbolsRec(const SymbolMap& symbolMap, SmallVector<const SymbolInterface*>& outSymbols, PointerSet<const SymbolInterface>& seenSymbols)
    {
        std::vector<const Symbol*> symbols;
        symbolMap.getAllSymbols(symbols);
        for (const Symbol* symbol : symbols)
        {
            SWC_ASSERT(symbol != nullptr);

            if (symbol->isInterface())
            {
                const auto* symInterface = &symbol->cast<SymbolInterface>();
                if (seenSymbols.insert(symInterface))
                    outSymbols.push_back(symInterface);
            }

            if (symbol->isModule() || symbol->isNamespace() || symbol->isStruct())
                collectRuntimeInterfaceSymbolsRec(*symbol->asSymMap(), outSymbols, seenSymbols);
        }
    }

    MicroOpBits loadIntrinsicNumericOperand(CodeGen& codeGen, MicroReg& outReg, const CodeGenNodePayload& operandPayload, const TypeInfo& operandType)
    {
        outReg                   = codeGen.nextVirtualRegisterForType(operandType.typeRef(), operandType);
        const MicroOpBits opBits = CodeGenTypeHelpers::numericBits(operandType);
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroBuilder& builder = codeGen.builder();
        if (operandPayload.isAddress())
            builder.emitLoadRegMem(outReg, operandPayload.reg, 0, opBits);
        else
            builder.emitLoadRegReg(outReg, operandPayload.reg, opBits);
        return opBits;
    }

    void loadIntrinsicNumericOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef)
    {
        const TypeInfo& operandType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), operandTypeRef);
        loadIntrinsicNumericOperand(codeGen, outReg, operandPayload, operandType);
    }

    void convertIntrinsicNumericOperand(CodeGen& codeGen, MicroReg& outReg, const TypeInfo& srcType, MicroOpBits srcBits, TypeRef dstTypeRef)
    {
        const TypeInfo& dstType           = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        const TypeRef   dstStorageTypeRef = dstType.typeRef();
        if (srcType.typeRef() == dstStorageTypeRef)
            return;

        const MicroOpBits dstBits = CodeGenTypeHelpers::numericBits(dstType);
        SWC_ASSERT(srcBits != MicroOpBits::Zero);
        SWC_ASSERT(dstBits != MicroOpBits::Zero);

        if (!CodeGenIntegerConversion::tryConvertScalarOperand(codeGen, outReg, {&srcType, srcBits}, {&dstType, dstBits}, dstStorageTypeRef))
            SWC_INTERNAL_ERROR();
    }

    void materializeIntrinsicNumericOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef, TypeRef resultTypeRef)
    {
        const TypeInfo&   operandType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), operandTypeRef);
        const MicroOpBits operandBits = loadIntrinsicNumericOperand(codeGen, outReg, operandPayload, operandType);
        if (operandTypeRef != resultTypeRef)
            convertIntrinsicNumericOperand(codeGen, outReg, operandType, operandBits, resultTypeRef);
    }

    bool tryGetIntrinsicMemSizeConst(CodeGen& codeGen, AstNodeRef sizeRef, uint32_t& outSizeInBytes)
    {
        outSizeInBytes              = 0;
        const SemaNodeView sizeView = codeGen.viewConstant(sizeRef);
        if (!sizeView.hasConstant())
            return false;

        const ConstantValue& sizeCst = *sizeView.cst();
        if (!sizeCst.isInt())
            return false;

        const ApsInt& sizeInt = sizeCst.getInt();
        if (!sizeInt.fit64())
            return false;

        const uint64_t sizeU64 = sizeInt.as64();
        if (sizeU64 > std::numeric_limits<uint32_t>::max())
            return false;

        outSizeInBytes = static_cast<uint32_t>(sizeU64);
        return true;
    }

    bool isIntrinsicIntConstantZero(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        const SemaNodeView valueView = codeGen.viewConstant(nodeRef);
        if (!valueView.hasConstant())
            return false;

        const ConstantValue& valueCst = *valueView.cst();
        if (!valueCst.isInt())
            return false;

        return valueCst.getInt().isZero();
    }

    MicroReg materializeIntrinsicIntArgReg(CodeGen& codeGen, const CodeGenNodePayload& payload, MicroOpBits opBits)
    {
        const MicroReg outReg = codeGen.nextVirtualIntRegister();
        if (payload.isAddress())
            codeGen.builder().emitLoadRegMem(outReg, payload.reg, 0, opBits);
        else
            codeGen.builder().emitLoadRegReg(outReg, payload.reg, opBits);
        return outReg;
    }

    AstNodeRef fixedArrayIndex(CodeGen& codeGen, AstNodeRef pointerRef)
    {
        AstNodeRef pointerSourceRef = pointerRef;
        while (pointerSourceRef.isValid() && codeGen.node(pointerSourceRef).is(AstNodeId::ParenExpr))
            pointerSourceRef = codeGen.node(pointerSourceRef).cast<AstParenExpr>().nodeExprRef;

        if (!pointerSourceRef.isValid() || !codeGen.node(pointerSourceRef).is(AstNodeId::UnaryExpr) ||
            codeGen.token(codeGen.node(pointerSourceRef).codeRef()).id != TokenId::KwdRef)
            return AstNodeRef::invalid();

        const AstNodeRef elementRef = codeGen.node(pointerSourceRef).cast<AstUnaryExpr>().nodeExprRef;
        if (!elementRef.isValid() || !codeGen.node(elementRef).is(AstNodeId::IndexExpr))
            return AstNodeRef::invalid();

        const AstIndexExpr& indexNode = codeGen.node(elementRef).cast<AstIndexExpr>();
        const SemaNodeView  arrayView = codeGen.viewType(indexNode.nodeExprRef);
        if (!arrayView.type() || !arrayView.type()->isArray() || arrayView.type()->payloadArrayDims().empty())
            return AstNodeRef::invalid();

        return elementRef;
    }

    bool isStableDynamicFixedArrayIndex(CodeGen& codeGen, AstNodeRef indexRef)
    {
        while (indexRef.isValid() && codeGen.node(indexRef).is(AstNodeId::ParenExpr))
            indexRef = codeGen.node(indexRef).cast<AstParenExpr>().nodeExprRef;

        if (!indexRef.isValid() || codeGen.node(indexRef).isNot(AstNodeId::Identifier))
            return false;

        const Symbol* symbol = codeGen.viewSymbol(indexRef).sym();
        if (!symbol || !symbol->is(SymbolKind::Variable))
            return false;

        const SymbolVariable& variable = symbol->cast<SymbolVariable>();
        return variable.hasExtraFlag(SymbolVariableFlagsE::Let) &&
               variable.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) &&
               !variable.hasExtraFlag(SymbolVariableFlagsE::Parameter) &&
               !variable.hasExtraFlag(SymbolVariableFlagsE::ClosureCapture) &&
               !variable.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage);
    }

    AstNodeRef fixedArrayIndexThroughImmutableAlias(CodeGen& codeGen, AstNodeRef pointerRef, bool& isAlias, uint32_t aliasDepth = 0)
    {
        isAlias = false;
        if (const AstNodeRef directElementRef = fixedArrayIndex(codeGen, pointerRef); directElementRef.isValid())
            return directElementRef;
        if (aliasDepth >= 8)
            return AstNodeRef::invalid();

        AstNodeRef pointerSourceRef = pointerRef;
        while (pointerSourceRef.isValid() && codeGen.node(pointerSourceRef).is(AstNodeId::ParenExpr))
            pointerSourceRef = codeGen.node(pointerSourceRef).cast<AstParenExpr>().nodeExprRef;

        if (!pointerSourceRef.isValid() || codeGen.node(pointerSourceRef).isNot(AstNodeId::Identifier))
            return AstNodeRef::invalid();

        const SemaNodeView pointerView = codeGen.viewSymbol(pointerSourceRef);
        const Symbol*      symbol      = pointerView.sym();
        if (!symbol || !symbol->is(SymbolKind::Variable))
            return AstNodeRef::invalid();

        const SymbolVariable& variable = symbol->cast<SymbolVariable>();
        if (!variable.hasExtraFlag(SymbolVariableFlagsE::Let) ||
            !variable.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) ||
            variable.hasExtraFlag(SymbolVariableFlagsE::Parameter) ||
            variable.hasExtraFlag(SymbolVariableFlagsE::ClosureCapture) ||
            variable.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage))
            return AstNodeRef::invalid();

        const AstSingleVarDecl* declaration = variable.declAs<AstSingleVarDecl>();
        if (!declaration || declaration->nodeInitRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNodeRef elementRef = fixedArrayIndexThroughImmutableAlias(codeGen, declaration->nodeInitRef, isAlias, aliasDepth + 1);
        if (elementRef.isInvalid())
            return AstNodeRef::invalid();

        isAlias = true;
        return elementRef;
    }

    MicroReg materializeFixedArrayIndex(CodeGen& codeGen, AstNodeRef indexRef)
    {
        const CodeGenNodePayload& payload = codeGen.payload(indexRef);
        const TypeRef             typeRef = CodeGenExprView::payloadTypeRef(codeGen, payload, indexRef);
        const TypeInfo&           type    = codeGen.typeMgr().get(typeRef);
        const MicroOpBits         bits    = CodeGenTypeHelpers::copyBits(type);
        if (bits == MicroOpBits::B64)
            return materializeIntrinsicIntArgReg(codeGen, payload, bits);

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg result  = codeGen.nextVirtualIntRegister();
        if (payload.isAddress())
        {
            if (type.isIntSigned())
                builder.emitLoadSignedExtendRegMem(result, payload.reg, 0, MicroOpBits::B64, bits);
            else
                builder.emitLoadZeroExtendRegMem(result, payload.reg, 0, MicroOpBits::B64, bits);
        }
        else if (type.isIntSigned())
            builder.emitLoadSignedExtendRegReg(result, payload.reg, MicroOpBits::B64, bits);
        else
            builder.emitLoadZeroExtendRegReg(result, payload.reg, MicroOpBits::B64, bits);
        return result;
    }

    std::optional<uint64_t> unsignedConstant(const SemaNodeView& view)
    {
        if (!view.cst() || !view.cst()->isInt())
            return std::nullopt;

        const ApsInt& value = view.cst()->getInt();
        if (!value.fits64() || value.isNegative())
            return std::nullopt;
        return static_cast<uint64_t>(value.as64());
    }

    struct FixedArrayByteCheck
    {
        AstNodeRef dynamicIndexRef;
        uint64_t   arrayCount     = 0;
        uint64_t   arrayBytes     = 0;
        uint64_t   elementSize    = 0;
        uint64_t   availableBytes = 0;
        bool       rejectAll      = false;
    };

    std::optional<FixedArrayByteCheck> fixedArrayByteCheck(CodeGen& codeGen, AstNodeRef pointerRef, AstNodeRef sizeRef)
    {
        bool             isAlias    = false;
        const AstNodeRef elementRef = fixedArrayIndexThroughImmutableAlias(codeGen, pointerRef, isAlias);
        if (elementRef.isInvalid())
            return std::nullopt;

        const AstIndexExpr& indexNode   = codeGen.node(elementRef).cast<AstIndexExpr>();
        const SemaNodeView  arrayView   = codeGen.viewType(indexNode.nodeExprRef);
        const uint64_t      arrayCount  = arrayView.type()->payloadArrayDims()[0];
        const uint64_t      elementSize = codeGen.viewType(elementRef).type()->sizeOf(codeGen.ctx());
        const uint64_t      arraySize   = arrayView.type()->sizeOf(codeGen.ctx());
        const SemaNodeView  indexView   = codeGen.viewTypeConstant(indexNode.nodeArgRef);
        if (!indexView.cst() || !indexView.cst()->isInt())
        {
            if (isAlias && !isStableDynamicFixedArrayIndex(codeGen, indexNode.nodeArgRef))
                return std::nullopt;
            return FixedArrayByteCheck{.dynamicIndexRef = indexNode.nodeArgRef, .arrayCount = arrayCount, .arrayBytes = arraySize, .elementSize = elementSize};
        }

        const ApsInt& index = indexView.cst()->getInt();
        if (!index.fits64() || index.isNegative() || static_cast<uint64_t>(index.as64()) >= arrayCount)
            return FixedArrayByteCheck{.rejectAll = true};

        const uint64_t elementIndex = static_cast<uint64_t>(index.as64());
        if (elementSize && elementIndex > arraySize / elementSize)
            return FixedArrayByteCheck{.rejectAll = true};

        const uint64_t availableBytes = elementSize ? arraySize - elementIndex * elementSize : 0;
        const auto     size           = unsignedConstant(codeGen.viewTypeConstant(sizeRef));
        if (size && *size <= availableBytes)
            return std::nullopt;
        return FixedArrayByteCheck{.availableBytes = availableBytes};
    }

    Result emitFixedArrayByteCheck(CodeGen& codeGen, SymbolFunction& panicFunction, const FixedArrayByteCheck& check, MicroReg byteCountReg)
    {
        if (check.dynamicIndexRef.isValid())
        {
            const MicroReg indexReg = materializeFixedArrayIndex(codeGen, check.dynamicIndexRef);
            return CodeGenSafety::emitDynamicFixedArrayByteCountCheck(codeGen, panicFunction, indexReg, byteCountReg, check.arrayCount, check.arrayBytes, check.elementSize);
        }

        return CodeGenSafety::emitFixedArrayByteCountCheck(codeGen, panicFunction, byteCountReg, check.availableBytes, check.rejectAll);
    }

    Result waitFixedArrayPanic(CodeGen& codeGen, SymbolFunction*& panicFunction)
    {
        // Lowering can need this signature before the parallel runtime analysis publishes it.
        // Wait at the start of the intrinsic so its lowering can be retried without emitting twice.
        return codeGen.sema().waitRuntimeFunction(IdentifierManager::RuntimeFunctionKind::SafetyPanic, panicFunction, codeGen.curNode().codeRef());
    }

    TypeRef intrinsicOperandTypeRef(CodeGen& codeGen, AstNodeRef nodeRef, const CodeGenNodePayload& payload)
    {
        if (payload.typeRef.isValid())
            return payload.typeRef;
        return codeGen.viewType(nodeRef).typeRef();
    }

    using CodeGenInterfaceHelpers::prepareInterfaceMethodTable;
    using CodeGenInterfaceHelpers::resolveInterfaceCastInfo;

    Result prepareTypeInfoValuePointer(ConstantRef& outRef, CodeGen& codeGen, TypeRef typeRef, AstNodeRef ownerNodeRef)
    {
        SWC_RESULT(codeGen.cstMgr().makeTypeInfo(codeGen.sema(), outRef, typeRef, ownerNodeRef));
        const ConstantValue& typeInfoCst = codeGen.cstMgr().get(outRef);
        SWC_ASSERT(typeInfoCst.isValuePointer());
        return Result::Continue;
    }

    void collectMakeInterfaceRuntimeCandidatesRec(CodeGen& codeGen, const SymbolMap& symbolMap, const SymbolInterface& dstItf, SmallVector<InterfaceMakeRuntimeCandidate>& outCandidates)
    {
        std::vector<const Symbol*> symbols;
        symbolMap.getAllSymbols(symbols);
        for (const Symbol* symbol : symbols)
        {
            SWC_ASSERT(symbol != nullptr);

            if (symbol->isStruct())
            {
                const auto& symStruct = symbol->cast<SymbolStruct>();
                if (!symStruct.isTyped() || !symStruct.isSemaCompleted())
                    continue;

                const TypeRef objectTypeRef = symStruct.typeRef();
                if (objectTypeRef.isValid())
                {
                    const TypeInfo& objectType = codeGen.typeMgr().get(objectTypeRef);
                    if (objectType.isStruct())
                    {
                        InterfaceCastInfo castInfo;
                        if (resolveInterfaceCastInfo(codeGen, objectType.payloadSymStruct(), dstItf, castInfo))
                            outCandidates.push_back({.objectTypeRef = objectTypeRef, .castInfo = castInfo});
                    }
                }

                collectMakeInterfaceRuntimeCandidatesRec(codeGen, *symStruct.asSymMap(), dstItf, outCandidates);
                continue;
            }

            if (symbol->isModule() || symbol->isNamespace())
                collectMakeInterfaceRuntimeCandidatesRec(codeGen, *symbol->asSymMap(), dstItf, outCandidates);
        }
    }

    void collectTableOfRuntimeCandidatesRec(CodeGen& codeGen, const SymbolMap& symbolMap, std::span<const SymbolInterface* const> interfaces, SmallVector<InterfaceTableRuntimeCandidate>& outCandidates)
    {
        std::vector<const Symbol*> symbols;
        symbolMap.getAllSymbols(symbols);
        for (const Symbol* symbol : symbols)
        {
            SWC_ASSERT(symbol != nullptr);

            if (symbol->isStruct())
            {
                const auto& symStruct = symbol->cast<SymbolStruct>();
                if (!symStruct.isTyped() || !symStruct.isSemaCompleted())
                {
                    collectTableOfRuntimeCandidatesRec(codeGen, *symStruct.asSymMap(), interfaces, outCandidates);
                    continue;
                }

                const TypeRef objectTypeRef = symStruct.typeRef();
                if (objectTypeRef.isValid())
                {
                    const TypeInfo& objectType = codeGen.typeMgr().get(objectTypeRef);
                    if (objectType.isStruct())
                    {
                        for (const SymbolInterface* interfaceSym : interfaces)
                        {
                            SWC_ASSERT(interfaceSym != nullptr);
                            InterfaceCastInfo castInfo;
                            if (resolveInterfaceCastInfo(codeGen, objectType.payloadSymStruct(), *interfaceSym, castInfo))
                                outCandidates.push_back({.objectTypeRef = objectTypeRef, .interfaceTypeRef = interfaceSym->typeRef(), .castInfo = castInfo});
                        }
                    }
                }

                collectTableOfRuntimeCandidatesRec(codeGen, *symStruct.asSymMap(), interfaces, outCandidates);
                continue;
            }

            if (symbol->isModule() || symbol->isNamespace())
                collectTableOfRuntimeCandidatesRec(codeGen, *symbol->asSymMap(), interfaces, outCandidates);
        }
    }

    TypeRef intrinsicMakeInterfaceObjectTypeRef(CodeGen& codeGen, AstNodeRef typeRefNode)
    {
        const SemaNodeView typeView = codeGen.viewTypeConstant(typeRefNode);
        if (typeView.type() && typeView.type()->isTypeValue())
            return codeGen.typeMgr().unwrapAliasEnum(codeGen.ctx(), typeView.type()->payloadTypeRef());

        if (!typeView.cstRef().isValid())
            return TypeRef::invalid();

        const TypeRef resolvedTypeRef = codeGen.cstMgr().makeTypeValue(codeGen.sema(), typeView.cstRef());
        if (!resolvedTypeRef.isValid())
            return TypeRef::invalid();

        return codeGen.typeMgr().unwrapAliasEnum(codeGen.ctx(), resolvedTypeRef);
    }

    using CodeGenInterfaceHelpers::emitLoadInterfaceMethodTableAddress;

    MicroReg materializeInterfaceObjectPointer(CodeGen& codeGen, const CodeGenNodePayload& objectPayload, TypeRef objectValueTypeRef, const MicroReg runtimeStorageReg, const uint64_t objectSpillOffset)
    {
        MicroBuilder&   builder         = codeGen.builder();
        const TypeInfo& objectValueType = codeGen.typeMgr().get(objectValueTypeRef);

        if (objectValueType.isNull())
        {
            const MicroReg objectReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegImm(objectReg, ApInt(0, 64), MicroOpBits::B64);
            return objectReg;
        }

        if (objectValueType.isPointerLikeAliasAware(codeGen.ctx()) || objectValueType.isReference())
        {
            const MicroReg objectReg = codeGen.nextVirtualIntRegister();
            if (objectPayload.isAddress())
                builder.emitLoadRegMem(objectReg, objectPayload.reg, 0, MicroOpBits::B64);
            else
                builder.emitLoadRegReg(objectReg, objectPayload.reg, MicroOpBits::B64);
            return objectReg;
        }

        const uint64_t objectSize = objectValueType.sizeOf(codeGen.ctx());
        if (objectPayload.isAddress() || (objectPayload.isValue() && objectSize > sizeof(uint64_t)))
            return objectPayload.reg;

        SWC_ASSERT(objectSpillOffset <= std::numeric_limits<uint32_t>::max());
        const MicroReg spillReg  = codeGen.offsetAddressReg(runtimeStorageReg, static_cast<uint32_t>(objectSpillOffset));
        const auto     storeBits = CodeGenTypeHelpers::bitsFromStorageSize(objectSize);
        SWC_ASSERT(storeBits != MicroOpBits::Zero);
        builder.emitLoadMemReg(spillReg, 0, objectPayload.reg, storeBits);
        return spillReg;
    }

    Result emitMakeInterfaceValue(CodeGen& codeGen, const SymbolInterface& interfaceSym, const InterfaceCastInfo& castInfo, ConstantRef interfaceTableCstRef, const CodeGenNodePayload& objectPayload, TypeRef objectValueTypeRef, const MicroReg runtimeStorageReg, const uint64_t objectSpillOffset)
    {
        MicroBuilder&   builder         = codeGen.builder();
        const TypeInfo& objectValueType = codeGen.typeMgr().get(objectValueTypeRef);
        SWC_UNUSED(interfaceSym);

        MicroReg objectReg = materializeInterfaceObjectPointer(codeGen, objectPayload, objectValueTypeRef, runtimeStorageReg, objectSpillOffset);
        if (castInfo.usingField)
        {
            const SymbolVariable& usingField = *castInfo.usingField;
            if (objectValueType.isNull())
            {
                const MicroReg nullReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegImm(nullReg, ApInt(0, 64), MicroOpBits::B64);
                objectReg = nullReg;
            }
            else if (castInfo.usingFieldIsPointer)
            {
                const MicroReg adjustedReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(adjustedReg, objectReg, usingField.offset(), MicroOpBits::B64);
                objectReg = adjustedReg;
            }
            else if (usingField.offset())
            {
                const MicroReg adjustedReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(adjustedReg, objectReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(adjustedReg, ApInt(usingField.offset(), 64), MicroOp::Add, MicroOpBits::B64);
                objectReg = adjustedReg;
            }
        }

        builder.emitLoadMemReg(runtimeStorageReg, offsetof(Runtime::Interface, obj), objectReg, MicroOpBits::B64);
        MicroReg itableReg = MicroReg::invalid();
        emitLoadInterfaceMethodTableAddress(itableReg, codeGen, interfaceTableCstRef);
        builder.emitLoadMemReg(runtimeStorageReg, offsetof(Runtime::Interface, itable), itableReg, MicroOpBits::B64);
        return Result::Continue;
    }

    void emitTypeInfoIdentityMatchOrJump(CodeGen& codeGen, MicroReg runtimeTypeReg, MicroReg candidateTypeReg, MicroLabelRef matchLabel, MicroLabelRef mismatchLabel);

    // Build an interface value by reading the method table straight from the runtime typeinfo's
    // interface array (TypeValue.value, wired by TypeGen). This is the only mechanism that works
    // when the implementing struct lives in a module that the call site cannot enumerate as a
    // static candidate (e.g. a generic function of a library building an interface for a struct
    // declared by one of its importers). On a
    // match it fills `runtimeStorage` and jumps to `doneLabel`; otherwise it falls through leaving
    // the (already zeroed) storage untouched.
    Result emitMakeInterfaceFromRuntimeTypeInfo(CodeGen& codeGen, TypeRef interfaceTypeRef, AstNodeRef typeRefNode, MicroReg typeInfoReg, const CodeGenNodePayload& objectPayload, TypeRef objectValueTypeRef, MicroReg runtimeStorageReg, uint64_t objectSpillOffset, MicroLabelRef doneLabel)
    {
        MicroBuilder& builder = codeGen.builder();

        ConstantRef itfTypeCstRef = ConstantRef::invalid();
        SWC_RESULT(prepareTypeInfoValuePointer(itfTypeCstRef, codeGen, interfaceTypeRef, typeRefNode));
        if (!itfTypeCstRef.isValid())
            return Result::Continue;
        const ConstantValue& itfTypeCst = codeGen.cstMgr().get(itfTypeCstRef);
        SWC_ASSERT(itfTypeCst.isValuePointer());

        const MicroLabelRef skipLabel = builder.createLabel();

        // Only a non-null struct typeinfo carries an interface array.
        builder.emitCmpRegImm(typeInfoReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skipLabel);
        const MicroReg kindReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(kindReg, typeInfoReg, offsetof(Runtime::TypeInfo, kind), MicroOpBits::B8);
        builder.emitCmpRegImm(kindReg, ApInt(static_cast<uint64_t>(Runtime::TypeInfoKind::Struct), 8), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, skipLabel);

        const MicroReg entryReg = codeGen.nextVirtualIntRegister();
        const MicroReg cntReg   = codeGen.nextVirtualIntRegister();
        const MicroReg idxReg   = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(entryReg, typeInfoReg, offsetof(Runtime::TypeInfoStruct, interfaces), MicroOpBits::B64);
        builder.emitLoadRegMem(cntReg, typeInfoReg, offsetof(Runtime::TypeInfoStruct, interfaces) + static_cast<uint32_t>(sizeof(void*)), MicroOpBits::B64);
        builder.emitLoadRegImm(idxReg, ApInt(0, 64), MicroOpBits::B64);

        const MicroLabelRef loopLabel = builder.createLabel();
        const MicroLabelRef nextLabel = builder.createLabel();
        builder.placeLabel(loopLabel);
        builder.emitCmpRegReg(idxReg, cntReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skipLabel);

        const MicroReg pointedTypeReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(pointedTypeReg, entryReg, offsetof(Runtime::TypeValue, pointedType), MicroOpBits::B64);
        const MicroReg itfTypeReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrReloc(itfTypeReg, itfTypeCst.getValuePointer(), itfTypeCstRef);

        const MicroLabelRef matchLabel = builder.createLabel();
        emitTypeInfoIdentityMatchOrJump(codeGen, pointedTypeReg, itfTypeReg, matchLabel, nextLabel);

        builder.placeLabel(matchLabel);
        const MicroReg itableReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(itableReg, entryReg, offsetof(Runtime::TypeValue, value), MicroOpBits::B64);
        const MicroReg objReg = materializeInterfaceObjectPointer(codeGen, objectPayload, objectValueTypeRef, runtimeStorageReg, objectSpillOffset);
        builder.emitLoadMemReg(runtimeStorageReg, offsetof(Runtime::Interface, obj), objReg, MicroOpBits::B64);
        builder.emitLoadMemReg(runtimeStorageReg, offsetof(Runtime::Interface, itable), itableReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(nextLabel);
        builder.emitOpBinaryRegImm(entryReg, ApInt(sizeof(Runtime::TypeValue), 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(idxReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loopLabel);

        builder.placeLabel(skipLabel);
        return Result::Continue;
    }

    // `Swag.tableOf` counterpart of emitMakeInterfaceFromRuntimeTypeInfo: read the method table from the
    // runtime typeinfo's interface array. On a match writes the itable to `outTableReg` and jumps to
    // `doneLabel`; otherwise falls through leaving `outTableReg` untouched.
    Result emitTableOfFromRuntimeTypeInfo(CodeGen& codeGen, MicroReg objectTypeReg, MicroReg interfaceTypeReg, MicroReg outTableReg, MicroLabelRef doneLabel)
    {
        MicroBuilder&       builder   = codeGen.builder();
        const MicroLabelRef skipLabel = builder.createLabel();

        builder.emitCmpRegImm(objectTypeReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skipLabel);
        const MicroReg kindReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(kindReg, objectTypeReg, offsetof(Runtime::TypeInfo, kind), MicroOpBits::B8);
        builder.emitCmpRegImm(kindReg, ApInt(static_cast<uint64_t>(Runtime::TypeInfoKind::Struct), 8), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, skipLabel);

        const MicroReg entryReg = codeGen.nextVirtualIntRegister();
        const MicroReg cntReg   = codeGen.nextVirtualIntRegister();
        const MicroReg idxReg   = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(entryReg, objectTypeReg, offsetof(Runtime::TypeInfoStruct, interfaces), MicroOpBits::B64);
        builder.emitLoadRegMem(cntReg, objectTypeReg, offsetof(Runtime::TypeInfoStruct, interfaces) + static_cast<uint32_t>(sizeof(void*)), MicroOpBits::B64);
        builder.emitLoadRegImm(idxReg, ApInt(0, 64), MicroOpBits::B64);

        const MicroLabelRef loopLabel = builder.createLabel();
        const MicroLabelRef nextLabel = builder.createLabel();
        builder.placeLabel(loopLabel);
        builder.emitCmpRegReg(idxReg, cntReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skipLabel);

        const MicroReg pointedTypeReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(pointedTypeReg, entryReg, offsetof(Runtime::TypeValue, pointedType), MicroOpBits::B64);

        const MicroLabelRef matchLabel = builder.createLabel();
        emitTypeInfoIdentityMatchOrJump(codeGen, pointedTypeReg, interfaceTypeReg, matchLabel, nextLabel);

        builder.placeLabel(matchLabel);
        builder.emitLoadRegMem(outTableReg, entryReg, offsetof(Runtime::TypeValue, value), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(nextLabel);
        builder.emitOpBinaryRegImm(entryReg, ApInt(sizeof(Runtime::TypeValue), 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(idxReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loopLabel);

        builder.placeLabel(skipLabel);
        return Result::Continue;
    }

    Result codeGenAtomicBinaryRmw(CodeGen& codeGen, const AstIntrinsicCallExpr& node, MicroOp op)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          ptrRef         = children[0];
        const AstNodeRef          valueRef       = children[1];
        const CodeGenNodePayload& ptrPayload     = codeGen.payload(ptrRef);
        const CodeGenNodePayload& valuePayload   = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef   = intrinsicOperandTypeRef(codeGen, valueRef, valuePayload);
        const SemaNodeView        resultView     = codeGen.curViewType();
        const TypeRef             resultTypeRef  = resultView.typeRef();
        const TypeInfo&           resultTypeInfo = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits         = CodeGenTypeHelpers::numericBits(resultTypeInfo);
        MicroBuilder&             builder        = codeGen.builder();

        SWC_ASSERT(resultTypeInfo.isIntLike());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        const MicroReg ptrReg = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, ptrReg, resultTypeInfo.sizeOf(codeGen.ctx()), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));

        MicroReg valueReg = MicroReg::invalid();
        materializeIntrinsicNumericOperand(valueReg, codeGen, valuePayload, valueTypeRef, resultTypeRef);

        const MicroReg expectedReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(expectedReg, ptrReg, 0, opBits);

        // Lower atomic rmw through a compare-exchange retry loop so it maps cleanly to the generic micro
        // instruction set without needing dedicated rmw opcodes.
        const MicroLabelRef retryLabel = builder.createLabel();
        const MicroLabelRef doneLabel  = builder.createLabel();
        builder.placeLabel(retryLabel);

        const MicroReg desiredReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(desiredReg, expectedReg, opBits);
        builder.emitOpBinaryRegReg(desiredReg, valueReg, op, opBits);

        const MicroReg observedReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(observedReg, expectedReg, opBits);
        builder.emitCompareExchangeRegMemReg(observedReg, ptrReg, 0, desiredReg, opBits);
        builder.emitCmpRegReg(observedReg, expectedReg, opBits);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);
        builder.emitLoadRegReg(expectedReg, observedReg, opBits);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, retryLabel);
        builder.placeLabel(doneLabel);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = expectedReg;
        return Result::Continue;
    }

    Result codeGenAtomicExchange(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          ptrRef         = children[0];
        const AstNodeRef          valueRef       = children[1];
        const CodeGenNodePayload& ptrPayload     = codeGen.payload(ptrRef);
        const CodeGenNodePayload& valuePayload   = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef   = intrinsicOperandTypeRef(codeGen, valueRef, valuePayload);
        const SemaNodeView        resultView     = codeGen.curViewType();
        const TypeRef             resultTypeRef  = resultView.typeRef();
        const TypeInfo&           resultTypeInfo = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits         = CodeGenTypeHelpers::numericBits(resultTypeInfo);
        MicroBuilder&             builder        = codeGen.builder();

        SWC_ASSERT(resultTypeInfo.isIntLike());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        const MicroReg ptrReg = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, ptrReg, resultTypeInfo.sizeOf(codeGen.ctx()), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));

        MicroReg valueReg = MicroReg::invalid();
        materializeIntrinsicNumericOperand(valueReg, codeGen, valuePayload, valueTypeRef, resultTypeRef);
        builder.emitOpBinaryMemReg(ptrReg, 0, valueReg, MicroOp::Exchange, opBits);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = valueReg;
        return Result::Continue;
    }

    Result codeGenAtomicCompareExchange(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          ptrRef          = children[0];
        const AstNodeRef          compareRef      = children[1];
        const AstNodeRef          exchangeRef     = children[2];
        const CodeGenNodePayload& ptrPayload      = codeGen.payload(ptrRef);
        const CodeGenNodePayload& comparePayload  = codeGen.payload(compareRef);
        const CodeGenNodePayload& exchangePayload = codeGen.payload(exchangeRef);
        const TypeRef             compareTypeRef  = intrinsicOperandTypeRef(codeGen, compareRef, comparePayload);
        const TypeRef             exchangeTypeRef = intrinsicOperandTypeRef(codeGen, exchangeRef, exchangePayload);
        const SemaNodeView        resultView      = codeGen.curViewType();
        const TypeRef             resultTypeRef   = resultView.typeRef();
        const TypeInfo&           resultTypeInfo  = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits          = CodeGenTypeHelpers::numericBits(resultTypeInfo);
        MicroBuilder&             builder         = codeGen.builder();

        SWC_ASSERT(resultTypeInfo.isIntLike());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        const MicroReg ptrReg = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);

        MicroReg compareReg  = MicroReg::invalid();
        MicroReg exchangeReg = MicroReg::invalid();
        materializeIntrinsicNumericOperand(compareReg, codeGen, comparePayload, compareTypeRef, resultTypeRef);
        materializeIntrinsicNumericOperand(exchangeReg, codeGen, exchangePayload, exchangeTypeRef, resultTypeRef);
        MicroLabelRef done = MicroLabelRef::invalid();
        if (CodeGenSafety::hasValueBorrowSafety(codeGen))
        {
            // A mismatching compare is a read. Linearize that result at the volatile load,
            // so an unsuccessful exchange does not reject a valid immutable borrow.
            const MicroReg      observed = codeGen.nextVirtualIntRegister();
            const MicroLabelRef mayWrite = builder.createLabel();
            done                         = builder.createLabel();
            builder.emitLoadVolatileRegMem(observed, ptrReg, 0, opBits);
            builder.emitCmpRegReg(observed, compareReg, opBits);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, mayWrite);
            builder.emitLoadRegReg(compareReg, observed, opBits);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
            builder.placeLabel(mayWrite);
            SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, ptrReg, resultTypeInfo.sizeOf(codeGen.ctx()), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        }
        builder.emitCompareExchangeRegMemReg(compareReg, ptrReg, 0, exchangeReg, opBits);
        if (done.isValid())
            builder.placeLabel(done);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = compareReg;
        return Result::Continue;
    }

    // 'Swag.atomicLoad' is one plain load the optimizer never hoists, merges, or drops: an
    // aligned load is already an atomic acquire on x86-64, so the locked read-modify-write
    // the compare-exchange form paid for is not needed to read a value another thread writes.
    Result codeGenAtomicLoad(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef          ptrRef         = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& ptrPayload     = codeGen.payload(ptrRef);
        const SemaNodeView        ptrView        = codeGen.viewType(ptrRef);
        const TypeRef             resultTypeRef  = ptrView.type()->payloadTypeRef();
        const TypeInfo&           resultTypeInfo = codeGen.typeMgr().get(resultTypeRef).unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits         = CodeGenTypeHelpers::numericBits(resultTypeInfo);

        SWC_ASSERT(resultTypeInfo.isIntLike());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        const MicroReg ptrReg   = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);
        const MicroReg valueReg = codeGen.nextVirtualIntRegister();
        codeGen.builder().emitLoadVolatileRegMem(valueReg, ptrReg, 0, opBits);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = valueReg;
        return Result::Continue;
    }

    // 'Swag.atomicStore' is one plain store the optimizer never drops, merges, or moves an access
    // across: an aligned store is already a release on x86-64, so the locked exchange
    // 'Swag.atomicExchange' pays for is not needed to publish a value.
    Result codeGenAtomicStore(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          ptrRef         = children[0];
        const AstNodeRef          valueRef       = children[1];
        const CodeGenNodePayload& ptrPayload     = codeGen.payload(ptrRef);
        const CodeGenNodePayload& valuePayload   = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef   = intrinsicOperandTypeRef(codeGen, valueRef, valuePayload);
        const SemaNodeView        ptrView        = codeGen.viewType(ptrRef);
        const TypeRef             storageTypeRef = codeGen.typeMgr().unwrapAliasEnum(codeGen.ctx(), ptrView.type()->payloadTypeRef());
        const TypeInfo&           storageType    = codeGen.typeMgr().get(storageTypeRef);
        const MicroOpBits         opBits         = CodeGenTypeHelpers::numericBits(storageType);

        SWC_ASSERT(storageType.isIntLike());
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        const MicroReg ptrReg = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);

        MicroReg valueReg = MicroReg::invalid();
        materializeIntrinsicNumericOperand(valueReg, codeGen, valuePayload, valueTypeRef, storageTypeRef);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, ptrReg, storageType.sizeOf(codeGen.ctx()), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        codeGen.builder().emitStoreVolatileMemReg(ptrReg, 0, valueReg, opBits);
        return Result::Continue;
    }

    Result codeGenVecClmulXor(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        if (children.size() == 3)
        {
            SWC_ASSERT(node.intrinsicId == TokenId::IntrinsicVecClmul2XorQuad);
            const MicroReg state  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
            const MicroReg input  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
            const MicroReg groups = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2]), MicroOpBits::B64);
            SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, state, 4 * 8 * sizeof(uint64_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
            const SemaNodeView stateView    = codeGen.viewType(children[0]);
            const TypeRef      stateTypeRef = codeGen.typeMgr().unwrapAliasEnum(codeGen.ctx(), stateView.type()->payloadTypeRef());
            const TypeInfo&    stateType    = codeGen.typeMgr().get(stateTypeRef);
            constexpr uint64_t rowBytes     = 8 * sizeof(uint64_t);
            const uint64_t     storageBytes = stateType.sizeOf(codeGen.ctx());
            SWC_ASSERT(storageBytes == 5 * rowBytes || storageBytes == 6 * rowBytes);
            codeGen.builder().emitVecClmulXorQuadRun(state, input, groups, storageBytes == 6 * rowBytes);
            return Result::Continue;
        }

        SWC_ASSERT(children.size() == 5);

        SWC_RESULT(SemaCheck::isConstant(codeGen.sema(), children[3]));
        SWC_RESULT(SemaCheck::isConstant(codeGen.sema(), children[4]));
        const SemaNodeView firstView  = codeGen.viewTypeConstant(children[3]);
        const SemaNodeView secondView = codeGen.viewTypeConstant(children[4]);
        const auto         first      = static_cast<uint8_t>(firstView.cst()->getIntLike().as64());
        const auto         second     = static_cast<uint8_t>(secondView.cst()->getIntLike().as64());

        const MicroReg value  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg factor = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
        const MicroReg addend = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2]), MicroOpBits::B64);
        const bool     quad   = node.intrinsicId == TokenId::IntrinsicVecClmul2XorQuad;
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, value, (quad ? 8 : 4) * sizeof(uint64_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        codeGen.builder().emitVecClmulXor(value, factor, addend, first, second, quad);
        return Result::Continue;
    }

    Result codeGenVecWeightedByteSums(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 4);

        const MicroReg result  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg input   = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
        const MicroReg weights = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2]), MicroOpBits::B64);
        const MicroReg groups  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[3]), MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, result, 2 * 16 * sizeof(uint32_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        codeGen.builder().emitVecWeightedByteSums(result, input, weights, groups);
        return Result::Continue;
    }

    Result codeGenVecCarrylessProductSum16(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 4);

        const MicroReg result  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg input   = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
        const MicroReg factors = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2]), MicroOpBits::B64);
        const MicroReg shuffle = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(children[3]));

        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, result, 4 * sizeof(uint64_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        codeGen.builder().emitVecCarrylessProductSum16(result, input, factors, shuffle);
        return Result::Continue;
    }

    Result codeGenX64ReadXcr0(CodeGen& codeGen)
    {
        constexpr MicroReg eax     = MicroReg::intReg(0);
        constexpr MicroReg ecx     = MicroReg::intReg(2);
        MicroBuilder&      builder = codeGen.builder();
        builder.emitLoadRegImm(ecx, ApInt(uint64_t{0}, 32), MicroOpBits::B32);
        builder.emitXGetBv();

        CodeGenNodePayload& result = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        result.reg                 = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(result.reg, eax, MicroOpBits::B32);
        return Result::Continue;
    }

    Result codeGenX64CpuId(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const MicroReg output  = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg leaf    = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B32);
        const MicroReg subleaf = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2]), MicroOpBits::B32);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, output, 4 * sizeof(uint32_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));

        constexpr MicroReg eax     = MicroReg::intReg(0);
        constexpr MicroReg ebx     = MicroReg::intReg(1);
        constexpr MicroReg ecx     = MicroReg::intReg(2);
        constexpr MicroReg edx     = MicroReg::intReg(3);
        MicroBuilder&      builder = codeGen.builder();
        builder.emitLoadRegReg(eax, leaf, MicroOpBits::B32);
        builder.emitLoadRegReg(ecx, subleaf, MicroOpBits::B32);
        builder.emitCpuId();
        builder.emitLoadMemReg(output, 0, eax, MicroOpBits::B32);
        builder.emitLoadMemReg(output, 4, ebx, MicroOpBits::B32);
        builder.emitLoadMemReg(output, 8, ecx, MicroOpBits::B32);
        builder.emitLoadMemReg(output, 12, edx, MicroOpBits::B32);
        return Result::Continue;
    }

    Result codeGenMulWide(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3 || children.size() == 5);

        const size_t            addendCount = children.size() - 3;
        const MicroReg          left        = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg          right       = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
        const MicroReg          high        = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[2 + addendCount]), MicroOpBits::B64);
        std::array<MicroReg, 2> addends;
        size_t                  added = 0;
        for (size_t index = 0; index < addendCount; ++index)
        {
            const AstNodeRef addendRef = children[2 + index];
            if (!isIntrinsicIntConstantZero(codeGen, addendRef))
                addends[added++] = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(addendRef), MicroOpBits::B64);
        }
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, high, sizeof(uint64_t), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));

        constexpr MicroReg rax     = MicroReg::intReg(0);
        constexpr MicroReg rdx     = MicroReg::intReg(3);
        MicroBuilder&      builder = codeGen.builder();
        builder.emitLoadRegReg(rax, left, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(rax, right, MicroOp::MultiplyWideUnsigned, MicroOpBits::B64);
        for (size_t index = 0; index < added; ++index)
        {
            builder.emitOpBinaryRegReg(rax, addends[index], MicroOp::Add, MicroOpBits::B64);
            builder.emitAddCarryRegImm(rdx, 0, MicroOpBits::B64);
        }
        builder.emitLoadMemReg(high, 0, rdx, MicroOpBits::B64);

        CodeGenNodePayload& result = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        result.reg                 = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(result.reg, rax, MicroOpBits::B64);
        return Result::Continue;
    }

    Result codeGenPrefetch(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef argumentRef = codeGen.ast().oneNode(node.spanChildrenRef);

        const MicroReg ptrReg = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(argumentRef), MicroOpBits::B64);
        codeGen.builder().emitPrefetch(ptrReg);
        return Result::Continue;
    }

    // 'Swag.memcpy' and 'Swag.memmove' lower to an inline block copy only when the size is a constant;
    // otherwise the runtime call stands. They differ solely in overlap handling.
    Result codeGenMemBlockIntrinsic(CodeGen& codeGen, const AstIntrinsicCallExpr& node, bool mayOverlap)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          dstRef     = children[0];
        const AstNodeRef          srcRef     = children[1];
        const AstNodeRef          sizeRef    = children[2];
        const CodeGenNodePayload& dstPayload = codeGen.payload(dstRef);
        const CodeGenNodePayload& srcPayload = codeGen.payload(srcRef);

        const auto      dstCheck      = fixedArrayByteCheck(codeGen, dstRef, sizeRef);
        const auto      srcCheck      = fixedArrayByteCheck(codeGen, srcRef, sizeRef);
        SymbolFunction* panicFunction = nullptr;
        if (dstCheck || srcCheck)
            SWC_RESULT(waitFixedArrayPanic(codeGen, panicFunction));

        const MicroReg checkedDestination = materializeIntrinsicIntArgReg(codeGen, dstPayload, MicroOpBits::B64);
        const MicroReg checkedSize        = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(sizeRef), MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, checkedDestination, checkedSize, MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        if (dstCheck)
            SWC_RESULT(emitFixedArrayByteCheck(codeGen, *panicFunction, *dstCheck, checkedSize));
        if (srcCheck)
            SWC_RESULT(emitFixedArrayByteCheck(codeGen, *panicFunction, *srcCheck, checkedSize));

        uint32_t sizeInBytes = 0;
        if (!tryGetIntrinsicMemSizeConst(codeGen, sizeRef, sizeInBytes))
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef);

        const MicroReg dstReg = materializeIntrinsicIntArgReg(codeGen, dstPayload, MicroOpBits::B64);
        const MicroReg srcReg = materializeIntrinsicIntArgReg(codeGen, srcPayload, MicroOpBits::B64);
        if (mayOverlap)
            CodeGenMemoryHelpers::emitMemMove(codeGen, dstReg, srcReg, sizeInBytes);
        else
            CodeGenMemoryHelpers::emitMemCopy(codeGen, dstReg, srcReg, sizeInBytes);
        return Result::Continue;
    }

    Result codeGenMemSetIntrinsic(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          dstRef       = children[0];
        const AstNodeRef          valueRef     = children[1];
        const AstNodeRef          sizeRef      = children[2];
        const CodeGenNodePayload& dstPayload   = codeGen.payload(dstRef);
        const CodeGenNodePayload& valuePayload = codeGen.payload(valueRef);

        const auto      dstCheck      = fixedArrayByteCheck(codeGen, dstRef, sizeRef);
        SymbolFunction* panicFunction = nullptr;
        if (dstCheck)
            SWC_RESULT(waitFixedArrayPanic(codeGen, panicFunction));

        const MicroReg checkedDestination = materializeIntrinsicIntArgReg(codeGen, dstPayload, MicroOpBits::B64);
        const MicroReg checkedSize        = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(sizeRef), MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, checkedDestination, checkedSize, MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        if (dstCheck)
            SWC_RESULT(emitFixedArrayByteCheck(codeGen, *panicFunction, *dstCheck, checkedSize));

        uint32_t sizeInBytes = 0;
        if (!tryGetIntrinsicMemSizeConst(codeGen, sizeRef, sizeInBytes))
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef);

        const MicroReg dstReg = materializeIntrinsicIntArgReg(codeGen, dstPayload, MicroOpBits::B64);
        if (isIntrinsicIntConstantZero(codeGen, valueRef))
        {
            CodeGenMemoryHelpers::emitMemZero(codeGen, dstReg, sizeInBytes);
            return Result::Continue;
        }

        const MicroReg valueReg = materializeIntrinsicIntArgReg(codeGen, valuePayload, MicroOpBits::B8);
        CodeGenMemoryHelpers::emitMemSet(codeGen, dstReg, valueReg, sizeInBytes);
        return Result::Continue;
    }

    Result codeGenMemCmpIntrinsic(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          leftRef      = children[0];
        const AstNodeRef          rightRef     = children[1];
        const AstNodeRef          sizeRef      = children[2];
        const CodeGenNodePayload& leftPayload  = codeGen.payload(leftRef);
        const CodeGenNodePayload& rightPayload = codeGen.payload(rightRef);

        uint32_t sizeInBytes = 0;
        if (!tryGetIntrinsicMemSizeConst(codeGen, sizeRef, sizeInBytes))
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef);

        const MicroReg            leftReg       = materializeIntrinsicIntArgReg(codeGen, leftPayload, MicroOpBits::B64);
        const MicroReg            rightReg      = materializeIntrinsicIntArgReg(codeGen, rightPayload, MicroOpBits::B64);
        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        CodeGenMemoryHelpers::emitMemCompare(codeGen, resultPayload.reg, leftReg, rightReg, sizeInBytes);
        return Result::Continue;
    }

    Result codeGenMakeAny(CodeGen& codeGen, const AstIntrinsicCall& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          ptrRef        = children[0];
        const AstNodeRef          typeRef       = children[1];
        const CodeGenNodePayload& ptrPayload    = codeGen.payload(ptrRef);
        const CodeGenNodePayload& typePayload   = codeGen.payload(typeRef);
        const TypeRef             resultTypeRef = codeGen.curViewType().typeRef();

        const MicroReg ptrReg          = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);
        const MicroReg typeInfoReg     = materializeIntrinsicIntArgReg(codeGen, typePayload, MicroOpBits::B64);
        const MicroReg runtimeValueReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        MicroBuilder&  builder         = codeGen.builder();
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::Any, value), ptrReg, MicroOpBits::B64);
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::Any, type), typeInfoReg, MicroOpBits::B64);

        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeValueReg, resultTypeRef);
        return Result::Continue;
    }

    Result codeGenMakeSlice(CodeGen& codeGen, const AstIntrinsicCall& node, bool forString)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          ptrRef        = children[0];
        const AstNodeRef          sizeRef       = children[1];
        const CodeGenNodePayload& ptrPayload    = codeGen.payload(ptrRef);
        const CodeGenNodePayload& sizePayload   = codeGen.payload(sizeRef);
        const TypeRef             resultTypeRef = codeGen.curViewType().typeRef();

        AstNodeRef       indexRef;
        uint64_t         arrayCount = 0;
        bool             isAlias    = false;
        const AstNodeRef elementRef = fixedArrayIndexThroughImmutableAlias(codeGen, ptrRef, isAlias);
        if (elementRef.isValid())
        {
            const AstIndexExpr& indexNode = codeGen.node(elementRef).cast<AstIndexExpr>();
            arrayCount                    = codeGen.viewType(indexNode.nodeExprRef).type()->payloadArrayDims()[0];
            const SemaNodeView indexView  = codeGen.viewTypeConstant(indexNode.nodeArgRef);
            const auto         index      = unsignedConstant(indexView);
            const auto         count      = unsignedConstant(codeGen.viewTypeConstant(sizeRef));
            if ((!indexView.hasConstant() && (!isAlias || isStableDynamicFixedArrayIndex(codeGen, indexNode.nodeArgRef))) ||
                (indexView.hasConstant() && (!index || *index >= arrayCount || !count || *count > arrayCount - *index)))
                indexRef = indexNode.nodeArgRef;
        }

        SymbolFunction* panicFunction = nullptr;
        if (indexRef.isValid())
            SWC_RESULT(waitFixedArrayPanic(codeGen, panicFunction));

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg ptrReg  = materializeIntrinsicIntArgReg(codeGen, ptrPayload, MicroOpBits::B64);
        const MicroReg sizeReg = materializeIntrinsicIntArgReg(codeGen, sizePayload, MicroOpBits::B64);
        if (indexRef.isValid())
        {
            const MicroReg indexReg = materializeFixedArrayIndex(codeGen, indexRef);
            SWC_RESULT(CodeGenSafety::emitFixedArraySliceStorageCheck(codeGen, *panicFunction, indexReg, sizeReg, arrayCount));
        }

        const MicroReg runtimeStorageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        const uint64_t countOffset       = forString ? offsetof(Runtime::String, length) : offsetof(Runtime::Slice<std::byte>, count);
        builder.emitLoadMemReg(runtimeStorageReg, offsetof(Runtime::Slice<std::byte>, ptr), ptrReg, MicroOpBits::B64);
        builder.emitLoadMemReg(runtimeStorageReg, countOffset, sizeReg, MicroOpBits::B64);

        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeStorageReg, resultTypeRef);
        return Result::Continue;
    }

    // Emit a cross-module-stable type identity check between a runtime type info
    // pointer and a compile-time candidate type info. Types reflected from an
    // imported API are regenerated locally in every importing module, so the same
    // logical type has a different `TypeInfo` pointer per module; their reflection
    // `crc` remains stable across those module-local descriptors.
    // On match, falls through to the following code; otherwise jumps to mismatchLabel.
    void emitTypeInfoIdentityMatchOrJump(CodeGen& codeGen, MicroReg runtimeTypeReg, MicroReg candidateTypeReg, MicroLabelRef matchLabel, MicroLabelRef mismatchLabel)
    {
        MicroBuilder& builder = codeGen.builder();

        // Fast path: identical pointer (same module) is an immediate match.
        builder.emitCmpRegReg(runtimeTypeReg, candidateTypeReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, matchLabel);

        // The candidate is a compile-time constant pointer, so it is never null; a
        // null runtime type cannot match and must not be dereferenced for its crc.
        builder.emitCmpRegImm(runtimeTypeReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, mismatchLabel);

        const MicroReg runtimeCrcReg   = codeGen.nextVirtualIntRegister();
        const MicroReg candidateCrcReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(runtimeCrcReg, runtimeTypeReg, offsetof(Runtime::TypeInfo, crc), MicroOpBits::B32);
        builder.emitLoadRegMem(candidateCrcReg, candidateTypeReg, offsetof(Runtime::TypeInfo, crc), MicroOpBits::B32);
        builder.emitCmpRegReg(runtimeCrcReg, candidateCrcReg, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, mismatchLabel);
    }

    Result codeGenMakeInterface(CodeGen& codeGen, const AstIntrinsicCall& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          objectRef          = children[0];
        const AstNodeRef          typeRefNode        = children[1];
        const CodeGenNodePayload& objectPayload      = codeGen.payload(objectRef);
        const CodeGenNodePayload& typePayload        = codeGen.payload(typeRefNode);
        const SemaNodeView        resultView         = codeGen.curViewType();
        const TypeRef             resultTypeRef      = resultView.typeRef();
        const TypeInfo&           resultType         = *resultView.type();
        const TypeRef             objectValueTypeRef = intrinsicOperandTypeRef(codeGen, objectRef, objectPayload);
        const TypeRef             objectTypeRef      = intrinsicMakeInterfaceObjectTypeRef(codeGen, typeRefNode);
        constexpr uint64_t        interfaceSize      = sizeof(Runtime::Interface);
        constexpr uint64_t        objectSpillOff     = interfaceSize;
        const MicroReg            runtimeStorageReg  = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        MicroBuilder&             builder            = codeGen.builder();

        SWC_ASSERT(resultType.isInterface());
        SWC_ASSERT(interfaceSize <= std::numeric_limits<uint32_t>::max());

        InterfaceCastInfo directCastInfo;
        ConstantRef       directInterfaceTableCstRef = ConstantRef::invalid();
        bool              hasDirectCastInfo          = false;
        if (objectTypeRef.isValid())
        {
            const TypeInfo& concreteObjectType = codeGen.typeMgr().get(objectTypeRef);
            if (concreteObjectType.isStruct())
            {
                hasDirectCastInfo = resolveInterfaceCastInfo(codeGen, concreteObjectType.payloadSymStruct(), resultType.payloadSymInterface(), directCastInfo);
                if (hasDirectCastInfo)
                    SWC_RESULT(prepareInterfaceMethodTable(directInterfaceTableCstRef, codeGen, directCastInfo));
            }

            CodeGenMemoryHelpers::emitMemZero(codeGen, runtimeStorageReg, interfaceSize);
            if (hasDirectCastInfo)
                SWC_RESULT(emitMakeInterfaceValue(codeGen, resultType.payloadSymInterface(), directCastInfo, directInterfaceTableCstRef, objectPayload, objectValueTypeRef, runtimeStorageReg, objectSpillOff));

            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeStorageReg, resultTypeRef);
            return Result::Continue;
        }

        SmallVector<InterfaceMakeRuntimeCandidate> candidates;
        if (const SymbolModule* rootModule = codeGen.compiler().symModule())
            collectMakeInterfaceRuntimeCandidatesRec(codeGen, *rootModule, resultType.payloadSymInterface(), candidates);
        // Imported modules' symbols live under the import-root namespace (siblings of this module),
        // so enumerate them too — otherwise an imported struct could not be matched as a candidate.
        if (const SymbolNamespace* importRoot = codeGen.compiler().importRootNamespace())
            collectMakeInterfaceRuntimeCandidatesRec(codeGen, *importRoot, resultType.payloadSymInterface(), candidates);
        std::ranges::sort(candidates, [&](const InterfaceMakeRuntimeCandidate& lhs, const InterfaceMakeRuntimeCandidate& rhs) {
            return codeGen.typeMgr().get(lhs.objectTypeRef).toFullName(codeGen.ctx()) < codeGen.typeMgr().get(rhs.objectTypeRef).toFullName(codeGen.ctx());
        });

        SmallVector<PreparedInterfaceMakeRuntimeCandidate> preparedCandidates;
        preparedCandidates.reserve(candidates.size());
        for (const auto& candidate : candidates)
        {
            ConstantRef objectTypeCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareTypeInfoValuePointer(objectTypeCstRef, codeGen, candidate.objectTypeRef, typeRefNode));

            ConstantRef interfaceTableCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareInterfaceMethodTable(interfaceTableCstRef, codeGen, candidate.castInfo, true));
            if (!interfaceTableCstRef.isValid())
                continue;

            preparedCandidates.push_back({.objectTypeCstRef = objectTypeCstRef, .interfaceTableCstRef = interfaceTableCstRef, .castInfo = candidate.castInfo});
        }

        CodeGenMemoryHelpers::emitMemZero(codeGen, runtimeStorageReg, interfaceSize);

        const MicroReg      typeInfoReg = materializeIntrinsicIntArgReg(codeGen, typePayload, MicroOpBits::B64);
        const MicroLabelRef doneLabel   = builder.createLabel();

        // Static candidates first: they share `ensureInterfaceMethodTable`'s cached constant with
        // the direct path and `Swag.tableOf`, so all routes to the same (struct, interface) yield one
        // itable pointer.
        for (const auto& candidate : preparedCandidates)
        {
            const ConstantValue& typeInfoCst = codeGen.cstMgr().get(candidate.objectTypeCstRef);
            SWC_ASSERT(typeInfoCst.isValuePointer());

            const MicroLabelRef nextLabel        = builder.createLabel();
            const MicroLabelRef matchLabel       = builder.createLabel();
            const MicroReg      candidateTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegPtrReloc(candidateTypeReg, typeInfoCst.getValuePointer(), candidate.objectTypeCstRef);
            emitTypeInfoIdentityMatchOrJump(codeGen, typeInfoReg, candidateTypeReg, matchLabel, nextLabel);
            builder.placeLabel(matchLabel);
            SWC_RESULT(emitMakeInterfaceValue(codeGen, resultType.payloadSymInterface(), candidate.castInfo, candidate.interfaceTableCstRef, objectPayload, objectValueTypeRef, runtimeStorageReg, objectSpillOff));
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
            builder.placeLabel(nextLabel);
        }

        // Fallback: read the itable from the runtime typeinfo. Required when no module at this call
        // site enumerates the implementing struct as a candidate (e.g. a generic function of a
        // library building an interface for a struct declared by one of its importers).
        SWC_RESULT(emitMakeInterfaceFromRuntimeTypeInfo(codeGen, resultTypeRef, typeRefNode, typeInfoReg, objectPayload, objectValueTypeRef, runtimeStorageReg, objectSpillOff, doneLabel));

        builder.placeLabel(doneLabel);

        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeStorageReg, resultTypeRef);
        return Result::Continue;
    }

    Result codeGenIntrinsicTableOf(CodeGen& codeGen, const AstIntrinsicCall& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const TypeRef resultTypeRef = codeGen.curViewType().typeRef();

        SmallVector<const SymbolInterface*> interfaces;
        PointerSet<const SymbolInterface>   seenInterfaces;
        const SymbolModule*                 rootModule = codeGen.compiler().symModule();
        const SymbolNamespace*              importRoot = codeGen.compiler().importRootNamespace();
        if (rootModule)
            collectRuntimeInterfaceSymbolsRec(*rootModule, interfaces, seenInterfaces);
        if (importRoot)
            collectRuntimeInterfaceSymbolsRec(*importRoot, interfaces, seenInterfaces);
        std::ranges::sort(interfaces, [&](const SymbolInterface* lhs, const SymbolInterface* rhs) {
            return lhs->getFullScopedName(codeGen.ctx()) < rhs->getFullScopedName(codeGen.ctx());
        });

        SmallVector<InterfaceTableRuntimeCandidate> candidates;
        if (!interfaces.empty())
        {
            if (rootModule)
                collectTableOfRuntimeCandidatesRec(codeGen, *rootModule, interfaces.span(), candidates);
            // Imported structs live under the import-root namespace; enumerate them too.
            if (importRoot)
                collectTableOfRuntimeCandidatesRec(codeGen, *importRoot, interfaces.span(), candidates);
        }
        std::ranges::sort(candidates, [&](const InterfaceTableRuntimeCandidate& lhs, const InterfaceTableRuntimeCandidate& rhs) {
            const Utf8 lhsType = codeGen.typeMgr().get(lhs.objectTypeRef).toFullName(codeGen.ctx());
            const Utf8 rhsType = codeGen.typeMgr().get(rhs.objectTypeRef).toFullName(codeGen.ctx());
            if (lhsType != rhsType)
                return lhsType < rhsType;
            return codeGen.typeMgr().get(lhs.interfaceTypeRef).toFullName(codeGen.ctx()) < codeGen.typeMgr().get(rhs.interfaceTypeRef).toFullName(codeGen.ctx());
        });

        SmallVector<PreparedInterfaceTableRuntimeCandidate> preparedCandidates;
        preparedCandidates.reserve(candidates.size());
        for (const auto& candidate : candidates)
        {
            ConstantRef objectTypeCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareTypeInfoValuePointer(objectTypeCstRef, codeGen, candidate.objectTypeRef, children[0]));

            ConstantRef interfaceTypeCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareTypeInfoValuePointer(interfaceTypeCstRef, codeGen, candidate.interfaceTypeRef, children[1]));

            ConstantRef interfaceTableCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareInterfaceMethodTable(interfaceTableCstRef, codeGen, candidate.castInfo, true));
            if (!interfaceTableCstRef.isValid())
                continue;

            preparedCandidates.push_back({.objectTypeCstRef = objectTypeCstRef, .interfaceTypeCstRef = interfaceTypeCstRef, .interfaceTableCstRef = interfaceTableCstRef});
        }

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        builder.emitLoadRegImm(resultPayload.reg, ApInt(0, 64), MicroOpBits::B64);

        const MicroReg      objectTypeReg    = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[0]), MicroOpBits::B64);
        const MicroReg      interfaceTypeReg = materializeIntrinsicIntArgReg(codeGen, codeGen.payload(children[1]), MicroOpBits::B64);
        const MicroLabelRef doneLabel        = builder.createLabel();

        // Static candidates first (share `ensureInterfaceMethodTable`'s cached constant with
        // `Swag.makeInterface`, so both intrinsics yield the same itable pointer).
        for (const auto& candidate : preparedCandidates)
        {
            const ConstantValue& objectTypeCst = codeGen.cstMgr().get(candidate.objectTypeCstRef);
            SWC_ASSERT(objectTypeCst.isValuePointer());

            const ConstantValue& interfaceTypeCst = codeGen.cstMgr().get(candidate.interfaceTypeCstRef);
            SWC_ASSERT(interfaceTypeCst.isValuePointer());

            const MicroLabelRef nextLabel          = builder.createLabel();
            const MicroReg      candidateObjectReg = codeGen.nextVirtualIntRegister();
            const MicroReg      candidateItfReg    = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegPtrReloc(candidateObjectReg, objectTypeCst.getValuePointer(), candidate.objectTypeCstRef);
            builder.emitCmpRegReg(objectTypeReg, candidateObjectReg, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, nextLabel);
            builder.emitLoadRegPtrReloc(candidateItfReg, interfaceTypeCst.getValuePointer(), candidate.interfaceTypeCstRef);
            builder.emitCmpRegReg(interfaceTypeReg, candidateItfReg, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, nextLabel);

            MicroReg tableReg = MicroReg::invalid();
            emitLoadInterfaceMethodTableAddress(tableReg, codeGen, candidate.interfaceTableCstRef);
            builder.emitLoadRegReg(resultPayload.reg, tableReg, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
            builder.placeLabel(nextLabel);
        }

        // Fallback: read the itable from the runtime typeinfo (cross-module, where the struct is not
        // an enumerable candidate here).
        SWC_RESULT(emitTableOfFromRuntimeTypeInfo(codeGen, objectTypeReg, interfaceTypeReg, resultPayload.reg, doneLabel));

        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result codeGenDataOf(CodeGen& codeGen, const AstIntrinsicCall& node)
    {
        const auto* dataPayload = codeGen.sema().semaPayload<DataOfSpecOpPayload>(codeGen.curNodeRef());
        if (dataPayload && dataPayload->calledFn != nullptr)
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), dataPayload->calledFn);

        const AstNodeRef          exprRef      = codeGen.ast().oneNode(node.spanChildrenRef);
        CodeGenNodePayload        exprPayload  = codeGen.payload(exprRef);
        TypeRef                   exprTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, exprPayload, exprRef);
        const CodeGenNodePayload& payload      = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        MicroBuilder&             builder      = codeGen.builder();
        const TypeInfo*           exprTypeInfo = CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, exprPayload, exprTypeRef);
        SWC_ASSERT(exprTypeInfo);
        const TypeInfo& exprType = *exprTypeInfo;

        if (exprType.isInterface())
            builder.emitLoadRegMem(payload.reg, exprPayload.reg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
        else if (exprType.isStringOrSlice() || exprType.isAny())
            builder.emitLoadRegMem(payload.reg, exprPayload.reg, 0, MicroOpBits::B64);
        else if (exprType.isArray())
        {
            if (exprPayload.isAddress())
            {
                builder.emitLoadRegReg(payload.reg, exprPayload.reg, MicroOpBits::B64);
            }
            else
            {
                const uint32_t copySize = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, exprType);
                SWC_ASSERT(copySize == 1 || copySize == 2 || copySize == 4 || copySize == 8);

                const MicroReg storageReg = codeGen.runtimeStorageAddressReg(exprRef);
                CodeGenMemoryHelpers::storePayloadToAddress(codeGen, storageReg, exprPayload, copySize);
                builder.emitLoadRegReg(payload.reg, storageReg, MicroOpBits::B64);
            }
        }
        else if (exprPayload.isAddress())
            builder.emitLoadRegMem(payload.reg, exprPayload.reg, 0, MicroOpBits::B64);
        else
            builder.emitLoadRegReg(payload.reg, exprPayload.reg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result codeGenKindOf(CodeGen& codeGen, const AstIntrinsicCall& node)
    {
        const AstNodeRef   exprRef     = codeGen.ast().oneNode(node.spanChildrenRef);
        CodeGenNodePayload exprPayload = codeGen.payload(exprRef);
        TypeRef            exprTypeRef = CodeGenExprView::payloadTypeRef(codeGen, exprPayload, exprRef);
        if (const SymbolStruct* tagged = SemaTagged::unionOfPointee(codeGen.ctx(), exprTypeRef))
        {
            const MicroReg      tagReg = CodeGenTaggedHelpers::loadTag(codeGen, exprPayload, exprTypeRef, *tagged);
            CodeGenNodePayload& tag    = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
            tag.reg                    = tagReg;
            return Result::Continue;
        }

        CodeGenNodePayload& result   = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        MicroBuilder&       builder  = codeGen.builder();
        result.reg                   = codeGen.nextVirtualIntRegister();
        const TypeInfo* exprTypeInfo = CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, exprPayload, exprTypeRef);
        SWC_ASSERT(exprTypeInfo);
        const TypeInfo& exprType = *exprTypeInfo;

        if (exprType.isInterface())
        {
            const MicroReg itableReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(itableReg, exprPayload.reg, offsetof(Runtime::Interface, itable), MicroOpBits::B64);

            const MicroLabelRef doneLabel = builder.createLabel();
            builder.emitLoadRegImm(result.reg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(itableReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);
            builder.emitLoadRegMem(result.reg, itableReg, 0, MicroOpBits::B64);
            builder.placeLabel(doneLabel);
            return Result::Continue;
        }

        // kindOf reports the logical value type, without its backing-storage flag.
        const MicroReg      anyBaseReg     = exprPayload.reg;
        const MicroReg      anyTypeReg     = codeGen.nextVirtualIntRegister();
        const MicroReg      flagsReg       = codeGen.nextVirtualIntRegister();
        const MicroReg      unqualifiedReg = codeGen.nextVirtualIntRegister();
        const MicroLabelRef done           = builder.createLabel();
        builder.emitLoadRegMem(anyTypeReg, anyBaseReg, offsetof(Runtime::Any, type), MicroOpBits::B64);
        builder.emitLoadRegReg(result.reg, anyTypeReg, MicroOpBits::B64);
        builder.emitCmpRegImm(anyTypeReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        builder.emitLoadRegMem(flagsReg, anyTypeReg, offsetof(Runtime::TypeInfo, flags), MicroOpBits::B32);
        builder.emitOpBinaryRegImm(flagsReg, ApInt(static_cast<uint32_t>(Runtime::TypeInfoFlags::ReadOnlyStorage), 32), MicroOp::And, MicroOpBits::B32);
        builder.emitCmpRegImm(flagsReg, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        builder.emitLoadRegMem(unqualifiedReg, anyTypeReg, offsetof(Runtime::TypeInfo, unqualified), MicroOpBits::B64);
        builder.emitCmpRegImm(unqualifiedReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        builder.emitLoadRegReg(result.reg, unqualifiedReg, MicroOpBits::B64);
        builder.placeLabel(done);
        return Result::Continue;
    }

    Result codeGenAssert(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        MicroBuilder& builder  = codeGen.builder();
        const auto    children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        if (children.empty())
            return Result::Continue;

        const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(payload != nullptr);
        SWC_ASSERT(payload->runtimeFunctionSymbol != nullptr);

        auto&                             raiseExceptionFunction = *payload->runtimeFunctionSymbol;
        const CallConvKind                callConvKind           = raiseExceptionFunction.callConvKind();
        const CallConv&                   callConv               = CallConv::get(callConvKind);
        SmallVector<ABICall::PreparedArg> preparedArgs;
        preparedArgs.reserve(3);

        CodeGenNodePayload message;
        if (children.size() > 1)
            message = codeGen.payload(children[1]);
        else if (const std::string_view conditionText = isVerdictIntrinsic(node.intrinsicId) ? verdictConditionText(codeGen, node) : std::string_view{}; !conditionText.empty())
            message = CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, CodeGenConstantHelpers::materializeRuntimeStringConstant(codeGen, codeGen.typeMgr().typeString(), conditionText));
        else
            message = CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, makeZeroStructConstant(codeGen, codeGen.typeMgr().typeString()));

        CodeGenNodePayload sourceLoc;
        TypeRef            locationTypeRef;
        if (children.size() > 2)
        {
            sourceLoc       = codeGen.payload(children[2]);
            locationTypeRef = codeGen.viewType(children[2]).typeRef();
        }
        else
        {
            ConstantRef sourceLocRef = ConstantRef::invalid();
            SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), sourceLocRef, node));
            sourceLoc       = CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, sourceLocRef);
            locationTypeRef = codeGen.cstMgr().get(sourceLocRef).typeRef();
        }

        ABICall::PreparedArg messageArg;
        messageArg.srcReg = message.reg;
        {
            const ABITypeNormalize::NormalizedType normalizedArg = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(codeGen.typeMgr().typeString()), ABITypeNormalize::Usage::Argument);
            messageArg.kind                                      = ABICall::PreparedArgKind::Direct;
            messageArg.isFloat                                   = normalizedArg.isFloat;
            messageArg.numBits                                   = normalizedArg.numBits;
            messageArg.isAddressed                               = false;
        }
        preparedArgs.push_back(messageArg);

        ABICall::PreparedArg locationArg;
        locationArg.srcReg = sourceLoc.reg;
        {
            const ABITypeNormalize::NormalizedType normalizedArg = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(locationTypeRef), ABITypeNormalize::Usage::Argument);
            locationArg.kind                                     = ABICall::PreparedArgKind::Direct;
            locationArg.isFloat                                  = normalizedArg.isFloat;
            locationArg.numBits                                  = normalizedArg.numBits;
            locationArg.isAddressed                              = false;
        }
        preparedArgs.push_back(locationArg);

        ABICall::PreparedArg kindArg;
        kindArg.srcReg               = codeGen.nextVirtualIntRegister();
        const uint64_t exceptionKind = node.intrinsicId == TokenId::IntrinsicCheck ? K_RUNTIME_EXCEPTION_KIND_CHECK : K_RUNTIME_EXCEPTION_KIND_ASSERT;
        builder.emitLoadRegImm(kindArg.srcReg, ApInt(exceptionKind, 64), MicroOpBits::B64);
        kindArg.kind        = ABICall::PreparedArgKind::Direct;
        kindArg.isFloat     = false;
        kindArg.numBits     = 64;
        kindArg.isAddressed = false;
        preparedArgs.push_back(kindArg);

        const auto* state = codeGen.safeNodePayload<AssertCodeGenPayload>(codeGen.curNodeRef());
        SWC_ASSERT(state != nullptr && state->doneLabel.isValid());
        const MicroLabelRef doneLabel = state->doneLabel;
        CodeGenCallHelpers::isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs);
        const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.span());
        ABICall::callLocal(builder, callConvKind, &raiseExceptionFunction, preparedCall);
        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result codeGenSqrt(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef          exprRef       = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& exprPayload   = codeGen.payload(exprRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = *resultView.type();
        SWC_ASSERT(resultType.isFloat());

        const uint32_t    floatBits = resultType.payloadFloatBitsOr(64);
        const MicroOpBits opBits    = microOpBitsFromBitWidth(floatBits);
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        if (exprPayload.isAddress())
            builder.emitLoadRegMem(resultPayload.reg, exprPayload.reg, 0, opBits);
        else
            builder.emitLoadRegReg(resultPayload.reg, exprPayload.reg, opBits);

        const MicroLabelRef failLabel = builder.createLabel();
        const MicroLabelRef doneLabel = builder.createLabel();
        SWC_RESULT(CodeGenSafety::emitUnaryMathDomainCheck(codeGen, resultPayload.reg, resultType, Math::FoldIntrinsicUnaryFloatOp::Sqrt, failLabel));
        builder.emitOpBinaryRegReg(resultPayload.reg, resultPayload.reg, MicroOp::FloatSqrt, opBits);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
        builder.placeLabel(failLabel);
        SWC_RESULT(CodeGenSafety::emitMathCheck(codeGen, node));
        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result codeGenAbs(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef          exprRef       = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& exprPayload   = codeGen.payload(exprRef);
        const TypeRef             exprTypeRef   = CodeGenExprView::payloadTypeRef(codeGen, exprPayload, exprRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits        = CodeGenTypeHelpers::numericBits(resultType);
        CodeGenNodePayload&       resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        MicroReg                  materializedReg;

        SWC_ASSERT(opBits != MicroOpBits::Zero);
        materializeIntrinsicNumericOperand(materializedReg, codeGen, exprPayload, exprTypeRef, resultTypeRef);

        if (resultType.isFloat())
        {
            resultPayload.reg = codeGen.nextVirtualRegisterForType(resultType.typeRef(), resultType);
            builder.emitLoadRegReg(resultPayload.reg, materializedReg, opBits);

            const uint64_t mask    = opBits == MicroOpBits::B32 ? 0x7FFFFFFFu : 0x7FFFFFFFFFFFFFFFull;
            const MicroReg maskReg = codeGen.nextVirtualRegisterForType(resultTypeRef);
            builder.emitLoadRegImm(maskReg, ApInt(mask, 64), opBits);
            builder.emitOpBinaryRegReg(resultPayload.reg, maskReg, MicroOp::FloatAnd, opBits);
            return Result::Continue;
        }

        SWC_ASSERT(resultType.isIntLike());
        resultPayload.reg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(resultPayload.reg, materializedReg, opBits);
        if (resultType.isIntLikeUnsigned())
            return Result::Continue;

        const uint32_t bitWidth = getNumBits(opBits);
        SWC_ASSERT(bitWidth > 0);

        const MicroReg signMaskReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(signMaskReg, resultPayload.reg, opBits);
        builder.emitOpBinaryRegImm(signMaskReg, ApInt(bitWidth - 1, 64), MicroOp::ShiftArithmeticRight, opBits);
        builder.emitOpBinaryRegReg(resultPayload.reg, signMaskReg, MicroOp::Xor, opBits);
        builder.emitOpBinaryRegReg(resultPayload.reg, signMaskReg, MicroOp::Subtract, opBits);
        return Result::Continue;
    }

    Result codeGenMinMax(CodeGen& codeGen, const AstIntrinsicCallExpr& node, bool isMin)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          leftRef             = children[0];
        const AstNodeRef          rightRef            = children[1];
        const CodeGenNodePayload& leftPayload         = codeGen.payload(leftRef);
        const CodeGenNodePayload& rightPayload        = codeGen.payload(rightRef);
        const TypeRef             leftOperandTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, leftPayload, leftRef);
        const TypeRef             rightOperandTypeRef = CodeGenExprView::payloadTypeRef(codeGen, rightPayload, rightRef);
        const SemaNodeView        resultView          = codeGen.curViewType();
        const TypeRef             resultTypeRef       = resultView.typeRef();
        const TypeInfo&           resultType          = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         opBits              = CodeGenTypeHelpers::numericBits(resultType);
        SWC_ASSERT(opBits != MicroOpBits::Zero);

        MicroReg leftReg, rightReg;
        materializeIntrinsicNumericOperand(leftReg, codeGen, leftPayload, leftOperandTypeRef, resultTypeRef);
        materializeIntrinsicNumericOperand(rightReg, codeGen, rightPayload, rightOperandTypeRef, resultTypeRef);

        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);

        if (resultType.isFloat())
        {
            resultPayload.reg = codeGen.nextVirtualRegisterForType(resultType.typeRef(), resultType);
            builder.emitLoadRegReg(resultPayload.reg, leftReg, opBits);
            builder.emitOpBinaryRegReg(resultPayload.reg, rightReg, isMin ? MicroOp::FloatMin : MicroOp::FloatMax, opBits);
            return Result::Continue;
        }

        SWC_ASSERT(resultType.isIntLike());
        resultPayload.reg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(resultPayload.reg, leftReg, opBits);
        builder.emitCmpRegReg(leftReg, rightReg, opBits);

        auto takeLeftCond = MicroCond::Equal;
        if (resultType.isIntLikeUnsigned())
            takeLeftCond = isMin ? MicroCond::BelowOrEqual : MicroCond::AboveOrEqual;
        else
            takeLeftCond = isMin ? MicroCond::LessOrEqual : MicroCond::GreaterOrEqual;

        const MicroLabelRef doneLabel = builder.createLabel();
        builder.emitJumpToLabel(takeLeftCond, MicroOpBits::B32, doneLabel);
        builder.emitLoadRegReg(resultPayload.reg, rightReg, opBits);
        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result codeGenRotate(CodeGen& codeGen, const AstIntrinsicCallExpr& node, MicroOp op)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 2);

        const AstNodeRef          valueRef      = children[0];
        const AstNodeRef          countRef      = children[1];
        const CodeGenNodePayload& valuePayload  = codeGen.payload(valueRef);
        const CodeGenNodePayload& countPayload  = codeGen.payload(countRef);
        const TypeRef             valueTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
        const TypeRef             countTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, countPayload, countRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const TypeInfo&           countType     = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), countTypeRef);
        const MicroOpBits         resultBits    = CodeGenTypeHelpers::numericBits(resultType);
        CodeGenNodePayload&       resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        MicroReg                  materializedValue;
        MicroReg                  materializedCount;

        SWC_ASSERT(resultType.isIntLikeUnsigned());
        SWC_ASSERT(countType.isIntLikeUnsigned());
        SWC_ASSERT(resultBits != MicroOpBits::Zero);

        materializeIntrinsicNumericOperand(materializedValue, codeGen, valuePayload, valueTypeRef, resultTypeRef);
        loadIntrinsicNumericOperand(codeGen, materializedCount, countPayload, countType);

        resultPayload.reg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(resultPayload.reg, materializedValue, resultBits);
        builder.emitOpBinaryRegReg(resultPayload.reg, materializedCount, op, resultBits);
        return Result::Continue;
    }

    Result codeGenByteSwap(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef          valueRef      = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& valuePayload  = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits         resultBits    = CodeGenTypeHelpers::numericBits(resultType);
        CodeGenNodePayload&       resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&             builder       = codeGen.builder();
        MicroReg                  materializedValue;

        SWC_ASSERT(resultType.isIntLikeUnsigned());
        SWC_ASSERT(resultBits == MicroOpBits::B16 || resultBits == MicroOpBits::B32 || resultBits == MicroOpBits::B64);

        materializeIntrinsicNumericOperand(materializedValue, codeGen, valuePayload, valueTypeRef, resultTypeRef);
        resultPayload.reg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(resultPayload.reg, materializedValue, resultBits);
        builder.emitOpUnaryReg(resultPayload.reg, MicroOp::ByteSwap, resultBits);
        return Result::Continue;
    }

    Result codeGenBitCount(CodeGen& codeGen, const AstIntrinsicCallExpr& node, BitCountKind kind)
    {
        const AstNodeRef          valueRef     = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& valuePayload = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
        // A surrounding cast converts the count, not the input width used by the count.
        const TypeRef       resultTypeRef = codeGen.transparentPayloadTypeRef();
        const TypeInfo&     resultType    = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), resultTypeRef);
        const MicroOpBits   resultBits    = CodeGenTypeHelpers::numericBits(resultType);
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&       builder       = codeGen.builder();
        MicroReg            materializedValue;

        SWC_ASSERT(resultType.isIntLikeUnsigned());
        SWC_ASSERT(resultBits == MicroOpBits::B8 || resultBits == MicroOpBits::B16 || resultBits == MicroOpBits::B32 || resultBits == MicroOpBits::B64);

        materializeIntrinsicNumericOperand(materializedValue, codeGen, valuePayload, valueTypeRef, resultTypeRef);

        resultPayload.reg = codeGen.nextVirtualIntRegister();
        if (kind == BitCountKind::Nz)
        {
            // A narrow count is the count of the value widened to 32 bits. The widened form
            // has no 16-bit operand prefix and clears and writes the whole register, so the
            // count carries no partial-register merge from one use to the next.
            if (resultBits == MicroOpBits::B8 || resultBits == MicroOpBits::B16)
            {
                const MicroReg wideReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadZeroExtendRegReg(wideReg, materializedValue, MicroOpBits::B32, resultBits);
                builder.emitClearReg(resultPayload.reg, MicroOpBits::B32);
                builder.emitOpBinaryRegReg(resultPayload.reg, wideReg, MicroOp::PopCount, MicroOpBits::B32);
                return Result::Continue;
            }

            builder.emitClearReg(resultPayload.reg, resultBits);
            builder.emitOpBinaryRegReg(resultPayload.reg, materializedValue, MicroOp::PopCount, resultBits);
            return Result::Continue;
        }

        // The target has the counts as single instructions, defined at zero as the operand
        // width, which is what the language specifies; the scan-and-select sequence they
        // replace was six instructions on every leading-zero count of every hot loop. The
        // destination is cleared first, because the binary form reads it and because the
        // count instructions carry a false dependency on it.
        //
        // A byte has no count instruction of its own. Widened to 32 bits, its leading zeros
        // are the 32-bit count less the 24 bits added above it, at zero included; its trailing
        // zeros are those of the widened value with bit 8 set, which stops the count at the
        // byte's width when the byte is zero and changes nothing otherwise.
        const MicroOp countOp = kind == BitCountKind::Tz ? MicroOp::TrailingZeroCount : MicroOp::LeadingZeroCount;
        if (resultBits == MicroOpBits::B8)
        {
            const MicroReg wideReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadZeroExtendRegReg(wideReg, materializedValue, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitClearReg(resultPayload.reg, MicroOpBits::B32);
            if (kind == BitCountKind::Tz)
            {
                builder.emitOpBinaryRegImm(wideReg, ApInt(0x100, 64), MicroOp::Or, MicroOpBits::B32);
                builder.emitOpBinaryRegReg(resultPayload.reg, wideReg, countOp, MicroOpBits::B32);
            }
            else
            {
                builder.emitOpBinaryRegReg(resultPayload.reg, wideReg, countOp, MicroOpBits::B32);
                builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(24, 64), MicroOp::Subtract, MicroOpBits::B32);
            }

            return Result::Continue;
        }

        builder.emitClearReg(resultPayload.reg, resultBits);
        builder.emitOpBinaryRegReg(resultPayload.reg, materializedValue, countOp, resultBits);
        return Result::Continue;
    }

    Result codeGenMulAdd(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const auto children = codeGen.ast().nodeRefs(node.spanChildrenRef);
        SWC_ASSERT(children.size() == 3);

        const AstNodeRef          aRef          = children[0];
        const AstNodeRef          bRef          = children[1];
        const AstNodeRef          cRef          = children[2];
        const CodeGenNodePayload& aPayload      = codeGen.payload(aRef);
        const CodeGenNodePayload& bPayload      = codeGen.payload(bRef);
        const CodeGenNodePayload& cPayload      = codeGen.payload(cRef);
        const TypeRef             aTypeRef      = CodeGenExprView::payloadTypeRef(codeGen, aPayload, aRef);
        const TypeRef             bTypeRef      = CodeGenExprView::payloadTypeRef(codeGen, bPayload, bRef);
        const TypeRef             cTypeRef      = CodeGenExprView::payloadTypeRef(codeGen, cPayload, cRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = *resultView.type();
        const MicroOpBits         opBits        = CodeGenTypeHelpers::numericBits(resultType);
        SWC_ASSERT(resultType.isFloat());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

        MicroReg aReg, bReg, cReg;
        materializeIntrinsicNumericOperand(aReg, codeGen, aPayload, aTypeRef, resultTypeRef);
        materializeIntrinsicNumericOperand(bReg, codeGen, bPayload, bTypeRef, resultTypeRef);
        materializeIntrinsicNumericOperand(cReg, codeGen, cPayload, cTypeRef, resultTypeRef);

        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        builder.emitLoadRegReg(resultPayload.reg, aReg, opBits);
        builder.emitOpTernaryRegRegReg(resultPayload.reg, bReg, cReg, MicroOp::MultiplyAdd, opBits);
        return Result::Continue;
    }

    Result codeGenFloatRoundIntrinsic(CodeGen& codeGen, const AstIntrinsicCallExpr& node, FloatRoundKind kind)
    {
        const AstNodeRef          valueRef      = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& valuePayload  = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = *resultView.type();
        const MicroOpBits         opBits        = CodeGenTypeHelpers::numericBits(resultType);
        SWC_ASSERT(resultType.isFloat());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

        MicroReg materializedValue = MicroReg::invalid();
        materializeIntrinsicNumericOperand(materializedValue, codeGen, valuePayload, valueTypeRef, resultTypeRef);

        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        builder.emitLoadRegReg(resultPayload.reg, materializedValue, opBits);
        builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(static_cast<uint64_t>(kind), 64), MicroOp::FloatRound, opBits);
        return Result::Continue;
    }

    Result codeGenRoundAwayFromZero(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef          valueRef      = codeGen.ast().oneNode(node.spanChildrenRef);
        const CodeGenNodePayload& valuePayload  = codeGen.payload(valueRef);
        const TypeRef             valueTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
        const SemaNodeView        resultView    = codeGen.curViewType();
        const TypeRef             resultTypeRef = resultView.typeRef();
        const TypeInfo&           resultType    = *resultView.type();
        const MicroOpBits         opBits        = CodeGenTypeHelpers::numericBits(resultType);
        SWC_ASSERT(resultType.isFloat());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

        MicroReg materializedValue = MicroReg::invalid();
        materializeIntrinsicNumericOperand(materializedValue, codeGen, valuePayload, valueTypeRef, resultTypeRef);

        MicroBuilder&       builder       = codeGen.builder();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        builder.emitLoadRegReg(resultPayload.reg, materializedValue, opBits);

        const MicroReg zeroReg = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        builder.emitClearReg(zeroReg, opBits);

        const uint64_t halfBits = opBits == MicroOpBits::B32 ? 0x3F000000ull : 0x3FE0000000000000ull;
        const MicroReg halfReg  = codeGen.nextVirtualRegisterForType(resultTypeRef, resultType);
        builder.emitLoadRegImm(halfReg, ApInt(halfBits, 64), opBits);

        const MicroLabelRef negativeLabel = builder.createLabel();
        const MicroLabelRef doneLabel     = builder.createLabel();
        builder.emitCmpRegReg(resultPayload.reg, zeroReg, opBits);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, negativeLabel);

        builder.emitOpBinaryRegReg(resultPayload.reg, halfReg, MicroOp::FloatAdd, opBits);
        builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(static_cast<uint64_t>(FloatRoundKind::Floor), 64), MicroOp::FloatRound, opBits);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(negativeLabel);
        builder.emitOpBinaryRegReg(resultPayload.reg, halfReg, MicroOp::FloatSubtract, opBits);
        builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(static_cast<uint64_t>(FloatRoundKind::Ceil), 64), MicroOp::FloatRound, opBits);
        builder.placeLabel(doneLabel);
        return Result::Continue;
    }

    Result codeGenCompiler(CodeGen& codeGen)
    {
        const uint64_t      compilerIfAddress = reinterpret_cast<uint64_t>(&codeGen.compiler().runtimeCompiler());
        const ConstantValue compilerIfCst     = ConstantValue::makeValuePointer(codeGen.ctx(), codeGen.typeMgr().typeVoid(), compilerIfAddress, TypeInfoFlagsE::Const);
        const ConstantRef   compilerIfCstRef  = codeGen.cstMgr().addConstant(codeGen.ctx(), compilerIfCst);
        const SemaNodeView  view              = codeGen.curViewType();
        const auto&         payload           = codeGen.setPayloadValue(codeGen.curNodeRef(), view.typeRef());
        codeGen.builder().emitLoadRegPtrReloc(payload.reg, compilerIfAddress, compilerIfCstRef);
        return Result::Continue;
    }

    SymbolFunction* runtimeFunctionByName(CodeGen& codeGen, const std::string_view name)
    {
        const IdentifierRef idRef = codeGen.idMgr().addIdentifier(name);
        if (idRef.isInvalid())
            return nullptr;

        return codeGen.compiler().runtimeFunctionSymbol(idRef);
    }

    Result materializeNativeRuntimeContextTlsId(MicroReg& outTlsIdReg, CodeGen& codeGen, const SymbolFunction& tlsAllocFunction)
    {
        codeGen.function().addCallDependency(&tlsAllocFunction);

        MicroBuilder&  builder       = codeGen.builder();
        const uint32_t tlsIdOffset   = codeGen.compiler().nativeRuntimeContextTlsIdOffset();
        const MicroReg tlsStorageReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegDataSegmentReloc(tlsStorageReg, DataSegmentKind::GlobalZero, tlsIdOffset);

        const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(tlsIdPlusOneReg, tlsStorageReg, 0, MicroOpBits::B64);

        const MicroLabelRef haveTlsIdLabel = builder.createLabel();
        builder.emitCmpRegImm(tlsIdPlusOneReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, haveTlsIdLabel);

        const CallConvKind          tlsAllocCallConvKind = tlsAllocFunction.callConvKind();
        const ABICall::PreparedCall preparedTlsAllocCall = ABICall::prepareArgs(builder, tlsAllocCallConvKind, {});
        ABICall::callLocal(builder, tlsAllocCallConvKind, &tlsAllocFunction, preparedTlsAllocCall);

        const CallConv&                        tlsAllocCallConv = CallConv::get(tlsAllocCallConvKind);
        const ABITypeNormalize::NormalizedType tlsAllocRet      = ABITypeNormalize::normalize(codeGen.ctx(), tlsAllocCallConv, codeGen.typeMgr().get(tlsAllocFunction.returnTypeRef()), ABITypeNormalize::Usage::Return);
        SWC_ASSERT(!tlsAllocRet.isVoid);
        SWC_ASSERT(!tlsAllocRet.isIndirect);

        ABICall::materializeReturnToReg(builder, tlsIdPlusOneReg, tlsAllocCallConvKind, tlsAllocRet);
        builder.emitOpBinaryRegImm(tlsIdPlusOneReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(tlsStorageReg, 0, tlsIdPlusOneReg, MicroOpBits::B64);
        builder.placeLabel(haveTlsIdLabel);

        outTlsIdReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(outTlsIdReg, tlsIdPlusOneReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(outTlsIdReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        return Result::Continue;
    }

    MicroReg materializeHostRuntimeContextTlsId(CodeGen& codeGen)
    {
        MicroBuilder&     builder        = codeGen.builder();
        const uint64_t    tlsIdAddress   = reinterpret_cast<uint64_t>(CompilerInstance::runtimeContextTlsIdStorage());
        const ConstantRef tlsIdAddressCf = codeGen.cstMgr().addConstant(codeGen.ctx(), ConstantValue::makeValuePointer(codeGen.ctx(), codeGen.typeMgr().typeU64(), tlsIdAddress, TypeInfoFlagsE::Const));
        const MicroReg    tlsIdPtrReg    = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrReloc(tlsIdPtrReg, tlsIdAddress, tlsIdAddressCf);

        const MicroReg tlsIdReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(tlsIdReg, tlsIdPtrReg, 0, MicroOpBits::B64);
        return tlsIdReg;
    }

    Result emitTlsSetValueCall(CodeGen& codeGen, const SymbolFunction& tlsSetValueFunction, MicroReg tlsIdReg, MicroReg contextReg)
    {
        codeGen.function().addCallDependency(&tlsSetValueFunction);

        ABICall::PreparedArg directU64Arg;
        directU64Arg.kind    = ABICall::PreparedArgKind::Direct;
        directU64Arg.numBits = 64;

        SmallVector<ABICall::PreparedArg> preparedArgs;
        directU64Arg.srcReg = tlsIdReg;
        preparedArgs.push_back(directU64Arg);
        directU64Arg.srcReg = contextReg;
        preparedArgs.push_back(directU64Arg);

        const CallConvKind callConvKind = tlsSetValueFunction.callConvKind();
        const CallConv&    callConv     = CallConv::get(callConvKind);
        CodeGenCallHelpers::isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs);
        MicroBuilder&               builder      = codeGen.builder();
        const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.span());
        ABICall::callLocal(builder, callConvKind, &tlsSetValueFunction, preparedCall);
        return Result::Continue;
    }

    MicroReg materializeSetContextArgument(CodeGen& codeGen, AstNodeRef contextRef)
    {
        const CodeGenNodePayload& contextPayload = codeGen.payload(contextRef);
        const TypeRef             contextTypeRef = intrinsicOperandTypeRef(codeGen, contextRef, contextPayload);
        SWC_ASSERT(contextTypeRef.isValid());

        const TypeInfo& contextType    = codeGen.typeMgr().get(contextTypeRef);
        const TypeInfo& rawContextType = contextType.unwrapAliasTypeOrSelf(codeGen.ctx());
        if (rawContextType.isPointerOrReference())
        {
            if (!contextPayload.isAddress())
                return contextPayload.reg;

            const MicroReg contextReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegMem(contextReg, contextPayload.reg, 0, MicroOpBits::B64);
            return contextReg;
        }

        SWC_ASSERT(contextPayload.isAddress());
        return contextPayload.reg;
    }

    Result codeGenProcessInfo(CodeGen& codeGen)
    {
        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        codeGen.builder().emitLoadRegDataSegmentReloc(resultPayload.reg, DataSegmentKind::GlobalZero, codeGen.compiler().nativeProcessInfoOffset());
        return Result::Continue;
    }

    MicroReg globalsToDropScratchAddressReg(CodeGen& codeGen)
    {
        SWC_ASSERT(codeGen.hasGlobalsToDropScratchLayout());
        SWC_ASSERT(codeGen.localStackBaseReg().isValid());

        if (!codeGen.globalsToDropScratchOffset())
            return codeGen.localStackBaseReg();

        MicroBuilder&  builder    = codeGen.builder();
        const MicroReg addressReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(addressReg, codeGen.localStackBaseReg(), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(addressReg, ApInt(codeGen.globalsToDropScratchOffset(), 64), MicroOp::Add, MicroOpBits::B64);
        return addressReg;
    }

    Result codeGenGlobalsToDrop(CodeGen& codeGen)
    {
        constexpr uint32_t slicePtrOffset   = offsetof(Runtime::Slice<Runtime::GlobalToDrop>, ptr);
        constexpr uint32_t sliceCountOffset = offsetof(Runtime::Slice<Runtime::GlobalToDrop>, count);
        constexpr uint32_t entriesOffset    = (sizeof(Runtime::Slice<Runtime::GlobalToDrop>) + alignof(Runtime::GlobalToDrop) - 1) & ~(alignof(Runtime::GlobalToDrop) - 1);

        SWC_ASSERT(codeGen.hasGlobalsToDropScratchLayout());

        // Rebuild the returned slice in frame-local scratch storage on each call so both the slice header
        // and the entry array stay valid for the duration of the current function.
        const MicroReg scratchReg = globalsToDropScratchAddressReg(codeGen);
        MicroBuilder&  builder    = codeGen.builder();
        const auto     entries    = codeGen.globalsToDropScratchEntries();

        if (entries.empty())
        {
            builder.emitLoadMemImm(scratchReg, slicePtrOffset, ApInt(0, 64), MicroOpBits::B64);
        }
        else
        {
            const MicroReg entriesReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(entriesReg, scratchReg, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(entriesReg, ApInt(entriesOffset, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadMemReg(scratchReg, slicePtrOffset, entriesReg, MicroOpBits::B64);

            for (size_t i = 0; i < entries.size(); ++i)
            {
                const auto&    entry   = entries[i];
                const uint64_t baseOff = entriesOffset + i * sizeof(Runtime::GlobalToDrop);

                const MicroReg ptrReg = codeGen.nextVirtualIntRegister();
                CodeGenMemoryHelpers::emitGlobalVariableAddress(codeGen, ptrReg, *entry.variable);
                builder.emitLoadMemReg(scratchReg, baseOff + offsetof(Runtime::GlobalToDrop, ptr), ptrReg, MicroOpBits::B64);

                const MicroReg opDropReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegPtrReloc(opDropReg, 0, ConstantRef::invalid(), entry.opDrop);
                builder.emitLoadMemReg(scratchReg, baseOff + offsetof(Runtime::GlobalToDrop, opDrop), opDropReg, MicroOpBits::B64);
                builder.emitLoadMemImm(scratchReg, baseOff + offsetof(Runtime::GlobalToDrop, sizeOf), ApInt(entry.sizeOf, 32), MicroOpBits::B32);
                builder.emitLoadMemImm(scratchReg, baseOff + offsetof(Runtime::GlobalToDrop, count), ApInt(entry.count, 32), MicroOpBits::B32);
            }
        }

        builder.emitLoadMemImm(scratchReg, sliceCountOffset, ApInt(entries.size(), 64), MicroOpBits::B64);

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
        resultPayload.reg                 = scratchReg;
        return Result::Continue;
    }

    Result codeGenGetContextNative(CodeGen& codeGen)
    {
        const SymbolFunction* tlsAllocFunction  = runtimeFunctionByName(codeGen, "__tlsAlloc");
        const SymbolFunction* tlsGetPtrFunction = runtimeFunctionByName(codeGen, "__tlsGetPtr");
        SWC_ASSERT(tlsAllocFunction != nullptr);
        SWC_ASSERT(tlsGetPtrFunction != nullptr);
        if (!tlsAllocFunction || !tlsGetPtrFunction)
            return Result::Error;

        codeGen.function().addCallDependency(tlsGetPtrFunction);

        MicroBuilder&       builder         = codeGen.builder();
        const MicroReg      contextReg      = codeGen.nextVirtualIntRegister();
        const MicroLabelRef haveContext     = builder.createLabel();
        const MicroReg      threadOffsetReg = codeGen.nextVirtualIntRegister();
        if (CodeGenCallHelpers::canReadContextThreadSlot(codeGen))
        {
            // The slot needs no number here, so the number is only fetched for
            // the runtime helper.
            const MicroLabelRef slowPath = builder.createLabel();
            CodeGenCallHelpers::emitLoadContextFromThreadSlot(codeGen, contextReg, slowPath);
            builder.emitCmpRegImm(contextReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, haveContext);
            builder.placeLabel(slowPath);

            // The helper records the slot's place for the next lookups.
            builder.emitLoadRegDataSegmentReloc(threadOffsetReg, DataSegmentKind::GlobalZero, codeGen.compiler().nativeRuntimeContextThreadOffsetOffset());
        }
        else
        {
            builder.emitLoadRegImm(threadOffsetReg, ApInt(0, 64), MicroOpBits::B64);
        }

        MicroReg tlsIdReg;
        SWC_RESULT(materializeNativeRuntimeContextTlsId(tlsIdReg, codeGen, *tlsAllocFunction));

        const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(tlsIdPlusOneReg, tlsIdReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(tlsIdPlusOneReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);

        if (codeGen.ctx().cmdLine().targetOs == Runtime::TargetOs::Windows)
        {
            // Windows keeps the first 64 dynamic TLS slots in the TEB. Expansion
            // slots and threads without a context still use the runtime helper.
            const MicroLabelRef slowPath = builder.createLabel();
            builder.emitCmpRegImm(tlsIdReg, ApInt(64, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, slowPath);
            builder.emitLoadRegTlsSlot(contextReg, tlsIdPlusOneReg);
            builder.emitCmpRegImm(contextReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, haveContext);
            builder.placeLabel(slowPath);
        }

        // The runtime creates a missing context itself, zeroed, so every call site passes the
        // slot and the module's record of its place.
        ABICall::PreparedArg directU64Arg;
        directU64Arg.kind    = ABICall::PreparedArgKind::Direct;
        directU64Arg.numBits = 64;
        directU64Arg.srcReg  = tlsIdReg;

        ABICall::PreparedArg threadOffsetArg = directU64Arg;
        threadOffsetArg.srcReg               = threadOffsetReg;

        const std::array<ABICall::PreparedArg, 2> preparedArgs = {directU64Arg, threadOffsetArg};

        const CallConvKind          tlsGetPtrCallConvKind = tlsGetPtrFunction->callConvKind();
        const ABICall::PreparedCall preparedTlsGetPtrCall = ABICall::prepareArgs(builder, tlsGetPtrCallConvKind, preparedArgs);
        ABICall::callLocal(builder, tlsGetPtrCallConvKind, tlsGetPtrFunction, preparedTlsGetPtrCall);

        const SemaNodeView                     resultView        = codeGen.curViewType();
        const CallConv&                        tlsGetPtrCallConv = CallConv::get(tlsGetPtrCallConvKind);
        const ABITypeNormalize::NormalizedType tlsGetPtrRet      = ABITypeNormalize::normalize(codeGen.ctx(), tlsGetPtrCallConv, *resultView.type(), ABITypeNormalize::Usage::Return);
        SWC_ASSERT(!tlsGetPtrRet.isVoid);
        SWC_ASSERT(!tlsGetPtrRet.isIndirect);

        ABICall::materializeReturnToReg(builder, contextReg, tlsGetPtrCallConvKind, tlsGetPtrRet);
        builder.placeLabel(haveContext);
        // The context records its slot where it is installed, by '__tlsCreatePtr' or
        // 'Swag.setContext', so the lookup on every call stays a read.
        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultView.typeRef());
        builder.emitLoadRegReg(resultPayload.reg, contextReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result codeGenGetContext(CodeGen& codeGen)
    {
        if (codeGen.isNativeBuild() && !SemaRuntime::isCompilerOnlyFunction(codeGen.compiler(), codeGen.function()))
            return codeGenGetContextNative(codeGen);

        const CallConvKind                callConvKind = CallConv::hostKind();
        const SemaNodeView                resultView   = codeGen.curViewType();
        MicroBuilder&                     builder      = codeGen.builder();
        SmallVector<ABICall::PreparedArg> preparedArgs;

        const MicroReg tlsIdReg = materializeHostRuntimeContextTlsId(codeGen);

        ABICall::PreparedArg arg;
        arg.srcReg      = tlsIdReg;
        arg.kind        = ABICall::PreparedArgKind::Direct;
        arg.isFloat     = false;
        arg.isAddressed = false;
        arg.numBits     = 64;
        preparedArgs.push_back(arg);

        const MicroReg targetReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrImm(targetReg, reinterpret_cast<uint64_t>(&Os::tlsGetValue));
        const CallConv& callConv = CallConv::get(callConvKind);
        CodeGenCallHelpers::isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs);
        const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.span());
        ABICall::callReg(builder, callConvKind, targetReg, preparedCall);

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, *resultView.type(), ABITypeNormalize::Usage::Return);
        SWC_ASSERT(!normalizedRet.isVoid);
        SWC_ASSERT(!normalizedRet.isIndirect);

        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultView.typeRef());
        ABICall::materializeReturnToReg(builder, resultPayload.reg, callConvKind, normalizedRet);

        const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(tlsIdPlusOneReg, tlsIdReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(tlsIdPlusOneReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(resultPayload.reg, offsetof(Runtime::Context, runtimeTlsIdPlusOne), tlsIdPlusOneReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result codeGenSetContext(CodeGen& codeGen, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef argumentRef = codeGen.ast().oneNode(node.spanChildrenRef);

        const MicroReg contextReg = materializeSetContextArgument(codeGen, argumentRef);
        MicroReg       tlsIdReg   = MicroReg::invalid();
        if (codeGen.isNativeBuild() && !SemaRuntime::isCompilerOnlyFunction(codeGen.compiler(), codeGen.function()))
        {
            const SymbolFunction* tlsAllocFunction = runtimeFunctionByName(codeGen, "__tlsAlloc");
            SWC_ASSERT(tlsAllocFunction != nullptr);
            if (!tlsAllocFunction)
                return Result::Error;

            SWC_RESULT(materializeNativeRuntimeContextTlsId(tlsIdReg, codeGen, *tlsAllocFunction));

            // An installed context carries its slot, which a dynamically loaded module syncs to.
            MicroBuilder&  builder         = codeGen.builder();
            const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(tlsIdPlusOneReg, tlsIdReg, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(tlsIdPlusOneReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadMemReg(contextReg, offsetof(Runtime::Context, runtimeTlsIdPlusOne), tlsIdPlusOneReg, MicroOpBits::B64);
            const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
            SWC_ASSERT(payload && payload->runtimeFunctionSymbol);
            return emitTlsSetValueCall(codeGen, *payload->runtimeFunctionSymbol, tlsIdReg, contextReg);
        }
        tlsIdReg                 = materializeHostRuntimeContextTlsId(codeGen);
        MicroBuilder&  builder   = codeGen.builder();
        const MicroReg targetReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrImm(targetReg, reinterpret_cast<uint64_t>(&Os::tlsSetValue));
        const std::array<ABICall::PreparedArg, 2> args{{{.srcReg = tlsIdReg, .numBits = 64}, {.srcReg = contextReg, .numBits = 64}}};
        const auto                                prepared = ABICall::prepareArgs(builder, CallConv::hostKind(), args);
        ABICall::callReg(builder, CallConv::hostKind(), targetReg, prepared);
        return Result::Continue;
    }
}

Result AstIntrinsicCall::codeGenPostNode(CodeGen& codeGen) const
{
    switch (intrinsicId)
    {
        case TokenId::IntrinsicDataOf:
            return codeGenDataOf(codeGen, *this);
        case TokenId::IntrinsicKindOf:
            return codeGenKindOf(codeGen, *this);
        case TokenId::IntrinsicMakeAny:
            return codeGenMakeAny(codeGen, *this);
        case TokenId::IntrinsicMakeSlice:
            return codeGenMakeSlice(codeGen, *this, false);
        case TokenId::IntrinsicMakeString:
            return codeGenMakeSlice(codeGen, *this, true);
        case TokenId::IntrinsicMakeInterface:
            return codeGenMakeInterface(codeGen, *this);
        case TokenId::IntrinsicTableOf:
            return codeGenIntrinsicTableOf(codeGen, *this);

        default:
            SWC_UNREACHABLE();
    }
}

namespace
{
    // Reads a permutation pattern that is already a constant. Every lane index
    // is reduced into range, so no pattern is out of bounds.
    bool tryConstantLaneIndices(CodeGen& codeGen, AstNodeRef patternRef, uint32_t laneBytes, uint32_t laneCount, uint32_t indexMask, std::array<uint8_t, 16>& outIndices)
    {
        const SemaNodeView patternView = codeGen.viewTypeConstant(patternRef);
        if (!patternView.hasConstant())
            return false;

        const ConstantValue& patternCst = *patternView.cst();
        if (!patternCst.isArray())
            return false;

        const std::span<const std::byte> bytes = patternCst.getArray();
        if (bytes.size() != laneCount * laneBytes || laneCount > outIndices.size())
            return false;

        for (uint32_t lane = 0; lane < laneCount; ++lane)
        {
            uint64_t value = 0;
            for (uint32_t byteIndex = 0; byteIndex < laneBytes; ++byteIndex)
                value |= static_cast<uint64_t>(std::to_integer<uint8_t>(bytes[lane * laneBytes + byteIndex])) << (8 * byteIndex);
            outIndices[lane] = static_cast<uint8_t>(value & indexMask);
        }

        return true;
    }

    // 'Swag.vecSplat' fills every lane with one scalar. The result type carries the lane, and
    // the argument already has that exact type, so nothing converts here.
    Result codeGenVectorSplat(CodeGen& codeGen, AstNodeRef srcNodeRef, bool& outHandled)
    {
        const SemaNodeView resultView = codeGen.curViewType();
        const TypeInfo&    resultType = resultView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (!resultType.isSimd())
            return Result::Continue;

        const TypeRef       laneTypeRef = resultType.payloadSimdLaneTypeRef();
        const TypeInfo&     laneType    = codeGen.typeMgr().get(laneTypeRef);
        CodeGenNodePayload& srcPayload  = codeGen.payload(srcNodeRef);

        // A scalar living in memory is read into a register first: the broadcast forms
        // take a register source.
        MicroReg scalarReg = srcPayload.reg;
        if (srcPayload.isAddress())
        {
            scalarReg = codeGen.nextVirtualRegisterForType(laneTypeRef, laneType);
            codeGen.builder().emitLoadRegMem(scalarReg, srcPayload.reg, 0, CodeGenTypeHelpers::numericBits(laneType));
        }

        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultView.typeRef());
        resultPayload.reg                 = CodeGenVectorHelpers::splatScalarLane(codeGen, scalarReg, laneType, CodeGenTypeHelpers::scalarStoreBits(resultType, codeGen.ctx()));
        outHandled                        = true;
        return Result::Continue;
    }

    // Element-wise vector intrinsics: everything routes on the first
    // argument's simd type, so the scalar lowerings below stay untouched.
    Result codeGenVectorIntrinsic(CodeGen& codeGen, const AstIntrinsicCallExpr& node, TokenId tokId, bool& outHandled)
    {
        outHandled = false;

        SmallVector<AstNodeRef> children;
        codeGen.ast().appendNodes(children, node.spanChildrenRef);
        if (children.empty())
            return Result::Continue;

        // The broadcast is the one vector intrinsic taking a scalar, so it routes on the
        // result type instead of the argument's.
        if (tokId == TokenId::IntrinsicVecSplat || tokId == TokenId::IntrinsicVecSplatWide)
            return codeGenVectorSplat(codeGen, children[0], outHandled);

        // The halves of a 32-byte vector, and the 32-byte vector two halves make.
        if (tokId == TokenId::IntrinsicVecHalfLo || tokId == TokenId::IntrinsicVecHalfHi || tokId == TokenId::IntrinsicVecJoin)
        {
            const MicroReg      firstReg      = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(children[0]));
            CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
            if (tokId == TokenId::IntrinsicVecJoin)
            {
                SWC_ASSERT(children.size() == 2);
                const MicroReg secondReg = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(children[1]));
                resultPayload.reg        = CodeGenVectorHelpers::joinHalves(codeGen, firstReg, secondReg);
            }
            else if (tokId == TokenId::IntrinsicVecHalfHi)
            {
                resultPayload.reg = CodeGenVectorHelpers::extractUpperHalf(codeGen, firstReg);
            }
            else
            {
                resultPayload.reg = codeGen.nextVirtualFloatRegister();
                codeGen.builder().emitLoadRegReg(resultPayload.reg, firstReg, MicroOpBits::B128);
            }

            outHandled = true;
            return Result::Continue;
        }

        // Gather four signed dwords through four unsigned indices, through the
        // baseline's VPGATHERDD.
        if (tokId == TokenId::IntrinsicVecGather)
        {
            SWC_ASSERT(children.size() == 2);

            MicroBuilder& builder = codeGen.builder();

            const CodeGenNodePayload& basePayload = codeGen.payload(children[0]);
            MicroReg                  baseReg     = basePayload.reg;
            if (basePayload.isAddress())
            {
                baseReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(baseReg, basePayload.reg, 0, MicroOpBits::B64);
            }

            const MicroReg      indicesReg    = CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(children[1]));
            CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.curViewType().typeRef());
            resultPayload.reg                 = codeGen.nextVirtualFloatRegister();

            // The gather op requires its destination, index, and destructive mask to be
            // pairwise distinct. Making the destination use-def keeps it distinct from
            // the live index; the reserved register holds the mask.
            const MicroReg maskScratchReg = MicroReg::floatReg(15);
            const auto     gatherHalf     = [&](MicroReg destReg, MicroReg halfIndicesReg) {
                builder.addVirtualRegForbiddenPhysReg(destReg, maskScratchReg);
                if (halfIndicesReg.isVirtual())
                    builder.addVirtualRegForbiddenPhysReg(halfIndicesReg, maskScratchReg);
                builder.emitOpBinaryRegRegReg(destReg, halfIndicesReg, halfIndicesReg, MicroOp::VecXor, MicroOpBits::B128);
                builder.emitVecGatherS32(destReg, baseReg, halfIndicesReg);
            };

            // Eight indices gather as two groups of four, joined into one 32-byte vector.
            if (codeGen.typeMgr().get(resultPayload.typeRef).sizeOf(codeGen.ctx()) == 32)
            {
                const MicroReg lowReg  = codeGen.nextVirtualFloatRegister();
                const MicroReg highReg = codeGen.nextVirtualFloatRegister();
                gatherHalf(lowReg, indicesReg);
                gatherHalf(highReg, CodeGenVectorHelpers::extractUpperHalf(codeGen, indicesReg));
                builder.emitLoadRegReg(resultPayload.reg, CodeGenVectorHelpers::joinHalves(codeGen, lowReg, highReg), MicroOpBits::B256);
            }
            else
            {
                gatherHalf(resultPayload.reg, indicesReg);
            }

            outHandled = true;
            return Result::Continue;
        }

        const CodeGenNodePayload& firstPayload = codeGen.payload(children[0]);
        const TypeInfo&           declaredType = firstPayload.typeRef.isValid() ? codeGen.typeMgr().get(firstPayload.typeRef) : *codeGen.viewType(children[0]).type();
        const TypeInfo&           firstType    = declaredType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (!firstType.isSimd())
            return Result::Continue;

        const TypeInfo& laneType    = codeGen.typeMgr().get(firstType.payloadSimdLaneTypeRef());
        const uint32_t  laneBits    = laneType.isFloat() ? laneType.payloadFloatBits() : laneType.payloadIntBits();
        const bool      floatLanes  = laneType.isFloat();
        const bool      signedLanes = laneType.isIntSigned();
        const uint32_t  laneCount   = firstType.payloadSimdLaneCount();
        const auto      vectorBits  = microOpBitsFromChunkSize(static_cast<uint32_t>(firstType.sizeOf(codeGen.ctx())));

        MicroBuilder& builder = codeGen.builder();
        const auto    loadArg = [&](size_t index) {
            return CodeGenVectorHelpers::loadVectorOperand(codeGen, codeGen.payload(children[index]));
        };
        const TypeRef resultTypeRef = codeGen.curViewType().typeRef();

        // The reductions produce a scalar, everything else a vector.
        switch (tokId)
        {
            case TokenId::IntrinsicVecReduceAdd:
            case TokenId::IntrinsicVecReduceMin:
            case TokenId::IntrinsicVecReduceMax:
            case TokenId::IntrinsicVecReduceAnd:
            case TokenId::IntrinsicVecReduceOr:
            case TokenId::IntrinsicVecReduceXor:
            {
                CodeGenVectorHelpers::LaneReduceKind kind = CodeGenVectorHelpers::LaneReduceKind::Add;
                switch (tokId)
                {
                    case TokenId::IntrinsicVecReduceMin:
                        kind = CodeGenVectorHelpers::LaneReduceKind::Min;
                        break;
                    case TokenId::IntrinsicVecReduceMax:
                        kind = CodeGenVectorHelpers::LaneReduceKind::Max;
                        break;
                    case TokenId::IntrinsicVecReduceAnd:
                        kind = CodeGenVectorHelpers::LaneReduceKind::And;
                        break;
                    case TokenId::IntrinsicVecReduceOr:
                        kind = CodeGenVectorHelpers::LaneReduceKind::Or;
                        break;
                    case TokenId::IntrinsicVecReduceXor:
                        kind = CodeGenVectorHelpers::LaneReduceKind::Xor;
                        break;
                    default:
                        break;
                }

                MicroReg inputReg = loadArg(0);
                if (vectorBits == MicroOpBits::B256)
                {
                    // The two halves fold first, which is the widest step of the same tree.
                    const MicroReg upperReg = CodeGenVectorHelpers::extractUpperHalf(codeGen, inputReg);
                    if (kind == CodeGenVectorHelpers::LaneReduceKind::Min || kind == CodeGenVectorHelpers::LaneReduceKind::Max)
                    {
                        inputReg = CodeGenVectorHelpers::emitMinMax(codeGen, inputReg, upperReg, laneType, kind == CodeGenVectorHelpers::LaneReduceKind::Min);
                    }
                    else
                    {
                        MicroOp foldOp = MicroOp::VecXor;
                        if (kind == CodeGenVectorHelpers::LaneReduceKind::Add)
                            foldOp = CodeGenVectorHelpers::binaryMicroOpForLane(TokenId::SymPlus, laneType);
                        else if (kind == CodeGenVectorHelpers::LaneReduceKind::And)
                            foldOp = MicroOp::VecAnd;
                        else if (kind == CodeGenVectorHelpers::LaneReduceKind::Or)
                            foldOp = MicroOp::VecOr;
                        const MicroReg pairedReg = codeGen.nextVirtualFloatRegister();
                        builder.emitOpBinaryRegRegReg(pairedReg, inputReg, upperReg, foldOp, MicroOpBits::B128);
                        inputReg = pairedReg;
                    }
                }

                const MicroReg      reducedReg    = CodeGenVectorHelpers::emitLaneReduction(codeGen, inputReg, laneType, kind);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = CodeGenVectorHelpers::emitExtractLaneZero(codeGen, reducedReg, laneType);
                outHandled                        = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecMask:
            case TokenId::IntrinsicVecAny:
            case TokenId::IntrinsicVecAll:
            {
                MicroReg    srcReg       = loadArg(0);
                MicroOp     maskOp       = MicroOp::VecMoveMaskB;
                const bool  wideMask     = vectorBits == MicroOpBits::B256;
                uint32_t    fullMask     = wideMask ? 0xFFFFFFFF : 0xFFFF;
                uint32_t    laneBitsMask = 0;
                MicroOpBits maskBits     = vectorBits;
                if (laneBits == 16 && tokId != TokenId::IntrinsicVecMask)
                {
                    // A word lane's sign is the sign of its high byte: the byte
                    // movemask already holds it at every odd bit, so the any and
                    // all tests read those bits without first narrowing the lanes.
                    laneBitsMask = wideMask ? 0xAAAAAAAA : 0xAAAA;
                    fullMask     = laneBitsMask;
                }
                else if (laneBits == 16 && wideMask)
                {
                    // Narrowing a 32-byte vector packs each half in place, so the two
                    // halves narrow together into one 16-byte vector instead.
                    const MicroReg upperReg  = CodeGenVectorHelpers::extractUpperHalf(codeGen, srcReg);
                    const MicroReg packedReg = codeGen.nextVirtualFloatRegister();
                    builder.emitOpBinaryRegRegReg(packedReg, srcReg, upperReg, MicroOp::VecPackSS16, MicroOpBits::B128);
                    srcReg   = packedReg;
                    maskBits = MicroOpBits::B128;
                    fullMask = 0xFFFF;
                }
                else if (laneBits == 16)
                {
                    // No word movemask exists: narrow the mask lanes to bytes
                    // first, one bit per lane.
                    const MicroReg packedReg = codeGen.nextVirtualFloatRegister();
                    builder.emitOpBinaryRegRegReg(packedReg, srcReg, srcReg, MicroOp::VecPackSS16, MicroOpBits::B128);
                    srcReg   = packedReg;
                    fullMask = 0xFF;
                }
                else if (laneBits == 32)
                {
                    maskOp   = MicroOp::VecMoveMaskF32;
                    fullMask = wideMask ? 0xFF : 0xF;
                }
                else if (laneBits == 64)
                {
                    maskOp   = MicroOp::VecMoveMaskF64;
                    fullMask = wideMask ? 0xF : 0x3;
                }

                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = codeGen.nextVirtualIntRegister();
                builder.emitVecUnaryRegReg(resultPayload.reg, srcReg, maskOp, maskBits);
                if (laneBitsMask)
                    builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(laneBitsMask, 32), MicroOp::And, MicroOpBits::B32);
                else if (laneBits == 16 && !wideMask)
                    builder.emitOpBinaryRegImm(resultPayload.reg, ApInt(0xFF, 32), MicroOp::And, MicroOpBits::B32);

                if (tokId == TokenId::IntrinsicVecAny)
                {
                    builder.emitCmpRegImm(resultPayload.reg, ApInt(0, 32), MicroOpBits::B32);
                    builder.emitSetCondReg(resultPayload.reg, MicroCond::NotEqual);
                }
                else if (tokId == TokenId::IntrinsicVecAll)
                {
                    builder.emitCmpRegImm(resultPayload.reg, ApInt(fullMask, 32), MicroOpBits::B32);
                    builder.emitSetCondReg(resultPayload.reg, MicroCond::Equal);
                }

                outHandled = true;
                return Result::Continue;
            }

            default:
                break;
        }

        // The bit vocabulary has no packed instruction of its own: rotates,
        // counts and byte reversal each lower to a sequence over their lanes.
        switch (tokId)
        {
            case TokenId::IntrinsicRol:
            case TokenId::IntrinsicRor:
            {
                SWC_ASSERT(children.size() == 2);

                const bool          rotateLeft    = tokId == TokenId::IntrinsicRol;
                const MicroReg      valueReg      = loadArg(0);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);

                const SemaNodeView countView = codeGen.viewTypeConstant(children[1]);
                if (countView.hasConstant())
                {
                    const ConstantValue& countCst = *countView.cst();
                    const uint32_t       count    = static_cast<uint32_t>(countCst.getIntLike().as64());
                    resultPayload.reg             = CodeGenVectorHelpers::emitRotateImm(codeGen, valueReg, laneType, count, rotateLeft, vectorBits);
                }
                else
                {
                    MicroReg countReg;
                    materializeIntrinsicNumericOperand(countReg, codeGen, codeGen.payload(children[1]), countView.typeRef(), codeGen.typeMgr().typeU32());
                    resultPayload.reg = CodeGenVectorHelpers::emitRotateVar(codeGen, valueReg, laneType, countReg, rotateLeft, vectorBits);
                }

                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicCountOnes:
            case TokenId::IntrinsicTrailingZeros:
            case TokenId::IntrinsicLeadingZeros:
            case TokenId::IntrinsicByteSwap:
            {
                SWC_ASSERT(children.size() == 1);

                const MicroReg      valueReg      = loadArg(0);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                switch (tokId)
                {
                    case TokenId::IntrinsicCountOnes:
                        resultPayload.reg = CodeGenVectorHelpers::emitPopCount(codeGen, valueReg, laneType, vectorBits);
                        break;
                    case TokenId::IntrinsicTrailingZeros:
                        resultPayload.reg = CodeGenVectorHelpers::emitCountTrailingZeros(codeGen, valueReg, laneType, vectorBits);
                        break;
                    case TokenId::IntrinsicLeadingZeros:
                        resultPayload.reg = CodeGenVectorHelpers::emitCountLeadingZeros(codeGen, valueReg, laneType, vectorBits);
                        break;
                    default:
                        resultPayload.reg = CodeGenVectorHelpers::emitByteSwap(codeGen, valueReg, laneType, vectorBits);
                        break;
                }

                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecShuffle:
            case TokenId::IntrinsicVecShuffle2:
            {
                const bool     twoSource  = tokId == TokenId::IntrinsicVecShuffle2;
                const size_t   patternArg = twoSource ? 2 : 1;
                const uint32_t indexMask  = (twoSource ? laneCount * 2 : laneCount) - 1;
                const MicroReg firstReg   = loadArg(0);
                const MicroReg secondReg  = twoSource ? loadArg(1) : firstReg;

                std::array<uint8_t, 16> laneIndices{};
                const bool              constantPattern = tryConstantLaneIndices(codeGen, children[patternArg], laneBits / 8, laneCount, indexMask, laneIndices);

                // A 32-byte shuffle permutes 32-bit lanes; a 64-bit lane moves as its pair of
                // 32-bit lanes, so its index k becomes the indices 2k and 2k + 1.
                if (vectorBits == MicroOpBits::B256 && laneBits == 64)
                {
                    SWC_ASSERT(laneCount == 4);
                    std::array<uint8_t, 16> pairIndices{};
                    for (uint32_t lane = 0; lane < 4; ++lane)
                    {
                        pairIndices[lane * 2]     = static_cast<uint8_t>(laneIndices[lane] * 2);
                        pairIndices[lane * 2 + 1] = static_cast<uint8_t>(laneIndices[lane] * 2 + 1);
                    }
                    laneIndices = pairIndices;
                }

                const auto wideIndexReg = [&]() {
                    if (laneBits == 32)
                        return loadArg(patternArg);
                    if (constantPattern)
                    {
                        std::array<uint32_t, 8> indices{};
                        for (uint32_t lane = 0; lane < 8; ++lane)
                            indices[lane] = laneIndices[lane];
                        return CodeGenVectorHelpers::loadVectorConstant(codeGen, resultTypeRef, std::as_bytes(std::span{indices}));
                    }

                    // Double each index, copy it into both halves of its 64-bit lane, then
                    // set the low bit of the upper half.
                    constexpr std::array<uint32_t, 8> PairBits{0, 1, 0, 1, 0, 1, 0, 1};
                    const MicroReg                    pattern  = loadArg(patternArg);
                    const MicroReg                    doubled  = codeGen.nextVirtualFloatRegister();
                    const MicroReg                    spread   = codeGen.nextVirtualFloatRegister();
                    const MicroReg                    indices  = codeGen.nextVirtualFloatRegister();
                    const MicroReg                    pairBits = CodeGenVectorHelpers::loadVectorConstant(codeGen, resultTypeRef, std::as_bytes(std::span{PairBits}));
                    builder.emitOpBinaryRegRegReg(doubled, pattern, pattern, MicroOp::VecAdd32, vectorBits);
                    builder.emitVecShuffleRegRegImm(spread, doubled, 0xA0, vectorBits);
                    builder.emitOpBinaryRegRegReg(indices, spread, pairBits, MicroOp::VecOr, vectorBits);
                    return indices;
                };

                if (vectorBits == MicroOpBits::B256 && twoSource)
                {
                    SWC_ASSERT(laneBits * laneCount == 256);
                    auto& result = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                    result.reg   = codeGen.nextVirtualFloatRegister();
                    if (constantPattern)
                    {
                        struct UnpackPattern
                        {
                            std::array<uint8_t, 8> indices;
                            MicroOp                operation;
                        };
                        constexpr UnpackPattern patterns[]{
                            {{0, 8, 1, 9, 4, 12, 5, 13}, MicroOp::VecUnpackLo32},
                            {{2, 10, 3, 11, 6, 14, 7, 15}, MicroOp::VecUnpackHi32},
                            {{0, 1, 8, 9, 4, 5, 12, 13}, MicroOp::VecUnpackLo64},
                            {{2, 3, 10, 11, 6, 7, 14, 15}, MicroOp::VecUnpackHi64},
                        };
                        for (const auto& pattern : patterns)
                        {
                            if (std::equal(pattern.indices.begin(), pattern.indices.end(), laneIndices.begin()))
                            {
                                builder.emitOpBinaryRegRegReg(result.reg, firstReg, secondReg, pattern.operation, vectorBits);
                                outHandled = true;
                                return Result::Continue;
                            }
                        }

                        bool wholeHalves = true;
                        for (uint32_t half : {0u, 4u})
                        {
                            for (uint32_t lane = 0; lane < 4; ++lane)
                                wholeHalves &= laneIndices[half + lane] == (laneIndices[half] & 12u) + lane;
                        }
                        if (wholeHalves)
                        {
                            const auto control = static_cast<uint8_t>((laneIndices[0] >> 2) | ((laneIndices[4] >> 2) << 4));
                            builder.emitOpTernaryRegRegRegImm(result.reg, firstReg, secondReg, control, MicroOp::VecPermute128, vectorBits);
                            outHandled = true;
                            return Result::Continue;
                        }

                        // A source no lane reads needs no permutation, nor does one whose lanes
                        // all stay in place. vpermd reads the low three bits of each index, so
                        // the pattern itself permutes either source.
                        bool    usesFirst      = false;
                        bool    usesSecond     = false;
                        bool    firstInPlace   = true;
                        bool    secondInPlace  = true;
                        uint8_t secondLaneMask = 0;
                        for (uint32_t lane = 0; lane < 8; ++lane)
                        {
                            const bool fromSecond = laneIndices[lane] >= 8;
                            usesFirst |= !fromSecond;
                            usesSecond |= fromSecond;
                            firstInPlace &= fromSecond || laneIndices[lane] == lane;
                            secondInPlace &= !fromSecond || laneIndices[lane] == lane + 8;
                            secondLaneMask |= static_cast<uint8_t>(fromSecond ? 1u << lane : 0u);
                        }

                        const auto permuteSource = [&](MicroReg sourceReg, bool inPlace) {
                            if (inPlace)
                                return sourceReg;
                            uint8_t control = 0;
                            bool    same128 = true;
                            for (uint32_t lane = 0; lane < 4; ++lane)
                            {
                                const uint32_t low  = laneIndices[lane] & 7u;
                                const uint32_t high = laneIndices[lane + 4] & 7u;
                                same128 &= low < 4 && high == low + 4;
                                control |= static_cast<uint8_t>(low << (lane * 2));
                            }
                            const MicroReg permuted = codeGen.nextVirtualFloatRegister();
                            if (same128)
                                builder.emitVecShuffleRegRegImm(permuted, sourceReg, control, vectorBits);
                            else
                                builder.emitOpBinaryRegRegReg(permuted, wideIndexReg(), sourceReg, MicroOp::VecPermD32, vectorBits);
                            return permuted;
                        };

                        if (!usesFirst || !usesSecond)
                        {
                            const MicroReg sourceReg = usesFirst ? firstReg : secondReg;
                            const MicroReg permuted  = permuteSource(sourceReg, usesFirst ? firstInPlace : secondInPlace);
                            builder.emitLoadRegReg(result.reg, permuted, vectorBits);
                            outHandled = true;
                            return Result::Continue;
                        }

                        if (firstInPlace || secondInPlace)
                        {
                            const MicroReg firstPart  = permuteSource(firstReg, firstInPlace);
                            const MicroReg secondPart = permuteSource(secondReg, secondInPlace);
                            builder.emitOpTernaryRegRegRegImm(result.reg, firstPart, secondPart, secondLaneMask, MicroOp::VecBlend32, vectorBits);
                            outHandled = true;
                            return Result::Continue;
                        }
                    }

                    const MicroReg index  = wideIndexReg();
                    const MicroReg first  = codeGen.nextVirtualFloatRegister();
                    const MicroReg second = codeGen.nextVirtualFloatRegister();
                    builder.emitOpBinaryRegRegReg(first, index, firstReg, MicroOp::VecPermD32, vectorBits);
                    builder.emitOpBinaryRegRegReg(second, index, secondReg, MicroOp::VecPermD32, vectorBits);
                    if (constantPattern)
                    {
                        uint8_t laneMask = 0;
                        for (uint32_t lane = 0; lane < 8; ++lane)
                            laneMask |= static_cast<uint8_t>((laneIndices[lane] >> 3) << lane);
                        builder.emitOpTernaryRegRegRegImm(result.reg, first, second, laneMask, MicroOp::VecBlend32, vectorBits);
                    }
                    else
                    {
                        constexpr std::array<uint32_t, 8> SourceBits{8, 8, 8, 8, 8, 8, 8, 8};
                        const auto                        sourceBits = CodeGenVectorHelpers::loadVectorConstant(codeGen, resultTypeRef, std::as_bytes(std::span{SourceBits}));
                        const auto                        selected   = codeGen.nextVirtualFloatRegister();
                        const auto                        mask       = codeGen.nextVirtualFloatRegister();
                        const auto                        lower      = codeGen.nextVirtualFloatRegister();
                        const auto                        upper      = codeGen.nextVirtualFloatRegister();
                        builder.emitOpBinaryRegRegReg(selected, sourceBits, index, MicroOp::VecAnd, vectorBits);
                        builder.emitOpBinaryRegRegReg(mask, sourceBits, selected, MicroOp::VecCmpEq32, vectorBits);
                        builder.emitOpBinaryRegRegReg(lower, mask, first, MicroOp::VecAndNot, vectorBits);
                        builder.emitOpBinaryRegRegReg(upper, mask, second, MicroOp::VecAnd, vectorBits);
                        builder.emitOpBinaryRegRegReg(result.reg, lower, upper, MicroOp::VecOr, vectorBits);
                    }
                    outHandled = true;
                    return Result::Continue;
                }

                if (vectorBits == MicroOpBits::B256)
                {
                    SWC_ASSERT(laneBits * laneCount == 256);
                    auto& result        = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                    result.reg          = codeGen.nextVirtualFloatRegister();
                    uint8_t control     = 0;
                    uint8_t pairControl = 0;
                    bool    same128     = constantPattern;
                    bool    wholePairs  = constantPattern;
                    for (uint32_t lane = 0; lane < 4; ++lane)
                    {
                        same128 &= laneIndices[lane] < 4 && laneIndices[lane + 4] == laneIndices[lane] + 4;
                        control |= static_cast<uint8_t>(laneIndices[lane] << (lane * 2));

                        // A low dword and its adjacent high dword can move as one quadword.
                        const uint8_t low = laneIndices[lane * 2];
                        wholePairs &= (low & 1u) == 0 && laneIndices[lane * 2 + 1] == low + 1;
                        pairControl |= static_cast<uint8_t>((low >> 1) << (lane * 2));
                    }
                    if (same128)
                        builder.emitVecShuffleRegRegImm(result.reg, firstReg, control, vectorBits);
                    else if (wholePairs)
                        builder.emitOpBinaryRegRegImm(result.reg, firstReg, ApInt(pairControl, 8), MicroOp::VecPermQ64, vectorBits);
                    else
                        builder.emitOpBinaryRegRegReg(result.reg, wideIndexReg(), firstReg, MicroOp::VecPermD32, vectorBits);
                    outHandled = true;
                    return Result::Continue;
                }

                MicroReg patternReg = MicroReg::invalid();
                if (!constantPattern)
                    patternReg = loadArg(patternArg);

                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                if (constantPattern)
                {
                    const std::span<const uint8_t> indices{laneIndices.data(), laneCount};
                    resultPayload.reg = twoSource ? CodeGenVectorHelpers::emitConstantShuffle2(codeGen, firstReg, secondReg, laneType, indices)
                                                  : CodeGenVectorHelpers::emitConstantShuffle(codeGen, firstReg, laneType, indices);
                }
                else if (twoSource)
                {
                    const TypeInfo& byteLaneType = codeGen.typeMgr().get(codeGen.typeMgr().typeU8());
                    resultPayload.reg            = CodeGenVectorHelpers::emitDynamicShuffle2(codeGen, firstReg, secondReg, patternReg, laneType, byteLaneType);
                }
                else
                {
                    resultPayload.reg = CodeGenVectorHelpers::emitDynamicShuffle(codeGen, firstReg, patternReg, laneType);
                }

                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecAlign:
            {
                SWC_ASSERT(children.size() == 3);

                const MicroReg     lowReg    = loadArg(0);
                const MicroReg     highReg   = loadArg(1);
                const SemaNodeView countView = codeGen.viewTypeConstant(children[2]);

                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                if (countView.hasConstant())
                {
                    const ConstantValue& countCst = *countView.cst();
                    resultPayload.reg             = CodeGenVectorHelpers::emitConstantAlign(codeGen, lowReg, highReg, static_cast<uint32_t>(countCst.getIntLike().as64()), vectorBits);
                }
                else
                {
                    MicroReg countReg;
                    materializeIntrinsicNumericOperand(countReg, codeGen, codeGen.payload(children[2]), countView.typeRef(), codeGen.typeMgr().typeU8());
                    const TypeInfo& byteLaneType = codeGen.typeMgr().get(codeGen.typeMgr().typeU8());
                    resultPayload.reg            = CodeGenVectorHelpers::emitDynamicAlign(codeGen, lowReg, highReg, countReg, byteLaneType, vectorBits);
                }

                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecRotateRight:
            {
                SWC_ASSERT(children.size() == 2 && (laneBits == 32 || laneBits == 64));
                SWC_RESULT(SemaCheck::isConstant(codeGen.sema(), children[1]));
                const SemaNodeView  countView     = codeGen.viewTypeConstant(children[1]);
                const auto          count         = static_cast<uint8_t>(countView.cst()->getIntLike().as64());
                const MicroReg      srcReg        = loadArg(0);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = codeGen.nextVirtualFloatRegister();
                builder.emitOpBinaryRegRegImm(resultPayload.reg, srcReg, ApInt(count, 8), laneBits == 32 ? MicroOp::VecRotateRight32 : MicroOp::VecRotateRight64, vectorBits);
                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecClmul:
            {
                SWC_ASSERT(children.size() == 3);

                // The selector is baked into the instruction: it must be a constant.
                SWC_RESULT(SemaCheck::isConstant(codeGen.sema(), children[2]));
                const SemaNodeView   selView = codeGen.viewTypeConstant(children[2]);
                const ConstantValue& selCst  = *selView.cst();

                const MicroReg      leftReg       = loadArg(0);
                const MicroReg      rightReg      = loadArg(1);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = codeGen.nextVirtualFloatRegister();
                builder.emitOpTernaryRegRegRegImm(resultPayload.reg, leftReg, rightReg, static_cast<uint8_t>(selCst.getIntLike().as64()), MicroOp::VecClmul, vectorBits);
                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicMin:
            case TokenId::IntrinsicMax:
            {
                const MicroReg      leftReg       = loadArg(0);
                const MicroReg      rightReg      = loadArg(1);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = CodeGenVectorHelpers::emitMinMax(codeGen, leftReg, rightReg, laneType, tokId == TokenId::IntrinsicMin, vectorBits);
                outHandled                        = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecSha1Schedule1:
            case TokenId::IntrinsicVecSha1Schedule2:
            case TokenId::IntrinsicVecSha1NextE:
            case TokenId::IntrinsicVecSha1Rounds4:
            case TokenId::IntrinsicVecSha256Schedule1:
            case TokenId::IntrinsicVecSha256Schedule2:
            case TokenId::IntrinsicVecSha256Rounds2:
            {
                MicroOp shaOp;
                switch (tokId)
                {
                    case TokenId::IntrinsicVecSha1NextE: shaOp = MicroOp::VecSha1NextE; break;
                    case TokenId::IntrinsicVecSha1Schedule1: shaOp = MicroOp::VecSha1Schedule1; break;
                    case TokenId::IntrinsicVecSha1Schedule2: shaOp = MicroOp::VecSha1Schedule2; break;
                    case TokenId::IntrinsicVecSha256Schedule1: shaOp = MicroOp::VecSha256Schedule1; break;
                    case TokenId::IntrinsicVecSha256Schedule2: shaOp = MicroOp::VecSha256Schedule2; break;
                    case TokenId::IntrinsicVecSha256Rounds2: shaOp = MicroOp::VecSha256Rounds2; break;
                    case TokenId::IntrinsicVecSha1Rounds4:
                    {
                        SWC_RESULT(SemaCheck::isConstant(codeGen.sema(), children[2]));
                        const SemaNodeView phaseView = codeGen.viewTypeConstant(children[2]);
                        const uint8_t      phase     = static_cast<uint8_t>(phaseView.cst()->getIntLike().as64()) & 3;
                        shaOp                        = static_cast<MicroOp>(static_cast<uint8_t>(MicroOp::VecSha1Rounds4Phase0) + phase);
                        break;
                    }
                    default: SWC_UNREACHABLE();
                }

                const MicroReg      leftReg       = loadArg(0);
                const MicroReg      rightReg      = loadArg(1);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = codeGen.nextVirtualFloatRegister();
                if (shaOp == MicroOp::VecSha256Rounds2)
                    builder.emitLoadRegReg(MicroReg::floatReg(0), loadArg(2), MicroOpBits::B128);
                builder.emitLoadRegReg(resultPayload.reg, leftReg, MicroOpBits::B128);
                builder.emitOpBinaryRegReg(resultPayload.reg, rightReg, shaOp, MicroOpBits::B128);
                outHandled = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecSad:
            {
                if (!signedLanes)
                    break;

                const MicroReg      leftReg       = loadArg(0);
                const MicroReg      rightReg      = loadArg(1);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = CodeGenVectorHelpers::emitSumAbsoluteDifferences(codeGen, leftReg, rightReg, laneType, vectorBits);
                outHandled                        = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicVecMulHi:
            {
                const MicroReg      leftReg       = loadArg(0);
                const MicroReg      rightReg      = loadArg(1);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = CodeGenVectorHelpers::emitMultiplyHigh(codeGen, leftReg, rightReg, laneType, vectorBits);
                outHandled                        = true;
                return Result::Continue;
            }

            case TokenId::IntrinsicAbs:
            {
                if (!floatLanes)
                    break;

                const MicroReg      valueReg      = loadArg(0);
                CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
                resultPayload.reg                 = CodeGenVectorHelpers::emitFloatAbs(codeGen, valueReg, laneType, vectorBits);
                outHandled                        = true;
                return Result::Continue;
            }

            default:
                break;
        }

        MicroOp op        = MicroOp::VecAnd;
        bool    isUnary   = false;
        bool    isWidenHi = false;
        uint8_t roundMode = 0;
        bool    isRound   = false;
        bool    isSelect  = false;
        bool    isMulAdd  = false;

        switch (tokId)
        {
            case TokenId::IntrinsicAbs:
                op      = laneBits == 8 ? MicroOp::VecAbsS8 : laneBits == 16 ? MicroOp::VecAbsS16
                                                                             : MicroOp::VecAbsS32;
                isUnary = true;
                break;
            case TokenId::IntrinsicSqrt:
                op      = laneBits == 32 ? MicroOp::VecSqrtF32 : MicroOp::VecSqrtF64;
                isUnary = true;
                break;
            case TokenId::IntrinsicVecTruncS32:
                SWC_ASSERT(floatLanes && laneBits == 32 && (laneCount == 4 || laneCount == 8));
                op      = MicroOp::VecTruncF32ToS32;
                isUnary = true;
                break;

            case TokenId::IntrinsicMulAdd:
                isMulAdd = true;
                break;

            case TokenId::IntrinsicVecMultiplyAdd52Low:
            case TokenId::IntrinsicVecMultiplyAdd52High:
                SWC_ASSERT(laneBits == 64 && (laneCount == 2 || laneCount == 4) && !floatLanes);
                op       = tokId == TokenId::IntrinsicVecMultiplyAdd52Low ? MicroOp::VecMultiplyAdd52Low : MicroOp::VecMultiplyAdd52High;
                isMulAdd = true;
                break;

            case TokenId::IntrinsicVecDotAddPairs:
                SWC_ASSERT(signedLanes && laneBits == 32 && (laneCount == 4 || laneCount == 8));
                op       = MicroOp::VecDotAddPairsS16;
                isMulAdd = true;
                break;

            case TokenId::IntrinsicFloor:
                isRound   = true;
                roundMode = 9;
                break;
            case TokenId::IntrinsicCeil:
                isRound   = true;
                roundMode = 10;
                break;
            case TokenId::IntrinsicTrunc:
                isRound   = true;
                roundMode = 11;
                break;

            case TokenId::IntrinsicVecSatAdd:
                if (laneBits == 8)
                    op = signedLanes ? MicroOp::VecSatAddS8 : MicroOp::VecSatAddU8;
                else
                    op = signedLanes ? MicroOp::VecSatAddS16 : MicroOp::VecSatAddU16;
                break;
            case TokenId::IntrinsicVecSatSub:
                if (laneBits == 8)
                    op = signedLanes ? MicroOp::VecSatSubS8 : MicroOp::VecSatSubU8;
                else
                    op = signedLanes ? MicroOp::VecSatSubS16 : MicroOp::VecSatSubU16;
                break;

            case TokenId::IntrinsicVecPackUS:
                op = laneBits == 16 ? MicroOp::VecPackUS16 : MicroOp::VecPackUS32;
                break;
            case TokenId::IntrinsicVecPackSS:
                op = laneBits == 16 ? MicroOp::VecPackSS16 : MicroOp::VecPackSS32;
                break;

            case TokenId::IntrinsicVecInterleaveLo:
                op = laneBits == 8 ? MicroOp::VecUnpackLo8 : laneBits == 16 ? MicroOp::VecUnpackLo16
                                                         : laneBits == 32   ? MicroOp::VecUnpackLo32
                                                                            : MicroOp::VecUnpackLo64;
                break;
            case TokenId::IntrinsicVecInterleaveHi:
                op = laneBits == 8 ? MicroOp::VecUnpackHi8 : laneBits == 16 ? MicroOp::VecUnpackHi16
                                                         : laneBits == 32   ? MicroOp::VecUnpackHi32
                                                                            : MicroOp::VecUnpackHi64;
                break;

            case TokenId::IntrinsicVecWidenHi:
                isWidenHi = true;
                [[fallthrough]];
            case TokenId::IntrinsicVecWidenLo:
                if (laneBits == 8)
                    op = signedLanes ? MicroOp::VecWidenLoS8 : MicroOp::VecWidenLoU8;
                else if (laneBits == 16)
                    op = signedLanes ? MicroOp::VecWidenLoS16 : MicroOp::VecWidenLoU16;
                else
                    op = signedLanes ? MicroOp::VecWidenLoS32 : MicroOp::VecWidenLoU32;

                isUnary = true;
                break;

            case TokenId::IntrinsicVecAvgR:
                op = laneBits == 8 ? MicroOp::VecAvgU8 : MicroOp::VecAvgU16;
                break;
            case TokenId::IntrinsicVecSad:
                op = MicroOp::VecSadU8;
                break;
            case TokenId::IntrinsicVecMulRoundQ15:
                SWC_ASSERT(signedLanes && laneBits == 16);
                op = MicroOp::VecMulRoundQ15;
                break;
            case TokenId::IntrinsicVecMadd:
                op = MicroOp::VecMaddS16;
                break;
            case TokenId::IntrinsicVecMaddUBS:
                op = MicroOp::VecMaddUBS16;
                break;

            case TokenId::IntrinsicVecAesEncryptRound:
                op = MicroOp::VecAesEncryptRound;
                break;
            case TokenId::IntrinsicVecAesEncryptLastRound:
                op = MicroOp::VecAesEncryptLastRound;
                break;
            case TokenId::IntrinsicVecAesDecryptRound:
                op = MicroOp::VecAesDecryptRound;
                break;
            case TokenId::IntrinsicVecAesDecryptLastRound:
                op = MicroOp::VecAesDecryptLastRound;
                break;
            case TokenId::IntrinsicVecAesInverseMixColumns:
                op      = MicroOp::VecAesInverseMixColumns;
                isUnary = true;
                break;

            case TokenId::IntrinsicVecPerm:
                op = MicroOp::VecPermB;
                break;

            case TokenId::IntrinsicVecSelect:
                isSelect = true;
                break;

            default:
                return Result::Continue;
        }

        SWC_UNUSED(laneCount);
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        resultPayload.reg                 = codeGen.nextVirtualFloatRegister();

        if (isSelect)
        {
            // select(mask, a, b): one byte blend on the mask sign bits. A
            // comparison mask is all-ones or all-zeros per lane, so every byte
            // of a lane carries the lane's verdict. The blend keeps its
            // destination where the mask is clear, so the false operand is
            // copied in first; the allocator folds that copy when it dies here.
            const MicroReg maskReg  = loadArg(0);
            const MicroReg trueReg  = loadArg(1);
            const MicroReg falseReg = loadArg(2);
            builder.emitLoadRegReg(resultPayload.reg, falseReg, vectorBits);
            builder.emitOpTernaryRegRegReg(resultPayload.reg, trueReg, maskReg, MicroOp::VecBlendVB, vectorBits);
            outHandled = true;
            return Result::Continue;
        }

        if (tokId == TokenId::IntrinsicAbs && laneBits == 64)
        {
            // abs(x) = (x xor sign) - sign, where the signed compare supplies
            // the all-ones mask that a packed arithmetic shift would produce.
            const MicroReg srcReg  = loadArg(0);
            const MicroReg zeroReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(zeroReg, srcReg, srcReg, MicroOp::VecXor, vectorBits);

            const MicroReg signReg = CodeGenVectorHelpers::emitCompare(codeGen, TokenId::SymGreater, zeroReg, srcReg, laneType, vectorBits);
            const MicroReg xorReg  = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(xorReg, srcReg, signReg, MicroOp::VecXor, vectorBits);
            builder.emitOpBinaryRegRegReg(resultPayload.reg, xorReg, signReg, MicroOp::VecSub64, vectorBits);
            outHandled = true;
            return Result::Continue;
        }

        if (isMulAdd)
        {
            const MicroReg aReg = loadArg(0);
            const MicroReg bReg = loadArg(1);
            const MicroReg cReg = loadArg(2);
            if (tokId == TokenId::IntrinsicMulAdd)
                op = laneBits == 32 ? MicroOp::VecMultiplyAddF32 : MicroOp::VecMultiplyAddF64;
            builder.emitLoadRegReg(resultPayload.reg, aReg, vectorBits);
            builder.emitOpTernaryRegRegReg(resultPayload.reg, bReg, cReg, op, vectorBits);
            outHandled = true;
            return Result::Continue;
        }

        if (isRound)
        {
            const MicroOp roundOp = laneBits == 32 ? MicroOp::VecRoundF32 : MicroOp::VecRoundF64;
            builder.emitOpBinaryRegRegImm(resultPayload.reg, loadArg(0), ApInt(roundMode, 8), roundOp, vectorBits);
            outHandled = true;
            return Result::Continue;
        }

        if (isUnary)
        {
            MicroReg srcReg = loadArg(0);
            if (vectorBits == MicroOpBits::B256 && (tokId == TokenId::IntrinsicVecWidenLo || tokId == TokenId::IntrinsicVecWidenHi))
            {
                // A 32-byte vector widens the low or high half of each of its 16-byte halves,
                // as the 16-byte form would on each: the lanes interleave with zero, or with
                // their own sign.
                const MicroOp unpackOp     = isWidenHi ? (laneBits == 8 ? MicroOp::VecUnpackHi8 : laneBits == 16 ? MicroOp::VecUnpackHi16
                                                                                                                 : MicroOp::VecUnpackHi32)
                                                       : (laneBits == 8 ? MicroOp::VecUnpackLo8 : laneBits == 16 ? MicroOp::VecUnpackLo16
                                                                                                                 : MicroOp::VecUnpackLo32);
                MicroReg      extensionReg = codeGen.vectorZeroRegister();
                if (signedLanes)
                    extensionReg = CodeGenVectorHelpers::emitCompare(codeGen, TokenId::SymGreater, codeGen.vectorZeroRegister(), srcReg, laneType, vectorBits);
                builder.emitOpBinaryRegRegReg(resultPayload.reg, srcReg, extensionReg, unpackOp, vectorBits);
                outHandled = true;
                return Result::Continue;
            }

            if (isWidenHi && !signedLanes && laneBits <= 32)
            {
                // Interleaving the high half with zero is the zero extension
                // in one instruction, against the function's shared zero.
                const MicroOp unpackOp = laneBits == 8 ? MicroOp::VecUnpackHi8 : laneBits == 16 ? MicroOp::VecUnpackHi16
                                                                                                : MicroOp::VecUnpackHi32;
                builder.emitOpBinaryRegRegReg(resultPayload.reg, srcReg, codeGen.vectorZeroRegister(), unpackOp, MicroOpBits::B128);
                outHandled = true;
                return Result::Continue;
            }
            if (isWidenHi)
            {
                // The high half slides down eight bytes, then the low widen
                // finishes the job.
                const MicroReg slidReg = codeGen.nextVirtualFloatRegister();
                builder.emitOpBinaryRegRegImm(slidReg, srcReg, ApInt(8, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
                srcReg = slidReg;
            }
            builder.emitVecUnaryRegReg(resultPayload.reg, srcReg, op, vectorBits);
            outHandled = true;
            return Result::Continue;
        }

        builder.emitOpBinaryRegRegReg(resultPayload.reg, loadArg(0), loadArg(1), op, vectorBits);
        outHandled = true;
        return Result::Continue;
    }
}

Result AstIntrinsicCallExpr::codeGenPreNode(CodeGen& codeGen) const
{
    if (!isAssertLikeIntrinsic(intrinsicId))
        return Result::Continue;

    const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (isVerdictIntrinsic(intrinsicId))
        SWC_ASSERT(payload != nullptr && payload->runtimeFunctionSymbol != nullptr);
    else if (!payload || !payload->hasRuntimeSafety(Runtime::SafetyWhat::Assert))
        return Result::SkipChildren;

    codeGen.ensureNodePayload<AssertCodeGenPayload>(codeGen.curNodeRef());
    return Result::Continue;
}

Result AstIntrinsicCallExpr::codeGenPostNodeChild(CodeGen& codeGen, const AstNodeRef& childRef) const
{
    if (!isAssertLikeIntrinsic(intrinsicId))
        return Result::Continue;

    const AstNodeRef conditionRef = codeGen.ast().nthNode(spanChildrenRef, 0);
    if (conditionRef.isInvalid() || codeGen.resolvedNodeRef(childRef) != codeGen.resolvedNodeRef(conditionRef))
        return Result::Continue;

    // Branch before visiting the diagnostic arguments: successful assertions do not evaluate them.
    const CodeGenNodePayload& condition = codeGen.payload(childRef);
    const MicroReg            condReg   = codeGen.nextVirtualIntRegister();
    MicroBuilder&             builder   = codeGen.builder();
    if (condition.isAddress())
        builder.emitLoadRegMem(condReg, condition.reg, 0, MicroOpBits::B8);
    else
        builder.emitLoadRegReg(condReg, condition.reg, MicroOpBits::B8);

    auto* state = codeGen.safeNodePayload<AssertCodeGenPayload>(codeGen.curNodeRef());
    SWC_ASSERT(state != nullptr);
    state->doneLabel = builder.createLabel();
    builder.emitCmpRegImm(condReg, ApInt(0, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, state->doneLabel);
    return Result::Continue;
}

Result AstIntrinsicCallExpr::codeGenPostNode(CodeGen& codeGen) const
{
    // Vector dispatch materializes its first argument, so assertions must be handled before it.
    if (isVerdictIntrinsic(intrinsicId))
        return codeGenAssert(codeGen, *this);

    if (intrinsicId == TokenId::IntrinsicAssert)
    {
        const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
        if (!payload || !payload->hasRuntimeSafety(Runtime::SafetyWhat::Assert))
            return Result::Continue;

        return codeGenAssert(codeGen, *this);
    }

    bool vectorHandled = false;
    SWC_RESULT(codeGenVectorIntrinsic(codeGen, *this, intrinsicId, vectorHandled));
    if (vectorHandled)
        return Result::Continue;

    switch (intrinsicId)
    {
        case TokenId::IntrinsicSqrt:
            return codeGenSqrt(codeGen, *this);
        case TokenId::IntrinsicASin:
            return CodeGenSafety::emitUnaryMathIntrinsicCall(codeGen, *this, Math::FoldIntrinsicUnaryFloatOp::ASin, materializeIntrinsicNumericOperand);
        case TokenId::IntrinsicACos:
            return CodeGenSafety::emitUnaryMathIntrinsicCall(codeGen, *this, Math::FoldIntrinsicUnaryFloatOp::ACos, materializeIntrinsicNumericOperand);
        case TokenId::IntrinsicLog:
            return CodeGenSafety::emitUnaryMathIntrinsicCall(codeGen, *this, Math::FoldIntrinsicUnaryFloatOp::Log, materializeIntrinsicNumericOperand);
        case TokenId::IntrinsicLog2:
            return CodeGenSafety::emitUnaryMathIntrinsicCall(codeGen, *this, Math::FoldIntrinsicUnaryFloatOp::Log2, materializeIntrinsicNumericOperand);
        case TokenId::IntrinsicLog10:
            return CodeGenSafety::emitUnaryMathIntrinsicCall(codeGen, *this, Math::FoldIntrinsicUnaryFloatOp::Log10, materializeIntrinsicNumericOperand);
        case TokenId::IntrinsicPow:
            return CodeGenSafety::emitPowIntrinsicCall(codeGen, *this, loadIntrinsicNumericOperand);

        case TokenId::IntrinsicAbs:
            return codeGenAbs(codeGen, *this);
        case TokenId::IntrinsicMin:
            return codeGenMinMax(codeGen, *this, true);
        case TokenId::IntrinsicMax:
            return codeGenMinMax(codeGen, *this, false);

        case TokenId::IntrinsicRol:
            return codeGenRotate(codeGen, *this, MicroOp::RotateLeft);
        case TokenId::IntrinsicRor:
            return codeGenRotate(codeGen, *this, MicroOp::RotateRight);
        case TokenId::IntrinsicByteSwap:
            return codeGenByteSwap(codeGen, *this);
        case TokenId::IntrinsicCountOnes:
            return codeGenBitCount(codeGen, *this, BitCountKind::Nz);
        case TokenId::IntrinsicTrailingZeros:
            return codeGenBitCount(codeGen, *this, BitCountKind::Tz);
        case TokenId::IntrinsicLeadingZeros:
            return codeGenBitCount(codeGen, *this, BitCountKind::Lz);

        case TokenId::IntrinsicMulAdd:
            return codeGenMulAdd(codeGen, *this);
        case TokenId::IntrinsicMulWide:
            return codeGenMulWide(codeGen, *this);

        case TokenId::IntrinsicFloor:
            return codeGenFloatRoundIntrinsic(codeGen, *this, FloatRoundKind::Floor);
        case TokenId::IntrinsicCeil:
            return codeGenFloatRoundIntrinsic(codeGen, *this, FloatRoundKind::Ceil);
        case TokenId::IntrinsicTrunc:
            return codeGenFloatRoundIntrinsic(codeGen, *this, FloatRoundKind::Trunc);
        case TokenId::IntrinsicRound:
            return codeGenRoundAwayFromZero(codeGen, *this);

        case TokenId::IntrinsicMemCpy:
            return codeGenMemBlockIntrinsic(codeGen, *this, false);
        case TokenId::IntrinsicMemSet:
            return codeGenMemSetIntrinsic(codeGen, *this);
        case TokenId::IntrinsicMemMove:
            return codeGenMemBlockIntrinsic(codeGen, *this, true);
        case TokenId::IntrinsicMemCmp:
            return codeGenMemCmpIntrinsic(codeGen, *this);
        case TokenId::IntrinsicPrefetch:
            return codeGenPrefetch(codeGen, *this);
        case TokenId::IntrinsicVecClmul2XorPair:
        case TokenId::IntrinsicVecClmul2XorQuad:
            return codeGenVecClmulXor(codeGen, *this);
        case TokenId::IntrinsicVecCarrylessProductSum16:
            return codeGenVecCarrylessProductSum16(codeGen, *this);
        case TokenId::IntrinsicVecWeightedByteSums:
            return codeGenVecWeightedByteSums(codeGen, *this);

        case TokenId::IntrinsicX64ReadXcr0:
            return codeGenX64ReadXcr0(codeGen);

        case TokenId::IntrinsicX64CpuId:
            return codeGenX64CpuId(codeGen, *this);

        case TokenId::IntrinsicAtomicAdd:
            return codeGenAtomicBinaryRmw(codeGen, *this, MicroOp::Add);
        case TokenId::IntrinsicAtomicAnd:
            return codeGenAtomicBinaryRmw(codeGen, *this, MicroOp::And);
        case TokenId::IntrinsicAtomicOr:
            return codeGenAtomicBinaryRmw(codeGen, *this, MicroOp::Or);
        case TokenId::IntrinsicAtomicXor:
            return codeGenAtomicBinaryRmw(codeGen, *this, MicroOp::Xor);
        case TokenId::IntrinsicAtomicXchg:
            return codeGenAtomicExchange(codeGen, *this);
        case TokenId::IntrinsicAtomicCmpXchg:
            return codeGenAtomicCompareExchange(codeGen, *this);
        case TokenId::IntrinsicAtomicGet:
            return codeGenAtomicLoad(codeGen, *this);
        case TokenId::IntrinsicAtomicSet:
            return codeGenAtomicStore(codeGen, *this);

        case TokenId::IntrinsicGetContext:
            return codeGenGetContext(codeGen);
        case TokenId::IntrinsicSetContext:
            return codeGenSetContext(codeGen, *this);
        case TokenId::IntrinsicProcessInfo:
            return codeGenProcessInfo(codeGen);
        case TokenId::IntrinsicGlobalsToDrop:
            return codeGenGlobalsToDrop(codeGen);
        case TokenId::IntrinsicCompiler:
            return codeGenCompiler(codeGen);
        case TokenId::IntrinsicBreakpoint:
            codeGen.builder().emitBreakpoint();
            return Result::Continue;

        default:
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, nodeExprRef);
    }
}

SWC_END_NAMESPACE();
