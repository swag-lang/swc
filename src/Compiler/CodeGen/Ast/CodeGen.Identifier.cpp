#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenGlobalVariablePayload.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMoveElision.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenStructHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool functionVariableDeclSymbolMatches(const AstNode* decl, TokenRef tokRef, const SymbolVariable* symVar)
    {
        if (!symVar || symVar->decl() != decl)
            return false;

        return !tokRef.isValid() || symVar->tokRef() == tokRef;
    }

    void tryRecoverFunctionLocalSymbolMatch(Symbol*& ioBestMatch, const CodeGen& codeGen, const TokenRef nodeTokRef, const std::string_view identifierName, const Symbol* symbol)
    {
        if (!symbol || symbol->isIgnored() || symbol->name(codeGen.ctx()) != identifierName)
            return;
        if (symbol->tokRef().isValid() && symbol->tokRef().get() > nodeTokRef.get())
            return;

        if (!ioBestMatch ||
            !ioBestMatch->tokRef().isValid() ||
            (symbol->tokRef().isValid() && ioBestMatch->tokRef().get() < symbol->tokRef().get()))
            ioBestMatch = const_cast<Symbol*>(symbol);
    }

    const SymbolVariable* findFunctionVariableDeclSymbol(const CodeGen& codeGen, const AstNodeRef declRef, const TokenRef tokRef)
    {
        if (!declRef.isValid())
            return nullptr;

        const AstNode* const decl = &codeGen.node(declRef);

        for (const SymbolVariable* symVar : codeGen.function().parameters())
        {
            if (functionVariableDeclSymbolMatches(decl, tokRef, symVar))
                return symVar;
        }

        for (const SymbolVariable* symVar : codeGen.function().localVariables())
        {
            if (functionVariableDeclSymbolMatches(decl, tokRef, symVar))
                return symVar;
        }

        return nullptr;
    }

    const SymbolVariable* canonicalFunctionVariableSymbol(const CodeGen& codeGen, const SymbolVariable& symVar)
    {
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter) &&
            symVar.hasParameterIndex() &&
            symVar.parameterIndex() < codeGen.function().parameters().size())
        {
            if (const SymbolVariable* canonicalParam = codeGen.function().parameters()[symVar.parameterIndex()])
                return canonicalParam;
        }

        return &symVar;
    }

    void recoverFunctionVariableDeclSymbols(const CodeGen& codeGen, const AstNodeRef declRef, std::span<const TokenRef> tokRefs, SmallVector<Symbol*>& outSymbols)
    {
        outSymbols.reserve(tokRefs.size());

        for (const TokenRef tokRef : tokRefs)
        {
            if (tokRef.isInvalid())
                continue;

            const SymbolVariable* symVar = findFunctionVariableDeclSymbol(codeGen, declRef, tokRef);
            if (symVar)
                outSymbols.push_back(const_cast<SymbolVariable*>(symVar));
        }
    }

    Symbol* recoverFunctionLocalIdentifierSymbol(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (!nodeRef.isValid())
            return nullptr;

        const AstNode& node = codeGen.node(nodeRef);
        if (node.isNot(AstNodeId::Identifier) || !node.tokRef().isValid())
            return nullptr;

        const SourceView&      srcView        = codeGen.ast().srcView();
        const std::string_view identifierName = srcView.tokenString(node.tokRef());
        if (identifierName.empty())
            return nullptr;

        Symbol* bestMatch = nullptr;

        for (const SymbolVariable* symVar : codeGen.function().parameters())
            tryRecoverFunctionLocalSymbolMatch(bestMatch, codeGen, node.tokRef(), identifierName, symVar);

        for (const SymbolVariable* symVar : codeGen.function().localVariables())
            tryRecoverFunctionLocalSymbolMatch(bestMatch, codeGen, node.tokRef(), identifierName, symVar);

        if (bestMatch)
            return bestMatch;

        const IdentifierRef identifierId = codeGen.sema().idMgr().addIdentifier(identifierName);
        const Symbol*       firstSymbol  = codeGen.function().findFirstSymbol(identifierId, true);
        if (!firstSymbol || !firstSymbol->nextHomonym())
        {
            tryRecoverFunctionLocalSymbolMatch(bestMatch, codeGen, node.tokRef(), identifierName, firstSymbol);
            return bestMatch;
        }

        SmallVector<const Symbol*, 4> localSymbols;
        codeGen.function().getAllSymbols(localSymbols, true);

        for (const Symbol* symbol : localSymbols)
            tryRecoverFunctionLocalSymbolMatch(bestMatch, codeGen, node.tokRef(), identifierName, symbol);

        return bestMatch;
    }

    Symbol* recoverIdentifierSymbol(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (!nodeRef.isValid())
            return nullptr;

        if (Symbol* symbol = codeGen.sema().viewStored(nodeRef, SemaNodeViewPartE::Symbol).sym())
            return symbol;

        const AstNodeRef resolvedRef = codeGen.resolvedNodeRef(nodeRef);
        if (resolvedRef.isValid() && resolvedRef != nodeRef)
        {
            if (Symbol* symbol = codeGen.sema().viewStored(resolvedRef, SemaNodeViewPartE::Symbol).sym())
                return symbol;

            if (const SymbolVariable* symVar = findFunctionVariableDeclSymbol(codeGen, resolvedRef, TokenRef::invalid()))
                return const_cast<SymbolVariable*>(symVar);
        }

        return recoverFunctionLocalIdentifierSymbol(codeGen, nodeRef);
    }

    SymbolVariable* implicitMeReceiver(CodeGen& codeGen)
    {
        const auto& params = codeGen.function().parameters();
        if (params.empty() || !params.front())
            return nullptr;

        SymbolVariable* receiver = params.front();
        if (receiver->idRef() != codeGen.sema().idMgr().predefined(IdentifierManager::PredefinedName::Me))
            return nullptr;

        return receiver;
    }

    bool tryResolveImplicitReceiverFieldPayload(CodeGen& codeGen, const SymbolVariable& symVar, CodeGenNodePayload& outPayload)
    {
        // Static impl members have their own global storage. Use the global path
        // rather than an address relative to the receiver instance.
        if (symVar.hasGlobalStorage())
            return false;

        const SymbolVariable* receiver = implicitMeReceiver(codeGen);
        if (!receiver)
            return false;

        const SymbolStruct* receiverStruct = CodeGenStructHelpers::resolveRuntimeStructType(codeGen, receiver->typeRef());
        if (!receiverStruct)
            receiverStruct = codeGen.function().ownerStruct();
        if (!receiverStruct)
            return false;

        const SymbolVariable* concreteField = CodeGenStructHelpers::tryResolveSameGenericFamilyFieldSymbol(*receiverStruct, symVar);
        const SymbolVariable& resolvedField = concreteField ? *concreteField : symVar;
        const SymbolStruct*   fieldOwner    = CodeGenStructHelpers::variableOwnerStruct(resolvedField);
        if (!fieldOwner || !fieldOwner->sameGenericFamily(*receiverStruct))
            return false;

        const CodeGenNodePayload receiverPayload = CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, codeGen.function(), *receiver);
        const TypeRef            receiverTypeRef = receiver->typeRef();
        if (receiverTypeRef.isInvalid())
            return false;

        const TypeInfo& receiverType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), receiverTypeRef);
        if (!receiverType.isPointerOrReference())
            return false;

        const MicroReg baseAddressReg = codeGen.valueReg(receiverPayload);

        outPayload.typeRef = resolvedField.typeRef();
        outPayload.reg     = codeGen.nextVirtualIntRegister();
        outPayload.setIsAddress();
        codeGen.builder().emitLoadAddressRegMem(outPayload.reg, baseAddressReg, resolvedField.offset(), MicroOpBits::B64);
        return true;
    }

    MicroOpBits identifierPayloadCopyBits(CodeGen& codeGen, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return MicroOpBits::B64;

        const TypeInfo& typeInfo = codeGen.typeMgr().get(typeRef);
        const TypeInfo& resolved = typeInfo.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (resolved.isSimd() && resolved.sizeOf(codeGen.ctx()) == 32)
            return MicroOpBits::B256;
        return CodeGenTypeHelpers::copyBits(typeInfo);
    }

    CodeGenNodePayload resolveIdentifierVariablePayload(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        const SymbolVariable& payloadSym = *canonicalFunctionVariableSymbol(codeGen, symVar);
        CodeGenNodePayload    implicitFieldPayload;
        if (tryResolveImplicitReceiverFieldPayload(codeGen, payloadSym, implicitFieldPayload))
            return implicitFieldPayload;

        if (payloadSym.isClosureCapture())
            return CodeGenFunctionHelpers::resolveClosureCapturePayload(codeGen, payloadSym);

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, payloadSym))
            return CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, payloadSym);

        if (payloadSym.hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            const SymbolFunction& symbolFunc = codeGen.function();
            return CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, symbolFunc, payloadSym);
        }

        const CodeGenNodePayload* symbolPayload = codeGen.variablePayload(payloadSym);
        if (symbolPayload)
            return *symbolPayload;

        if (payloadSym.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack))
            return codeGen.resolveLocalStackPayload(payloadSym);
        if (codeGen.localStackBaseReg().isValid() && payloadSym.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
            return codeGen.resolveLocalStackPayload(payloadSym);

        if (payloadSym.hasGlobalStorage())
        {
            return CodeGenMemoryHelpers::globalVariableAddressPayload(codeGen, payloadSym);
        }

        SWC_UNREACHABLE();
    }

    bool emitDefaultValueToLocalStack(CodeGen& codeGen, const SymbolVariable& symVar, const MicroReg dstReg, uint32_t localSize)
    {
        const ConstantRef defaultValueRef = symVar.defaultValueRef();
        if (defaultValueRef.isInvalid())
            return false;

        const ConstantValue& defaultValue = codeGen.cstMgr().get(defaultValueRef);

        std::span<const std::byte> rawBytes;
        if (defaultValue.isStruct())
        {
            SWC_ASSERT(defaultValue.getStruct().size() == localSize);
            rawBytes = defaultValue.getStruct();
        }
        else if (defaultValue.isArray())
        {
            SWC_ASSERT(defaultValue.getArray().size() == localSize);
            rawBytes = defaultValue.getArray();
        }
        else
            return false;

        if (CodeGenMemoryHelpers::emitZeroOrSparsePayloadBytes(codeGen, dstReg, rawBytes, true))
            return true;

        const ConstantRef safeDefaultValueRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, defaultValueRef, symVar.typeRef());
        if (safeDefaultValueRef.isInvalid())
            return false;

        std::span<const std::byte> payloadBytes;
        const ConstantValue&       safeDefaultValue = codeGen.cstMgr().get(safeDefaultValueRef);
        if (safeDefaultValue.isStruct())
            payloadBytes = safeDefaultValue.getStruct();
        else if (safeDefaultValue.isArray())
            payloadBytes = safeDefaultValue.getArray();
        else
            return false;

        MicroBuilder&  builder    = codeGen.builder();
        const MicroReg payloadReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrReloc(payloadReg, reinterpret_cast<uint64_t>(payloadBytes.data()), safeDefaultValueRef);
        CodeGenMemoryHelpers::emitMemCopy(codeGen, dstReg, payloadReg, localSize);
        return true;
    }

    // Mixin locals can share the caller's symbol map, so function-wide flow
    // facts do not describe each expansion's storage. Keep declared defaults
    // here; ordinary inline functions have per-call cloned symbols and can elide them.
    bool isInsideMixinExpansion(const CodeGen& codeGen)
    {
        for (uint32_t up = 0;; ++up)
        {
            const AstNodeRef nodeRef = up == 0 ? codeGen.curNodeRef() : codeGen.visit().parentNodeRef(up - 1);
            if (nodeRef.isInvalid())
                return false;

            const SemaInlinePayload* inlinePayload = codeGen.sema().inlinePayload(nodeRef);
            if (inlinePayload && inlinePayload->sourceFunction &&
                inlinePayload->sourceFunction->attributes().hasRtFlag(RtAttributeFlagsE::Mixin))
                return true;
        }
    }

    bool shouldSkipVariableDefaultInit(const CodeGen& codeGen, const SymbolVariable& symVar)
    {
        return symVar.hasExtraFlag(SymbolVariableFlagsE::DefaultInitElided) && !isInsideMixinExpansion(codeGen);
    }

    // Every field of a variable without a default is written before it is read. A 'late' field is
    // the exception: it may be tested before it is set, so its storage starts at null.
    Result emitVariableWithoutDefault(CodeGen& codeGen, const SymbolVariable& symVar, const MicroReg dstReg)
    {
        const TypeInfo& storageType = codeGen.typeMgr().get(symVar.typeRef()).unwrapAliasTypeOrSelf(codeGen.ctx());
        if (storageType.isStruct())
        {
            for (const SymbolVariable* field : storageType.payloadSymStruct().fields())
            {
                if (!field || !field->hasExtraFlag(SymbolVariableFlagsE::LateInit))
                    continue;

                const uint32_t fieldSize = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, codeGen.typeMgr().get(field->typeRef()));
                CodeGenMemoryHelpers::emitMemZero(codeGen, codeGen.offsetAddressReg(dstReg, field->offset(), false), fieldSize);
            }
        }

        return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, symVar.typeRef(), dstReg);
    }

    Result emitVariableDefaultValueToAddress(CodeGen& codeGen, const SymbolVariable& symVar, const MicroReg dstReg, uint32_t localSize)
    {
        if (SymbolStruct::typeRequiresExplicitInitialization(codeGen.sema(), symVar.typeRef()))
            return emitVariableWithoutDefault(codeGen, symVar, dstReg);

        const TypeInfo* storageType = &codeGen.typeMgr().get(symVar.typeRef());
        if (const TypeInfo* unwrappedType = storageType->unwrapAliasType(codeGen.ctx()))
            storageType = unwrappedType;

        if (storageType->isStruct())
        {
            SWC_RESULT(CodeGenFunctionHelpers::emitStructDefaultValue(codeGen, *storageType, dstReg));
            return Result::Continue;
        }

        if (emitDefaultValueToLocalStack(codeGen, symVar, dstReg, localSize))
            return Result::Continue;

        return CodeGenFunctionHelpers::emitTypeDefaultValue(codeGen, symVar.typeRef(), dstReg);
    }

    void codeGenIdentifierVariable(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        const CodeGenNodePayload symbolPayload = resolveIdentifierVariablePayload(codeGen, symVar);
        CodeGenNodePayload&      payload       = codeGen.setPayload(codeGen.curNodeRef(), symVar.typeRef());
        payload.reg                            = symbolPayload.reg;
        payload.storageKind                    = symbolPayload.storageKind;
    }

    void codeGenIdentifierFromSymbol(CodeGen& codeGen, const Symbol& symbol)
    {
        switch (symbol.kind())
        {
            case SymbolKind::Variable:
                codeGenIdentifierVariable(codeGen, symbol.cast<SymbolVariable>());
                return;

            case SymbolKind::Function:
                return;

            case SymbolKind::Namespace:
            case SymbolKind::Module:
                return;

            case SymbolKind::Alias:
            {
                const auto* aliased = symbol.cast<SymbolAlias>().aliasedSymbol();
                if (aliased)
                    codeGenIdentifierFromSymbol(codeGen, *aliased);
                return;
            }

            default:
                if (symbol.isType())
                    return;

                SWC_UNREACHABLE();
        }
    }

    // Gives a variable its own register, copied from the value or the address of its initializer.
    void bindVariableToPayload(CodeGen& codeGen, const SymbolVariable& symVar, const CodeGenNodePayload& initPayload)
    {
        CodeGenNodePayload symbolPayload;
        symbolPayload.typeRef     = symVar.typeRef();
        symbolPayload.storageKind = initPayload.storageKind;

        MicroBuilder& builder = codeGen.builder();
        if (initPayload.isAddress())
        {
            symbolPayload.reg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(symbolPayload.reg, initPayload.reg, MicroOpBits::B64);
        }
        else
        {
            const MicroOpBits copyBits = identifierPayloadCopyBits(codeGen, symVar.typeRef());
            symbolPayload.reg          = codeGen.nextVirtualRegisterForType(symVar.typeRef());
            builder.emitLoadRegReg(symbolPayload.reg, initPayload.reg, copyBits);
        }

        codeGen.setVariablePayload(symVar, symbolPayload);
    }

    void materializeSingleVarFromPayload(CodeGen& codeGen, const SymbolVariable& symVar, const CodeGenNodePayload& initPayload)
    {
        if (symVar.hasGlobalStorage())
            return;

        const uint32_t valueSize = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, codeGen.typeMgr().get(symVar.typeRef()));
        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
        {
            const CodeGenNodePayload symbolPayload = CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, symVar);
            CodeGenMemoryHelpers::storePayloadToAddress(codeGen, symbolPayload.reg, initPayload, valueSize);
            return;
        }

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && codeGen.localStackBaseReg().isValid())
        {
            const CodeGenNodePayload symbolPayload = codeGen.resolveLocalStackPayload(symVar);
            CodeGenMemoryHelpers::storePayloadToAddress(codeGen, symbolPayload.reg, initPayload, valueSize);
            return;
        }

        bindVariableToPayload(codeGen, symVar, initPayload);
    }

    // Caller return slots and stack locals receive a copy; register bindings
    // can instead alias the source address.
    bool variableHasOwnStorage(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        if (symVar.hasGlobalStorage())
            return false;

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
            return true;

        return symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && codeGen.localStackBaseReg().isValid();
    }

    void materializeAggregateSourceAddress(CodeGen& codeGen, MicroReg& outAddressReg, AstNodeRef storageNodeRef, const TypeInfo& sourceType, const CodeGenNodePayload& sourcePayload)
    {
        outAddressReg = MicroReg::invalid();
        if (sourcePayload.isAddress())
        {
            outAddressReg = sourcePayload.reg;
            return;
        }

        const uint64_t sourceSize = sourceType.sizeOf(codeGen.ctx());
        SWC_ASSERT(sourceSize && sourceSize < std::numeric_limits<uint32_t>::max());

        const CodeGenNodePayload* storagePayload = codeGen.safePayload(storageNodeRef);
        SWC_ASSERT(storagePayload && storagePayload->runtimeStorageSym != nullptr);

        outAddressReg = codeGen.runtimeStorageAddressReg(storageNodeRef);
        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, outAddressReg, sourcePayload, static_cast<uint32_t>(sourceSize));
    }

    bool initPayloadAliasesSymbolStorage(const CodeGen& codeGen, const SymbolVariable& symVar, AstNodeRef payloadNodeRef, const CodeGenNodePayload& initPayload)
    {
        if (!initPayload.isAddress() || initPayload.runtimeStorageSym != &symVar)
            return false;

        if (initPayload.runtimeStorageOverridden)
            return true;

        return payloadNodeRef.isValid() && codeGen.node(payloadNodeRef).is(AstNodeId::ErrorManagementExpr);
    }

    bool varInitNeedsPostCopy(CodeGen& codeGen, AstNodeRef initRef, const CodeGenNodePayload& initPayload)
    {
        const AstNodeRef resolvedInitRef = initRef.isValid() ? codeGen.resolvedNodeRef(initRef) : AstNodeRef::invalid();
        if (resolvedInitRef.isValid())
        {
            if (codeGen.sema().isLValue(resolvedInitRef))
                return true;

            // Address-backed selections can forward a named variable's storage,
            // so binding their result copies live storage rather than adopting it.
            const AstNode& resolvedInit = codeGen.node(resolvedInitRef);
            if (initPayload.isAddress() && (resolvedInit.is(AstNodeId::ConditionalExpr) || resolvedInit.is(AstNodeId::NullCoalescingExpr)))
                return true;
        }

        return initPayload.runtimeStorageSym != nullptr;
    }

    AstModifierFlags varInitModifierFlags(const CodeGen& codeGen, AstNodeRef initRef)
    {
        if (initRef.isInvalid())
            return AstModifierFlagsE::Zero;

        if (const auto* initExpr = codeGen.node(initRef).safeCast<AstInitializerExpr>())
            return initExpr->modifierFlags;

        return AstModifierFlagsE::Zero;
    }

    // A #move initializer can convert a move reference (such as a #fwd parameter)
    // to a value. Reset the caller's pointee rather than the conversion result.
    // Recover the reference expression, if any.
    AstNodeRef varInitMoveReferenceSource(CodeGen& codeGen, AstNodeRef initRef)
    {
        AstNodeRef exprRef = initRef;
        if (exprRef.isValid())
        {
            if (const auto* initExpr = codeGen.node(exprRef).safeCast<AstInitializerExpr>())
                exprRef = initExpr->nodeExprRef;
        }

        while (exprRef.isValid() && codeGen.node(exprRef).is(AstNodeId::ParenExpr))
            exprRef = codeGen.node(exprRef).cast<AstParenExpr>().nodeExprRef;

        if (exprRef.isInvalid())
            return AstNodeRef::invalid();

        const SemaNodeView view = codeGen.sema().viewStored(exprRef, SemaNodeViewPartE::Type);
        if (!view.type() || !view.type()->isMoveReference())
            return AstNodeRef::invalid();

        return exprRef;
    }

    MicroReg moveReferencePointeeReg(CodeGen& codeGen, AstNodeRef referenceRef)
    {
        const CodeGenNodePayload& payload = codeGen.payload(referenceRef);
        return codeGen.valueReg(payload);
    }

    Result emitVarInitPostCopy(CodeGen& codeGen, const SymbolVariable& symVar, AstNodeRef initRef, const CodeGenNodePayload& initPayload, const CodeGenNodePayload& symbolPayload)
    {
        if (!symbolPayload.isAddress())
            return Result::Continue;
        if (initPayloadAliasesSymbolStorage(codeGen, symVar, initRef, initPayload))
            return Result::Continue;
        if (initPayload.isAddress() && initPayload.reg == symbolPayload.reg)
            return Result::Continue;

        SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, symVar.typeRef(), symbolPayload.reg));

        if (initPayload.ownsValue)
        {
            if (codeGen.hasLifecycle(symVar.typeRef(), CodeGen::LifecycleKind::PostMove))
                SWC_RESULT(codeGen.emitLifecycle(symVar.typeRef(), CodeGen::LifecycleKind::PostMove, symbolPayload.reg));

            if (initPayload.runtimeStorageSym)
                codeGen.cancelTemporaryDrop(*initPayload.runtimeStorageSym);

            return Result::Continue;
        }

        // 'var a = #move b' runs 'opPostMove' and resets the moved-from source (so its
        // later drop is a no-op); a plain init from an lvalue runs 'opPostCopy'.
        const AstModifierFlags initModifiers = varInitModifierFlags(codeGen, initRef);
        const bool             isMove        = initModifiers.has(AstModifierFlagsE::Move) || initModifiers.has(AstModifierFlagsE::Relocate);
        const bool             isRelocate    = initModifiers.has(AstModifierFlagsE::Relocate);

        if (!isMove && !varInitNeedsPostCopy(codeGen, initRef, initPayload))
            return Result::Continue;

        // A literal built in an unnamed temporary can be adopted, just like
        // an owned call result.
        const bool                   adoptsLiteral = !isMove && CodeGenFunctionHelpers::isFreshAggregateLiteral(codeGen, initRef);
        const CodeGen::LifecycleKind postKind      = isMove || adoptsLiteral ? CodeGen::LifecycleKind::PostMove : CodeGen::LifecycleKind::PostCopy;
        if (codeGen.hasLifecycle(symVar.typeRef(), postKind))
            SWC_RESULT(codeGen.emitLifecycle(symVar.typeRef(), postKind, symbolPayload.reg));

        if (isMove && initPayload.isAddress())
        {
            const AstNodeRef resolvedInitRef = initRef.isValid() ? codeGen.resolvedNodeRef(initRef) : AstNodeRef::invalid();
            const AstNodeRef referenceRef    = varInitMoveReferenceSource(codeGen, initRef);
            if (referenceRef.isValid())
            {
                // The caller's object stays alive after this call, so it is reset whether or not
                // the reference is used again: its drop must find nothing left to release.
                const MicroReg pointeeReg = moveReferencePointeeReg(codeGen, referenceRef);
                if (!isRelocate && codeGen.hasLifecycle(symVar.typeRef(), CodeGen::LifecycleKind::Drop))
                    SWC_RESULT(CodeGenFunctionHelpers::emitMovedFromDefaultValue(codeGen, symVar.typeRef(), pointeeReg));
                else if (CodeGenSafety::hasLifecycleInvalidate(codeGen))
                    SWC_RESULT(CodeGenSafety::emitLifecycleInvalidate(codeGen, pointeeReg, symVar.typeRef(), referenceRef));

                return Result::Continue;
            }

            const bool sourceIsLValue = resolvedInitRef.isValid() && codeGen.sema().isLValue(codeGen.node(resolvedInitRef));
            if (sourceIsLValue)
            {
                // A '#move' source with a drop is reset. A relocated local that its scope still
                // drops is reset too: dropping its abandoned bits would release them twice.
                AstNodeRef            resolvedSourceRef = AstNodeRef::invalid();
                const SymbolVariable* sourceVar         = CodeGenMoveElision::directStructVariable(codeGen, initRef, &resolvedSourceRef);
                const bool            shouldResetSource = isRelocate ? sourceVar && codeGen.hasImplicitDrop(*sourceVar) : codeGen.hasLifecycle(symVar.typeRef(), CodeGen::LifecycleKind::Drop);
                if (shouldResetSource)
                {
                    // Drop elision: a provably dead source skips both its reset and its
                    // scope-exit drop; under lifecycle safety it is poisoned instead.
                    if (sourceVar && CodeGenMoveElision::canElideMoveSource(codeGen, *sourceVar, resolvedSourceRef))
                    {
                        codeGen.markImplicitDropElided(*sourceVar);
                        if (CodeGenSafety::hasLifecycleInvalidate(codeGen))
                            SWC_RESULT(CodeGenSafety::emitLifecycleInvalidate(codeGen, initPayload.reg, symVar.typeRef(), resolvedInitRef));
                    }
                    else
                        SWC_RESULT(CodeGenFunctionHelpers::emitMovedFromDefaultValue(codeGen, symVar.typeRef(), initPayload.reg));
                }
                else if (CodeGenSafety::hasLifecycleInvalidate(codeGen))
                    SWC_RESULT(CodeGenSafety::emitLifecycleInvalidate(codeGen, initPayload.reg, symVar.typeRef(), resolvedInitRef));
            }
        }

        return Result::Continue;
    }

    // Stores the initializer of 'symVar' at its address, or its default value without one, unless
    // the initializer already lives in the variable's storage.
    Result storeVarInitToAddress(CodeGen& codeGen, const SymbolVariable& symVar, AstNodeRef initRef, const CodeGenNodePayload& symbolPayload, uint32_t localSize)
    {
        if (initRef.isInvalid())
            return emitVariableDefaultValueToAddress(codeGen, symVar, symbolPayload.reg, localSize);

        const CodeGenNodePayload& initPayload = codeGen.payload(initRef);
        if (initPayloadAliasesSymbolStorage(codeGen, symVar, initRef, initPayload))
            return Result::Continue;

        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, symbolPayload.reg, initPayload, localSize);
        return emitVarInitPostCopy(codeGen, symVar, initRef, initPayload, symbolPayload);
    }

    Result materializeSingleVarFromInit(CodeGen& codeGen, const SymbolVariable& symVar, AstNodeRef initRef)
    {
        MicroBuilder& builder  = codeGen.builder();
        const bool    skipInit = shouldSkipVariableDefaultInit(codeGen, symVar);
        if (symVar.hasGlobalStorage())
            return Result::Continue;

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
        {
            if (skipInit)
                return emitVariableWithoutDefault(codeGen, symVar, CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, symVar).reg);

            const uint32_t localSize = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, codeGen.typeMgr().get(symVar.typeRef()));
            SWC_ASSERT(localSize > 0);

            const CodeGenNodePayload symbolPayload = CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, symVar);

            const auto* initNodePayload = initRef.isValid() ? codeGen.safeNodePayload<CodeGenNodePayload>(initRef) : nullptr;
            if (initNodePayload && initPayloadAliasesSymbolStorage(codeGen, symVar, initRef, *initNodePayload))
                return Result::Continue;

            SWC_RESULT(storeVarInitToAddress(codeGen, symVar, initRef, symbolPayload, localSize));

            return Result::Continue;
        }

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && codeGen.localStackBaseReg().isValid())
        {
            // Stack locals are committed to memory immediately, so later address-taking observes a stable
            // location, regardless of how the initializer was produced.
            const uint32_t localSize = symVar.codeGenLocalSize();
            SWC_ASSERT(localSize > 0);

            const CodeGenNodePayload symbolPayload   = codeGen.resolveLocalStackPayload(symVar);
            const auto*              initNodePayload = initRef.isValid() ? codeGen.safeNodePayload<CodeGenNodePayload>(initRef) : nullptr;
            if (initNodePayload && initPayloadAliasesSymbolStorage(codeGen, symVar, initRef, *initNodePayload))
                return Result::Continue;

            if (!skipInit)
            {
                SWC_RESULT(storeVarInitToAddress(codeGen, symVar, initRef, symbolPayload, localSize));
            }
            else
                SWC_RESULT(emitVariableWithoutDefault(codeGen, symVar, symbolPayload.reg));

            return Result::Continue;
        }

        if (skipInit)
            return Result::Continue;

        if (initRef.isInvalid())
        {
            CodeGenNodePayload symbolPayload;
            symbolPayload.typeRef = symVar.typeRef();
            symbolPayload.setIsValue();
            symbolPayload.reg = codeGen.nextVirtualRegisterForType(symVar.typeRef());
            builder.emitClearReg(symbolPayload.reg, identifierPayloadCopyBits(codeGen, symVar.typeRef()));
            codeGen.setVariablePayload(symVar, symbolPayload);
            return Result::Continue;
        }

        bindVariableToPayload(codeGen, symVar, codeGen.payload(initRef));
        return Result::Continue;
    }

    Result emitVarInitSpecOp(CodeGen& codeGen, const SymbolVariable& symVar, SymbolFunction& calledFn)
    {
        SWC_RESULT(materializeSingleVarFromInit(codeGen, symVar, AstNodeRef::invalid()));

        const AstNodeRef receiverRef = codeGen.sema().getResolvedCallArgument(codeGen.curNodeRef(), 0).argRef;
        SWC_ASSERT(receiverRef.isValid());

        const CodeGenNodePayload receiverPayload = resolveIdentifierVariablePayload(codeGen, symVar);
        CodeGenNodePayload&      receiverArg     = codeGen.setPayload(receiverRef, symVar.typeRef());
        receiverArg.reg                          = receiverPayload.reg;
        receiverArg.typeRef                      = receiverPayload.typeRef;
        receiverArg.storageKind                  = receiverPayload.storageKind;

        return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), &calledFn);
    }
}

