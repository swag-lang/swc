#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/ABI/ABICall.SystemV.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/RuntimeContext.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenGlobalVariablePayload.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMoveElision.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    SymbolFunction* recoverFunctionExprSymbolFromDependencies(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (!nodeRef.isValid())
            return nullptr;

        const AstNode& node = codeGen.node(nodeRef);

        SmallVector<SymbolFunction*> deps;
        codeGen.function().appendCallDependencies(deps);
        for (SymbolFunction* dep : deps)
        {
            SWC_ASSERT(dep != nullptr);
            if (dep->declNodeRef() == nodeRef && dep->declNodePayloadContext() == &codeGen.sema().currentNodePayloadContext())
                return dep;
        }

        SymbolFunction* sourceLocationMatch = nullptr;
        for (SymbolFunction* dep : deps)
        {
            SWC_ASSERT(dep != nullptr);
            if (dep->declNodeRef().isInvalid())
                continue;

            // A nested function can be lowered before its symbol view is rebound.
            // Recover by source location only when unique; inline clones share tokens.
            if (dep->srcViewRef() != node.srcViewRef())
                continue;
            if (dep->tokRef() != node.tokRef())
                continue;
            if (sourceLocationMatch)
                return nullptr;

            sourceLocationMatch = dep;
        }

        return sourceLocationMatch;
    }

    AstNodeRef resolvedCallableDeclRef(CodeGen& codeGen, AstNodeRef nodeRef, AstNodeId nodeId)
    {
        const AstNodeRef resolvedRef = codeGen.resolvedNodeRef(nodeRef);
        if (resolvedRef.isValid() && codeGen.node(resolvedRef).is(nodeId))
            return resolvedRef;

        return nodeRef;
    }

    AstNodeRef resolvedFunctionLikeDeclRef(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& node = codeGen.node(nodeRef);
        if (node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
            return resolvedCallableDeclRef(codeGen, nodeRef, node.id());

        const AstNodeRef resolvedRef = codeGen.resolvedNodeRef(nodeRef);
        return resolvedRef.isValid() ? resolvedRef : nodeRef;
    }

    SymbolFunction& functionExprSymbol(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (Symbol* sym = codeGen.sema().viewStored(nodeRef, SemaNodeViewPartE::Symbol).sym())
            return sym->cast<SymbolFunction>();

        if (Symbol* sym = codeGen.viewSymbol(nodeRef).sym())
            return sym->cast<SymbolFunction>();

        if (auto* dep = recoverFunctionExprSymbolFromDependencies(codeGen, nodeRef))
            return *dep;

        const SemaNodeView view = codeGen.viewType(nodeRef);
        SWC_ASSERT(view.type());
        const TypeInfo& typeInfo = *view.type();
        SWC_ASSERT(typeInfo.isFunction());
        return typeInfo.payloadSymFunction();
    }

    enum class FallibleHandlerKind : uint8_t
    {
        None,
        Catch,
        Expect,
        Assume,
    };

    struct FallibleTarget
    {
        enum class Kind : uint8_t
        {
            Handler,
            FunctionReturn,
        };

        Kind          kind            = Kind::FunctionReturn;
        AstNodeRef    scopeRef        = AstNodeRef::invalid();
        MicroLabelRef failLabel       = MicroLabelRef::invalid();
        bool          uncheckedAssume = false;
    };

    bool isFallibleWrapperOwnerNode(AstNodeId nodeId)
    {
        return nodeId == AstNodeId::ErrorManagementExpr || nodeId == AstNodeId::ErrorManagementStmt;
    }

    bool isFallibleWrapperBreadcrumbNode(AstNodeId nodeId)
    {
        return isFallibleWrapperOwnerNode(nodeId) || nodeId == AstNodeId::CallExpr;
    }

    CodeGenNodePayload* fallibleWrapperOwnerPayload(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (!nodeRef.isValid())
            return nullptr;

        // A contextual conversion substitutes the wrapper's result, but the raw catch or
        // expect still owns the handler while its operand is being evaluated.
        const AstNodeRef resolvedNodeRef = isFallibleWrapperOwnerNode(codeGen.node(nodeRef).id()) ? nodeRef : codeGen.resolvedNodeRef(nodeRef);
        if (!resolvedNodeRef.isValid())
            return nullptr;

        if (!isFallibleWrapperOwnerNode(codeGen.node(resolvedNodeRef).id()))
            return nullptr;

        CodeGenNodePayload* payload = codeGen.safePayload(resolvedNodeRef);
        if (!payload || !payload->hasFallibleWrapper())
            return nullptr;

        return payload;
    }

    CodeGenNodePayload* fallibleWrapperBreadcrumbPayload(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (!nodeRef.isValid())
            return nullptr;

        const AstNodeRef resolvedNodeRef = isFallibleWrapperBreadcrumbNode(codeGen.node(nodeRef).id()) ? nodeRef : codeGen.resolvedNodeRef(nodeRef);
        if (!resolvedNodeRef.isValid())
            return nullptr;

        if (!isFallibleWrapperBreadcrumbNode(codeGen.node(resolvedNodeRef).id()))
            return nullptr;

        CodeGenNodePayload* payload = codeGen.safePayload(nodeRef);
        if (!payload || !payload->hasFallibleWrapper())
            return nullptr;

        return payload;
    }

    void clearFallibleWrapperPayload(CodeGenNodePayload& payload)
    {
        payload.clearFallibleWrapper();
    }

    CodeGenNodePayload* fallibleFunctionPayload(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        return codeGen.safePayload(nodeRef);
    }

    CodeGenNodePayload& ensureFallibleFunctionPayload(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        return codeGen.ensureNodePayload<CodeGenNodePayload>(nodeRef);
    }

    SymbolFunction* runtimeFunctionByKind(CodeGen& codeGen, IdentifierManager::RuntimeFunctionKind kind)
    {
        return codeGen.compiler().runtimeFunctionSymbol(kind);
    }

    FallibleHandlerKind fallibleHandlerKind(TokenId tokenId)
    {
        switch (tokenId)
        {
            case TokenId::KwdCatch:
                return FallibleHandlerKind::Catch;

            case TokenId::KwdExpect:
                return FallibleHandlerKind::Expect;

            case TokenId::KwdAssume:
                return FallibleHandlerKind::Assume;

            default:
                return FallibleHandlerKind::None;
        }
    }

    bool isHandledFallibleContext(TokenId tokenId)
    {
        return fallibleHandlerKind(tokenId) != FallibleHandlerKind::None;
    }

    bool tryResolveFallibleHandlerTarget(CodeGen& codeGen, AstNodeRef candidateRef, FallibleTarget& outTarget)
    {
        const CodeGenNodePayload* breadcrumbPayload = fallibleWrapperBreadcrumbPayload(codeGen, candidateRef);
        if (!breadcrumbPayload || !isHandledFallibleContext(breadcrumbPayload->fallibleWrapperTokenId))
            return false;

        AstNodeRef ownerRef = breadcrumbPayload->fallibleWrapperOwnerRef;
        if (!ownerRef.isValid())
            ownerRef = codeGen.resolvedNodeRef(candidateRef);

        const CodeGenNodePayload* ownerPayload = fallibleWrapperOwnerPayload(codeGen, ownerRef);
        if (!ownerPayload || !ownerPayload->fallibleFailLabel.isValid())
            return false;

        outTarget = {
            .kind            = FallibleTarget::Kind::Handler,
            .scopeRef        = codeGen.resolvedNodeRef(ownerRef),
            .failLabel       = ownerPayload->fallibleFailLabel,
            .uncheckedAssume = ownerPayload->fallibleWrapperTokenId == TokenId::KwdAssume && !ownerPayload->hasRuntimeSafety(Runtime::SafetyWhat::Assume),
        };
        return true;
    }

    MicroOpBits scalarStoreBitsForType(CodeGen& codeGen, const TypeInfo& typeInfo)
    {
        const TypeInfo& scalarType = typeInfo.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        return CodeGenTypeHelpers::scalarStoreBits(scalarType, codeGen.ctx());
    }

    bool isReferenceValueType(CodeGen& codeGen, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return false;

        const TypeInfo& typeInfo = codeGen.typeMgr().get(typeRef);
        if (!typeInfo.isAlias())
            return typeInfo.isReference();

        const TypeInfo* unwrappedType = typeInfo.unwrapAliasType(codeGen.ctx());
        return unwrappedType ? unwrappedType->isReference() : typeInfo.isReference();
    }

    MicroReg materializeReferenceValueReg(CodeGen& codeGen, const CodeGenNodePayload& payload, TypeRef sourceTypeRef)
    {
        if (payload.isValue())
            return payload.reg;

        const MicroReg resultReg = codeGen.nextVirtualIntRegister();
        if (isReferenceValueType(codeGen, sourceTypeRef))
        {
            const ScopedDebugSource source(codeGen.builder(), payload);
            codeGen.builder().emitLoadRegMem(resultReg, payload.reg, 0, MicroOpBits::B64);
        }
        else
            codeGen.builder().emitLoadRegReg(resultReg, payload.reg, MicroOpBits::B64);

        return resultReg;
    }

    bool usesAddressBackedFallibleExprResult(CodeGen& codeGen, TypeRef typeRef)
    {
        if (!typeRef.isValid() || typeRef == codeGen.typeMgr().typeVoid())
            return false;

        const TypeInfo& typeInfo = codeGen.typeMgr().get(typeRef);
        const uint64_t  sizeOf   = typeInfo.sizeOf(codeGen.ctx());
        if (sizeOf > sizeof(uint64_t))
            return true;

        return scalarStoreBitsForType(codeGen, typeInfo) == MicroOpBits::Zero;
    }

    bool hasNotNullRuntimeSafety(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        const AstNodeRef resolvedNodeRef = codeGen.resolvedNodeRef(nodeRef);
        if (!resolvedNodeRef.isValid())
            return false;

        const auto* payload = codeGen.loweringPayload(resolvedNodeRef);
        return payload && payload->notNullUnwrap && payload->hasRuntimeSafety(Runtime::SafetyWhat::Expect);
    }

    AstNodeRef resolveCodeGenErrorNodeRef(CodeGen& codeGen, AstNodeRef preferredNodeRef)
    {
        if (preferredNodeRef.isValid())
        {
            preferredNodeRef = codeGen.resolvedNodeRef(preferredNodeRef);
            if (preferredNodeRef.isValid())
                return preferredNodeRef;
        }

        const AstNodeRef currentNodeRef = codeGen.resolvedNodeRef(codeGen.curNodeRef());
        if (currentNodeRef.isValid())
            return currentNodeRef;

        const AstNodeRef functionDeclRef = codeGen.resolvedNodeRef(codeGen.function().declNodeRef());
        SWC_ASSERT(functionDeclRef.isValid());
        return functionDeclRef;
    }

    Result raiseInternalCodeGenError(CodeGen& codeGen, std::string_view because, AstNodeRef nodeRef = AstNodeRef::invalid(), SemaError::ReportLocation location = SemaError::ReportLocation::Token)
    {
        SWC_ASSERT(!because.empty());

        const AstNodeRef errorNodeRef = resolveCodeGenErrorNodeRef(codeGen, nodeRef);
        SWC_ASSERT(errorNodeRef.isValid());

        return CodeGenFunctionHelpers::raiseInternalFailure(codeGen, errorNodeRef, location, because);
    }

    Result emitRuntimeHelperCallWithNoArgs(CodeGen& codeGen, IdentifierManager::RuntimeFunctionKind kind, std::string_view missingHelperName, AstNodeRef nodeRef)
    {
        const SymbolFunction* runtimeFn = runtimeFunctionByKind(codeGen, kind);
        SWC_ASSERT(runtimeFn != nullptr);
        if (!runtimeFn)
            return raiseInternalCodeGenError(codeGen, missingHelperName, nodeRef);

        return CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *runtimeFn, std::span<const MicroReg>{});
    }

    Result emitFailedExpectRuntimeCall(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        SymbolFunction* runtimeFailedExpect = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::FailedExpect);
        SWC_ASSERT(runtimeFailedExpect != nullptr);
        if (!runtimeFailedExpect)
            return raiseInternalCodeGenError(codeGen, "missing runtime helper '__failedExpect'", nodeRef);

        ConstantRef sourceLocCstRef = ConstantRef::invalid();
        SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), sourceLocCstRef, codeGen.node(nodeRef)));

        CodeGenNodePayload sourceLocPayload;
        const TypeRef      sourceLocTypeRef = runtimeFailedExpect->parameters().front()->typeRef();
        if (!CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, sourceLocPayload, sourceLocTypeRef, sourceLocCstRef))
            return raiseInternalCodeGenError(codeGen, "cannot materialize the failed-expect source location payload", nodeRef);

        const std::array args = {sourceLocPayload.reg};
        return CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *runtimeFailedExpect, args);
    }

    Result emitNotNullRuntimeSafety(CodeGen& codeGen, AstNodeRef ownerRef, AstNodeRef exprRef)
    {
        if (!hasNotNullRuntimeSafety(codeGen, ownerRef))
            return Result::Continue;

        const AstNodeRef resolvedExprRef = codeGen.resolvedNodeRef(exprRef);
        if (!resolvedExprRef.isValid())
            return raiseInternalCodeGenError(codeGen, "cannot resolve the presence assertion operand", ownerRef);

        const SemaNodeView exprView    = codeGen.viewType(resolvedExprRef);
        TypeRef            exprTypeRef = exprView.typeRef();
        if (!exprTypeRef.isValid())
            return raiseInternalCodeGenError(codeGen, "missing the presence assertion operand type", ownerRef);

        const TypeInfo& originalType      = *exprView.type();
        const TypeInfo* unwrappedExprType = originalType.unwrapAliasEnumType(codeGen.ctx());
        if (unwrappedExprType)
            exprTypeRef = unwrappedExprType->typeRef();

        const TypeInfo&           exprType     = unwrappedExprType ? *unwrappedExprType : originalType;
        const MicroOpBits         presenceBits = CodeGenTypeHelpers::compareBits(exprType, codeGen.ctx());
        const CodeGenNodePayload& exprPayload  = codeGen.payload(resolvedExprRef);
        const MicroReg            presenceReg  = CodeGenCompareHelpers::materializeConditionOperand(codeGen, exprPayload, exprTypeRef, exprType, presenceBits);

        MicroBuilder&       builder      = codeGen.builder();
        const MicroLabelRef presentLabel = builder.createLabel();
        builder.emitCmpRegImm(presenceReg, ApInt(0, 64), presenceBits);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, presentLabel);
        SWC_RESULT(CodeGenSafety::emitNotNullCheck(codeGen, codeGen.node(ownerRef)));
        builder.placeLabel(presentLabel);
        return Result::Continue;
    }

    Result emitPayloadToAddress(CodeGen& codeGen, MicroReg dstAddressReg, const CodeGenNodePayload& srcPayload, TypeRef typeRef);

    void assignFallibleExprResult(CodeGen& codeGen, const CodeGenNodePayload& dstPayload, const CodeGenNodePayload& srcPayload, TypeRef typeRef)
    {
        MicroBuilder& builder = codeGen.builder();
        if (dstPayload.isAddress())
        {
            const Result storeResult = emitPayloadToAddress(codeGen, dstPayload.reg, srcPayload, typeRef);
            SWC_INTERNAL_CHECK(storeResult == Result::Continue);
            return;
        }

        const TypeInfo& typeInfo  = codeGen.typeMgr().get(typeRef);
        MicroOpBits     storeBits = scalarStoreBitsForType(codeGen, typeInfo);
        if (storeBits == MicroOpBits::Zero)
            storeBits = CodeGenTypeHelpers::bitsFromStorageSize(typeInfo.sizeOf(codeGen.ctx()));
        SWC_ASSERT(storeBits != MicroOpBits::Zero);

        if (srcPayload.isAddress())
        {
            const ScopedDebugSource source(builder, srcPayload);
            builder.emitLoadRegMem(dstPayload.reg, srcPayload.reg, 0, storeBits);
        }
        else
            builder.emitLoadRegReg(dstPayload.reg, srcPayload.reg, storeBits);
    }

    Result emitPayloadToAddress(CodeGen& codeGen, MicroReg dstAddressReg, const CodeGenNodePayload& srcPayload, TypeRef typeRef)
    {
        const TypeInfo& typeInfo = codeGen.typeMgr().get(typeRef);
        const uint32_t  sizeOf   = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, typeInfo);
        if (typeInfo.isReference())
        {
            const MicroReg referenceReg = materializeReferenceValueReg(codeGen, srcPayload, srcPayload.typeRef);
            codeGen.builder().emitLoadMemReg(dstAddressReg, 0, referenceReg, MicroOpBits::B64);
            return Result::Continue;
        }

        if (srcPayload.isAddress())
        {
            CodeGenMemoryHelpers::storePayloadToAddress(codeGen, dstAddressReg, srcPayload, sizeOf);
            return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, typeRef, dstAddressReg);
        }

        const MicroOpBits storeBits = scalarStoreBitsForType(codeGen, typeInfo);
        if (storeBits != MicroOpBits::Zero)
        {
            codeGen.builder().emitLoadMemReg(dstAddressReg, 0, srcPayload.reg, storeBits);
            return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, typeRef, dstAddressReg);
        }

        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, dstAddressReg, srcPayload, sizeOf);
        return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, typeRef, dstAddressReg);
    }

    // Owned call temporaries and fresh aggregate literals transfer with opPostMove;
    // nothing drops the abandoned temporary. Caller-owned retval storage is excluded.
    bool returnSourceIsOwnedTemporary(CodeGen& codeGen, AstNodeRef exprRef, const CodeGenNodePayload& exprPayload)
    {
        if (exprPayload.ownsValue)
            return true;
        if (exprRef.isInvalid())
            return false;
        // A narrow value can reach the return in a register. Only a hook makes its owner matter.
        if (!exprPayload.isAddress() && !SemaHelpers::typeHasLifecycle(codeGen.ctx(), codeGen.viewType(exprRef).typeRef()))
            return false;
        if (exprPayload.runtimeStorageOverridden && exprPayload.runtimeStorageSym == nullptr)
            return false;
        if (exprPayload.runtimeStorageSym && CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *exprPayload.runtimeStorageSym))
            return false;

        return CodeGenFunctionHelpers::isFreshAggregateLiteral(codeGen, exprRef) || CodeGenFunctionHelpers::isOwnedCallResult(codeGen, exprRef);
    }

    // Folded literals come from constant data and had no previous owner. Their
    // fields cannot point into a new return slot, so entering it needs no lifecycle
    // hook, just as when the whole call folds.
    bool returnSourceIsConstantLiteral(CodeGen& codeGen, AstNodeRef exprRef, const CodeGenNodePayload& exprPayload)
    {
        return exprPayload.runtimeStorageSym == nullptr && codeGen.viewConstant(exprRef).hasConstant() && CodeGenFunctionHelpers::isFreshAggregateLiteral(codeGen, exprRef);
    }

    // The result slot owns what the fallback puts there, as it owns what the call returns.
    Result assignFallbackResult(CodeGen& codeGen, const CodeGenNodePayload& dstPayload, AstNodeRef fallbackRef, TypeRef typeRef)
    {
        const CodeGenNodePayload& fallback = codeGen.payload(fallbackRef);
        assignFallibleExprResult(codeGen, dstPayload, fallback, typeRef);
        if (!dstPayload.isAddress() || returnSourceIsConstantLiteral(codeGen, fallbackRef, fallback))
            return Result::Continue;

        const bool borrows  = !fallback.ownsValue && SemaHelpers::expressionBorrowsStorage(codeGen.sema(), fallbackRef);
        const auto postKind = borrows ? CodeGen::LifecycleKind::PostCopy : CodeGen::LifecycleKind::PostMove;
        if (codeGen.hasLifecycle(typeRef, postKind))
            SWC_RESULT(codeGen.emitLifecycle(typeRef, postKind, dstPayload.reg));
        if (!borrows && fallback.runtimeStorageSym && codeGen.hasTemporaryDrop(*fallback.runtimeStorageSym))
            codeGen.cancelTemporaryDrop(*fallback.runtimeStorageSym);

        return Result::Continue;
    }

    const AstUnaryExpr* returnedMoveExpr(CodeGen& codeGen, AstNodeRef exprRef)
    {
        while (const auto* paren = codeGen.node(exprRef).safeCast<AstParenExpr>())
            exprRef = paren->nodeExprRef;

        const auto* unary = codeGen.node(exprRef).safeCast<AstUnaryExpr>();
        if (unary && isMoveTransferToken(codeGen.token(unary->codeRef()).id))
            return unary;

        return nullptr;
    }

    // Returning an eligible local transfers ownership and suppresses its deferred
    // drop. Look through #move, which requests the same transfer as a bare local.
    const SymbolVariable* returnMoveOutSource(CodeGen& codeGen, AstNodeRef exprRef)
    {
        AstNodeRef sourceRef = exprRef;
        if (const auto* unary = returnedMoveExpr(codeGen, exprRef))
            sourceRef = unary->nodeExprRef;

        const SymbolVariable* symVar = CodeGenMoveElision::directStructVariable(codeGen, sourceRef);
        if (!symVar || !CodeGenMoveElision::canMoveOutAtReturn(codeGen, *symVar))
            return nullptr;

        return symVar;
    }

    // The place a return gives away while it outlives the return, so it is reset once its value
    // is in the return storage: what 'return #move place' names (a field, a global, a pointee),
    // and a local a defer still observes, which therefore cannot move out with its drop elided
    // (see 'returnMoveOutSource'). Such a local is copied when its type allows it; otherwise,
    // or when '#move' asks for it, it moves and the defer sees it moved from.
    AstNodeRef returnMovedPlace(CodeGen& codeGen, AstNodeRef exprRef)
    {
        AstNodeRef  placeRef     = exprRef;
        const auto* unary        = returnedMoveExpr(codeGen, exprRef);
        const bool  explicitMove = unary != nullptr;
        if (explicitMove)
            placeRef = unary->nodeExprRef;

        // An inline expansion substitutes a '#move' parameter with its '#move' argument: the
        // place is the caller's object under that argument.
        while (explicitMove)
        {
            const auto* inner = returnedMoveExpr(codeGen, placeRef);
            if (!inner)
                break;
            placeRef = inner->nodeExprRef;
        }

        const SymbolVariable* symVar = CodeGenMoveElision::directStructVariable(codeGen, placeRef);
        if (symVar && (symVar->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) || symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter) || symVar->hasExtraFlag(SymbolVariableFlagsE::RetVal)))
        {
            if (symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter) || symVar->hasExtraFlag(SymbolVariableFlagsE::RetVal) || CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *symVar))
                return AstNodeRef::invalid();
            if (!explicitMove && TypeGen::lifecycleFlagsOfTypeRef(codeGen.ctx(), symVar->typeRef()).canCopy)
                return AstNodeRef::invalid();
            return placeRef;
        }

        if (!explicitMove || !codeGen.sema().isLValue(codeGen.node(placeRef)))
            return AstNodeRef::invalid();

        return placeRef;
    }

    // Once the value of a moved place is in the return storage, the place is reset, so its own
    // drop later finds nothing to release: exactly what 'var x = #move place' does.
    Result resetMovedReturnPlace(CodeGen& codeGen, TypeRef typeRef, AstNodeRef exprRef, AstNodeRef placeRef)
    {
        if (!codeGen.hasLifecycle(typeRef, CodeGen::LifecycleKind::Drop))
            return Result::Continue;

        // A defer or capture can keep a local observable until after the transfer.
        // If lowering must leave a live source, it needs a complete moved-from value.
        if (SymbolStruct::typeRequiresExplicitInitialization(codeGen.sema(), typeRef))
            return SemaError::raiseTypeArgumentError(codeGen.sema(), DiagnosticId::sema_err_move_source_no_default, codeGen.node(exprRef).codeRef(), typeRef);

        // A reference place, such as a '#move' parameter, names the object it points to: the
        // returned value was read through it, so that object is what moved.
        const CodeGenNodePayload& placePayload = codeGen.payload(placeRef);
        const SemaNodeView        placeView    = codeGen.viewType(placeRef);
        if (placeView.type() && placeView.type()->isReference())
        {
            const MicroReg targetReg = codeGen.valueReg(placePayload);

            return CodeGenFunctionHelpers::emitMovedFromDefaultValue(codeGen, typeRef, targetReg);
        }

        const MicroReg placeReg = placePayload.isAddress() ? placePayload.reg : codeGen.payload(exprRef).reg;
        return CodeGenFunctionHelpers::emitMovedFromDefaultValue(codeGen, typeRef, placeReg);
    }

    Result finishMovedPlaceReturn(CodeGen& codeGen, TypeRef typeRef, AstNodeRef exprRef, AstNodeRef placeRef, MicroReg outputStorageReg)
    {
        // An address payload already ran the hook with the return copy.
        if (!codeGen.payload(exprRef).isAddress() && codeGen.hasLifecycle(typeRef, CodeGen::LifecycleKind::PostMove))
            SWC_RESULT(codeGen.emitLifecycle(typeRef, CodeGen::LifecycleKind::PostMove, outputStorageReg));

        return resetMovedReturnPlace(codeGen, typeRef, exprRef, placeRef);
    }

    Result emitFallibleCleanup(CodeGen& codeGen, FallibleHandlerKind kind, AstNodeRef nodeRef, bool failurePath)
    {
        switch (kind)
        {
            case FallibleHandlerKind::Catch:
            {
                const SymbolFunction*         catchErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::CatchErr);
                const CodeGenLoweringPayload* lowering = codeGen.loweringPayload(nodeRef);
                if (!catchErr || !lowering || !lowering->errHandlerOwnerSym)
                    return raiseInternalCodeGenError(codeGen, "missing catch error owner or runtime helper '__catchErr'", nodeRef);

                const MicroReg args[] = {codeGen.resolveLocalStackPayload(*lowering->errHandlerOwnerSym).reg};
                SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *catchErr, args));

                const AstNode&   node       = codeGen.node(nodeRef);
                const AstNodeRef captureRef = node.is(AstNodeId::ErrorManagementExpr) ? node.cast<AstErrorManagementExpr>().nodeCaptureRef : node.cast<AstErrorManagementStmt>().nodeCaptureRef;
                if (captureRef.isValid())
                {
                    const SymbolFunction* storeErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::StoreErr);
                    SWC_ASSERT(storeErr);
                    const CodeGenNodePayload& ownerPayload = codeGen.payload(captureRef);
                    if (!ownerPayload.isAddress())
                        return raiseInternalCodeGenError(codeGen, "catch error owner is not addressable", nodeRef);
                    const MicroReg storeArgs[] = {ownerPayload.reg};
                    SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *storeErr, storeArgs));
                }
                return Result::Continue;
            }

            case FallibleHandlerKind::Assume:
            {
                const auto* lowering = codeGen.loweringPayload(nodeRef);
                if (!lowering || !lowering->hasRuntimeSafety(Runtime::SafetyWhat::Assume))
                {
                    if (failurePath)
                        codeGen.builder().emitTrap();

                    return Result::Continue;
                }

                [[fallthrough]];
            }

            case FallibleHandlerKind::Expect:
            {
                if (failurePath)
                {
                    SWC_RESULT(emitFailedExpectRuntimeCall(codeGen, nodeRef));
                    codeGen.builder().emitTrap();
                    return Result::Continue;
                }

                return emitRuntimeHelperCallWithNoArgs(codeGen, IdentifierManager::RuntimeFunctionKind::PopErr, "missing runtime helper '__popErr'", nodeRef);
            }

            case FallibleHandlerKind::None:
                break;
        }

        return Result::Continue;
    }

    const SymbolVariable& inlineResultStorageSymbol(CodeGen& codeGen, const SemaInlinePayload& inlinePayload)
    {
        SWC_ASSERT(inlinePayload.resultVar != nullptr);
        const CodeGenFrame::InlineContext& inlineCtx = codeGen.frame().currentInlineContext();
        SWC_ASSERT(inlineCtx.payload == &inlinePayload);
        return inlineCtx.resultStorageSym ? *inlineCtx.resultStorageSym : *inlinePayload.resultVar;
    }

    MicroReg inlineResultAddressReg(CodeGen& codeGen, const SemaInlinePayload& inlinePayload)
    {
        const CodeGenFrame::InlineContext& inlineCtx = codeGen.frame().currentInlineContext();
        SWC_ASSERT(inlineCtx.payload == &inlinePayload);
        if (inlineCtx.resultStorageReg.isValid())
            return inlineCtx.resultStorageReg;

        // Recompute the address: this undeclared result temporary has no cached
        // register definition guaranteed to dominate returns in separate branches.
        return codeGen.resolveLocalStackPayload(inlineResultStorageSymbol(codeGen, inlinePayload), false).reg;
    }

    // Returning a temporary transfers its drop obligation. An implicit conversion
    // can give the value storage different from the node's recorded temporary.
    void cancelReturnedTemporaryDrops(CodeGen& codeGen, AstNodeRef exprRef, const CodeGenNodePayload& exprPayload)
    {
        const SymbolVariable* nodeStorage = codeGen.runtimeStorageSymbol(exprRef);
        if (nodeStorage && codeGen.hasTemporaryDrop(*nodeStorage))
            codeGen.cancelTemporaryDrop(*nodeStorage);

        const SymbolVariable* valueStorage = exprPayload.runtimeStorageSym;
        if (valueStorage && valueStorage != nodeStorage && codeGen.hasTemporaryDrop(*valueStorage))
            codeGen.cancelTemporaryDrop(*valueStorage);
    }

    Result emitDiscardedCallResult(CodeGen& codeGen, AstNodeRef exprRef, TypeRef typeRef)
    {
        const CodeGenNodePayload& exprPayload = codeGen.payload(exprRef);
        const bool                ownsValue   = exprPayload.ownsValue || CodeGenFunctionHelpers::isOwnedCallResult(codeGen, exprRef);
        if (!ownsValue || !codeGen.hasLifecycle(typeRef, CodeGen::LifecycleKind::Drop))
            return Result::Continue;

        MicroReg                  addressReg  = exprPayload.reg;
        if (!exprPayload.isAddress())
        {
            // Small aggregates can arrive in a register. Their destructor still
            // needs an address, using the wrapper's existing result storage.
            const SymbolVariable* storage = codeGen.runtimeStorageSymbol(codeGen.curNodeRef());
            SWC_ASSERT(storage != nullptr);
            // A cached address can have been defined only on the other catch edge.
            addressReg = codeGen.resolveLocalStackPayload(*storage, false).reg;
            SWC_RESULT(emitPayloadToAddress(codeGen, addressReg, exprPayload, typeRef));
        }
        cancelReturnedTemporaryDrops(codeGen, exprRef, exprPayload);
        return codeGen.emitLifecycle(typeRef, CodeGen::LifecycleKind::Drop, addressReg);
    }

    const SymbolVariable* returnedStorageLocal(CodeGen& codeGen, AstNodeRef exprRef, const SemaInlinePayload* returnContext);
    AstNodeRef            returnExprThroughStorageLocalMove(CodeGen& codeGen, AstNodeRef exprRef, const SemaInlinePayload* returnContext);

    Result emitInlineResultStore(CodeGen& codeGen, const SemaInlinePayload& inlinePayload, AstNodeRef returnExprRef, const SymbolVariable* moveOutVar)
    {
        // The returned local was built in the result storage: nothing moves.
        if (moveOutVar && returnedStorageLocal(codeGen, returnExprRef, &inlinePayload) == moveOutVar)
            return Result::Continue;

        const AstNodeRef exprRef = returnExprThroughStorageLocalMove(codeGen, returnExprRef, &inlinePayload);
        SWC_ASSERT(inlinePayload.resultVar != nullptr);
        SWC_ASSERT(exprRef.isValid());

        const SymbolVariable& resultStorage  = inlineResultStorageSymbol(codeGen, inlinePayload);
        const MicroReg        resultAddr     = inlineResultAddressReg(codeGen, inlinePayload);
        AstNodeRef            payloadExprRef = codeGen.resolvedNodeRef(exprRef);
        if (payloadExprRef.isInvalid())
            payloadExprRef = exprRef;

        const CodeGenNodePayload& exprPayload = codeGen.payload(payloadExprRef);

        // Storage identity proves an in-place result even when the expression and
        // return path materialize distinct address registers. Avoid a self-copy. A result
        // built in the enclosing function's return slot has no symbol to compare with.
        const CodeGenFrame::InlineContext& inlineCtx      = codeGen.frame().currentInlineContext();
        const bool                         resultIsSymbol = !inlineCtx.directReturnStorage || inlineCtx.resultStorageSym;
        if (resultIsSymbol && exprPayload.isAddress() && exprPayload.runtimeStorageSym == &resultStorage)
            return Result::Continue;

        SWC_RESULT(emitPayloadToAddress(codeGen, resultAddr, exprPayload, inlinePayload.returnTypeRef));

        // Inline result storage must own its value just like a real return slot.
        // Locals moved out, moved places, and owned call temporaries transfer with
        // opPostMove; other lifecycle sources need a deep copy.
        if (codeGen.typeMgr().get(inlinePayload.returnTypeRef).isReference())
            return Result::Continue;

        const AstNodeRef movedPlaceRef      = moveOutVar ? AstNodeRef::invalid() : returnMovedPlace(codeGen, exprRef);
        const bool       movesOwnership     = moveOutVar != nullptr || movedPlaceRef.isValid() || returnSourceIsOwnedTemporary(codeGen, exprRef, exprPayload);
        const auto       storeLifecycleKind = movesOwnership ? CodeGen::LifecycleKind::PostMove : CodeGen::LifecycleKind::PostCopy;
        if (!returnSourceIsConstantLiteral(codeGen, payloadExprRef, exprPayload) && codeGen.hasLifecycle(inlinePayload.returnTypeRef, storeLifecycleKind))
            SWC_RESULT(codeGen.emitLifecycle(inlinePayload.returnTypeRef, storeLifecycleKind, resultAddr));

        if (movedPlaceRef.isValid())
            SWC_RESULT(resetMovedReturnPlace(codeGen, inlinePayload.returnTypeRef, exprRef, movedPlaceRef));

        if (movesOwnership)
            cancelReturnedTemporaryDrops(codeGen, exprRef, exprPayload);

        return Result::Continue;
    }

    Result emitInlineReturn(CodeGen& codeGen, const SemaInlinePayload& inlinePayload, AstNodeRef exprRef)
    {
        const SymbolVariable* moveOutVar = nullptr;
        if (inlinePayload.returnTypeRef != codeGen.typeMgr().typeVoid())
        {
            SWC_ASSERT(exprRef.isValid());
            if (!codeGen.typeMgr().get(inlinePayload.returnTypeRef).isReference())
            {
                moveOutVar = returnedStorageLocal(codeGen, exprRef, &inlinePayload);
                if (!moveOutVar)
                    moveOutVar = returnMoveOutSource(codeGen, exprRef);
            }
            SWC_RESULT(emitInlineResultStore(codeGen, inlinePayload, exprRef, moveOutVar));
        }

        SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));
        SWC_RESULT(codeGen.emitTemporaryDropsForInlineReturn(inlinePayload.inlineRootRef));

        const SymbolVariable* previousMoveOutVar = codeGen.returnMoveOutVar();
        codeGen.setReturnMoveOutVar(moveOutVar);
        const Result deferredResult = codeGen.emitDeferredActionsUntilScopeRef(inlinePayload.inlineRootRef);
        codeGen.setReturnMoveOutVar(previousMoveOutVar);
        SWC_RESULT(deferredResult);

        CodeGenFrame& frame     = codeGen.frame();
        MicroLabelRef doneLabel = frame.currentInlineContext().doneLabel;
        if (doneLabel == MicroLabelRef::invalid())
        {
            doneLabel = codeGen.builder().createLabel();
            frame.setCurrentInlineDoneLabel(doneLabel);
        }

        MicroBuilder& builder = codeGen.builder();
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
        return Result::Continue;
    }

    CodeGenNodePayload resolveClosureCaptureSourcePayload(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        if (symVar.isClosureCapture())
            return CodeGenFunctionHelpers::resolveClosureCapturePayload(codeGen, symVar);

        if (const SymbolVariable* canonicalParam = CodeGenFunctionHelpers::resolveCanonicalParameter(codeGen.function(), symVar))
            return resolveClosureCaptureSourcePayload(codeGen, *canonicalParam);

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
            return CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, symVar);

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            if (symVar.hasExtraFlag(SymbolVariableFlagsE::NeedsAddressableStorage) &&
                symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack))
            {
                const CodeGenNodePayload* symbolPayload = codeGen.variablePayload(symVar);
                if (symbolPayload && symbolPayload->isAddress())
                    return *symbolPayload;

                return codeGen.resolveLocalStackPayload(symVar);
            }

            if (const CodeGenNodePayload* symbolPayload = codeGen.variablePayload(symVar))
                return *symbolPayload;

            const SymbolFunction& symbolFunc = codeGen.function();
            return CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, symbolFunc, symVar);
        }

        if (const CodeGenNodePayload* symbolPayload = codeGen.variablePayload(symVar))
            return *symbolPayload;

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack))
            return codeGen.resolveLocalStackPayload(symVar);
        if (codeGen.localStackBaseReg().isValid() && symVar.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
            return codeGen.resolveLocalStackPayload(symVar);

        if (symVar.hasGlobalStorage())
        {
            return CodeGenMemoryHelpers::globalVariableAddressPayload(codeGen, symVar);
        }

        SWC_UNREACHABLE();
    }

    void emitClosureCaptureStore(CodeGen& codeGen, const SymbolVariable& captureVar, MicroReg closureValueReg)
    {
        const CodeGenNodePayload* sourcePayload = nullptr;
        if (const auto* captureArg = captureVar.declAs<AstClosureArgument>())
        {
            const CodeGenNodePayload* capturePayload = codeGen.safePayload(captureArg->nodeIdentifierRef);
            if (capturePayload && capturePayload->reg.isValid())
                sourcePayload = capturePayload;
        }

        CodeGenNodePayload resolvedSourcePayload;
        if (!sourcePayload)
        {
            const SymbolVariable* sourceVar = captureVar.closureCapturedSource();
            SWC_ASSERT(sourceVar != nullptr);
            resolvedSourcePayload = resolveClosureCaptureSourcePayload(codeGen, *sourceVar);
            sourcePayload         = &resolvedSourcePayload;
        }

        const TypeInfo& typeInfo      = codeGen.typeMgr().get(captureVar.typeRef());
        const uint32_t  captureOffset = offsetof(Runtime::ClosureValue, capture) + captureVar.closureCaptureOffset();
        const MicroReg  captureDstReg = codeGen.offsetAddressReg(closureValueReg, captureOffset);
        if (typeInfo.isAnyVariadic())
        {
            MicroReg sourceReg = sourcePayload->reg;
            if (sourcePayload->isAddress())
            {
                sourceReg = codeGen.nextVirtualIntRegister();
                codeGen.builder().emitLoadRegMem(sourceReg, sourcePayload->reg, 0, MicroOpBits::B64);
            }

            codeGen.builder().emitLoadMemReg(captureDstReg, 0, sourceReg, MicroOpBits::B64);
            return;
        }

        if (captureVar.closureCaptureByRef())
        {
            SWC_ASSERT(sourcePayload->isAddress());
            codeGen.builder().emitLoadMemReg(captureDstReg, 0, sourcePayload->reg, MicroOpBits::B64);
            return;
        }

        const uint32_t copySize = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, typeInfo);
        if (sourcePayload->isAddress())
        {
            CodeGenMemoryHelpers::emitMemCopy(codeGen, captureDstReg, sourcePayload->reg, copySize);
            return;
        }

        const MicroOpBits storeBits = microOpBitsFromChunkSize(copySize);
        SWC_ASSERT(storeBits != MicroOpBits::Zero);
        codeGen.builder().emitLoadMemReg(captureDstReg, 0, sourcePayload->reg, storeBits);
    }

    bool hasRuntimeStoragePayload(const CodeGen& codeGen, AstNodeRef nodeRef)
    {
        const auto* payload = codeGen.loweringPayload(nodeRef);
        return payload && payload->runtimeStorageSym != nullptr;
    }

    AstNodeRef resolveClosureExprStorageNodeRef(const CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (hasRuntimeStoragePayload(codeGen, nodeRef))
            return nodeRef;

        const AstNodeRef currentNodeRef = codeGen.curNodeRef();
        SWC_ASSERT(currentNodeRef.isValid());
        SWC_ASSERT(currentNodeRef != nodeRef);
        SWC_ASSERT(hasRuntimeStoragePayload(codeGen, currentNodeRef));
        return currentNodeRef;
    }

    Result emitClosureExprValue(CodeGen& codeGen, AstNodeRef nodeRef, const SymbolFunction& symFunc, TypeRef typeRef)
    {
        const AstNodeRef storageNodeRef          = resolveClosureExprStorageNodeRef(codeGen, nodeRef);
        MicroBuilder&    builder                 = codeGen.builder();
        MicroReg         dstReg                  = MicroReg::invalid();
        SymbolVariable*  directReturnStorageSym  = nullptr;
        const bool       usesDirectReturnStorage = CodeGenFunctionHelpers::tryUseDirectReturnStorage(codeGen, storageNodeRef, typeRef, dstReg, directReturnStorageSym);
        if (!usesDirectReturnStorage)
            dstReg = codeGen.runtimeStorageAddressReg(storageNodeRef);

        constexpr auto dstSize = static_cast<uint32_t>(sizeof(Runtime::ClosureValue));
        CodeGenMemoryHelpers::emitMemZero(codeGen, dstReg, dstSize);

        const MicroReg invokeReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrReloc(invokeReg, 0, ConstantRef::invalid(), &symFunc);
        builder.emitLoadMemReg(dstReg, offsetof(Runtime::ClosureValue, invoke), invokeReg, MicroOpBits::B64);

        SmallVector<const Symbol*, 4> symbols;
        symFunc.getAllSymbols(symbols);
        for (const Symbol* symbol : symbols)
        {
            const auto* captureVar = symbol ? symbol->safeCast<SymbolVariable>() : nullptr;
            if (!captureVar || !captureVar->isClosureCapture())
                continue;

            emitClosureCaptureStore(codeGen, *captureVar, dstReg);
        }

        codeGen.function().addCallDependency(&symFunc);

        CodeGenNodePayload& nodePayload = codeGen.setPayloadAddressReg(nodeRef, dstReg, typeRef);
        if (usesDirectReturnStorage)
            nodePayload.setRuntimeStorageSymbol(directReturnStorageSym);
        if (storageNodeRef != nodeRef)
        {
            CodeGenNodePayload& storagePayload = codeGen.setPayloadAddressReg(storageNodeRef, dstReg, typeRef);
            if (usesDirectReturnStorage)
                storagePayload.setRuntimeStorageSymbol(directReturnStorageSym);
        }

        return Result::Continue;
    }

    // A local built in the storage this return goes through: returning it leaves the value
    // where it already is (see CodeGenMoveElision::selectReturnStorageLocals).
    const SymbolVariable* returnedStorageLocal(CodeGen& codeGen, AstNodeRef exprRef, const SemaInlinePayload* returnContext)
    {
        const SymbolVariable* symVar = CodeGenMoveElision::returnedVariable(codeGen, exprRef);
        if (!symVar || !codeGen.isReturnStorageLocal(*symVar) || codeGen.returnStorageLocalContext(*symVar) != returnContext)
            return nullptr;

        return symVar;
    }

    // Look through #move on such a local, so its storage is not copied onto itself.
    AstNodeRef returnExprThroughStorageLocalMove(CodeGen& codeGen, AstNodeRef exprRef, const SemaInlinePayload* returnContext)
    {
        if (exprRef.isInvalid() || !returnedStorageLocal(codeGen, exprRef, returnContext))
            return exprRef;

        const auto* unary = codeGen.node(exprRef).safeCast<AstUnaryExpr>();
        return unary ? unary->nodeExprRef : exprRef;
    }

    bool shouldDelayReturnMaterializationForDeferredActions(const CodeGenNodePayload& exprPayload)
    {
        return exprPayload.runtimeStorageSym && exprPayload.runtimeStorageSym->hasExtraFlag(SymbolVariableFlagsE::RetVal);
    }

    // Values built in the caller's slot already own their contents; copying or
    // running a copy hook again would duplicate ownership. Check storage symbols,
    // since distinct virtual registers can name the same slot.
    bool returnValueAlreadyInCallerStorage(CodeGen& codeGen, AstNodeRef exprRef, const CodeGenNodePayload& exprPayload)
    {
        if (!exprPayload.isAddress())
            return false;
        if (exprPayload.runtimeStorageOverridden && exprPayload.runtimeStorageSym == nullptr)
            return true;
        if (exprPayload.runtimeStorageSym != nullptr && CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *exprPayload.runtimeStorageSym))
            return true;

        return returnedStorageLocal(codeGen, exprRef, nullptr) != nullptr;
    }

    void emitIndirectReturnValuePayload(CodeGen& codeGen, MicroReg outputStorageReg, MicroReg valueReg, uint32_t copySize)
    {
        SWC_ASSERT(copySize > 0);

        const MicroOpBits copyBits = CodeGenTypeHelpers::bitsFromStorageSize(copySize);

        if (copyBits != MicroOpBits::Zero)
            codeGen.builder().emitLoadMemReg(outputStorageReg, 0, valueReg, copyBits);
        else
            CodeGenMemoryHelpers::emitMemCopy(codeGen, outputStorageReg, valueReg, copySize);
    }

    Result emitLifecycleAfterIndirectReturnCopy(CodeGen& codeGen, TypeRef returnTypeRef, const CodeGenNodePayload& exprPayload, MicroReg outputStorageReg, std::optional<CodeGen::LifecycleKind> lifecycleKind)
    {
        if (!exprPayload.isAddress() || exprPayload.reg != outputStorageReg)
            SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, returnTypeRef, outputStorageReg));

        if ((exprPayload.isAddress() && exprPayload.reg == outputStorageReg) || !lifecycleKind)
            return Result::Continue;
        if (!codeGen.hasLifecycle(returnTypeRef, *lifecycleKind))
            return Result::Continue;

        return codeGen.emitLifecycle(returnTypeRef, *lifecycleKind, outputStorageReg);
    }

    bool isFunctionDeclOf(CodeGen& codeGen, AstNodeId declId);

    Result emitFunctionReturn(CodeGen& codeGen, const SymbolFunction& symbolFunc, AstNodeRef returnExprRef)
    {
        const AstNodeRef exprRef = returnExprThroughStorageLocalMove(codeGen, returnExprRef, nullptr);
        MicroBuilder&    builder = codeGen.builder();

        const CallConvKind callConvKind  = symbolFunc.callConvKind();
        const CallConv&    callConv      = CallConv::get(callConvKind);
        const TypeRef      returnTypeRef = symbolFunc.returnTypeRef();

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(returnTypeRef), ABITypeNormalize::Usage::Return);

        const bool needsPersistentCompilerReturn = isFunctionDeclOf(codeGen, AstNodeId::CompilerFunc) && CodeGenFunctionHelpers::needsPersistentCompilerRunReturn(codeGen.ctx(), returnTypeRef);

        if (normalizedRet.isVoid)
        {
            // Void returns only need control transfer; ABI return registers are irrelevant.
            SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));
            SWC_RESULT(codeGen.emitTemporaryDropsForExit(0));
            SWC_RESULT(codeGen.emitDeferredActionsForReturn());

            const ScopedDebugNoStep noStep(builder, true);
            CodeGenFunctionHelpers::emitLocalStackFrameEpilogue(codeGen, callConvKind);
            builder.emitRet();
            return Result::Continue;
        }

        SWC_ASSERT(exprRef.isValid());

        const CodeGenNodePayload& exprPayload                = codeGen.payload(exprRef);
        const bool                delayReturnMaterialization = shouldDelayReturnMaterializationForDeferredActions(exprPayload);
        const bool                returnValueIsInPlace       = returnValueAlreadyInCallerStorage(codeGen, exprRef, exprPayload);

        // Returning a dead local or an owned temporary transfers ownership: the copy runs
        // 'opPostMove' instead of 'opPostCopy', and the moved-out local is not dropped.
        // Compiler-run persisted returns keep the copy semantics their machinery expects,
        // and a reference return borrows the local rather than consuming it.
        const SymbolVariable* moveOutVar          = nullptr;
        AstNodeRef            movedPlaceRef       = AstNodeRef::invalid();
        bool                  movesOwnedTemporary = false;
        std::optional         copyLifecycleKind   = CodeGen::LifecycleKind::PostCopy;
        if (!needsPersistentCompilerReturn && !codeGen.typeMgr().get(returnTypeRef).isReference())
        {
            // A local built in the return slot is the result: it is neither copied nor dropped.
            moveOutVar = returnedStorageLocal(codeGen, exprRef, nullptr);
            if (!moveOutVar)
                moveOutVar = returnMoveOutSource(codeGen, exprRef);
            movedPlaceRef       = moveOutVar ? AstNodeRef::invalid() : returnMovedPlace(codeGen, exprRef);
            movesOwnedTemporary = returnSourceIsOwnedTemporary(codeGen, exprRef, exprPayload);
            if (moveOutVar != nullptr || movedPlaceRef.isValid() || movesOwnedTemporary)
                copyLifecycleKind = CodeGen::LifecycleKind::PostMove;

            if (returnSourceIsConstantLiteral(codeGen, exprRef, exprPayload))
                copyLifecycleKind.reset();
        }

        if (movesOwnedTemporary)
            cancelReturnedTemporaryDrops(codeGen, exprRef, exprPayload);

        // The local this return replaces is released right before its storage takes the value.
        const SymbolVariable* replacedLocal      = codeGen.returnReplacedLocal(codeGen.curNodeRef());
        const SymbolVariable* previousMoveOutVar = codeGen.returnMoveOutVar();
        if (normalizedRet.isIndirect || normalizedRet.isSystemVStorage())
        {
            MicroReg outputStorageReg;
            if (normalizedRet.isIndirect)
                outputStorageReg = codeGen.ensureCurrentFunctionIndirectReturnReg(callConvKind);
            else
            {
                // Capture the whole result before deferred actions can destroy its
                // source or clobber ABI lanes. Sixteen bytes retain call alignment.
                SWC_ASSERT(normalizedRet.indirectSize <= 16 && normalizedRet.indirectAlign <= 16);
                builder.emitOpBinaryRegImm(callConv.stackPointer, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
                outputStorageReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(outputStorageReg, callConv.stackPointer, MicroOpBits::B64);
            }
            SWC_ASSERT(!replacedLocal || !returnValueIsInPlace);
            const bool dropsReplaced = replacedLocal && codeGen.hasLifecycle(returnTypeRef, CodeGen::LifecycleKind::Drop);
            if (dropsReplaced && !delayReturnMaterialization)
                SWC_RESULT(codeGen.emitLifecycle(returnTypeRef, CodeGen::LifecycleKind::Drop, outputStorageReg));

            if (!delayReturnMaterialization && needsPersistentCompilerReturn)
            {
                CodeGenFunctionHelpers::emitPersistCompilerRunValue(codeGen, returnTypeRef, outputStorageReg, exprPayload.reg, codeGen.localStackBaseReg(), codeGen.localStackFrameSize());
            }
            else if (!delayReturnMaterialization && exprPayload.isAddress())
            {
                if (exprPayload.reg != outputStorageReg && !returnValueIsInPlace)
                {
                    CodeGenMemoryHelpers::storePayloadToAddress(codeGen, outputStorageReg, exprPayload, normalizedRet.indirectSize);
                    SWC_RESULT(emitLifecycleAfterIndirectReturnCopy(codeGen, returnTypeRef, exprPayload, outputStorageReg, copyLifecycleKind));
                    if (movedPlaceRef.isValid())
                        SWC_RESULT(finishMovedPlaceReturn(codeGen, returnTypeRef, exprRef, movedPlaceRef, outputStorageReg));
                }
            }
            else if (!delayReturnMaterialization)
            {
                if (normalizedRet.indirectSize == 32 && exprPayload.reg.isAnyFloat())
                    CodeGenMemoryHelpers::storePayloadToAddress(codeGen, outputStorageReg, exprPayload, normalizedRet.indirectSize);
                else
                    emitIndirectReturnValuePayload(codeGen, outputStorageReg, exprPayload.reg, normalizedRet.indirectSize);
                SWC_RESULT(emitLifecycleAfterIndirectReturnCopy(codeGen, returnTypeRef, exprPayload, outputStorageReg, copyLifecycleKind));
                if (movedPlaceRef.isValid())
                    SWC_RESULT(finishMovedPlaceReturn(codeGen, returnTypeRef, exprRef, movedPlaceRef, outputStorageReg));
            }

            // Capture the result before destroying operand temporaries. Their
            // generic post-node flush would execute after the return instruction.
            SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));
            SWC_RESULT(codeGen.emitTemporaryDropsForExit(0));

            codeGen.setReturnMoveOutVar(moveOutVar);
            codeGen.setReturnReplacedLocal(replacedLocal);
            const Result deferredResult = codeGen.emitDeferredActionsForReturn();
            codeGen.setReturnReplacedLocal(nullptr);
            codeGen.setReturnMoveOutVar(previousMoveOutVar);
            SWC_RESULT(deferredResult);

            if (dropsReplaced && delayReturnMaterialization)
                SWC_RESULT(codeGen.emitLifecycle(returnTypeRef, CodeGen::LifecycleKind::Drop, outputStorageReg));

            if (delayReturnMaterialization && needsPersistentCompilerReturn)
                CodeGenFunctionHelpers::emitPersistCompilerRunValue(codeGen, returnTypeRef, outputStorageReg, exprPayload.reg, codeGen.localStackBaseReg(), codeGen.localStackFrameSize());
            else if (delayReturnMaterialization && exprPayload.isAddress() && exprPayload.reg != outputStorageReg && !returnValueIsInPlace)
            {
                CodeGenMemoryHelpers::storePayloadToAddress(codeGen, outputStorageReg, exprPayload, normalizedRet.indirectSize);
                SWC_RESULT(emitLifecycleAfterIndirectReturnCopy(codeGen, returnTypeRef, exprPayload, outputStorageReg, copyLifecycleKind));
                if (movedPlaceRef.isValid())
                    SWC_RESULT(finishMovedPlaceReturn(codeGen, returnTypeRef, exprRef, movedPlaceRef, outputStorageReg));
            }

            if (normalizedRet.isIndirect)
                builder.emitLoadRegReg(callConv.intReturn, outputStorageReg, MicroOpBits::B64);
            else
            {
                ABICall::loadSystemVReturn(builder, outputStorageReg, normalizedRet.systemVStorageType());
                builder.emitOpBinaryRegImm(callConv.stackPointer, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
            }
        }
        else
        {
            // Direct returns are normalized to ABI return registers (int/float lane).
            const TypeInfo& returnTypeInfo = codeGen.ctx().typeMgr().get(returnTypeRef);
            SWC_ASSERT(!CodeGenFunctionHelpers::shouldMaterializeAddressBackedValue(codeGen, returnTypeInfo, normalizedRet.isIndirect, normalizedRet.isFloat, normalizedRet.numBits));

            const MicroOpBits retBits = ABICall::valueBits(normalizedRet.numBits);

            const MicroReg returnValueReg = codeGen.nextVirtualRegisterForType(returnTypeRef, returnTypeInfo);
            const TypeRef  exprTypeRef    = returnTypeInfo.isReference() ? codeGen.viewType(exprRef).typeRef() : TypeRef::invalid();

            const auto materializeReturnValue = [&]() -> Result {
                if (returnTypeInfo.isReference())
                {
                    const MicroReg referenceReg = materializeReferenceValueReg(codeGen, exprPayload, exprTypeRef);
                    if (referenceReg != returnValueReg)
                        builder.emitLoadRegReg(returnValueReg, referenceReg, MicroOpBits::B64);
                }
                else if (exprPayload.isAddress())
                {
                    const ScopedDebugSource source(builder, exprPayload);
                    builder.emitLoadRegMem(returnValueReg, exprPayload.reg, 0, retBits);
                }
                else
                    builder.emitLoadRegReg(returnValueReg, exprPayload.reg, retBits);

                // A register return transfers the bits and runs no hook; the moved place is still reset.
                if (movedPlaceRef.isValid())
                    SWC_RESULT(resetMovedReturnPlace(codeGen, returnTypeRef, exprRef, movedPlaceRef));
                return Result::Continue;
            };

            if (!delayReturnMaterialization)
                SWC_RESULT(materializeReturnValue());

            // Capture the result before destroying operand temporaries. Their
            // generic post-node flush would execute after the return instruction.
            SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));
            SWC_RESULT(codeGen.emitTemporaryDropsForExit(0));

            codeGen.setReturnMoveOutVar(moveOutVar);
            const Result deferredResult = codeGen.emitDeferredActionsForReturn();
            codeGen.setReturnMoveOutVar(previousMoveOutVar);
            SWC_RESULT(deferredResult);

            if (delayReturnMaterialization)
                SWC_RESULT(materializeReturnValue());

            ABICall::materializeValueToReturnRegs(builder, callConvKind, returnValueReg, false, normalizedRet);
        }

        {
            const ScopedDebugNoStep noStep(builder, true);
            CodeGenFunctionHelpers::emitLocalStackFrameEpilogue(codeGen, callConvKind);
            builder.emitRet();
        }

        return Result::Continue;
    }

    bool isFunctionDeclOf(CodeGen& codeGen, AstNodeId declId)
    {
        const AstNodeRef declRef = codeGen.function().declNodeRef();
        return declRef.isValid() && codeGen.node(declRef).is(declId);
    }

    Result emitCompilerRunBlockReturn(CodeGen& codeGen, AstNodeRef exprRef)
    {
        const SymbolFunction& symbolFunc    = codeGen.function();
        const CallConvKind    callConvKind  = symbolFunc.callConvKind();
        const CallConv&       callConv      = CallConv::get(callConvKind);
        const TypeRef         returnTypeRef = symbolFunc.returnTypeRef();

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(returnTypeRef), ABITypeNormalize::Usage::Return);

        const MicroReg outputStorageReg = codeGen.ensureCurrentFunctionIndirectReturnReg(callConvKind);
        MicroBuilder&  builder          = codeGen.builder();

        if (exprRef.isValid() && !normalizedRet.isVoid)
        {
            const CodeGenNodePayload& exprPayload   = codeGen.payload(exprRef);
            const MicroReg            payloadReg    = exprPayload.reg;
            const bool                payloadLValue = exprPayload.isAddress();
            CodeGenFunctionHelpers::emitCompilerRunReturnValue(codeGen, callConvKind, returnTypeRef, outputStorageReg, payloadReg, payloadLValue, normalizedRet);
        }

        SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));
        SWC_RESULT(codeGen.emitTemporaryDropsForExit(0));
        SWC_RESULT(codeGen.emitDeferredActionsForReturn());
        {
            const ScopedDebugNoStep noStep(builder, true);
            CodeGenFunctionHelpers::emitLocalStackFrameEpilogue(codeGen, callConvKind);
            builder.emitRet();
        }

        return Result::Continue;
    }

    bool isActiveFunctionRoot(CodeGen& codeGen, AstNodeRef declRef)
    {
        const AstNodeRef currentDeclRef = resolvedFunctionLikeDeclRef(codeGen, codeGen.curNodeRef());
        const AstNodeRef activeDeclRef  = resolvedFunctionLikeDeclRef(codeGen, codeGen.function().declNodeRef());
        return currentDeclRef == declRef && activeDeclRef == declRef;
    }

    bool tryResolveEnclosingFallibleHandler(CodeGen& codeGen, FallibleTarget& handlerTarget)
    {
        if (tryResolveFallibleHandlerTarget(codeGen, codeGen.curNodeRef(), handlerTarget))
            return true;

        for (size_t parentIndex = 0;; ++parentIndex)
        {
            const AstNodeRef parentRef = codeGen.visit().parentNodeRef(parentIndex);
            if (!parentRef.isValid())
                break;

            if (tryResolveFallibleHandlerTarget(codeGen, parentRef, handlerTarget))
                return true;
        }

        // Lazy handlers have their own visitor. The live cleanup scopes preserve
        // enclosing handlers even when those ancestors are absent from that visitor.
        if (tryResolveFallibleHandlerTarget(codeGen, codeGen.currentFallibleScope(), handlerTarget))
            return true;

        for (size_t frameIndex = codeGen.frames().size(); frameIndex != 0; --frameIndex)
        {
            const CodeGenFrame& frame = codeGen.frames()[frameIndex - 1];
            if (!frame.hasCurrentInlineContext())
                continue;

            const CodeGenFrame::InlineContext& inlineCtx = frame.currentInlineContext();
            if (inlineCtx.payload && tryResolveFallibleHandlerTarget(codeGen, inlineCtx.payload->callRef, handlerTarget))
                return true;
        }

        return false;
    }

    FallibleTarget resolveFallibleTarget(CodeGen& codeGen)
    {
        FallibleTarget handlerTarget;
        if (tryResolveEnclosingFallibleHandler(codeGen, handlerTarget))
            return handlerTarget;

        const AstNodeRef functionDeclRef = codeGen.resolvedNodeRef(codeGen.function().declNodeRef());
        SWC_ASSERT(functionDeclRef.isValid());

        CodeGenNodePayload& payload = ensureFallibleFunctionPayload(codeGen, functionDeclRef);
        if (!payload.fallibleFunctionFailLabel.isValid())
        {
            MicroBuilder& builder             = codeGen.builder();
            payload.fallibleFunctionFailLabel = builder.createLabel();
            payload.fallibleFunctionDoneLabel = builder.createLabel();
        }

        return {
            .kind      = FallibleTarget::Kind::FunctionReturn,
            .scopeRef  = functionDeclRef,
            .failLabel = payload.fallibleFunctionFailLabel,
        };
    }

    Result emitFallibleFunctionFailureReturn(CodeGen& codeGen)
    {
        // A failed call produces no value. In particular, its indirect result storage
        // is not initialized, copied, or made into an owner on the propagation path.
        const ScopedDebugNoStep noStep(codeGen.builder(), true);
        CodeGenFunctionHelpers::emitLocalStackFrameEpilogue(codeGen, codeGen.function().callConvKind());
        codeGen.builder().emitRet();
        return Result::Continue;
    }

    Result emitFallibleDeferredActions(CodeGen& codeGen, const FallibleTarget& target)
    {
        SWC_RESULT(codeGen.emitTemporaryDropsForFailure(target.scopeRef));
        if (target.kind == FallibleTarget::Kind::Handler)
            return codeGen.emitDeferredActionsUntilScopeRef(target.scopeRef, false);

        return codeGen.emitDeferredActionsForReturn();
    }

    // Park the propagating failure across the entire deferred block. Cleanup can
    // catch and dismiss its own failures, clearing the ambient error flag. Restoring
    // inside that catch would make the guarded call's following check jump out
    // before cleanup finishes. Restore only just before the final jump.
    Result emitFallibleJump(CodeGen& codeGen)
    {
        const FallibleTarget target = resolveFallibleTarget(codeGen);
        if (target.uncheckedAssume)
        {
            codeGen.builder().emitTrap();
            return Result::Continue;
        }

        // Nothing runs between the failure and its target: no need to park the error.
        if (!codeGen.hasFailureCleanup(target.scopeRef, target.kind == FallibleTarget::Kind::Handler))
        {
            SWC_RESULT(emitFallibleDeferredActions(codeGen, target));
            codeGen.builder().emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, target.failLabel);
            return Result::Continue;
        }

        const SymbolFunction* pushErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::PushErr);
        const SymbolFunction* popErr  = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::PopErr);
        SWC_ASSERT(pushErr != nullptr && popErr != nullptr);
        if (!pushErr || !popErr)
            return raiseInternalCodeGenError(codeGen, "missing runtime helper '__pushErr' or '__popErr'");

        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *pushErr, std::span<const MicroReg>{}));
        SWC_RESULT(emitFallibleDeferredActions(codeGen, target));
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *popErr, std::span<const MicroReg>{}));

        codeGen.builder().emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, target.failLabel);
        return Result::Continue;
    }

    Result codeGenFunctionLikePostNode(CodeGen& codeGen, AstNodeRef declRef, AstNodeRef bodyRef, bool hasExpressionBody)
    {
        declRef = resolvedFunctionLikeDeclRef(codeGen, declRef);
        if (!isActiveFunctionRoot(codeGen, declRef))
            return Result::Continue;

        const SymbolFunction& symbolFunc   = codeGen.function();
        const CallConvKind    callConvKind = symbolFunc.callConvKind();
        const CallConv&       callConv     = CallConv::get(callConvKind);

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(symbolFunc.returnTypeRef()), ABITypeNormalize::Usage::Return);

        if (hasExpressionBody)
        {
            SWC_ASSERT(bodyRef.isValid());
            SWC_RESULT(emitFunctionReturn(codeGen, symbolFunc, bodyRef));
            SWC_RESULT(codeGen.popDeferScope());
        }
        else if (normalizedRet.isVoid)
        {
            SWC_RESULT(emitFunctionReturn(codeGen, symbolFunc, AstNodeRef::invalid()));
            SWC_RESULT(codeGen.popDeferScope());
        }
        else
        {
            SWC_RESULT(codeGen.popDeferScope());
        }

        CodeGenNodePayload* payload = fallibleFunctionPayload(codeGen, declRef);
        if (payload && payload->fallibleFunctionFailLabel.isValid())
        {
            MicroBuilder& builder = codeGen.builder();
            if (!codeGen.currentInstructionBlocksFallthrough())
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, payload->fallibleFunctionDoneLabel);

            builder.placeLabel(payload->fallibleFunctionFailLabel);
            SWC_RESULT(emitFallibleFunctionFailureReturn(codeGen));
            builder.placeLabel(payload->fallibleFunctionDoneLabel);
            payload->clearFallibleFunctionTarget();
        }

        return Result::Continue;
    }
}

