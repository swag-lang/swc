#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/RuntimeAllocator.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenGlobalVariablePayload.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenReferenceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNode.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCallArgument.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/ApInt.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result raiseInternalCallCodeGenError(CodeGen& codeGen, std::string_view because, AstNodeRef nodeRef = AstNodeRef::invalid())
    {
        SWC_ASSERT(!because.empty());

        AstNodeRef errorNodeRef = nodeRef.isValid() ? codeGen.resolvedNodeRef(nodeRef) : AstNodeRef::invalid();
        if (errorNodeRef.isInvalid())
            errorNodeRef = codeGen.resolvedNodeRef(codeGen.curNodeRef());
        if (errorNodeRef.isInvalid())
            errorNodeRef = codeGen.function().declNodeRef();
        SWC_ASSERT(errorNodeRef.isValid());

        return CodeGenFunctionHelpers::raiseInternalFailure(codeGen, errorNodeRef, SemaError::ReportLocation::Token, because);
    }

    void appendUniqueCandidateRef(SmallVector<AstNodeRef>& outCandidateRefs, const AstNodeRef candidateRef)
    {
        if (candidateRef.isInvalid())
            return;

        if (std::ranges::find(outCandidateRefs, candidateRef) == outCandidateRefs.end())
            outCandidateRefs.push_back(candidateRef);
    }

    std::optional<CodeGenNodePayload> tryResolveVariableSymbolPayload(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        // A variable argument can be backed by several storage classes depending on
        // how sema lowered it. Keep this resolution centralized so call lowering can
        // reason about "address vs value" without duplicating storage rules.
        if (symVar.isClosureCapture())
            return CodeGenFunctionHelpers::resolveClosureCapturePayload(codeGen, symVar);

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
            return CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, symVar);

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, codeGen.function(), symVar);

        if (const auto* payload = codeGen.variablePayload(symVar))
            return *payload;

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) ||
            (codeGen.localStackBaseReg().isValid() && symVar.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal)))
            return codeGen.resolveLocalStackPayload(symVar);

        if (symVar.hasGlobalStorage())
        {
            CodeGenNodePayload payload = CodeGenMemoryHelpers::globalVariableAddressPayload(codeGen, symVar);
            return payload;
        }

        return std::nullopt;
    }

    std::optional<CodeGenNodePayload> tryResolveVariableViewPayload(CodeGen& codeGen, const SemaNodeView& view)
    {
        const auto* symVar = view.sym() ? view.sym()->safeCast<SymbolVariable>() : nullptr;
        if (!symVar)
            return std::nullopt;
        return tryResolveVariableSymbolPayload(codeGen, *symVar);
    }

    Result resolveSelectedCallFunction(CodeGen& codeGen, AstNodeRef calleeRef, SymbolFunction* selectedFunction, SymbolFunction*& outCalledFunction)
    {
        outCalledFunction = nullptr;

        // A special-operation lowering already knows which function it selected and hands it
        // over directly. It must NOT publish it on the node instead: writing a payload on a
        // node sema has substituted replaces the substitution record, and the node then stops
        // resolving to its replacement for the rest of code generation.
        if (selectedFunction)
        {
            outCalledFunction = selectedFunction;
            return Result::Continue;
        }

        // Prefer the active view, but keep stored/resolved fallbacks. Inlining,
        // auto-members and substitutions can move the selected symbol away from the
        // surface callee node while preserving it in NodePayload.
        if (SymbolFunction* calledFunction = CodeGenCallHelpers::selectedCallFunction(codeGen, codeGen.curNodeRef()))
        {
            outCalledFunction = calledFunction;
            return Result::Continue;
        }

        const SemaNodeView storedCallView = codeGen.sema().viewStored(codeGen.curNodeRef(), SemaNodeViewPartE::Symbol);
        if (SymbolFunction* calledFunction = storedCallView.singleFunction())
        {
            outCalledFunction = calledFunction;
            return Result::Continue;
        }

        if (calleeRef.isValid())
        {
            const SemaNodeView calleeView = codeGen.viewNodeSymbolList(calleeRef);
            if (SymbolFunction* calledFunction = calleeView.singleFunction())
            {
                outCalledFunction = calledFunction;
                return Result::Continue;
            }

            const SemaNodeView storedCalleeView = codeGen.sema().viewStored(calleeRef, SemaNodeViewPartE::Symbol);
            if (SymbolFunction* calledFunction = storedCalleeView.singleFunction())
            {
                outCalledFunction = calledFunction;
                return Result::Continue;
            }

            const AstNodeRef resolvedCalleeRef = codeGen.resolvedNodeRef(calleeRef);
            if (resolvedCalleeRef.isValid() && resolvedCalleeRef != calleeRef)
            {
                const SemaNodeView resolvedCalleeView = codeGen.sema().viewStored(resolvedCalleeRef, SemaNodeViewPartE::Symbol);
                if (SymbolFunction* calledFunction = resolvedCalleeView.singleFunction())
                {
                    outCalledFunction = calledFunction;
                    return Result::Continue;
                }
            }
        }

        return raiseInternalCallCodeGenError(codeGen, "missing bound function symbol for call expression", calleeRef);
    }

    AstNodeRef resolvePreparedArgSourceRef(CodeGen& codeGen, AstNodeRef argRef)
    {
        AstNodeRef sourceRef = codeGen.resolvedNodeRef(argRef);
        if (sourceRef.isInvalid())
            sourceRef = argRef;
        return SemaHelpers::resolveTransparentExprSourceRef(codeGen.sema(), sourceRef);
    }

    TypeRef resolveUntypedVariadicArgTypeRef(CodeGen& codeGen, const CodeGenNodePayload& argPayload, AstNodeRef argRef)
    {
        const TypeRef argTypeRef = CodeGenExprView::payloadTypeRef(codeGen, argPayload, argRef);
        if (argTypeRef.isValid() && !codeGen.ctx().typeMgr().get(argTypeRef).isAnyVariadic())
            return argTypeRef;

        const AstNodeRef sourceRef = resolvePreparedArgSourceRef(codeGen, argRef);
        if (sourceRef.isInvalid())
            return argTypeRef;

        const TypeRef sourceTypeRef = codeGen.viewType(sourceRef).typeRef();
        if (sourceTypeRef.isValid())
            return sourceTypeRef;

        const TypeRef storedSourceTypeRef = codeGen.sema().viewStored(sourceRef, SemaNodeViewPartE::Type).typeRef();
        if (storedSourceTypeRef.isValid())
            return storedSourceTypeRef;

        return argTypeRef;
    }

    TypeRef concretizeUntypedVariadicRuntimeTypeRef(CodeGen& codeGen, TypeRef argTypeRef)
    {
        if (!argTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& argType = codeGen.ctx().typeMgr().get(argTypeRef);
        if (argType.isIntUnsized())
        {
            TypeInfo::Sign sign = argType.payloadIntSign();
            if (sign == TypeInfo::Sign::Unknown)
                sign = TypeInfo::Sign::Signed;
            return codeGen.typeMgr().typeInt(64, sign);
        }

        if (argType.isFloatUnsized())
            return codeGen.typeMgr().typeF64();

        return argTypeRef;
    }

    bool isImplicitMethodReceiverArgument(CodeGen& codeGen, AstNodeRef argRef)
    {
        const AstNodeRef sourceRef = resolvePreparedArgSourceRef(codeGen, argRef);
        if (sourceRef.isInvalid())
            return false;

        const Symbol* symbol = codeGen.viewSymbol(sourceRef).sym();
        if (!symbol)
            symbol = codeGen.sema().viewStored(sourceRef, SemaNodeViewPartE::Symbol).sym();
        return symbol && symbol->idRef() == codeGen.sema().idMgr().predefined(IdentifierManager::PredefinedName::Me);
    }

    void dereferenceConstUntypedVariadicArgument(CodeGen& codeGen, CodeGenNodePayload& ioPayload, TypeRef& ioTypeRef, AstNodeRef argRef)
    {
        const TypeInfo& argType       = codeGen.typeMgr().get(ioTypeRef);
        const TypeInfo& referenceType = argType.unwrapAliasTypeOrSelf(codeGen.ctx());

        // The implicit receiver keeps its address identity for variadic APIs. Other const
        // references and const non-null value pointers represent borrowed values and are
        // boxed as their pointees.
        const bool borrowsValue = referenceType.isReferenceOrNonNullValuePointer();
        if (!borrowsValue || !referenceType.isConst() || isImplicitMethodReceiverArgument(codeGen, argRef))
            return;

        if (referenceType.isReference())
        {
            TypeRef payloadTypeRef = referenceType.typeRef();
            CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, ioPayload, payloadTypeRef);
            ioTypeRef         = payloadTypeRef;
            ioPayload.typeRef = ioTypeRef;
            return;
        }

        // The pointer VALUE is the pointee's address: load it when the payload still holds
        // the pointer's own storage, then continue as an address payload of the pointee.
        MicroReg pointeeAddressReg = ioPayload.reg;
        if (ioPayload.isAddress())
        {
            pointeeAddressReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegMem(pointeeAddressReg, ioPayload.reg, 0, MicroOpBits::B64);
        }

        ioTypeRef = referenceType.payloadTypeRef();
        ioPayload.setIsAddress();
        ioPayload.reg     = pointeeAddressReg;
        ioPayload.typeRef = ioTypeRef;
    }

    std::optional<CodeGenNodePayload> resolveVariableArgumentPayload(CodeGen& codeGen, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return std::nullopt;

        // Prepared arguments may be wrappers (named arg, transparent expr, substitute).
        // Walk the small set of likely source refs instead of assuming the syntax node
        // is also the storage node.
        SmallVector<AstNodeRef> candidateRefs;
        appendUniqueCandidateRef(candidateRefs, argRef);
        appendUniqueCandidateRef(candidateRefs, codeGen.resolvedNodeRef(argRef));
        appendUniqueCandidateRef(candidateRefs, resolvePreparedArgSourceRef(codeGen, argRef));
        if (!candidateRefs.empty())
            appendUniqueCandidateRef(candidateRefs, codeGen.resolvedNodeRef(candidateRefs.back()));

        for (const AstNodeRef candidateRef : candidateRefs)
        {
            if (const auto payload = tryResolveVariableViewPayload(codeGen, codeGen.viewSymbol(candidateRef)))
                return payload;

            if (const auto payload = tryResolveVariableViewPayload(codeGen, codeGen.sema().viewStored(candidateRef, SemaNodeViewPartE::Symbol)))
                return payload;
        }

        return std::nullopt;
    }
    ABICall::PreparedArgKind abiPreparedArgKind(CallArgumentPassKind passKind)
    {
        switch (passKind)
        {
            case CallArgumentPassKind::Direct:
                return ABICall::PreparedArgKind::Direct;

            case CallArgumentPassKind::InterfaceObject:
                return ABICall::PreparedArgKind::InterfaceObject;

            default:
                SWC_UNREACHABLE();
        }
    }

    void setPayloadStorageKind(CodeGenNodePayload& payload, bool isIndirect)
    {
        if (isIndirect)
            payload.setIsAddress();
        else
            payload.setIsValue();
    }

    const TypeInfo* resolveNormalizedArgType(CodeGen& codeGen, const SymbolVariable* param, const SemaNodeView& argView)
    {
        const TypeRef paramTypeRef = param ? param->typeRef() : TypeRef::invalid();
        if (paramTypeRef.isInvalid())
            return argView.type();

        const TypeInfo& paramType = codeGen.typeMgr().get(paramTypeRef);
        return paramType.isAnyVariadic() ? argView.type() : &paramType;
    }

    TypeRef resolveConstantMaterializationTypeRef(CodeGen& codeGen, const TypeInfo* normalizedType, ConstantRef cstRef)
    {
        if (!normalizedType)
            return TypeRef::invalid();

        const TypeRef normalizedTypeRef = normalizedType->typeRef();
        if (!cstRef.isValid() || !normalizedType->isReference())
            return normalizedTypeRef;

        const ConstantValue& cst = codeGen.cstMgr().get(cstRef);
        if (cst.isNull() || cst.isAnyPointer())
            return normalizedTypeRef;

        const TypeRef pointeeTypeRef = normalizedType->payloadTypeRef();
        return pointeeTypeRef.isValid() ? pointeeTypeRef : normalizedTypeRef;
    }

    void materializePreparedDirectScalarArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, const ABITypeNormalize::NormalizedType& normalizedArg)
    {
        if (normalizedArg.isIndirect || normalizedArg.isSystemVStorage())
            return;

        TaskContext&       ctx               = codeGen.ctx();
        const TypeManager& typeMgr           = ctx.typeMgr();
        MicroBuilder&      builder           = codeGen.builder();
        const TypeRef      normalizedTypeRef = normalizedType.typeRef();
        if (normalizedType.isReference())
            return;

        const TypeInfo& dstType = normalizedType.unwrapAliasTypeOrSelf(ctx);

        if (argPayload.typeRef.isValid() && dstType.isFloat())
        {
            const TypeInfo& srcTypeInfo = typeMgr.get(argPayload.typeRef);
            const TypeInfo& srcType     = srcTypeInfo.unwrapAliasTypeOrSelf(ctx);
            const auto      srcBits     = CodeGenTypeHelpers::numericOrBoolBits(srcType);
            const auto      dstBits     = CodeGenTypeHelpers::numericOrBoolBits(dstType);

            if (srcType.isIntLike() && srcBits != MicroOpBits::Zero && dstBits != MicroOpBits::Zero)
            {
                MicroReg srcReg = argPayload.reg;
                if (argPayload.isAddress())
                {
                    srcReg = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegMem(srcReg, argPayload.reg, 0, srcBits);
                }

                const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
                CodeGenMemoryHelpers::emitConvertIntToFloat(codeGen, dstReg, srcReg, srcBits, dstBits, !srcType.isIntSigned());
                argPayload.reg     = dstReg;
                argPayload.typeRef = normalizedTypeRef;
                argPayload.setIsValue();
                return;
            }

            if (srcType.isFloat() && srcBits != MicroOpBits::Zero && dstBits != MicroOpBits::Zero)
            {
                MicroReg srcReg = argPayload.reg;
                if (argPayload.isAddress())
                {
                    srcReg = codeGen.nextVirtualFloatRegister();
                    builder.emitLoadRegMem(srcReg, argPayload.reg, 0, srcBits);
                }

                if (srcBits == dstBits)
                {
                    argPayload.reg     = srcReg;
                    argPayload.typeRef = normalizedTypeRef;
                    argPayload.setIsValue();
                    return;
                }

                const MicroReg dstReg = codeGen.nextVirtualFloatRegister();
                builder.emitClearReg(dstReg, dstBits);
                builder.emitOpBinaryRegReg(dstReg, srcReg, MicroOp::ConvertFloatToFloat, srcBits);
                argPayload.reg     = dstReg;
                argPayload.typeRef = normalizedTypeRef;
                argPayload.setIsValue();
                return;
            }
        }

        if (!argPayload.isAddress())
            return;

        MicroReg dstReg   = MicroReg::invalid();
        auto     loadBits = MicroOpBits::Zero;
        if (normalizedArg.isFloat)
        {
            if (normalizedArg.numBits != 32 && normalizedArg.numBits != 64 && normalizedArg.numBits != 128)
                return;

            dstReg   = codeGen.nextVirtualFloatRegister();
            loadBits = microOpBitsFromBitWidth(normalizedArg.numBits);
        }
        else if (normalizedArg.numBits == 64 && normalizedType.sizeOf(codeGen.ctx()) == sizeof(uint64_t))
        {
            dstReg   = codeGen.nextVirtualIntRegister();
            loadBits = MicroOpBits::B64;
        }
        else
        {
            return;
        }

        builder.emitLoadRegMem(dstReg, argPayload.reg, 0, loadBits);
        argPayload.reg = dstReg;
        argPayload.setIsValue();
    }

    void materializePreparedReferenceArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, const ResolvedCallArgument& resolvedArg, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return;

        TaskContext&  ctx               = codeGen.ctx();
        const TypeRef normalizedTypeRef = normalizedType.typeRef();
        if (!normalizedType.isReference())
            return;

        if (argPayload.isAddress())
            return;

        const TypeRef sourceTypeRef = CodeGenExprView::payloadTypeRef(codeGen, argPayload, argRef);
        SWC_ASSERT(sourceTypeRef.isValid());
        const TypeInfo& sourceType = ctx.typeMgr().get(sourceTypeRef);
        if ((sourceType.isPointerOrReference() && !resolvedArg.bindsReferenceToValue) || argPayload.hasMaterializedPointerLikeValue())
            return;

        const CallConv&                        callConv         = CallConv::get(codeGen.function().callConvKind());
        const ABITypeNormalize::NormalizedType normalizedSource = ABITypeNormalize::normalize(ctx, callConv, sourceType, ABITypeNormalize::Usage::Argument);
        if (normalizedSource.isIndirect)
            return;

        const uint64_t rawSize = sourceType.sizeOf(ctx);
        SWC_ASSERT(rawSize == 1 || rawSize == 2 || rawSize == 4 || rawSize == 8);

        const CodeGenNodePayload* storedPayload = codeGen.safePayload(argRef);
        SWC_ASSERT(storedPayload != nullptr && storedPayload->runtimeStorageSym != nullptr);

        MicroBuilder&  builder     = codeGen.builder();
        const MicroReg storageReg  = codeGen.runtimeStorageAddressReg(argRef);
        const auto     storageBits = CodeGenTypeHelpers::bitsFromStorageSize(rawSize);
        builder.emitLoadMemReg(storageReg, 0, argPayload.reg, storageBits);

        // Reference parameters expect the pointee address itself as the ABI value.
        argPayload.reg     = storageReg;
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsValue();
    }

    struct PostCallTemporaryDrop
    {
        TypeRef  typeRef;
        MicroReg addressReg;
    };

    struct PreparedCallArguments
    {
        SmallVector<ABICall::PreparedArg>  args;
        SmallVector<PostCallTemporaryDrop> postCallDrops;
        uint32_t                           transientStackSize = 0;
    };

    struct MoveArgumentOrigin
    {
        AstNodeRef nodeRef;
        bool       ownsCastResult = false;
    };

    MoveArgumentOrigin moveArgumentOrigin(CodeGen& codeGen, AstNodeRef argRef)
    {
        AstNodeRef nodeRef = argRef;
        while (nodeRef.isValid())
        {
            const AstNode& node = codeGen.node(nodeRef);
            if (const auto* paren = node.safeCast<AstParenExpr>())
                nodeRef = paren->nodeExprRef;
            else if (const auto* wrapper = node.safeCast<AstErrorManagementExpr>())
            {
                const TokenId kind = codeGen.token(wrapper->codeRef()).id;
                if (kind != TokenId::KwdTry && kind != TokenId::KwdExpect)
                    return {nodeRef};

                nodeRef = wrapper->nodeExprRef;
            }
            else if (const auto* cast = node.safeCast<AstCastExpr>())
            {
                // A user conversion can borrow its input and build a separate result.
                // Only the result may transfer to the parameter.
                const auto* operation = codeGen.sema().semaPayload<CastSpecOpPayload>(nodeRef);
                if (operation && operation->kind == CastSpecialOpPayloadKind::OpCast && operation->calledFn)
                    return {nodeRef, !codeGen.typeMgr().get(operation->calledFn->returnTypeRef()).isReference()};

                const auto* lowering = codeGen.loweringPayload(nodeRef);
                if (lowering && lowering->ownsValue)
                    return {nodeRef, true};

                nodeRef = cast->nodeExprRef;
            }
            else if (const auto* asCast = node.safeCast<AstAsCastExpr>())
                nodeRef = asCast->nodeExprRef;
            else
                return {nodeRef};
        }

        return {argRef};
    }

    // A plain struct value bound to a '#move' parameter is passed as a temporary deep copy:
    // copy the value into the call-site storage, run 'opPostCopy', and pass the storage
    // address as the move reference. The temporary is dropped right after the call: a no-op
    // when the callee consumed it (the move-assign reset it), a real drop when it did not.
    // A value nobody else owns, an aggregate literal or a call result, is handed over as it
    // is: no copy hook runs, and the call-site storage takes over its pending drop.
    Result materializePreparedCopyToMoveArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, const ResolvedCallArgument& resolvedArg, AstNodeRef argRef, SmallVector<PostCallTemporaryDrop>& outPostCallDrops)
    {
        if (argRef.isInvalid() || !resolvedArg.bindsReferenceToValue)
            return Result::Continue;

        TaskContext&  ctx               = codeGen.ctx();
        const TypeRef normalizedTypeRef = normalizedType.typeRef();
        if (!normalizedType.isMoveReference())
            return Result::Continue;
        if (argPayload.hasMaterializedPointerLikeValue())
            return Result::Continue;

        const TypeRef   pointeeTypeRef = normalizedType.payloadTypeRef();
        const TypeInfo& storageType    = ctx.typeMgr().unwrapAliasEnumTypeOrSelf(ctx, pointeeTypeRef);
        const TypeRef   storageTypeRef = storageType.typeRef();
        if (!storageType.isStruct())
            return Result::Continue;

        const uint64_t rawSize = storageType.sizeOf(ctx);
        SWC_ASSERT(rawSize > 0 && rawSize <= std::numeric_limits<uint32_t>::max());
        const SymbolVariable* copyStorage = codeGen.runtimeStorageSymbol(argRef);
        SWC_ASSERT(copyStorage != nullptr);
        SWC_ASSERT(!copyStorage->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) || copyStorage->codeGenLocalSize() >= rawSize);
        SWC_UNUSED(copyStorage);

        const MoveArgumentOrigin origin         = moveArgumentOrigin(codeGen, argRef);
        const bool               ownedTemporary = origin.ownsCastResult ||
                                    CodeGenFunctionHelpers::isFreshAggregateLiteral(codeGen, origin.nodeRef) ||
                                    CodeGenFunctionHelpers::isOwnedCallResult(codeGen, origin.nodeRef);
        if (ownedTemporary)
        {
            const CodeGenNodePayload* originPayload = codeGen.safePayload(origin.nodeRef);
            const SymbolVariable*     storages[]    = {
                codeGen.runtimeStorageSymbol(argRef),
                argPayload.runtimeStorageSym,
                codeGen.runtimeStorageSymbol(origin.nodeRef),
                originPayload ? originPayload->runtimeStorageSym : nullptr,
            };
            for (const SymbolVariable* storage : storages)
            {
                if (storage && codeGen.hasTemporaryDrop(*storage))
                    codeGen.cancelTemporaryDrop(*storage);
            }
        }

        const MicroReg storageReg = codeGen.runtimeStorageAddressReg(argRef);
        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, storageReg, argPayload, static_cast<uint32_t>(rawSize));
        SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, storageTypeRef, storageReg));
        const CodeGenLifecycleKind entryKind = ownedTemporary ? CodeGenLifecycleKind::PostMove : CodeGenLifecycleKind::PostCopy;
        if (codeGen.hasLifecycle(storageTypeRef, entryKind))
            SWC_RESULT(codeGen.emitLifecycle(storageTypeRef, entryKind, storageReg));
        if (codeGen.hasLifecycle(storageTypeRef, CodeGenLifecycleKind::Drop))
            outPostCallDrops.push_back({storageTypeRef, storageReg});

        argPayload.reg     = storageReg;
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsValue();
        argPayload.markMaterializedPointerLikeValue();
        return Result::Continue;
    }

    uint32_t alignTransientCallStackSize(const CallConv& callConv, uint64_t size)
    {
        if (!size)
            return 0;

        const uint32_t stackAlignment = callConv.stackAlignment ? callConv.stackAlignment : 16;
        size                          = Math::alignUpU64(size, stackAlignment);
        SWC_ASSERT(size <= std::numeric_limits<uint32_t>::max());
        return static_cast<uint32_t>(size);
    }

    MicroReg reserveTransientCallStorage(CodeGen& codeGen, const CallConv& callConv, uint32_t sizeInBytes, uint32_t& outTransientStackSize)
    {
        const uint32_t stackSize = alignTransientCallStackSize(callConv, sizeInBytes);
        SWC_ASSERT(stackSize != 0);
        outTransientStackSize += stackSize;

        MicroBuilder&  builder    = codeGen.builder();
        const MicroReg storageReg = codeGen.nextVirtualIntRegister();
        CodeGenFunctionHelpers::emitStackPointerSubtract(codeGen, callConv, stackSize, storageReg);
        builder.emitLoadRegReg(storageReg, callConv.stackPointer, MicroOpBits::B64);
        return storageReg;
    }

    bool tryResolvePayloadRuntimeStorageAddress(CodeGen& codeGen, const CodeGenNodePayload& payload, MicroReg& outStorageReg)
    {
        outStorageReg          = MicroReg::invalid();
        const auto* storageSym = payload.runtimeStorageSym;
        if (!storageSym)
            return false;

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *storageSym))
        {
            const CodeGenNodePayload storagePayload = CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, *storageSym);
            SWC_ASSERT(storagePayload.isAddress());
            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if (storageSym->hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            const CodeGenNodePayload storagePayload = CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, codeGen.function(), *storageSym);
            if (!storagePayload.isAddress())
                return false;

            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if ((storageSym->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) ||
             (codeGen.localStackBaseReg().isValid() && storageSym->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))))
        {
            const CodeGenNodePayload storagePayload = codeGen.resolveLocalStackPayload(*storageSym);
            SWC_ASSERT(storagePayload.isAddress());
            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if (!storageSym->hasGlobalStorage())
            return false;

        CodeGenNodePayload storagePayload = CodeGenMemoryHelpers::globalVariableAddressPayload(codeGen, *storageSym);
        outStorageReg                     = storagePayload.reg;
        return outStorageReg.isValid();
    }

    bool tryResolvePreparedIndirectArgAddress(CodeGen& codeGen, CodeGenNodePayload& argPayload, TypeRef normalizedTypeRef, AstNodeRef argRef)
    {
        if (argPayload.isAddress())
            return true;

        MicroReg storageReg = MicroReg::invalid();
        if (tryResolvePayloadRuntimeStorageAddress(codeGen, argPayload, storageReg))
        {
            argPayload.reg     = storageReg;
            argPayload.typeRef = normalizedTypeRef;
            argPayload.setIsAddress();
            return true;
        }

        const AstNodeRef sourceRef = resolvePreparedArgSourceRef(codeGen, argRef);
        if (!sourceRef.isValid())
            return false;

        if (const auto sourcePayload = resolveVariableArgumentPayload(codeGen, sourceRef); sourcePayload && sourcePayload->isAddress())
        {
            argPayload.reg     = sourcePayload->reg;
            argPayload.typeRef = normalizedTypeRef;
            argPayload.setIsAddress();
            return true;
        }

        const SymbolVariable* sourceStorageSym = codeGen.runtimeStorageSymbol(sourceRef);
        if (sourceStorageSym == nullptr)
            return false;
        if (!sourceStorageSym->hasGlobalStorage() &&
            !CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *sourceStorageSym) &&
            !sourceStorageSym->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) &&
            !(codeGen.localStackBaseReg().isValid() && sourceStorageSym->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal)))
            return false;

        argPayload.reg     = codeGen.runtimeStorageAddressReg(sourceRef);
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsAddress();
        return true;
    }

    Result materializePreparedIndirectCopyArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const CallConv& callConv, TypeRef normalizedTypeRef, const ABITypeNormalize::NormalizedType& normalizedArg, AstNodeRef argRef, uint32_t& outTransientStackSize)
    {
        if (!normalizedArg.isIndirect || !normalizedArg.needsIndirectCopy)
            return Result::Continue;

        SWC_ASSERT(normalizedArg.indirectSize != 0);
        tryResolvePreparedIndirectArgAddress(codeGen, argPayload, normalizedTypeRef, argRef);

        const MicroReg storageReg = reserveTransientCallStorage(codeGen, callConv, normalizedArg.indirectSize, outTransientStackSize);
        // Some indirect ABI arguments are materialized as immediate payloads that still
        // carry the address of their backing bytes in the register payload itself (for
        // example a constant string value). Spill through the generic payload helper
        // instead of requiring an l-value address here.
        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, storageReg, argPayload, normalizedArg.indirectSize);
        SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, normalizedTypeRef, storageReg));

        argPayload.reg     = storageReg;
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsValue();
        return Result::Continue;
    }

    TypeRef borrowedAggregateStorageTypeRef(CodeGen& codeGen, const TypeInfo& typeInfo)
    {
        const TypeInfo& storageType         = typeInfo.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const bool      isBorrowedAggregate = SemaHelpers::isByValueAggregateType(storageType) || (storageType.isFunction() && storageType.isLambdaClosure());
        return isBorrowedAggregate ? storageType.typeRef() : TypeRef::invalid();
    }

    void materializePreparedBorrowedAggregateArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const CallConv& callConv, const TypeInfo& normalizedType, const ABITypeNormalize::NormalizedType& normalizedArg, AstNodeRef argRef, uint32_t& outTransientStackSize)
    {
        if ((!normalizedArg.isIndirect && !normalizedArg.isSystemVStorage()) || normalizedArg.needsIndirectCopy)
            return;
        if (argRef.isInvalid() || !argPayload.isValue())
            return;

        const TypeRef storageTypeRef = borrowedAggregateStorageTypeRef(codeGen, normalizedType);
        if (storageTypeRef.isInvalid())
            return;
        const TypeRef            normalizedTypeRef = normalizedType.typeRef();
        const CodeGenNodePayload sourcePayload     = argPayload;

        if (!tryResolvePreparedIndirectArgAddress(codeGen, argPayload, normalizedTypeRef, argRef))
        {
            SWC_ASSERT(normalizedArg.indirectSize != 0);
            const MicroReg storageReg = reserveTransientCallStorage(codeGen, callConv, normalizedArg.indirectSize, outTransientStackSize);
            CodeGenMemoryHelpers::storePayloadToAddress(codeGen, storageReg, sourcePayload, normalizedArg.indirectSize);
            argPayload.reg = storageReg;
        }
        else
        {
            CodeGenMemoryHelpers::storePayloadToAddress(codeGen, argPayload.reg, sourcePayload, normalizedArg.indirectSize);
        }

        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsAddress();
    }

    void materializePreparedPointerDecayArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return;
        if (!argPayload.isAddress() || argPayload.hasMaterializedPointerLikeValue())
            return;

        const TypeRef normalizedTypeRef = normalizedType.typeRef();
        if (!normalizedType.isAnyPointer() && !normalizedType.isCString())
            return;

        const AstNodeRef sourceRef = resolvePreparedArgSourceRef(codeGen, argRef);
        if (sourceRef.isInvalid())
            return;

        const SemaNodeView sourceView = codeGen.sema().viewStored(sourceRef, SemaNodeViewPartE::Type);
        if (!sourceView.typeRef().isValid())
            return;

        const TypeInfo& sourceType = *sourceView.type();
        if (!sourceType.isArray() && !sourceType.isAggregateArray())
            return;

        // Array-to-pointer decay passes the address itself as the runtime pointer value.
        // Keeping the payload address-backed makes ABI lowering load the first array bytes instead,
        // which turns zero-initialized buffers into null pointer arguments.
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsValue();
        argPayload.markMaterializedPointerLikeValue();
    }

    void fillPreparedDirectArgType(ABICall::PreparedArg& outPreparedArg, CodeGen& codeGen, const CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, const ABITypeNormalize::NormalizedType& normalizedArg, const ResolvedCallArgument& resolvedArg)
    {
        SWC_ASSERT(!CodeGenFunctionHelpers::shouldMaterializeAddressBackedValue(codeGen, normalizedType, normalizedArg.isIndirect || normalizedArg.isSystemVStorage(), normalizedArg.isFloat, normalizedArg.numBits));
        const bool passAddressRef = normalizedType.isReference() && resolvedArg.bindsReferenceToValue;

        outPreparedArg.systemVTypeRef = normalizedArg.isSystemVStorage() ? normalizedType.typeRef() : TypeRef::invalid();
        outPreparedArg.isFloat        = normalizedArg.isFloat;
        outPreparedArg.isSigned       = normalizedArg.isSigned;
        outPreparedArg.numBits        = normalizedArg.numBits;
        outPreparedArg.isAddressed    = argPayload.isAddress() && !normalizedArg.isIndirect && !passAddressRef;
    }

    void doIsolatePreparedRegisterArgSources(CodeGen& codeGen, const CallConv& callConv, SmallVector<ABICall::PreparedArg>& args)
    {
        // The System V aggregate path snapshots all sources before assigning lanes.
        if (callConv.isSystemVAMD64 && std::ranges::any_of(args, [](const ABICall::PreparedArg& arg) { return arg.hasSystemVStorage(); }))
            return;
        MicroBuilder&             builder = codeGen.builder();
        ABICall::ArgRegisterState registerState;
        for (uint32_t i = 0; i < args.size(); ++i)
        {
            ABICall::PreparedArg& arg = args[i];
            if (registerState.next(callConv, i, arg.isFloat) == UINT32_MAX)
                continue;
            if (arg.kind == ABICall::PreparedArgKind::InterfaceObject)
            {
                if (!arg.srcReg.isVirtualInt())
                    continue;

                // Interface dispatch dereferences the runtime interface pair to recover the concrete
                // receiver object. Keep that source address pinned to this argument lane so earlier
                // argument materialization cannot clobber it before the dereference happens.
                const MicroReg argLaneSourceReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(argLaneSourceReg, arg.srcReg, MicroOpBits::B64);
                builder.preserveVirtualCopy(argLaneSourceReg);
                arg.srcReg             = argLaneSourceReg;
                arg.constrainToArgLane = true;
                continue;
            }

            if (arg.kind != ABICall::PreparedArgKind::Direct)
                continue;

            // An integer read from memory loads straight into its lane, through
            // an address pinned to that lane like an interface's.
            if (arg.isAddressed)
            {
                if (arg.isFloat || !arg.srcReg.isVirtualInt())
                    continue;
                const MicroReg argLaneAddressReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(argLaneAddressReg, arg.srcReg, MicroOpBits::B64);
                builder.preserveVirtualCopy(argLaneAddressReg);
                arg.srcReg             = argLaneAddressReg;
                arg.constrainToArgLane = true;
                continue;
            }

            MicroReg argLaneSourceReg = MicroReg::invalid();
            if (arg.isFloat)
            {
                if (!arg.srcReg.isVirtualFloat())
                    continue;

                argLaneSourceReg = codeGen.nextVirtualFloatRegister();
            }
            else
            {
                if (!arg.srcReg.isVirtualInt())
                    continue;

                argLaneSourceReg = codeGen.nextVirtualIntRegister();
            }

            builder.emitLoadRegReg(argLaneSourceReg, arg.srcReg, ABICall::valueBits(arg.numBits));
            builder.preserveVirtualCopy(argLaneSourceReg);
            arg.srcReg             = argLaneSourceReg;
            arg.constrainToArgLane = true;
        }
    }

    const SymbolFunction* currentLocationFunction(CodeGen& codeGen)
    {
        if (codeGen.frame().hasCurrentInlineContext())
        {
            const CodeGenFrame::InlineContext& inlineCtx = codeGen.frame().currentInlineContext();
            if (inlineCtx.payload && inlineCtx.payload->sourceFunction)
                return SemaRuntime::transparentLocationFunction(inlineCtx.payload->sourceFunction);
        }

        return SemaRuntime::transparentLocationFunction(&codeGen.function());
    }

    Result defaultArgumentConstantRef(CodeGen& codeGen, ConstantRef& outCstRef, AstNodeRef callRef, const ResolvedCallArgument& arg)
    {
        if (SemaCallArgument::tryResolveDefaultConstant(outCstRef, arg))
            return Result::Continue;

        const SourceCodeRange codeRange = codeGen.node(callRef).codeRangeWithChildren(codeGen.ctx(), codeGen.ast());
        return ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), outCstRef, codeRange, currentLocationFunction(codeGen));
    }

    // An explicit '#move' argument bound to a by-value aggregate parameter: move the source
    // into a call-site temporary (bitwise copy + 'opPostMove'), consume the source (reset
    // when it has a drop lifecycle, poisoned under lifecycle safety otherwise), and pass
    // the temporary's address as the borrowed argument. The temporary belongs to the
    // caller - the callee only borrows it - so it is dropped right after the call.
    Result materializePreparedMovedValueArg(CodeGen& codeGen, CodeGenNodePayload& argPayload, const TypeInfo& normalizedType, const ResolvedCallArgument& resolvedArg, AstNodeRef argRef, SmallVector<PostCallTemporaryDrop>& outPostCallDrops)
    {
        if (argRef.isInvalid() || !resolvedArg.movesValueToParam)
            return Result::Continue;
        if (argPayload.hasMaterializedPointerLikeValue())
            return Result::Continue;

        TaskContext&    ctx               = codeGen.ctx();
        const TypeRef   normalizedTypeRef = normalizedType.typeRef();
        const TypeInfo& storageType       = normalizedType.unwrapAliasEnumTypeOrSelf(ctx);
        const TypeRef   storageTypeRef    = storageType.typeRef();
        if (!storageType.isStruct() && !storageType.isArray())
            return Result::Continue;

        // The argument is the freshly formed move reference: resolve the source address
        // (an address-backed moveref payload holds the address of the reference cell).
        MicroBuilder&      builder       = codeGen.builder();
        const SemaNodeView argView       = codeGen.viewType(argRef);
        CodeGenNodePayload sourcePayload = argPayload;
        if (argView.type() && argView.type()->isMoveReference() && sourcePayload.isAddress())
        {
            const MicroReg pointeeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(pointeeReg, sourcePayload.reg, 0, MicroOpBits::B64);
            sourcePayload.reg = pointeeReg;
        }
        sourcePayload.typeRef = storageTypeRef;
        sourcePayload.setIsAddress();

        const MicroReg storageReg = codeGen.runtimeStorageAddressReg(argRef);
        SWC_RESULT(CodeGenFunctionHelpers::emitMoveValue(codeGen, storageTypeRef, storageReg, sourcePayload.reg, argRef));
        if (codeGen.hasLifecycle(storageTypeRef, CodeGenLifecycleKind::Drop))
            outPostCallDrops.push_back({storageTypeRef, storageReg});

        argPayload.reg     = storageReg;
        argPayload.typeRef = normalizedTypeRef;
        argPayload.setIsAddress();
        return Result::Continue;
    }

    Result appendPreparedFixedArg(PreparedCallArguments& out, CodeGen& codeGen, AstNodeRef callRef, const CallConv& callConv, const SymbolVariable* param, const ResolvedCallArgument& arg)
    {
        CodeGenNodePayload argPayload;
        const TypeInfo*    normalizedTypeInfo = nullptr;
        const AstNodeRef   argRef             = arg.argRef;
        if (argRef.isValid())
        {
            const AstNodeRef                  resolvedArgRef = codeGen.resolvedNodeRef(argRef);
            SemaNodeView                      argView        = codeGen.viewTypeConstant(argRef);
            std::optional<CodeGenNodePayload> fallbackPayload;
            const CodeGenNodePayload*         payload = codeGen.safePayload(argRef);

            if (resolvedArgRef != argRef &&
                (!payload || !payload->reg.isValid()) &&
                !argView.cstRef().isValid())
            {
                argView = codeGen.sema().viewStored(argRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            }

            normalizedTypeInfo              = resolveNormalizedArgType(codeGen, param, argView);
            const TypeRef constantTypeRef   = resolveConstantMaterializationTypeRef(codeGen, normalizedTypeInfo, argView.cstRef());
            const bool    isNullConstantArg = argView.cst() && argView.cst()->isNull();

            if ((!payload || !payload->reg.isValid()) && resolvedArgRef == argRef)
            {
                SWC_RESULT(codeGen.emitNodeNow(argRef));
                payload = codeGen.safePayload(argRef);
            }

            if ((!payload || !payload->reg.isValid()) && argRef.isValid())
            {
                fallbackPayload = resolveVariableArgumentPayload(codeGen, argRef);
                if (fallbackPayload)
                    payload = &fallbackPayload.value();
            }

            if (payload && payload->reg.isValid())
            {
                argPayload = *payload;

                bool requiresTypedConstMaterialization = constantTypeRef.isValid() && isNullConstantArg;
                if (!arg.passUfcsAddressAsPointer && !requiresTypedConstMaterialization && constantTypeRef.isValid())
                {
                    const TaskContext& ctx             = codeGen.ctx();
                    const TypeRef      expectedTypeRef = ctx.typeMgr().unwrapAlias(ctx, constantTypeRef);
                    const TypeRef      payloadTypeRef  = ctx.typeMgr().unwrapAlias(ctx, argPayload.typeRef);
                    requiresTypedConstMaterialization  = expectedTypeRef.isValid() && (payloadTypeRef.isInvalid() || expectedTypeRef != payloadTypeRef);
                }

                if (requiresTypedConstMaterialization)
                {
                    if (argView.cstRef().isValid())
                        SWC_INTERNAL_CHECK(CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, argPayload, constantTypeRef, argView.cstRef()));
                }
            }
            else
            {
                SWC_ASSERT(argView.cstRef().isValid());
                SWC_INTERNAL_CHECK(CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, argPayload, constantTypeRef, argView.cstRef()));
            }
        }
        else
        {
            SWC_ASSERT(param != nullptr);
            const TypeRef normalizedTypeRef = param->typeRef();
            ConstantRef   defaultCstRef     = ConstantRef::invalid();
            SWC_RESULT(defaultArgumentConstantRef(codeGen, defaultCstRef, callRef, arg));
            SWC_ASSERT(defaultCstRef.isValid());
            if (normalizedTypeRef.isValid())
                normalizedTypeInfo = &codeGen.typeMgr().get(normalizedTypeRef);
            const TypeRef constantTypeRef = resolveConstantMaterializationTypeRef(codeGen, normalizedTypeInfo, defaultCstRef);
            SWC_INTERNAL_CHECK(CodeGenCallHelpers::materializeTypedConstantPayload(codeGen, argPayload, constantTypeRef, defaultCstRef));
        }

        ABICall::PreparedArg preparedArg;
        if (normalizedTypeInfo)
        {
            const TypeInfo& normalizedType    = *normalizedTypeInfo;
            const TypeRef   normalizedTypeRef = normalizedType.typeRef();
            // An rvalue receiver held in a register gets its call-site home first, so its
            // address can travel into the pointer parameter like any other receiver. A
            // value payload that is already pointer-typed (a materialized constant
            // receiver) holds the receiver's address itself and passes through as-is.
            if (arg.passUfcsAddressAsPointer && !argPayload.isAddress() && !argPayload.hasMaterializedPointerLikeValue() && argPayload.reg.isValid())
            {
                const TypeRef pointeeTypeRef = normalizedType.isAnyPointer() ? normalizedType.payloadTypeRef() : TypeRef::invalid();
                if (pointeeTypeRef.isValid())
                {
                    const TypeInfo& pointeeType = codeGen.typeMgr().get(pointeeTypeRef);
                    MicroOpBits     storeBits   = CodeGenTypeHelpers::scalarStoreBits(pointeeType, codeGen.ctx());
                    if (storeBits == MicroOpBits::Zero)
                    {
                        // A register-held small aggregate receiver (an 8-byte struct
                        // returned in a register) has no scalar bits but still needs its
                        // call-site home: spill it by storage size before its address
                        // travels into the pointer parameter.
                        const uint64_t pointeeSize = pointeeType.sizeOf(codeGen.ctx());
                        if (pointeeSize == 1 || pointeeSize == 2 || pointeeSize == 4 || pointeeSize == 8)
                            storeBits = CodeGenTypeHelpers::bitsFromStorageSize(pointeeSize);
                    }
                    if (storeBits != MicroOpBits::Zero)
                    {
                        const MicroReg storageReg = codeGen.runtimeStorageAddressReg(argRef);
                        codeGen.builder().emitLoadMemReg(storageReg, 0, argPayload.reg, storeBits);
                        argPayload.reg = storageReg;
                        argPayload.setIsAddress();
                    }
                }
            }

            if (arg.passUfcsAddressAsPointer && argPayload.isAddress())
            {
                argPayload.typeRef = normalizedTypeRef;
                argPayload.setIsValue();
            }

            SWC_RESULT(materializePreparedCopyToMoveArg(codeGen, argPayload, normalizedType, arg, argRef, out.postCallDrops));
            SWC_RESULT(materializePreparedMovedValueArg(codeGen, argPayload, normalizedType, arg, argRef, out.postCallDrops));
            materializePreparedReferenceArg(codeGen, argPayload, normalizedType, arg, argRef);
            materializePreparedPointerDecayArg(codeGen, argPayload, normalizedType, argRef);
            ABITypeNormalize::NormalizedType normalizedArg = ABITypeNormalize::normalize(codeGen.ctx(), callConv, normalizedType, ABITypeNormalize::Usage::Argument);
            if (arg.passKind == CallArgumentPassKind::InterfaceObject)
                normalizedArg.needsIndirectCopy = false;
            SWC_RESULT(materializePreparedIndirectCopyArg(codeGen, argPayload, callConv, normalizedTypeRef, normalizedArg, argRef, out.transientStackSize));
            materializePreparedBorrowedAggregateArg(codeGen, argPayload, callConv, normalizedType, normalizedArg, argRef, out.transientStackSize);
            materializePreparedDirectScalarArg(codeGen, argPayload, normalizedType, normalizedArg);
            fillPreparedDirectArgType(preparedArg, codeGen, argPayload, normalizedType, normalizedArg, arg);
        }

        preparedArg.srcReg = argPayload.reg;
        preparedArg.kind   = abiPreparedArgKind(arg.passKind);
        out.args.push_back(preparedArg);
        return Result::Continue;
    }

    const CodeGenNodePayload* resolveCallPayload(CodeGen& codeGen, AstNodeRef calleeRef)
    {
        const CodeGenNodePayload* payload = codeGen.safePayload(calleeRef);
        if (payload && payload->reg.isValid())
            return payload;

        return nullptr;
    }

    bool typeIsCallableValue(CodeGen& codeGen, const TypeInfo* typeInfo)
    {
        while (typeInfo)
        {
            if (typeInfo->isAlias())
            {
                if (const TypeInfo* unwrappedType = typeInfo->unwrapAliasType(codeGen.ctx()))
                    typeInfo = unwrappedType;
            }

            if (!typeInfo->isReference())
                return typeInfo->isFunction();
            const TypeRef referencedTypeRef = typeInfo->payloadTypeRef();
            if (referencedTypeRef.isInvalid())
                return false;
            typeInfo = &codeGen.typeMgr().get(referencedTypeRef);
        }

        return false;
    }

    bool calleeTypeIsCallableValue(CodeGen& codeGen, AstNodeRef calleeRef)
    {
        if (calleeRef.isInvalid())
            return false;

        const SemaNodeView calleeTypeView = codeGen.viewType(calleeRef);
        return typeIsCallableValue(codeGen, calleeTypeView.type());
    }

    bool callRequiresRuntimeTarget(CodeGen& codeGen, AstNodeRef calleeRef, const SymbolFunction& calledFunction)
    {
        if (calledFunction.isClosure() || calledFunction.hasInterfaceMethodSlot())
            return true;
        return calleeTypeIsCallableValue(codeGen, calleeRef);
    }

    MicroReg materializeCallTargetReg(CodeGen& codeGen, const CodeGenNodePayload& calleePayload, const SymbolFunction& calledFunction, const CallConv& callConv, MicroReg& outClosureContextReg)
    {
        outClosureContextReg = MicroReg::invalid();

        MicroBuilder&  builder   = codeGen.builder();
        const MicroReg targetReg = codeGen.nextVirtualIntRegister();
        if (calledFunction.isClosure())
        {
            SWC_ASSERT(calleePayload.isAddress());
            builder.emitLoadRegMem(targetReg, calleePayload.reg, offsetof(Runtime::ClosureValue, invoke), MicroOpBits::B64);
            outClosureContextReg = codeGen.offsetAddressReg(calleePayload.reg, offsetof(Runtime::ClosureValue, capture));
        }
        else if (calleePayload.isAddress())
            builder.emitLoadRegMem(targetReg, calleePayload.reg, 0, MicroOpBits::B64);
        else
            builder.emitLoadRegReg(targetReg, calleePayload.reg, MicroOpBits::B64);

        builder.addVirtualRegForbiddenPhysRegs(targetReg, callConv.intArgRegs);
        builder.addVirtualRegForbiddenPhysReg(targetReg, callConv.intReturn);
        return targetReg;
    }

    void emitFunctionCall(CodeGen& codeGen, const SymbolFunction& calledFunction, const ABICall::PreparedCall& preparedCall, MicroReg callTargetReg)
    {
        MicroBuilder&      builder      = codeGen.builder();
        const CallConvKind callConvKind = calledFunction.callConvKind();

        if (callTargetReg.isValid())
        {
            ABICall::callReg(builder, callConvKind, callTargetReg, preparedCall);
            return;
        }

        if (calledFunction.isForeign())
            ABICall::callExtern(builder, callConvKind, &calledFunction, preparedCall);
        else
            ABICall::callLocal(builder, callConvKind, &calledFunction, preparedCall);
    }

    // 'baseReg + offset' in a fresh register, or 'baseReg' itself when the offset is zero.
    MicroReg emitOffsetAddressReg(CodeGen& codeGen, MicroReg baseReg, uint64_t offset)
    {
        if (!offset)
            return baseReg;

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg addrReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(addrReg, baseReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(addrReg, ApInt(offset, 64), MicroOp::Add, MicroOpBits::B64);
        return addrReg;
    }

    void setDirectVariadicArg(ABICall::PreparedArg& outPreparedArg, const ABITypeNormalize::NormalizedType& normalizedVariadic, MicroReg srcReg, bool isAddressed)
    {
        outPreparedArg.srcReg      = srcReg;
        outPreparedArg.kind        = ABICall::PreparedArgKind::Direct;
        outPreparedArg.isFloat     = normalizedVariadic.isFloat;
        outPreparedArg.isSigned    = normalizedVariadic.isSigned;
        outPreparedArg.numBits     = normalizedVariadic.numBits;
        outPreparedArg.isAddressed = isAddressed;
    }

    // Reserves the transient stack frame that holds a packed variadic slice and its storage,
    // and returns a register addressing its base.
    MicroReg emitTransientVariadicFrame(CodeGen& codeGen, const CallConv& callConv, uint64_t totalFrameSize, uint32_t& outTransientStackSize)
    {
        const uint32_t frameSize    = alignTransientCallStackSize(callConv, totalFrameSize);
        const MicroReg frameBaseReg = codeGen.nextVirtualIntRegister();
        if (frameSize)
        {
            outTransientStackSize += frameSize;
            CodeGenFunctionHelpers::emitStackPointerSubtract(codeGen, callConv, frameSize, frameBaseReg);
        }

        codeGen.builder().emitLoadRegReg(frameBaseReg, callConv.stackPointer, MicroOpBits::B64);
        return frameBaseReg;
    }

    // Writes the slice header at 'frameBaseReg + sliceOffset' and passes its address.
    void emitVariadicSliceArg(ABICall::PreparedArg& outPreparedArg, CodeGen& codeGen, const ABITypeNormalize::NormalizedType& normalizedVariadic, MicroReg frameBaseReg, uint64_t sliceOffset, MicroReg dataReg, uint64_t variadicCount)
    {
        MicroBuilder&  builder      = codeGen.builder();
        const MicroReg sliceAddrReg = emitOffsetAddressReg(codeGen, frameBaseReg, sliceOffset);

        builder.emitLoadMemReg(sliceAddrReg, offsetof(Runtime::Slice<std::byte>, ptr), dataReg, MicroOpBits::B64);
        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(countReg, ApInt(variadicCount, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(sliceAddrReg, offsetof(Runtime::Slice<std::byte>, count), countReg, MicroOpBits::B64);
        setDirectVariadicArg(outPreparedArg, normalizedVariadic, sliceAddrReg, false);
    }

    void storeTypedVariadicElement(CodeGen& codeGen, MicroReg dstAddressReg, const CodeGenNodePayload& srcPayload, uint32_t elemSize)
    {
        MicroBuilder& builder = codeGen.builder();
        if (srcPayload.isAddress())
        {
            CodeGenMemoryHelpers::emitMemCopy(codeGen, dstAddressReg, srcPayload.reg, elemSize);
            return;
        }

        if (elemSize > 8)
        {
            CodeGenMemoryHelpers::emitMemCopy(codeGen, dstAddressReg, srcPayload.reg, elemSize);
            return;
        }

        if (elemSize == 1 || elemSize == 2 || elemSize == 4 || elemSize == 8)
        {
            builder.emitLoadMemReg(dstAddressReg, 0, srcPayload.reg, microOpBitsFromChunkSize(elemSize));
            return;
        }

        builder.emitLoadMemReg(dstAddressReg, 0, srcPayload.reg, MicroOpBits::B64);
    }

    bool isMatchingTypedVariadicForwardingArg(CodeGen& codeGen, const ResolvedCallArgument& arg, TypeRef variadicElemTypeRef)
    {
        if (arg.argRef.isInvalid() || !variadicElemTypeRef.isValid())
            return false;

        const SemaNodeView argView = codeGen.viewType(arg.argRef);
        return argView.type() && argView.type()->isTypedVariadic() && argView.type()->payloadTypeRef() == variadicElemTypeRef;
    }

    void packTypedVariadicArgument(ABICall::PreparedArg& outPreparedArg, uint32_t& outTransientStackSize, CodeGen& codeGen, const CallConv& callConv, std::span<const ResolvedCallArgument> args, TypeRef variadicElemTypeRef, const ABITypeNormalize::NormalizedType& normalizedVariadic)
    {
        SWC_ASSERT(normalizedVariadic.numBits == 64);
        SWC_ASSERT(!normalizedVariadic.isIndirect);

        if (args.size() == 1 && isMatchingTypedVariadicForwardingArg(codeGen, args[0], variadicElemTypeRef))
        {
            const CodeGenNodePayload& argPayload = codeGen.payload(args[0].argRef);
            setDirectVariadicArg(outPreparedArg, normalizedVariadic, argPayload.reg, argPayload.isAddress());
            return;
        }

        TaskContext&    ctx          = codeGen.ctx();
        const TypeInfo& variadicType = ctx.typeMgr().get(variadicElemTypeRef);
        const uint64_t  rawElemSize  = variadicType.sizeOf(ctx);
        SWC_ASSERT(rawElemSize > 0 && rawElemSize <= std::numeric_limits<uint32_t>::max());

        const auto     elemSize      = static_cast<uint32_t>(rawElemSize);
        const uint32_t elemAlign     = std::max<uint32_t>(variadicType.alignOf(ctx), 1);
        const uint64_t variadicCount = args.size();

        uint64_t elemStride       = 0;
        uint64_t totalStorageSize = 0;
        if (variadicCount)
        {
            elemStride = Math::alignUpU64(elemSize, elemAlign);
            // Padding separates elements; the slice receives its own alignment below.
            totalStorageSize = (variadicCount - 1) * elemStride + elemSize;
        }
        constexpr uint64_t sliceAlign     = alignof(Runtime::Slice<std::byte>);
        const uint64_t     sliceOffset    = Math::alignUpU64(totalStorageSize, sliceAlign);
        const uint64_t     totalFrameSize = sliceOffset + sizeof(Runtime::Slice<std::byte>);
        SWC_ASSERT(totalFrameSize <= std::numeric_limits<uint32_t>::max());

        const MicroReg frameBaseReg = emitTransientVariadicFrame(codeGen, callConv, totalFrameSize, outTransientStackSize);

        uint64_t offset = 0;
        for (uint64_t i = 0; i < variadicCount; ++i)
        {
            const AstNodeRef argRef = args[i].argRef;
            if (argRef.isInvalid())
                continue;

            const CodeGenNodePayload& argPayload    = codeGen.payload(argRef);
            const MicroReg            dstAddressReg = emitOffsetAddressReg(codeGen, frameBaseReg, offset);
            storeTypedVariadicElement(codeGen, dstAddressReg, argPayload, elemSize);
            offset += elemStride;
        }

        emitVariadicSliceArg(outPreparedArg, codeGen, normalizedVariadic, frameBaseReg, sliceOffset, frameBaseReg, variadicCount);
    }

    struct UntypedVariadicArgInfo
    {
        AstNodeRef         argRef = AstNodeRef::invalid();
        CodeGenNodePayload argPayload;
        TypeRef            argTypeRef     = TypeRef::invalid();
        ConstantRef        typeInfoCstRef = ConstantRef::invalid();
        uint32_t           valueSize      = 0;
        uint32_t           valueAlign     = 1;
        bool               isAny          = false;
        bool               needsSpill     = false;
        uint64_t           spillOffset    = 0;
    };

    void packUntypedVariadicArgument(ABICall::PreparedArg& outPreparedArg, uint32_t& outTransientStackSize, CodeGen& codeGen, const CallConv& callConv, std::span<const ResolvedCallArgument> args, const ABITypeNormalize::NormalizedType& normalizedVariadic)
    {
        MicroBuilder& builder = codeGen.builder();
        SWC_ASSERT(normalizedVariadic.numBits == 64);
        SWC_ASSERT(!normalizedVariadic.isIndirect);

        TaskContext& ctx = codeGen.ctx();

        // Forwarding: a single argument whose type is variadic is already a packed slice.
        // Pass it through directly without re-packing.
        if (args.size() == 1 && args[0].argRef.isValid())
        {
            const SemaNodeView argView = codeGen.viewType(args[0].argRef);
            if (argView.type() && argView.type()->isVariadic())
            {
                const CodeGenNodePayload& argPayload = codeGen.payload(args[0].argRef);
                setDirectVariadicArg(outPreparedArg, normalizedVariadic, argPayload.reg, argPayload.isAddress());
                return;
            }
        }

        SmallVector<UntypedVariadicArgInfo> variadicInfos;
        variadicInfos.reserve(args.size());

        for (const ResolvedCallArgument& resolvedArg : args)
        {
            if (resolvedArg.argRef.isInvalid())
                continue;

            CodeGenNodePayload argPayload     = codeGen.payload(resolvedArg.argRef);
            const TypeRef      wrapperTypeRef = codeGen.viewType(resolvedArg.argRef).typeRef();
            TypeRef            argTypeRef     = resolveUntypedVariadicArgTypeRef(codeGen, argPayload, resolvedArg.argRef);
            dereferenceConstUntypedVariadicArgument(codeGen, argPayload, argTypeRef, resolvedArg.argRef);
            argTypeRef = concretizeUntypedVariadicRuntimeTypeRef(codeGen, argTypeRef);
            SWC_ASSERT(argTypeRef.isValid());
            const TypeInfo& argType         = ctx.typeMgr().get(argTypeRef);
            const TypeInfo& resolvedArgType = argType.unwrapAliasEnumTypeOrSelf(ctx);
            const uint64_t  rawArgSize      = argType.sizeOf(ctx);
            SWC_ASSERT(rawArgSize > 0 && rawArgSize <= std::numeric_limits<uint32_t>::max());

            UntypedVariadicArgInfo& info = variadicInfos.emplace_back();
            info.argRef                  = resolvedArg.argRef;
            info.argPayload              = argPayload;
            info.argTypeRef              = argTypeRef;
            info.valueSize               = static_cast<uint32_t>(rawArgSize);
            info.valueAlign              = std::max<uint32_t>(argType.alignOf(ctx), 1);
            info.isAny                   = resolvedArgType.isAny();

            if (!info.isAny)
            {
                if (argTypeRef == wrapperTypeRef)
                    info.typeInfoCstRef = resolvedArg.typeInfoCstRef;
                if (!info.typeInfoCstRef.isValid())
                {
                    ConstantRef  typeInfoCstRef = ConstantRef::invalid();
                    const Result typeInfoRes    = codeGen.cstMgr().makeTypeInfo(codeGen.sema(), typeInfoCstRef, info.argTypeRef, info.argRef);
                    SWC_INTERNAL_CHECK(typeInfoRes == Result::Continue);
                    info.typeInfoCstRef = typeInfoCstRef;
                }
            }

            if (info.argPayload.reg == callConv.stackPointer)
            {
                info.argPayload.reg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(info.argPayload.reg, callConv.stackPointer, MicroOpBits::B64);
            }

            const MicroOpBits scalarBits = CodeGenTypeHelpers::scalarStoreBits(argType, ctx);
            if (info.argPayload.isAddress() && scalarBits != MicroOpBits::Zero)
            {
                const MicroReg addressReg = info.argPayload.reg;
                info.argPayload.reg       = argType.isFloat() ? codeGen.nextVirtualFloatRegister() : codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(info.argPayload.reg, addressReg, 0, scalarBits);
                info.argPayload.setIsValue();
            }

            info.needsSpill = info.valueSize <= 8 || info.isAny;
            SWC_ASSERT(info.isAny || info.typeInfoCstRef.isValid());
        }

        uint64_t spillStorageSize = 0;
        for (uint64_t i = 0; i < variadicInfos.size(); ++i)
        {
            UntypedVariadicArgInfo& info = variadicInfos[i];
            if (!info.needsSpill && info.argPayload.isValue() && info.valueSize > 8 && i + 1 < variadicInfos.size())
                info.needsSpill = true;

            if (info.needsSpill)
            {
                spillStorageSize = Math::alignUpU64(spillStorageSize, info.valueAlign);
                info.spillOffset = spillStorageSize;
                spillStorageSize += info.valueSize;
            }
        }

        const uint64_t     variadicCount = variadicInfos.size();
        constexpr uint64_t anyAlign      = alignof(Runtime::Any);
        const uint64_t     anyOffset     = Math::alignUpU64(spillStorageSize, anyAlign);
        const uint64_t     anyStorage    = variadicCount * sizeof(Runtime::Any);

        constexpr uint64_t sliceAlign     = alignof(Runtime::Slice<std::byte>);
        const uint64_t     sliceOffset    = Math::alignUpU64(anyOffset + anyStorage, sliceAlign);
        const uint64_t     totalFrameSize = sliceOffset + sizeof(Runtime::Slice<std::byte>);
        SWC_ASSERT(totalFrameSize <= std::numeric_limits<uint32_t>::max());

        const MicroReg frameBaseReg = emitTransientVariadicFrame(codeGen, callConv, totalFrameSize, outTransientStackSize);

        const MicroReg anyBaseReg = emitOffsetAddressReg(codeGen, frameBaseReg, anyOffset);

        for (uint64_t i = 0; i < variadicCount; ++i)
        {
            const UntypedVariadicArgInfo& info = variadicInfos[i];

            const MicroReg anyEntryReg = emitOffsetAddressReg(codeGen, anyBaseReg, i * sizeof(Runtime::Any));

            MicroReg valuePtrReg;
            if (info.needsSpill)
            {
                valuePtrReg = emitOffsetAddressReg(codeGen, frameBaseReg, info.spillOffset);
                storeTypedVariadicElement(codeGen, valuePtrReg, info.argPayload, info.valueSize);
            }
            else if (info.argPayload.isAddress())
            {
                valuePtrReg = info.argPayload.reg;
            }
            else
            {
                valuePtrReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(valuePtrReg, info.argPayload.reg, MicroOpBits::B64);
            }

            if (info.isAny)
            {
                // Passing an any through "..." must preserve the boxed payload instead of boxing the any object itself.
                SWC_ASSERT(info.needsSpill);

                const MicroReg boxedValueReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(boxedValueReg, valuePtrReg, offsetof(Runtime::Any, value), MicroOpBits::B64);
                builder.emitLoadMemReg(anyEntryReg, offsetof(Runtime::Any, value), boxedValueReg, MicroOpBits::B64);

                const MicroReg boxedTypeReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(boxedTypeReg, valuePtrReg, offsetof(Runtime::Any, type), MicroOpBits::B64);
                builder.emitLoadMemReg(anyEntryReg, offsetof(Runtime::Any, type), boxedTypeReg, MicroOpBits::B64);
                continue;
            }

            builder.emitLoadMemReg(anyEntryReg, offsetof(Runtime::Any, value), valuePtrReg, MicroOpBits::B64);

            const ConstantValue& typeInfoCst = codeGen.cstMgr().get(info.typeInfoCstRef);
            SWC_ASSERT(typeInfoCst.isValuePointer());

            const MicroReg typeInfoReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegPtrReloc(typeInfoReg, typeInfoCst.getValuePointer(), info.typeInfoCstRef);
            builder.emitLoadMemReg(anyEntryReg, offsetof(Runtime::Any, type), typeInfoReg, MicroOpBits::B64);
        }

        emitVariadicSliceArg(outPreparedArg, codeGen, normalizedVariadic, frameBaseReg, sliceOffset, anyBaseReg, variadicCount);
    }

    Result buildPreparedABIArguments(PreparedCallArguments& out, CodeGen& codeGen, AstNodeRef callRef, const SymbolFunction& calledFunction, MicroReg closureContextReg, std::span<const ResolvedCallArgument> args)
    {
        // Convert resolved semantic arguments into ABI-prepared argument descriptors.
        // This is still before ABICall assigns concrete registers/stack slots: the goal
        // here is to materialize storage, normalize pass kinds, and pack variadics.
        out.args.clear();
        out.args.reserve(args.size() + (closureContextReg.isValid() ? 1u : 0u));
        out.postCallDrops.clear();
        out.transientStackSize                           = 0;
        const CallConvKind                  callConvKind = calledFunction.callConvKind();
        const CallConv&                     callConv     = CallConv::get(callConvKind);
        const std::vector<SymbolVariable*>& params       = calledFunction.parameters();
        const size_t                        numParams    = params.size();

        if (closureContextReg.isValid())
            out.args.push_back({.srcReg = closureContextReg, .numBits = 64});

        bool    hasVariadic           = false;
        bool    hasTypedVariadic      = false;
        size_t  variadicParamIdx      = 0;
        TypeRef typedVariadicElemType = TypeRef::invalid();

        if (!params.empty())
        {
            const SymbolVariable* lastParam = params.back();
            SWC_ASSERT(lastParam != nullptr);

            const TypeInfo& lastParamType = codeGen.ctx().typeMgr().get(lastParam->typeRef());
            if (lastParamType.isTypedVariadic())
            {
                hasVariadic           = true;
                hasTypedVariadic      = true;
                variadicParamIdx      = numParams - 1;
                typedVariadicElemType = lastParamType.payloadTypeRef();
            }
            else if (lastParamType.isVariadic())
            {
                hasVariadic      = true;
                hasTypedVariadic = false;
                variadicParamIdx = numParams - 1;
            }
        }

        size_t argIndex   = 0;
        size_t paramIndex = 0;
        while (argIndex < args.size())
        {
            const ResolvedCallArgument& resolvedArg = args[argIndex];
            if (resolvedArg.passKind == CallArgumentPassKind::InterfaceObject)
            {
                // Interface dispatch prepends the runtime receiver object, but the selected
                // interface method symbol only exposes the explicit user parameters.
                SWC_RESULT(appendPreparedFixedArg(out, codeGen, callRef, callConv, nullptr, resolvedArg));
                ++argIndex;
                continue;
            }

            if (hasVariadic && paramIndex >= variadicParamIdx)
                break;

            const SymbolVariable* param = paramIndex < params.size() ? params[paramIndex] : nullptr;
            SWC_RESULT(appendPreparedFixedArg(out, codeGen, callRef, callConv, param, resolvedArg));
            ++argIndex;
            ++paramIndex;
        }

        if (!hasVariadic)
            return Result::Continue;

        // C ellipses use ordinary ABI slots for each promoted argument. Only Swag
        // variadics carry the packed slice expected by a Swag function body.
        if (!hasTypedVariadic && callConvKind != CallConvKind::Swag)
        {
            for (const ResolvedCallArgument& argument : args.subspan(argIndex))
                SWC_RESULT(appendPreparedFixedArg(out, codeGen, callRef, callConv, nullptr, argument));
            return Result::Continue;
        }

        ABICall::PreparedArg variadicPreparedArg;
        SWC_ASSERT(params[variadicParamIdx] != nullptr);
        const TypeRef                               variadicParamTypeRef = params[variadicParamIdx]->typeRef();
        const ABITypeNormalize::NormalizedType      normalizedVariadic   = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(variadicParamTypeRef), ABITypeNormalize::Usage::Argument);
        const std::span<const ResolvedCallArgument> variadicArgs         = args.subspan(argIndex);
        if (hasTypedVariadic)
            packTypedVariadicArgument(variadicPreparedArg, out.transientStackSize, codeGen, callConv, variadicArgs, typedVariadicElemType, normalizedVariadic);
        else
            packUntypedVariadicArgument(variadicPreparedArg, out.transientStackSize, codeGen, callConv, variadicArgs, normalizedVariadic);
        out.args.push_back(variadicPreparedArg);
        return Result::Continue;
    }
}

void CodeGenCallHelpers::isolatePreparedRegisterArgSources(CodeGen& codeGen, const CallConv& callConv, SmallVector<ABICall::PreparedArg>& args)
{
    doIsolatePreparedRegisterArgSources(codeGen, callConv, args);
}

// Isolates the register arguments, lays them out, and calls 'function', foreign or not.
void CodeGenCallHelpers::emitPreparedCall(CodeGen& codeGen, const SymbolFunction& function, const CallConv& callConv, SmallVector<ABICall::PreparedArg>& preparedArgs)
{
    isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs);
    MicroBuilder&               builder      = codeGen.builder();
    const CallConvKind          callConvKind = function.callConvKind();
    const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.span());
    if (function.isForeign())
        ABICall::callExtern(builder, callConvKind, &function, preparedCall);
    else
        ABICall::callLocal(builder, callConvKind, &function, preparedCall);
}