Result AstStructDecl::codeGenPreNode(const CodeGen& codeGen)
{
    SWC_UNUSED(codeGen);
    return Result::SkipChildren;
}

Result AstUnionDecl::codeGenPreNode(const CodeGen& codeGen)
{
    SWC_UNUSED(codeGen);
    return Result::SkipChildren;
}

Result AstAnonymousStructDecl::codeGenPreNode(const CodeGen& codeGen)
{
    SWC_UNUSED(codeGen);
    return Result::SkipChildren;
}

Result AstAnonymousUnionDecl::codeGenPreNode(const CodeGen& codeGen)
{
    SWC_UNUSED(codeGen);
    return Result::SkipChildren;
}

Result AstIdentifier::codeGenPostNode(CodeGen& codeGen)
{
    const SemaNodeView view      = codeGen.curViewSymbol();
    const Symbol*      symbol    = view.sym();
    const AstNodeRef   parentRef = codeGen.visit().parentNodeRef();
    if (!view.sym())
    {
        if (parentRef.isValid() &&
            (codeGen.node(parentRef).is(AstNodeId::NamedType) ||
             codeGen.node(parentRef).is(AstNodeId::IntrinsicCallExpr) ||
             codeGen.node(parentRef).is(AstNodeId::AutoMemberAccessExpr) ||
             codeGen.node(parentRef).is(AstNodeId::CompilerTypeExpr) ||
             codeGen.node(parentRef).is(AstNodeId::StructInitializerList) ||
             codeGen.node(parentRef).is(AstNodeId::SuffixLiteral) ||
             codeGen.node(parentRef).is(AstNodeId::QuotedExpr) ||
             codeGen.node(parentRef).is(AstNodeId::GenericArgListExpr)))
            return Result::Continue;

        // A generic enum type used as the source of a foreach has no runtime
        // identifier symbol. The foreach emits its reflected members itself.
        if (parentRef.isValid() && codeGen.node(parentRef).is(AstNodeId::ForeachStmt) &&
            codeGen.node(parentRef).cast<AstForeachStmt>().nodeExprRef == codeGen.curNodeRef())
        {
            const SemaNodeView typeView = codeGen.viewType(codeGen.curNodeRef());
            if (typeView.type() && SemaHelpers::enumSymbolFromType(codeGen.sema(), *typeView.type()))
                return Result::Continue;
        }
    }

    // CodeGen::postNode already handles live constants. Only a stored constant
    // from a named const or substituted conversion can remain here. An operator
    // conversion has no constant form: its resolved view describes the cast,
    // so the named const's stored value is the one to materialize.
    const bool isConstantBinding = codeGen.curNode().cast<AstIdentifier>().hasFlag(AstIdentifierFlagsE::ConstantBinding);
    if (isConstantBinding || codeGen.resolvedNodeRef(codeGen.curNodeRef()) != codeGen.curNodeRef())
    {
        const SemaNodeView constView = codeGen.sema().viewStored(codeGen.curNodeRef(), SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        if (constView.hasConstant())
        {
            CodeGenNodePayload constantPayload;
            SWC_INTERNAL_CHECK(CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, constantPayload, constView.typeRef(), constView.cstRef()));
            codeGen.setNodePayload<CodeGenNodePayload>(codeGen.curNodeRef(), constantPayload);
            return Result::Continue;
        }
    }

    if (!view.sym())
    {
        symbol = recoverIdentifierSymbol(codeGen, codeGen.curNodeRef());
        SWC_ASSERT(symbol);
        if (!symbol)
            return Result::Error;
    }

    codeGenIdentifierFromSymbol(codeGen, *symbol);

    // 'late' global read guard: emit the null-read check when sema requested it (a value
    // read that was not cleared by an assignment target, address-of or null comparison). The
    // global's payload is its storage address; the check panics if the value is null.
    if (symbol->isVariable() && symbol->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::LateInit))
    {
        const CodeGenNodePayload* payload = codeGen.safePayload(codeGen.curNodeRef());
        if (payload && payload->isAddress())
            SWC_RESULT(CodeGenSafety::emitLateReadCheck(codeGen, codeGen.curNode(), payload->reg, symbol->cast<SymbolVariable>().typeRef()));
    }

    return Result::Continue;
}