Result CodeGenCallHelpers::emitFallibleFailureJump(CodeGen& codeGen)
{
    return emitFallibleJump(codeGen);
}

Result CodeGenCallHelpers::emitFallibleCastFailure(CodeGen& codeGen)
{
    const IdentifierRef   failureId = codeGen.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::FailedCast);
    const SymbolFunction* failure   = codeGen.compiler().runtimeFunctionSymbol(failureId);
    SWC_ASSERT(failure != nullptr);
    SWC_RESULT(emitRuntimeCallWithDirectArgs(codeGen, *failure, std::span<const MicroReg>{}));
    return emitFallibleFailureJump(codeGen);
}

// A 'try' call that is the returned value of a function, with nothing to clean up on
// the way out, leaves through the same epilogue on both edges: the failure edge only
// skips copying a value the caller will not read. The error test is then useless.
// The result must already sit in the return registers or in the caller's storage,
// and carry no lifecycle, so the success edge runs no hook and no copy either.
bool CodeGenCallHelpers::isReturnedTryWithPlainFailure(CodeGen& codeGen, const SymbolFunction& calledFunction, const bool resultInCallerStorage)
{
    // A plain call: an operator call can still compute on its result after the call.
    if (codeGen.curNode().isNot(AstNodeId::CallExpr))
        return false;

    const AstNodeRef tryRef = codeGen.visit().parentNodeRef(0);
    if (!tryRef.isValid() || codeGen.resolvedNodeRef(tryRef) != tryRef)
        return false;

    const AstNode& tryNode = codeGen.node(tryRef);
    if (tryNode.isNot(AstNodeId::ErrorManagementExpr) || codeGen.token(tryNode.codeRef()).id != TokenId::KwdTry)
        return false;
    if (hasNotNullRuntimeSafety(codeGen, tryRef))
        return false;

    const SymbolFunction& function        = codeGen.function();
    const AstNodeRef      functionDeclRef = codeGen.resolvedNodeRef(function.declNodeRef());
    if (!functionDeclRef.isValid())
        return false;

    const AstNode& functionDecl = codeGen.node(functionDeclRef);
    if (functionDecl.isNot(AstNodeId::FunctionDecl) && functionDecl.isNot(AstNodeId::FunctionExpr) && functionDecl.isNot(AstNodeId::ClosureExpr))
        return false;

    // The 'try' is the return statement's value, or the expression body itself.
    const AstNodeRef ownerRef = codeGen.visit().parentNodeRef(1);
    if (!ownerRef.isValid())
        return false;
    if (codeGen.node(ownerRef).isNot(AstNodeId::ReturnStmt) && ownerRef != functionDeclRef)
        return false;

    // An inlined return jumps to the caller's site, not to the function exit.
    for (const CodeGenFrame& frame : codeGen.frames())
    {
        if (frame.hasCurrentInlineContext())
            return false;
    }

    FallibleTarget handlerTarget;
    if (tryResolveEnclosingFallibleHandler(codeGen, handlerTarget))
        return false;
    if (codeGen.hasFailureCleanup(functionDeclRef, false))
        return false;

    const TypeRef returnTypeRef = function.returnTypeRef();
    if (returnTypeRef != calledFunction.returnTypeRef() || isReferenceValueType(codeGen, returnTypeRef))
        return false;
    if (codeGen.hasLifecycle(returnTypeRef, CodeGen::LifecycleKind::Drop) ||
        codeGen.hasLifecycle(returnTypeRef, CodeGen::LifecycleKind::PostCopy) ||
        codeGen.hasLifecycle(returnTypeRef, CodeGen::LifecycleKind::PostMove))
        return false;

    const CallConv&                        callConv      = CallConv::get(function.callConvKind());
    const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(returnTypeRef), ABITypeNormalize::Usage::Return);
    if (normalizedRet.isVoid || normalizedRet.isSystemVStorage())
        return false;
    return !normalizedRet.isIndirect || resultInCallerStorage;
}