Result CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(CodeGen& codeGen, const SymbolFunction& runtimeFunction, std::span<const MicroReg> argRegs, MicroReg resultReg)
{
    codeGen.function().addCallDependency(&runtimeFunction);

    const CallConvKind                callConvKind = runtimeFunction.callConvKind();
    const CallConv&                   callConv     = CallConv::get(callConvKind);
    SmallVector<ABICall::PreparedArg> preparedArgs;
    preparedArgs.reserve(argRegs.size());

    const auto& params = runtimeFunction.parameters();
    SWC_ASSERT(params.size() == argRegs.size());
    for (size_t i = 0; i < argRegs.size(); ++i)
    {
        SWC_ASSERT(params[i] != nullptr);
        appendDirectPreparedArg(preparedArgs, codeGen, callConv, params[i]->typeRef(), argRegs[i]);
    }

    emitPreparedCall(codeGen, runtimeFunction, callConv, preparedArgs);

    MicroBuilder&                          builder       = codeGen.builder();
    const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(runtimeFunction.returnTypeRef()), ABITypeNormalize::Usage::Return);
    SWC_ASSERT(!normalizedRet.isVoid);
    SWC_ASSERT(!normalizedRet.isIndirect);
    ABICall::materializeReturnToReg(builder, resultReg, callConvKind, normalizedRet);
    return Result::Continue;
}