Result AstSingleVarDecl::codeGenPostNode(CodeGen& codeGen) const
{
    const SemaNodeView    view         = codeGen.curViewSymbol();
    const SymbolVariable* recoveredSym = !view.sym() ? findFunctionVariableDeclSymbol(codeGen, codeGen.curNodeRef(), tokNameRef) : nullptr;
    SWC_ASSERT(view.sym() || recoveredSym);
    const SymbolVariable& symVar = view.sym() ? view.sym()->cast<SymbolVariable>() : *recoveredSym;

    if (hasFlag(AstVarDeclFlagsE::Parameter))
    {
        const SymbolFunction& symbolFunc = codeGen.function();
        CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, symbolFunc, symVar);
    }
    else
    {
        const auto* initPayload = codeGen.sema().semaPayload<VarInitSpecOpPayload>(codeGen.curNodeRef());
        if (initPayload && initPayload->calledFn != nullptr)
        {
            SWC_RESULT(emitVarInitSpecOp(codeGen, symVar, *initPayload->calledFn));
        }
        else
        {
            SWC_RESULT(materializeSingleVarFromInit(codeGen, symVar, nodeInitRef));
        }

        codeGen.registerImplicitDrop(symVar);
    }

    return Result::Continue;
}

Result AstMultiVarDecl::codeGenPostNode(CodeGen& codeGen) const
{
    // Constants are fully resolved during sema and need no runtime codegen.
    if (hasFlag(AstVarDeclFlagsE::Const))
        return Result::Continue;

    const SemaNodeView       view = codeGen.curViewSymbol();
    SmallVector<TokenRef>    tokNames;
    SmallVector<Symbol*>     recoveredSymbols;
    std::span<Symbol* const> symbols = view.symList();
    if (symbols.empty())
    {
        codeGen.ast().appendTokens(tokNames, spanNamesRef);
        recoverFunctionVariableDeclSymbols(codeGen, codeGen.curNodeRef(), tokNames.span(), recoveredSymbols);
        symbols = recoveredSymbols.span();
    }

    SWC_ASSERT(!symbols.empty());

    if (hasFlag(AstVarDeclFlagsE::Parameter))
    {
        const SymbolFunction& symbolFunc = codeGen.function();
        for (Symbol* sym : symbols)
        {
            const SymbolVariable& symVar = sym->cast<SymbolVariable>();
            CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, symbolFunc, symVar);
        }
    }
    else
    {
        for (Symbol* sym : symbols)
        {
            const SymbolVariable& symVar = sym->cast<SymbolVariable>();
            SWC_RESULT(materializeSingleVarFromInit(codeGen, symVar, nodeInitRef));
            codeGen.registerImplicitDrop(symVar);
        }
    }

    return Result::Continue;
}