namespace
{
    // Native Windows code can reach the thread's error flag through its TLS slot.
    // Inlining avoids a runtime context lookup and caller-saved register spills
    // after each fallible call, especially inside loops.
    bool canReadErrorFlagInline(const CodeGen& codeGen)
    {
        return codeGen.isNativeBuild() && codeGen.ctx().cmdLine().targetOs == Runtime::TargetOs::Windows &&
               !SemaRuntime::isCompilerOnlyFunction(codeGen.compiler(), codeGen.function());
    }
}

// Native Linux code reads the context slot through the thread pointer, at the
// place the module's runtime learns on its first context lookup (see
// '__hostTlsThreadOffset'). Before that, and where the C library keeps no such
// place, it calls the runtime.
bool CodeGenCallHelpers::canReadContextThreadSlot(const CodeGen& codeGen)
{
    return codeGen.isNativeBuild() && codeGen.ctx().cmdLine().targetOs == Runtime::TargetOs::Linux &&
           !SemaRuntime::isCompilerOnlyFunction(codeGen.compiler(), codeGen.function());
}

// Loads the calling thread's context, null for a thread that has none, or jumps
// to `slowLabel` while the module holds no distance to the slot.
void CodeGenCallHelpers::emitLoadContextFromThreadSlot(CodeGen& codeGen, MicroReg contextReg, MicroLabelRef slowLabel)
{
    MicroBuilder&  builder    = codeGen.builder();
    const MicroReg storageReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegDataSegmentReloc(storageReg, DataSegmentKind::GlobalZero, codeGen.compiler().nativeRuntimeContextThreadOffsetOffset());

    const MicroReg offsetReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegMem(offsetReg, storageReg, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(offsetReg, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, slowLabel);
    builder.emitLoadRegThreadMem(contextReg, offsetReg);
}

Result CodeGenCallHelpers::emitFallibleFailureJumpIfHasError(CodeGen& codeGen)
{
    if (resolveFallibleTarget(codeGen).uncheckedAssume)
        return Result::Continue;

    MicroBuilder&       builder       = codeGen.builder();
    const MicroLabelRef continueLabel = builder.createLabel();

    if (SemaRuntime::isCompilerOnlyFunction(codeGen.compiler(), codeGen.function()))
    {
        // #run and compiler-only functions execute in the compiler even when its output
        // targets another OS. Their error flag belongs to the host thread's context.
        const CallConvKind hostKind  = CallConv::hostKind();
        const MicroReg     targetReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrImm(targetReg, reinterpret_cast<uint64_t>(&CompilerInstance::runtimeContextFromTls));
        const auto prepared = ABICall::prepareArgs(builder, hostKind, {});
        ABICall::callReg(builder, hostKind, targetReg, prepared);
        const MicroReg contextReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(contextReg, CallConv::get(hostKind).intReturn, MicroOpBits::B64);
        builder.emitCmpMemImm(contextReg, offsetof(Runtime::Context, hasError), ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, continueLabel);
        SWC_RESULT(emitFallibleJump(codeGen));
        builder.placeLabel(continueLabel);
        return Result::Continue;
    }

    const bool    readWindowsSlot = canReadErrorFlagInline(codeGen);
    const bool    readLinuxSlot   = canReadContextThreadSlot(codeGen);
    MicroLabelRef raisedLabel     = MicroLabelRef::invalid();
    if (readWindowsSlot || readLinuxSlot)
    {
        const MicroLabelRef slowPath   = builder.createLabel();
        const MicroReg      contextReg = codeGen.nextVirtualIntRegister();
        if (readWindowsSlot)
        {
            // The slot number plus one, as the runtime stores it: zero says no
            // thread has asked for a context yet, so no error can be waiting.
            const uint32_t tlsIdOffset   = codeGen.compiler().nativeRuntimeContextTlsIdOffset();
            const MicroReg tlsStorageReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegDataSegmentReloc(tlsStorageReg, DataSegmentKind::GlobalZero, tlsIdOffset);

            const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(tlsIdPlusOneReg, tlsStorageReg, 0, MicroOpBits::B64);
            builder.emitCmpRegImm(tlsIdPlusOneReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, continueLabel);

            // Windows keeps only the first 64 slots in the TEB's inline array.
            // A host with more TLS users can give the runtime an expansion slot.
            builder.emitCmpRegImm(tlsIdPlusOneReg, ApInt(64, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, slowPath);

            // The slot itself. A thread the runtime has never seen holds nothing
            // there, and has raised nothing either.
            builder.emitLoadRegTlsSlot(contextReg, tlsIdPlusOneReg);
        }
        else
        {
            emitLoadContextFromThreadSlot(codeGen, contextReg, slowPath);
        }

        // Both tests belong to one failure site and run the same cleanup.
        builder.emitCmpRegImm(contextReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, continueLabel);

        builder.emitCmpMemImm(contextReg, offsetof(Runtime::Context, hasError), ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, continueLabel);
        raisedLabel = builder.createLabel();
        builder.placeLabel(raisedLabel);
        SWC_RESULT(emitFallibleJump(codeGen));
        builder.placeLabel(slowPath);
    }

    const SymbolFunction* runtimeHasErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::HasErr);
    SWC_ASSERT(runtimeHasErr != nullptr);
    if (!runtimeHasErr)
        return raiseInternalCodeGenError(codeGen, "missing runtime helper '__hasErr'");

    const MicroReg hasErrReg = codeGen.nextVirtualIntRegister();
    SWC_RESULT(emitRuntimeCallWithDirectArgsToReg(codeGen, *runtimeHasErr, std::span<const MicroReg>{}, hasErrReg));
    builder.emitCmpRegImm(hasErrReg, ApInt(0, 64), MicroOpBits::B8);
    if (raisedLabel.isValid())
    {
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, raisedLabel);
    }
    else
    {
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, continueLabel);
        SWC_RESULT(emitFallibleJump(codeGen));
    }
    builder.placeLabel(continueLabel);
    return Result::Continue;
}