Result CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(CodeGen& codeGen, const SymbolFunction& runtimeFunction, std::span<const MicroReg> argRegs)
{
    codeGen.function().addCallDependency(&runtimeFunction);

    const CallConvKind                callConvKind = runtimeFunction.callConvKind();
    const CallConv&                   callConv     = CallConv::get(callConvKind);
    SmallVector<ABICall::PreparedArg> preparedArgs;
    preparedArgs.reserve(argRegs.size());

    const auto& params = runtimeFunction.parameters();
    SWC_ASSERT(params.size() == argRegs.size());
    for (size_t i = 0; i < argRegs.size(); ++i)
    {
        SWC_ASSERT(params[i] != nullptr);
        appendDirectPreparedArg(preparedArgs, codeGen, callConv, params[i]->typeRef(), argRegs[i]);
    }

    emitPreparedCall(codeGen, runtimeFunction, callConv, preparedArgs);
    return Result::Continue;
}

SymbolFunction* CodeGenCallHelpers::selectedCallFunction(CodeGen& codeGen, AstNodeRef callRef)
{
    if (auto* function = codeGen.viewSymbol(callRef).singleFunction())
        return function;

    // Operators retain their selected function in a semantic payload because publishing
    // a symbol on the result would overwrite its type or its inline substitution.
    switch (codeGen.node(callRef).id())
    {
        case AstNodeId::BinaryExpr:
            if (const auto* payload = codeGen.sema().semaPayload<BinarySpecOpPayload>(callRef))
                return payload->calledFn;
            break;
        case AstNodeId::RelationalExpr:
            if (const auto* payload = codeGen.sema().semaPayload<RelationalSpecOpPayload>(callRef))
                return payload->calledFn;
            break;
        case AstNodeId::UnaryExpr:
            if (const auto* payload = codeGen.sema().semaPayload<UnarySpecOpPayload>(callRef))
                return payload->calledFn;
            break;
        case AstNodeId::AssignStmt:
            if (const auto* payload = codeGen.sema().semaPayload<AssignSpecOpPayload>(callRef))
                return payload->calledFn;
            break;

        case AstNodeId::SingleVarDecl:
            if (const auto* payload = codeGen.sema().semaPayload<VarInitSpecOpPayload>(callRef))
                return payload->calledFn;
            break;

        case AstNodeId::CountOfExpr:
            if (const auto* payload = codeGen.sema().semaPayload<CountOfSpecOpPayload>(callRef))
                return payload->calledFn;
            break;

        case AstNodeId::IntrinsicCall:
            if (codeGen.token(codeGen.node(callRef).codeRef()).id == TokenId::IntrinsicDataOf)
            {
                if (const auto* payload = codeGen.sema().semaPayload<DataOfSpecOpPayload>(callRef))
                    return payload->calledFn;
            }
            break;

        case AstNodeId::IndexExpr:
        case AstNodeId::IndexListExpr:
            if (const auto* payload = codeGen.sema().semaPayload<IndexSpecOpPayloadBase>(callRef))
            {
                if (payload->kind == IndexSpecOpPayloadKind::Read)
                    return static_cast<const IndexSpecOpSemaPayload*>(payload)->calledFn;
                if (payload->kind == IndexSpecOpPayloadKind::ReadSlice)
                    return static_cast<const SliceSpecOpSemaPayload*>(payload)->calledFn;
            }
            break;

        case AstNodeId::CastExpr:
            if (const auto* payload = codeGen.sema().semaPayload<CastSpecOpPayload>(callRef))
            {
                if (payload->kind == CastSpecialOpPayloadKind::OpCast)
                    return payload->calledFn;

                return codeGen.sema().semaPayload<CastSetPayload>(callRef)->calledFn;
            }
            break;

        default:
            break;
    }

    return nullptr;
}