Result AstVarDeclDestructuring::codeGenPostNode(CodeGen& codeGen) const
{
    if (hasFlag(AstVarDeclFlagsE::Const))
        return Result::Continue;
    const SemaNodeView                           initView = codeGen.viewTypeConstant(nodeInitRef);
    const TypeInfo&                              initType = *initView.type();
    SmallVector<SemaHelpers::DestructuringField> fields;
    SWC_RESULT(SemaHelpers::resolveDestructuringPattern(codeGen.sema(), fields, nodePatternRef, initView.typeRef(), initView.cstRef()));

    SmallVector<TokenRef> names;
    codeGen.ast().appendTokens(names, spanNamesRef);
    SmallVector<Symbol*>     recoveredSymbols;
    std::span<Symbol* const> symbols = codeGen.curViewSymbol().symList();
    if (symbols.empty())
    {
        recoverFunctionVariableDeclSymbols(codeGen, codeGen.curNodeRef(), names.span(), recoveredSymbols);
        symbols = recoveredSymbols.span();
    }

    const CodeGenNodePayload* valuePayload   = codeGen.safePayload(nodeInitRef);
    const SymbolVariable*     sourceStorage  = valuePayload && valuePayload->runtimeStorageSym ? valuePayload->runtimeStorageSym : codeGen.runtimeStorageSymbol(nodeInitRef);
    const bool                movesTemporary = sourceStorage && codeGen.hasTemporaryDrop(*sourceStorage);
    const AstModifierFlags    modifiers      = varInitModifierFlags(codeGen, nodeInitRef);
    const bool                movesSource    = modifiers.hasAny({AstModifierFlagsE::Move, AstModifierFlagsE::Relocate});
    if (fields.empty() || (symbols.empty() && !movesTemporary && !movesSource))
        return Result::Continue;
    const bool                   copiesSource = !movesSource && CodeGenStructHelpers::destructuringSourceIsLValue(codeGen, nodeInitRef);
    const CodeGen::LifecycleKind postKind     = copiesSource ? CodeGen::LifecycleKind::PostCopy : CodeGen::LifecycleKind::PostMove;
    MicroReg                     source       = MicroReg::invalid();
    if (!initView.hasConstant() || movesTemporary || movesSource)
        materializeAggregateSourceAddress(codeGen, source, codeGen.curNodeRef(), initType, codeGen.payload(nodeInitRef));

    size_t symbolIndex = 0;
    for (const auto& field : fields)
    {
        if (field.ignored)
            continue;
        SWC_ASSERT(symbolIndex < symbols.size());
        const SymbolVariable& symbol = symbols[symbolIndex++]->cast<SymbolVariable>();
        if (symbol.hasGlobalStorage())
            continue;
        CodeGenNodePayload fieldPayload;
        if (field.constantRef.isValid())
            SWC_INTERNAL_CHECK(CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, fieldPayload, symbol.typeRef(), field.constantRef));
        else
        {
            fieldPayload.typeRef = field.typeRef;
            fieldPayload.setIsAddress();
            fieldPayload.reg = codeGen.offsetAddressReg(source, static_cast<uint32_t>(field.offset));
        }
        materializeSingleVarFromPayload(codeGen, symbol, fieldPayload);
        if (variableHasOwnStorage(codeGen, symbol) && codeGen.hasLifecycle(symbol.typeRef(), postKind))
        {
            const CodeGenNodePayload destination = resolveIdentifierVariablePayload(codeGen, symbol);
            SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, symbol.typeRef(), destination.reg));
            SWC_RESULT(codeGen.emitLifecycle(symbol.typeRef(), postKind, destination.reg));
        }
        codeGen.registerImplicitDrop(symbol);
    }
    if (movesTemporary || movesSource)
    {
        SWC_RESULT(CodeGenStructHelpers::emitDropDestructuringRemainder(codeGen, source, fields.span()));
        if (movesTemporary)
            codeGen.cancelTemporaryDrop(*sourceStorage);
    }
    if (movesSource && !movesTemporary && codeGen.hasLifecycle(initView.typeRef(), CodeGen::LifecycleKind::Drop))
    {
        const AstNodeRef reference = varInitMoveReferenceSource(codeGen, nodeInitRef);
        const MicroReg   original  = reference.isValid() ? moveReferencePointeeReg(codeGen, reference) : source;
        if (!modifiers.has(AstModifierFlagsE::Relocate))
            SWC_RESULT(CodeGenFunctionHelpers::emitMovedFromDefaultValue(codeGen, initView.typeRef(), original));
        else if (CodeGenSafety::hasLifecycleInvalidate(codeGen))
            SWC_RESULT(CodeGenSafety::emitLifecycleInvalidate(codeGen, original, initView.typeRef(), nodeInitRef));
    }
    return Result::Continue;
}

SWC_END_NAMESPACE();