namespace
{
    Result emitFallibleWrapperPreNode(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        CodeGenNodePayload* payload = fallibleWrapperOwnerPayload(codeGen, nodeRef);
        if (!payload || !isHandledFallibleContext(payload->fallibleWrapperTokenId))
            return Result::Continue;

        MicroBuilder& builder      = codeGen.builder();
        payload->fallibleFailLabel = builder.createLabel();
        payload->fallibleDoneLabel = builder.createLabel();

        const CodeGenLoweringPayload* lowering = codeGen.loweringPayload(nodeRef);
        if (lowering && lowering->errHandlerOwnerSym)
        {
            const SymbolVariable& handlerOwner = *lowering->errHandlerOwnerSym;
            const MicroReg        ownerReg     = codeGen.resolveLocalStackPayload(handlerOwner).reg;
            const uint32_t        sizeOf       = CodeGenFunctionHelpers::checkedTypeSizeInBytes(codeGen, codeGen.typeMgr().get(handlerOwner.typeRef()));
            CodeGenMemoryHelpers::emitMemZero(codeGen, ownerReg, sizeOf);
        }

        codeGen.pushDeferScope(nodeRef);

        if (payload->fallibleWrapperTokenId == TokenId::KwdAssume && !payload->hasRuntimeSafety(Runtime::SafetyWhat::Assume))
            return Result::Continue;

        const SymbolFunction* runtimePushErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::PushErr);
        SWC_ASSERT(runtimePushErr != nullptr);
        if (!runtimePushErr)
            return raiseInternalCodeGenError(codeGen, "missing runtime helper '__pushErr'", nodeRef);
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *runtimePushErr, std::span<const MicroReg>{}));

        // Return, break and continue bypass the wrapper's normal completion. Restore its
        // outer error frame after the body's cleanup, just as on ordinary success.
        codeGen.registerErrorScopePop();

        return Result::Continue;
    }
}