Result CodeGenCallHelpers::codeGenCallExprCommon(CodeGen& codeGen, AstNodeRef calleeRef, SymbolFunction* selectedFunction)
{
    MicroBuilder&   builder        = codeGen.builder();
    SymbolFunction* calledFunction = nullptr;
    SWC_RESULT(resolveSelectedCallFunction(codeGen, calleeRef, selectedFunction, calledFunction));
    SWC_ASSERT(calledFunction != nullptr);

    TypeRef nodePayloadTypeRef = calledFunction->returnTypeRef();
    if (!nodePayloadTypeRef.isValid())
        nodePayloadTypeRef = codeGen.curViewType().typeRef();

    const CallConvKind callConvKind = calledFunction->callConvKind();
    const CallConv&    callConv     = CallConv::get(callConvKind);
    // ABI return lowering must follow the callee signature. The expression type can be a
    // transformed view of that result and is not a reliable source for hidden sret decisions.
    const ABITypeNormalize::NormalizedType normalizedRet     = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(calledFunction->returnTypeRef()), ABITypeNormalize::Usage::Return);
    const CodeGenNodePayload*              calleePayload     = callRequiresRuntimeTarget(codeGen, calleeRef, *calledFunction) ? resolveCallPayload(codeGen, calleeRef) : nullptr;
    MicroReg                               callTargetReg     = MicroReg::invalid();
    MicroReg                               closureContextReg = MicroReg::invalid();

    if (calleePayload)
    {
        const ScopedDebugSource debugSource(builder, *calleePayload);
        CodeGenNodePayload      callablePayload = *calleePayload;
        TypeRef                 callableTypeRef = CodeGenExprView::payloadTypeRef(codeGen, callablePayload, calleeRef);
        CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, callablePayload, callableTypeRef);
        SWC_ASSERT(callableTypeRef.isValid() && codeGen.typeMgr().get(callableTypeRef).isFunction());
        callTargetReg = materializeCallTargetReg(codeGen, callablePayload, *calledFunction, callConv, closureContextReg);
    }

    // Lower calls in three phases: prepare semantic arguments, let ABICall perform
    // ABI placement and call emission, then materialize the return and post-call
    // cleanups back into the AST payload.
    SmallVector<ResolvedCallArgument> args;
    PreparedCallArguments             preparedArgs;
    codeGen.appendResolvedCallArguments(codeGen.curNodeRef(), args);
    SWC_RESULT(buildPreparedABIArguments(preparedArgs, codeGen, codeGen.curNodeRef(), *calledFunction, closureContextReg, args));

    if (!callTargetReg.isValid() && codeGen.isNativeBuild() && codeGen.ctx().cmdLine().targetOs == Runtime::TargetOs::Windows &&
        calledFunction == codeGen.compiler().runtimeFunctionSymbol(codeGen.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::TlsGetValue)))
    {
        // This internal runtime operation needs the value alone; unlike the
        // public Win32 binding, it has no GetLastError contract to preserve.
        SWC_ASSERT(preparedArgs.args.size() == 1 && preparedArgs.transientStackSize == 0 && preparedArgs.postCallDrops.empty());
        const MicroReg      tlsIdReg  = preparedArgs.args[0].srcReg;
        const MicroReg      resultReg = codeGen.setPayloadValue(codeGen.curNodeRef(), calledFunction->returnTypeRef()).reg;
        const MicroLabelRef slowPath  = builder.createLabel();
        const MicroLabelRef done      = builder.createLabel();
        builder.emitCmpRegImm(tlsIdReg, ApInt(64, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, slowPath);
        const MicroReg tlsIdPlusOneReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(tlsIdPlusOneReg, tlsIdReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(tlsIdPlusOneReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegTlsSlot(resultReg, tlsIdPlusOneReg);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        builder.placeLabel(slowPath);
        const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.args);
        ABICall::callLocal(builder, callConvKind, calledFunction, preparedCall);
        ABICall::materializeReturnToReg(builder, resultReg, callConvKind, normalizedRet);
        builder.placeLabel(done);
        return Result::Continue;
    }

    isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs.args);
    MicroReg              resultStorageReg        = MicroReg::invalid();
    SymbolVariable*       directVarInitStorageSym = nullptr;
    SymbolVariable*       directReturnStorageSym  = nullptr;
    bool                  usesDirectReturnStorage = false;
    const bool            needsResultStorage      = normalizedRet.isIndirect || normalizedRet.isSystemVStorage();
    const SymbolVariable* resultSlotSym           = nullptr;
    if (needsResultStorage)
    {
        // Reuse destination storage for both hidden-pointer and split-register results.
        // A dedicated semantic storage slot keeps other results in the caller's frame.
        CodeGenFunctionHelpers::tryUseDirectVarInitStorage(codeGen, codeGen.curNodeRef(), calledFunction->returnTypeRef(), resultStorageReg, directVarInitStorageSym);

        if (!resultStorageReg.isValid())
            usesDirectReturnStorage = CodeGenFunctionHelpers::tryUseDirectReturnStorage(codeGen, codeGen.curNodeRef(), calledFunction->returnTypeRef(), resultStorageReg, directReturnStorageSym);

        const CodeGenNodePayload* nodePayload = codeGen.safePayload(codeGen.curNodeRef());
        if (!resultStorageReg.isValid() &&
            nodePayload &&
            nodePayload->runtimeStorageSym != nullptr &&
            ((nodePayload->runtimeStorageSym->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && codeGen.localStackBaseReg().isValid()) ||
             CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *nodePayload->runtimeStorageSym)))
            resultStorageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());

        resultSlotSym = directVarInitStorageSym ? directVarInitStorageSym : directReturnStorageSym;
        if (!resultSlotSym && nodePayload)
            resultSlotSym = nodePayload->runtimeStorageSym;
        if (normalizedRet.isIndirect)
            SWC_RESULT(CodeGenSafety::emitCallerReturnSlotCheck(codeGen, resultStorageReg, normalizedRet.indirectSize, resultSlotSym));
    }

    // prepareArgs handles register placement, stack slots, and hidden indirect return arg.
    const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.args, normalizedRet, normalizedRet.isIndirect ? resultStorageReg : MicroReg::invalid());
    if (calledFunction->hasInterfaceMethodSlot() && calledFunction->name(codeGen.ctx()) == "free" && CodeGenSafety::hasLifecycleSanity(codeGen) && calledFunction->isAllocatorRelease(codeGen.ctx()))
    {
        // Interface dispatch has no direct-call relocation carrying a FREES summary.
        // Preserve the release of request.address before the opaque call discards
        // its provenance. This marker emits no machine instruction.
        SWC_ASSERT(preparedArgs.args.size() == 2);
        const auto*             inlinePayload   = codeGen.frame().currentInlineContext().payload;
        const SourceCodeRef     releaseLocation = inlinePayload ? codeGen.node(inlinePayload->callRef).codeRef() : codeGen.curNode().codeRef();
        const ScopedDebugSource debugSource(builder, releaseLocation);
        builder.emitSanityRelease(callConv.intArgRegs[1], offsetof(Runtime::AllocatorRequest, address));
    }

    CodeGenNodePayload& nodePayload = codeGen.setPayload(codeGen.curNodeRef(), nodePayloadTypeRef);
    if (!normalizedRet.isVoid)
        nodePayload.reg = normalizedRet.isFloat ? codeGen.nextVirtualFloatRegister() : codeGen.nextVirtualIntRegister();
    if (directVarInitStorageSym)
        nodePayload.setRuntimeStorageSymbol(directVarInitStorageSym);
    else if (usesDirectReturnStorage)
        nodePayload.setRuntimeStorageSymbol(directReturnStorageSym);
    emitFunctionCall(codeGen, *calledFunction, preparedCall, callTargetReg);
    if (preparedArgs.transientStackSize)
        builder.emitOpBinaryRegImm(callConv.stackPointer, ApInt(preparedArgs.transientStackSize, 64), MicroOp::Add, MicroOpBits::B64);

    ABICall::materializeReturnToReg(builder, nodePayload.reg, callConvKind, normalizedRet, resultStorageReg);
    setPayloadStorageKind(nodePayload, needsResultStorage);

    // Drop the '#move' argument temporaries: a no-op when the callee consumed them.
    for (const PostCallTemporaryDrop& drop : preparedArgs.postCallDrops)
        SWC_RESULT(codeGen.emitLifecycle(drop.typeRef, CodeGenLifecycleKind::Drop, drop.addressReg));

    if (calledFunction->isFallible())
    {
        if (!callTargetReg.isValid() && calledFunction->neverReturnsSuccess())
            SWC_RESULT(emitFallibleFailureJump(codeGen));
        else if (!isReturnedTryWithPlainFailure(codeGen, *calledFunction, usesDirectReturnStorage))
            SWC_RESULT(emitFallibleFailureJumpIfHasError(codeGen));
    }

    // Only the success edge owns a result that can be destroyed.
    const bool ownsTemporaryResult = needsResultStorage && directVarInitStorageSym == nullptr && !usesDirectReturnStorage;
    if (ownsTemporaryResult && codeGen.hasLifecycle(calledFunction->returnTypeRef(), CodeGenLifecycleKind::Drop))
    {
        const SymbolVariable* storageSym = codeGen.runtimeStorageSymbol(codeGen.curNodeRef());
        if (storageSym && storageSym->hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage))
            codeGen.registerTemporaryDrop(codeGen.curNodeRef(), calledFunction->returnTypeRef(), *storageSym);
    }

    return Result::Continue;
}