namespace
{
    AstNodeRef catchOperandRef(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        const auto* expression = codeGen.node(nodeRef).safeCast<AstErrorManagementExpr>();
        AstNodeRef  operandRef = expression ? expression->nodeExprRef : AstNodeRef::invalid();
        while (operandRef.isValid())
        {
            const auto* paren = codeGen.node(codeGen.resolvedNodeRef(operandRef)).safeCast<AstParenExpr>();
            if (!paren)
                break;
            operandRef = paren->nodeExprRef;
        }

        return operandRef;
    }

    bool catchOperandOwnsValue(CodeGen& codeGen, AstNodeRef operandRef)
    {
        return codeGen.payload(operandRef).ownsValue || CodeGenFunctionHelpers::isOwnedCallResult(codeGen, operandRef);
    }

    // The temporary where 'catch' joins its operand and its fallback, when the value has hooks. An
    // operand that builds its value already did so in this slot, unless a declaration or a return
    // gave it the final place: that place then owns the value, and there is no slot.
    SymbolVariable* catchOwnedSlot(CodeGen& codeGen, AstNodeRef nodeRef, TypeRef resultType)
    {
        const AstNodeRef operandRef = catchOperandRef(codeGen, nodeRef);
        if (operandRef.isInvalid() || !SemaHelpers::typeHasLifecycle(codeGen.ctx(), resultType))
            return nullptr;

        SymbolVariable*           storage = nullptr;
        const CodeGenNodePayload& operand = codeGen.payload(operandRef);
        if (!catchOperandOwnsValue(codeGen, operandRef))
            storage = codeGen.runtimeStorageSymbol(codeGen.node(nodeRef).cast<AstErrorManagementExpr>().nodeExprRef);
        else if (operand.runtimeStorageSym || operand.runtimeStorageOverridden)
            storage = operand.runtimeStorageSym;
        else
            storage = codeGen.runtimeStorageSymbol(operandRef);

        return storage && CodeGenFunctionHelpers::isValueTemporary(codeGen, operandRef, *storage) ? storage : nullptr;
    }

    // The slot owns the value on success as it does on failure: an operand that only names a place
    // is copied into it.
    Result emitCatchOperandResult(CodeGen& codeGen, AstNodeRef nodeRef, const CodeGenNodePayload& resultPayload, const CodeGenNodePayload& operandPayload, TypeRef resultType, const SymbolVariable* slot)
    {
        MicroBuilder& builder   = codeGen.builder();
        const bool    ownsValue = !slot || catchOperandOwnsValue(codeGen, catchOperandRef(codeGen, nodeRef));
        if (ownsValue && operandPayload.isAddress())
        {
            builder.emitLoadRegReg(resultPayload.reg, operandPayload.reg, MicroOpBits::B64);
            return Result::Continue;
        }

        builder.emitLoadRegReg(resultPayload.reg, codeGen.resolveLocalStackPayload(*slot, false).reg, MicroOpBits::B64);
        SWC_RESULT(emitPayloadToAddress(codeGen, resultPayload.reg, operandPayload, resultType));
        if (!ownsValue && codeGen.hasLifecycle(resultType, CodeGen::LifecycleKind::PostCopy))
            SWC_RESULT(codeGen.emitLifecycle(resultType, CodeGen::LifecycleKind::PostCopy, resultPayload.reg));

        return Result::Continue;
    }