Result CodeGenCallHelpers::emitCallWithResolvedArgsToReg(CodeGen& codeGen, AstNodeRef callRef, const SymbolFunction& calledFunction, std::span<const ResolvedCallArgument> args, MicroReg resultReg)
{
    codeGen.function().addCallDependency(&calledFunction);

    const CallConvKind                     callConvKind  = calledFunction.callConvKind();
    const CallConv&                        callConv      = CallConv::get(callConvKind);
    const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(calledFunction.returnTypeRef()), ABITypeNormalize::Usage::Return);
    SWC_ASSERT(!normalizedRet.isVoid);
    SWC_ASSERT(!normalizedRet.isIndirect && !normalizedRet.isSystemVStorage());

    PreparedCallArguments preparedArgs;
    SWC_RESULT(buildPreparedABIArguments(preparedArgs, codeGen, callRef, calledFunction, MicroReg::invalid(), args));
    isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs.args);

    MicroBuilder&               builder      = codeGen.builder();
    const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.args.span());
    if (calledFunction.isForeign())
        ABICall::callExtern(builder, callConvKind, &calledFunction, preparedCall);
    else
        ABICall::callLocal(builder, callConvKind, &calledFunction, preparedCall);

    if (preparedArgs.transientStackSize)
        builder.emitOpBinaryRegImm(callConv.stackPointer, ApInt(preparedArgs.transientStackSize, 64), MicroOp::Add, MicroOpBits::B64);

    ABICall::materializeReturnToReg(builder, resultReg, callConvKind, normalizedRet);

    // Drop the '#move' argument temporaries: a no-op when the callee consumed them.
    for (const PostCallTemporaryDrop& drop : preparedArgs.postCallDrops)
        SWC_RESULT(codeGen.emitLifecycle(drop.typeRef, CodeGenLifecycleKind::Drop, drop.addressReg));

    return Result::Continue;
}