    Result emitFallibleWrapperPostNode(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        CodeGenNodePayload* payload = fallibleWrapperOwnerPayload(codeGen, nodeRef);
        if (!payload || !payload->fallibleFailLabel.isValid() || !isHandledFallibleContext(payload->fallibleWrapperTokenId))
            return Result::Continue;

        const FallibleHandlerKind kind           = fallibleHandlerKind(payload->fallibleWrapperTokenId);
        const AstNodeRef          ownerRef       = payload->fallibleWrapperOwnerRef.isValid() ? payload->fallibleWrapperOwnerRef : nodeRef;
        const TypeRef             resultType     = codeGen.transparentPayloadTypeRef();
        const bool                hasResult      = resultType.isValid() && resultType != codeGen.typeMgr().typeVoid();
        const bool                hasFallthrough = !codeGen.currentInstructionBlocksFallthrough();
        const AstNodeRef          parentRef      = codeGen.visit().parentNodeRef(0);
        const bool                isDiscarded    = parentRef.isValid() && codeGen.node(parentRef).is(AstNodeId::DiscardExpr);
        MicroBuilder&             builder        = codeGen.builder();
        SymbolVariable*           catchSlot      = nullptr;
        SWC_ASSERT(kind != FallibleHandlerKind::None);

        if (hasResult && kind == FallibleHandlerKind::Catch)
        {
            CodeGenNodePayload& resultPayload = codeGen.payload(nodeRef);
            catchSlot                         = isDiscarded ? nullptr : catchOwnedSlot(codeGen, nodeRef, resultType);
            if (resultPayload.isAddress() || catchSlot)
            {
                // The operand can share its address register with a local, or even the
                // stack base. Catch rebinds its result on failure; keep that join private.
                const CodeGenNodePayload operandPayload = resultPayload;
                resultPayload.reg                       = codeGen.nextVirtualIntRegister();
                resultPayload.setIsAddress();
                if (hasFallthrough)
                    SWC_RESULT(emitCatchOperandResult(codeGen, nodeRef, resultPayload, operandPayload, resultType, catchSlot));
            }
        }

        const CodeGenLoweringPayload* lowering = codeGen.loweringPayload(ownerRef);
        if (hasFallthrough)
        {
            if (hasResult && isDiscarded)
            {
                // Only success constructed a result. Destroy it before joining the failure
                // path, which may have no result at all, including for non-defaultable types.
                SWC_RESULT(emitDiscardedCallResult(codeGen, nodeRef, resultType));
            }

            SWC_RESULT(emitFallibleCleanup(codeGen, kind, ownerRef, false));
            if (kind == FallibleHandlerKind::Catch)
                codeGen.registerImplicitDrop(*lowering->errHandlerOwnerSym);
        }

        SWC_RESULT(codeGen.popDeferScope());

        if (hasFallthrough && !codeGen.currentInstructionBlocksFallthrough())
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, payload->fallibleDoneLabel);

        builder.placeLabel(payload->fallibleFailLabel);
        if (kind == FallibleHandlerKind::Catch)
        {
            if (!lowering || !lowering->errHandlerOwnerSym)
                return raiseInternalCodeGenError(codeGen, "missing catch error owner", nodeRef);

            // Failure jumps past the success cleanup. Give the handler its own ordinary scope so
            // return, fail and break release the handled record as well as normal fallthrough.
            codeGen.pushDeferScope(ownerRef);
            codeGen.registerImplicitDrop(*lowering->errHandlerOwnerSym);
        }

        SWC_RESULT(emitFallibleCleanup(codeGen, kind, ownerRef, true));
        const auto*      expression  = codeGen.node(ownerRef).safeCast<AstErrorManagementExpr>();
        const AstNodeRef fallbackRef = expression ? expression->nodeFallbackRef : AstNodeRef::invalid();