Result CodeGenCallHelpers::emitCallWithResolvedArgs(CodeGen& codeGen, AstNodeRef callRef, const SymbolFunction& calledFunction, std::span<const ResolvedCallArgument> args)
{
    codeGen.function().addCallDependency(&calledFunction);

    const CallConvKind                     callConvKind  = calledFunction.callConvKind();
    const CallConv&                        callConv      = CallConv::get(callConvKind);
    const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(codeGen.ctx(), callConv, codeGen.typeMgr().get(calledFunction.returnTypeRef()), ABITypeNormalize::Usage::Return);
    SWC_ASSERT(normalizedRet.isVoid);

    PreparedCallArguments preparedArgs;
    SWC_RESULT(buildPreparedABIArguments(preparedArgs, codeGen, callRef, calledFunction, MicroReg::invalid(), args));
    isolatePreparedRegisterArgSources(codeGen, callConv, preparedArgs.args);

    MicroBuilder&               builder      = codeGen.builder();
    const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, callConvKind, preparedArgs.args.span());
    if (calledFunction.isForeign())
        ABICall::callExtern(builder, callConvKind, &calledFunction, preparedCall);
    else
        ABICall::callLocal(builder, callConvKind, &calledFunction, preparedCall);

    if (preparedArgs.transientStackSize)
        builder.emitOpBinaryRegImm(callConv.stackPointer, ApInt(preparedArgs.transientStackSize, 64), MicroOp::Add, MicroOpBits::B64);

    // Drop the '#move' argument temporaries: a no-op when the callee consumed them.
    for (const PostCallTemporaryDrop& drop : preparedArgs.postCallDrops)
        SWC_RESULT(codeGen.emitLifecycle(drop.typeRef, CodeGenLifecycleKind::Drop, drop.addressReg));

    return Result::Continue;
}
SWC_END_NAMESPACE();