        const bool writesFallback = fallbackRef.isValid() && codeGen.node(fallbackRef).isNot(AstNodeId::EmbeddedBlock);
        if (hasResult && kind == FallibleHandlerKind::Catch && writesFallback)
        {
            const CodeGenNodePayload& resultPayload = codeGen.payload(nodeRef);
            const SymbolVariable*     resultStorage = resultPayload.runtimeStorageSym;

            // The wrapper shares its payload slot with a contextual conversion. That slot
            // can name the conversion's smaller result buffer while its register still
            // addresses the operand. Reconstruct the operand's address on failure.
            const SymbolVariable* operandStorage = codeGen.payload(expression->nodeExprRef).runtimeStorageSym;
            if (!operandStorage)
                operandStorage = codeGen.runtimeStorageSymbol(expression->nodeExprRef);
            if (catchSlot)
                resultStorage = catchSlot;
            else if (operandStorage)
                resultStorage = operandStorage;

            // An inlined callee whose only exit is fail emits no success-path definition
            // of the result register. Define its address here too, from the local stack
            // base that dominates both paths, before writing the explicit fallback.
            MicroReg        directReturnReg = MicroReg::invalid();
            SymbolVariable* directReturnSym = nullptr;
            if (resultPayload.isAddress() && CodeGenFunctionHelpers::tryUseDirectReturnStorage(codeGen, nodeRef, resultType, directReturnReg, directReturnSym))
            {
                // The failed call may have targeted the caller's return buffer. Its
                // success-only result register cannot supply that address on failure.
                builder.emitLoadRegReg(resultPayload.reg, directReturnReg, MicroOpBits::B64);
            }
            else if (resultPayload.isAddress() && resultStorage && codeGen.localStackBaseReg().isValid() &&
                     resultStorage->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack))
            {
                builder.emitLoadAddressRegMem(resultPayload.reg, codeGen.localStackBaseReg(), resultStorage->offset(), MicroOpBits::B64);
            }
            else if (resultPayload.isAddress() && resultStorage && CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *resultStorage))
            {
                // A declaration initialized by the call can live in the caller's return
                // buffer. The callee hands that address back only when it succeeds.
                const CodeGenNodePayload storagePayload = CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, *resultStorage);
                SWC_ASSERT(storagePayload.isAddress());
                builder.emitLoadRegReg(resultPayload.reg, storagePayload.reg, MicroOpBits::B64);
            }
        }

        // A captured view and its owner exist only on the failure path. Register their
        // cleanup in the handler scope so every handler exit releases the payload.
        if (lowering && lowering->errBindingSym)
        {
            const SymbolFunction* clearErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::ClearErr);
            if (!clearErr || !lowering->errOwnerSym)
                return raiseInternalCodeGenError(codeGen, "missing catch capture owner or runtime helper '__clearErr'", nodeRef);

            codeGen.initializeLocalStorageAtScopeEntry(*lowering->errBindingSym);
            codeGen.initializeLocalStorageAtScopeEntry(*lowering->errOwnerSym);

            const MicroReg args[] = {
                codeGen.resolveLocalStackPayload(*lowering->errBindingSym).reg,
                codeGen.resolveLocalStackPayload(*lowering->errOwnerSym).reg,
            };
            SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *clearErr, args));
            codeGen.registerImplicitDrop(*lowering->errOwnerSym);
        }

        const SymbolVariable* const errSym = lowering ? lowering->errBindingSym : nullptr;
        if (errSym)
        {
            const SymbolFunction* bindErr = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::BindErr);
            if (!bindErr || !lowering->errOwnerSym)
                return raiseInternalCodeGenError(codeGen, "missing catch capture owner or runtime helper '__bindErr'", nodeRef);

            const MicroReg args[] = {
                codeGen.resolveLocalStackPayload(*errSym).reg,
                codeGen.resolveLocalStackPayload(*lowering->errOwnerSym).reg,
            };
            SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *bindErr, args));
        }

        // The operand's handler is finished. Errors raised by its fallback go outward.
        payload->fallibleFailLabel = MicroLabelRef::invalid();

        // 'catch e orelse V': evaluated on the failure path only, after the capture is bound so
        // 'V' can read the name 'as e' gives the error. It writes the result slot the success value inherited, joining both
        // paths.
        if (fallbackRef.isValid())
        {
            SWC_RESULT(codeGen.emitNodeNow(fallbackRef, true));
            if (isDiscarded && writesFallback)
                SWC_RESULT(emitDiscardedCallResult(codeGen, fallbackRef, resultType));
            else if (writesFallback)
                SWC_RESULT(assignFallbackResult(codeGen, codeGen.payload(nodeRef), fallbackRef, resultType));
        }

        // 'catch e { H }': the anonymous lazy handler runs here (failure path only).
        if (codeGen.node(ownerRef).is(AstNodeId::ErrorManagementStmt))
        {
            const AstNodeRef handlerRef = codeGen.node(ownerRef).cast<AstErrorManagementStmt>().nodeHandlerRef;
            if (handlerRef.isValid())
                SWC_RESULT(codeGen.emitNodeNow(handlerRef));
        }

        // Both owners release their references when the handler ends.
        if (kind == FallibleHandlerKind::Catch)
            SWC_RESULT(codeGen.popDeferScope());

        builder.placeLabel(payload->fallibleDoneLabel);
        clearFallibleWrapperPayload(*payload);

        // Both paths left a value in the slot. The consumer takes it, or it ends here.
        if (catchSlot)
        {
            codeGen.payload(nodeRef).setRuntimeStorageSymbol(catchSlot);
            if (codeGen.hasLifecycle(resultType, CodeGen::LifecycleKind::Drop))
                codeGen.registerTemporaryDrop(nodeRef, resultType, *catchSlot);
        }

        return Result::Continue;
    }
}

Result AstFunctionDecl::codeGenPostNode(CodeGen& codeGen) const
{
    return codeGenFunctionLikePostNode(codeGen, codeGen.curNodeRef(), nodeBodyRef, hasFlag(AstFunctionFlagsE::Short));
}

Result AstFunctionExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const AstNodeRef declRef = resolvedFunctionLikeDeclRef(codeGen, codeGen.curNodeRef());
    if (!isActiveFunctionRoot(codeGen, declRef))
    {
        const auto&               symFunc = functionExprSymbol(codeGen, declRef);
        const SemaNodeView        view    = codeGen.curViewType();
        const CodeGenNodePayload& payload = codeGen.setPayloadValue(declRef, view.typeRef());
        MicroBuilder&             builder = codeGen.builder();
        builder.emitLoadRegPtrReloc(payload.reg, 0, ConstantRef::invalid(), &symFunc);
        return Result::Continue;
    }

    const bool hasExpressionBody = nodeBodyRef.isValid() && codeGen.node(nodeBodyRef).isNot(AstNodeId::EmbeddedBlock);
    return codeGenFunctionLikePostNode(codeGen, declRef, nodeBodyRef, hasExpressionBody);
}

Result AstClosureExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const AstNodeRef declRef = resolvedFunctionLikeDeclRef(codeGen, codeGen.curNodeRef());
    if (!isActiveFunctionRoot(codeGen, declRef))
    {
        const auto&        symFunc = functionExprSymbol(codeGen, declRef);
        const SemaNodeView view    = codeGen.curViewType();
        return emitClosureExprValue(codeGen, declRef, symFunc, view.typeRef());
    }

    const bool hasExpressionBody = nodeBodyRef.isValid() && codeGen.node(nodeBodyRef).isNot(AstNodeId::EmbeddedBlock);
    return codeGenFunctionLikePostNode(codeGen, declRef, nodeBodyRef, hasExpressionBody);
}

Result AstReturnStmt::codeGenPostNode(CodeGen& codeGen) const
{
    if (codeGen.frame().hasCurrentInlineContext())
    {
        const CodeGenFrame::InlineContext& inlineCtx = codeGen.frame().currentInlineContext();
        SWC_ASSERT(inlineCtx.payload != nullptr);
        if (!inlineCtx.payload->returnsToCallerSite())
            return emitInlineReturn(codeGen, *inlineCtx.payload, nodeExprRef);
    }

    if (isFunctionDeclOf(codeGen, AstNodeId::CompilerRunBlock))
        return emitCompilerRunBlockReturn(codeGen, nodeExprRef);

    return emitFunctionReturn(codeGen, codeGen.function(), nodeExprRef);
}

Result AstErrorManagementExpr::codeGenPreNodeChild(CodeGen& codeGen, const AstNodeRef& childRef) const
{
    // 'catch e orelse V': the fallback is generated lazily inside the failure block. Compare
    // resolved nodes: an inlined fallback call is visited through its substitute.
    const AstNodeRef resolvedChildRef = codeGen.resolvedNodeRef(childRef);
    if (nodeFallbackRef.isValid() && resolvedChildRef == codeGen.resolvedNodeRef(nodeFallbackRef))
        return Result::SkipChildren;

    const AstNodeRef managedExprRef = codeGen.resolvedNodeRef(nodeExprRef);
    if (resolvedChildRef == managedExprRef)
        SWC_RESULT(emitFallibleWrapperPreNode(codeGen, codeGen.curNodeRef()));

    return Result::Continue;
}

Result AstErrorManagementExpr::codeGenPostNode(CodeGen& codeGen) const
{
    SWC_RESULT(emitNotNullRuntimeSafety(codeGen, codeGen.curNodeRef(), nodeExprRef));
    SymbolVariable*     operandStorage = codeGen.payload(nodeExprRef).runtimeStorageSym;
    CodeGenNodePayload& payload        = codeGen.inheritPayload(codeGen.curNodeRef(), nodeExprRef, codeGen.transparentPayloadTypeRef());
    const TokenId       kind           = codeGen.token(codeRef()).id;
    // A contextual cast can share the wrapper's payload. Until it runs, the address
    // and its pending drop still belong to the operand's storage.
    if ((kind == TokenId::KwdTry || kind == TokenId::KwdExpect || kind == TokenId::KwdAssume) && payload.isAddress() && operandStorage && codeGen.hasTemporaryDrop(*operandStorage))
        payload.setRuntimeStorageSymbol(operandStorage);
    return emitFallibleWrapperPostNode(codeGen, codeGen.curNodeRef());
}

Result AstErrorManagementStmt::codeGenPreNodeChild(CodeGen& codeGen, const AstNodeRef& childRef) const
{
    // 'catch e { H }': skip the handler in the normal traversal so it is not emitted on the
    // success path; it is generated lazily inside the failure block instead.
    // Compare resolved nodes: an inlined 'do call()' is visited through its substitute.
    const AstNodeRef resolvedChildRef = codeGen.resolvedNodeRef(childRef);
    if (nodeHandlerRef.isValid() && resolvedChildRef == codeGen.resolvedNodeRef(nodeHandlerRef))
        return Result::SkipChildren;

    const AstNodeRef managedBodyRef = codeGen.resolvedNodeRef(nodeBodyRef);
    if (resolvedChildRef == managedBodyRef)
        SWC_RESULT(emitFallibleWrapperPreNode(codeGen, codeGen.curNodeRef()));

    return Result::Continue;
}

Result AstErrorManagementStmt::codeGenPostNode(CodeGen& codeGen)
{
    return emitFallibleWrapperPostNode(codeGen, codeGen.curNodeRef());
}

Result AstFailExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const TypeRef resultTypeRef = codeGen.curViewType().typeRef();
    if (resultTypeRef.isValid() && resultTypeRef != codeGen.typeMgr().typeVoid())
    {
        // Enclosing expressions still need a typed payload while being lowered, but
        // the failure jump makes every use unreachable. There is no value to fill.
        if (usesAddressBackedFallibleExprResult(codeGen, resultTypeRef))
            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), codeGen.runtimeStorageAddressReg(codeGen.curNodeRef()), resultTypeRef);
        else
            codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
    }

    const SemaNodeView        exprView    = codeGen.viewType(nodeExprRef);
    const CodeGenNodePayload& exprPayload = codeGen.payload(nodeExprRef);
    const TypeRef             exprTypeRef = exprView.typeRef();
    const MicroReg            storageReg  = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
    SWC_RESULT(emitPayloadToAddress(codeGen, storageReg, exprPayload, exprTypeRef));

    SymbolFunction* runtimeSetErrRaw = runtimeFunctionByKind(codeGen, IdentifierManager::RuntimeFunctionKind::SetErrRaw);
    SWC_ASSERT(runtimeSetErrRaw != nullptr);
    if (!runtimeSetErrRaw)
        return raiseInternalCodeGenError(codeGen, "missing runtime helper '__setErrRaw'", codeGen.curNodeRef());

    ConstantRef typeInfoCstRef = ConstantRef::invalid();
    SWC_RESULT(codeGen.cstMgr().makeTypeInfo(codeGen.sema(), typeInfoCstRef, exprTypeRef, nodeExprRef));

    CodeGenNodePayload typeInfoPayload;
    const TypeRef      typeInfoTypeRef = runtimeSetErrRaw->parameters()[1]->typeRef();
    if (!CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, typeInfoPayload, typeInfoTypeRef, typeInfoCstRef))
        return raiseInternalCodeGenError(codeGen, "cannot materialize the 'fail' value type info payload", codeGen.curNodeRef());

    const std::array args = {storageReg, typeInfoPayload.reg};
    SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *runtimeSetErrRaw, args));
    return CodeGenCallHelpers::emitFallibleFailureJump(codeGen);
}

SWC_END_NAMESPACE();
