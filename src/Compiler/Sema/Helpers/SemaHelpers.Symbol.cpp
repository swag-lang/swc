#include "pch.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Backend/RuntimeTypeInfo.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantExtract.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaAccess.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaSymbolLookup.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/Fold.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{

    // A binding to a nullable slot ('&nullable *T', what an 'opIndex' hands back) is exactly
    // as nullable as the slot it names. References are transparent, so the layer must be
    // looked through before deciding whether a use site still needs a proof.
    bool useSiteTypeIsNullable(Sema& sema, const SemaNodeView& view)
    {
        TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), view.typeRef());
        if (typeRef.isInvalid())
            typeRef = view.typeRef();
        return typeRef.isValid() && sema.typeMgr().get(typeRef).isNullable();
    }

    Result checkPointerArithmeticOperand(Sema& sema, AstNodeRef nodeRef, AstNodeRef operandRef, const SemaNodeView& operandView, const TypeInfo& operandType)
    {
        if (!operandType.isAnyPointer())
            return Result::Continue;

        TypeRef         payloadTypeRef = operandType.payloadTypeRef();
        const TypeInfo* payloadType    = nullptr;
        if (payloadTypeRef != sema.typeMgr().typeVoid())
        {
            payloadType                   = &sema.typeMgr().get(payloadTypeRef);
            const TypeInfo* unwrappedType = payloadType->unwrapAliasEnumType(sema.ctx());
            if (unwrappedType)
                payloadType = unwrappedType;
            payloadTypeRef = payloadType->typeRef();
        }

        if (payloadTypeRef == sema.typeMgr().typeVoid())
            return SemaError::raisePointerArithmeticVoidPointer(sema, nodeRef, operandRef, operandView.typeRef());
        if (operandType.isValuePointer())
            return SemaError::raisePointerArithmeticValuePointer(sema, nodeRef, operandRef, operandView.typeRef());

        // A pointer's own type is complete before its pointee layout. Both binary and compound
        // arithmetic need that layout for their element stride before code generation can start.
        return sema.waitSemaCompleted(payloadType, operandRef);
    }

    // A pointer beside a struct is not pointer arithmetic: it reaches here when none of the
    // struct's operator overloads accepts a pointer, so the operator does not apply to the pair.
    // Report that rather than a pointer-arithmetic rule, and say how to reach the value when the
    // pointer points to the struct's own type.
    Result checkPointerOperandPair(Sema& sema, AstNodeRef nodeRef, AstNodeRef leftRef, AstNodeRef rightRef, const SemaNodeView& leftView, const SemaNodeView& rightView, const TypeInfo& leftType, const TypeInfo& rightType)
    {
        const bool structPair = (leftType.isAnyPointer() && rightType.isStruct()) || (rightType.isAnyPointer() && leftType.isStruct());
        if (!structPair)
            return Result::Continue;

        const bool          pointerRight  = rightType.isAnyPointer();
        const TypeInfo&     pointerType   = pointerRight ? rightType : leftType;
        const SemaNodeView& otherView     = pointerRight ? leftView : rightView;
        const AstNodeRef    pointerRef    = pointerRight ? rightRef : leftRef;
        const TypeRef       pointeeRef    = sema.typeMgr().unwrapAliasEnum(sema.ctx(), pointerType.payloadTypeRef());
        const TypeRef       otherRef      = sema.typeMgr().unwrapAliasEnum(sema.ctx(), otherView.typeRef());
        const bool          pointsToOther = pointeeRef.isValid() && pointeeRef == otherRef;
        return SemaError::raiseBinaryOperandType(sema, nodeRef, pointerRef, leftView.typeRef(), rightView.typeRef(), pointsToOther ? pointeeRef : TypeRef::invalid());
    }

    bool blockPointerPayloadsMatch(Sema& sema, const TypeInfo& leftType, const TypeInfo& rightType)
    {
        TypeRef leftPayloadTypeRef  = leftType.payloadTypeRef();
        TypeRef rightPayloadTypeRef = rightType.payloadTypeRef();
        if (leftPayloadTypeRef == rightPayloadTypeRef)
            return true;

        leftPayloadTypeRef = sema.typeMgr().unwrapAliasEnum(sema.ctx(), leftPayloadTypeRef);

        rightPayloadTypeRef = sema.typeMgr().unwrapAliasEnum(sema.ctx(), rightPayloadTypeRef);

        return leftPayloadTypeRef == rightPayloadTypeRef;
    }

    bool isPointerOrReferenceAliasAware(Sema& sema, const SemaNodeView& view)
    {
        const TypeInfo& typeInfo = SemaHelpers::aliasEnumType(sema, view);
        return typeInfo.isPointerOrReference();
    }

    TypeRef countOfPassthroughTypeRef(TaskContext& ctx, TypeRef typeRef)
    {
        while (typeRef.isValid())
        {
            const TypeInfo& typeInfo = ctx.typeMgr().get(typeRef);
            if (typeInfo.isReference())
            {
                typeRef = typeInfo.payloadTypeRef();
                continue;
            }

            if (!typeInfo.isAlias())
                return typeRef;

            const TypeInfo* unwrappedType = typeInfo.unwrapAliasType(ctx);
            if (unwrappedType && !unwrappedType->isInt())
                return unwrappedType->typeRef();
            return typeRef;
        }

        return TypeRef::invalid();
    }
}

AstNodeRef SemaHelpers::stripParens(const Sema& sema, AstNodeRef ref)
{
    ref = sema.resolvedNodeRef(ref);
    while (ref.isValid() && sema.node(ref).is(AstNodeId::ParenExpr))
        ref = sema.resolvedNodeRef(sema.node(ref).cast<AstParenExpr>().nodeExprRef);
    return ref;
}

AstNodeRef SemaHelpers::unwrapCallCalleeRef(Sema& sema, AstNodeRef nodeRef)
{
    while (nodeRef.isValid())
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isValid() && resolvedRef != nodeRef)
        {
            nodeRef = resolvedRef;
            continue;
        }

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::ParenExpr))
        {
            nodeRef = node.cast<AstParenExpr>().nodeExprRef;
            continue;
        }

        if (node.is(AstNodeId::QuotedExpr))
        {
            nodeRef = node.cast<AstQuotedExpr>().nodeExprRef;
            continue;
        }

        if (node.is(AstNodeId::GenericArgListExpr))
        {
            nodeRef = node.cast<AstGenericArgListExpr>().nodeExprRef;
            continue;
        }

        break;
    }

    return nodeRef;
}

const SymbolFunction* SemaHelpers::currentLocationFunction(const Sema& sema)
{
    const auto* inlinePayload = effectiveInlinePayload(sema);
    if (inlinePayload && inlinePayload->sourceFunction)
        return SemaRuntime::transparentLocationFunction(inlinePayload->sourceFunction);

    return SemaRuntime::transparentLocationFunction(sema.currentFunction());
}

AstNodeRef SemaHelpers::defaultArgumentExprRef(const SymbolVariable& param)
{
    const AstNode* declNode = param.decl();
    if (!declNode)
        return AstNodeRef::invalid();

    if (const auto* singleVar = declNode->safeCast<AstSingleVarDecl>())
        return singleVar->nodeInitRef;

    if (const auto* multiVar = declNode->safeCast<AstMultiVarDecl>())
        return multiVar->nodeInitRef;

    return AstNodeRef::invalid();
}

bool SemaHelpers::isCallerLocationDefaultInitializer(Sema& sema, AstNodeRef initRef)
{
    if (initRef.isInvalid())
        return false;

    const AstNode& initNode = sema.node(initRef);
    if (!initNode.is(AstNodeId::CompilerLiteral))
        return false;

    const SourceCodeRef codeRef = initNode.codeRef();
    return codeRef.isValid() && sema.token(codeRef).id == TokenId::CompilerCallerLocation;
}

bool SemaHelpers::isDirectCallerLocationDefault(const Sema& /*sema*/, const SymbolVariable& param)
{
    return param.hasExtraFlag(SymbolVariableFlagsE::CallerLocationDefault);
}

void SemaHelpers::pushConstExprRequirement(Sema& sema, AstNodeRef childRef)
{
    SWC_ASSERT(childRef.isValid());
    auto frame = sema.frame();
    frame.addContextFlag(SemaFrameContextFlagsE::RequireConstExpr);
    sema.pushFramePopOnPostChild(std::move(frame), childRef);
}

Result SemaHelpers::makePredefinedEnumConstant(Sema& sema, ConstantRef& outCstRef, IdentifierManager::PredefinedName enumName, int32_t value, const SourceCodeRef& codeRef)
{
    TypeRef typeRef = TypeRef::invalid();
    SWC_RESULT(sema.waitPredefined(enumName, typeRef, codeRef));

    const TaskContext& ctx      = sema.ctx();
    const ConstantRef  valueCst = sema.cstMgr().addS32(ctx, value);
    outCstRef                   = sema.cstMgr().addConstant(ctx, ConstantValue::makeEnumValue(ctx, valueCst, typeRef));
    return Result::Continue;
}

Result SemaHelpers::appendConstantText(Sema& sema, std::span<const AstNodeRef> parts, Utf8& outText)
{
    for (const AstNodeRef partRef : parts)
    {
        SWC_RESULT(SemaCheck::isConstant(sema, partRef));
        const SemaNodeView partView = sema.viewConstant(partRef);
        SWC_ASSERT(partView.hasConstant());
        outText += partView.cst()->toString(sema.ctx());
    }

    return Result::Continue;
}

IdentifierRef SemaHelpers::getUniqueIdentifier(Sema& sema, const std::string_view& name)
{
    const uint32_t id = sema.compiler().atomicId().fetch_add(1);
    return sema.idMgr().addIdentifierOwned(std::format("{}_{}", name, id));
}

namespace
{
    void appendStableOwnerIdentity(const TaskContext& ctx, Utf8& out, const SymbolMap* map)
    {
        for (; map; map = map->ownerSymMap())
        {
            out += '/';

            // A type's full name spells its generic arguments and every scope around it.
            if ((map->isStruct() || map->isInterface() || map->isEnum()) && map->typeRef().isValid())
            {
                out += ctx.typeMgr().get(map->typeRef()).toFullName(ctx);
                return;
            }

            out += map->name(ctx);
        }
    }

    void appendStableFunctionIdentity(const TaskContext& ctx, Utf8& out, const SymbolFunction& function)
    {
        out += '/';
        out += function.name(ctx);

        SmallVector<GenericInstanceKey> args;
        if (function.tryGetGenericInstanceArgs(ctx, args))
        {
            for (const GenericInstanceKey& arg : args)
            {
                out += '\'';
                if (arg.typeRef.isValid())
                    out += ctx.typeMgr().get(arg.typeRef).toFullName(ctx);
                else if (arg.cstRef.isValid())
                    out += ctx.cstMgr().get(arg.cstRef).toString(ctx);
            }
        }

        appendStableOwnerIdentity(ctx, out, function.ownerSymMap());
    }
}

IdentifierRef SemaHelpers::getStableIdentifier(Sema& sema, const AstNode& node, const std::string_view& name)
{
    // Describe what is named rather than when a worker reached it: its declaration, the inline
    // call sites that copied it, and the function or scope that owns it. Generic instances and
    // expansions of one declaration differ by the last two.
    const TaskContext& ctx      = sema.ctx();
    Utf8               identity = name;
    ctx.compiler().appendStableSourceIdentity(identity, node.codeRef());
    for (const SemaInlinePayload* payload = sema.frame().currentInlinePayload(); payload; payload = payload->parentInlinePayload)
        ctx.compiler().appendStableSourceIdentity(identity, payload->callSite);

    if (const SymbolFunction* function = sema.frame().currentFunction())
        appendStableFunctionIdentity(ctx, identity, *function);
    else
        appendStableOwnerIdentity(ctx, identity, SemaFrame::currentSymMap(sema));

    // Two independent 32-bit hashes keep collisions out of reach in a large module.
    const uint64_t hash = (static_cast<uint64_t>(Math::hash(identity.view())) << 32) | Math::hash(identity.view(), 0x9e3779b97f4a7c15ull);
    return sema.idMgr().addIdentifierOwned(std::format("{}_{:016x}", name, hash));
}

IdentifierRef SemaHelpers::resolveIdentifier(Sema& sema, const SourceCodeRef& codeRef)
{
    const SourceView& srcView = sema.srcView(codeRef.srcViewRef);
    const Token&      tok     = srcView.token(codeRef.tokRef);
    if (Token::isCompilerUniq(tok.id))
        return resolveUniqIdentifier(sema, tok.id);

    return sema.idMgr().addIdentifier(sema.ctx(), codeRef);
}

bool SemaHelpers::nullabilityValidatedBeforeInlining(const Sema& sema)
{
    const SemaInlinePayload* inlinePayload = effectiveInlinePayload(sema);
    if (!inlinePayload || !inlinePayload->sourceFunction)
        return false;

    const AttributeList& attributes = inlinePayload->sourceFunction->attributes();
    return !attributes.hasMacroOrMixin();
}

const SemaInlinePayload* SemaHelpers::effectiveInlinePayload(const Sema& sema)
{
    // Walk the visit path from the current node outward and let the CLOSEST inline
    // context win, whether it is an explicit #inject override or a materialized inline
    // body's payload. A separate "all overrides first, then any payload" lookup would let
    // an outer caller's #inject override shadow an inner inline that is materialized inside
    // it — e.g. a foreach `opVisit` macro expanded inside an inlined callee, whose own
    // #inject must see the opVisit payload (to route the loop body's `return` to the
    // inlined callee) rather than the enclosing caller's override.
    for (uint32_t i = 0;; i++)
    {
        const AstNodeRef nodeRef = (i == 0) ? sema.curNodeRef() : sema.visit().parentNodeRef(i - 1);
        if (nodeRef.isInvalid())
            break;
        void* inlinePayload   = nullptr;
        void* overridePayload = nullptr;
        sema.inlineContext(nodeRef, inlinePayload, overridePayload);
        if (overridePayload)
            return static_cast<const SemaInlineContextOverride*>(overridePayload)->targetInlinePayload;
        if (inlinePayload)
            return static_cast<const SemaInlinePayload*>(inlinePayload);
    }

    if (const auto* inlinePayload = sema.frame().currentInlinePayload())
        return inlinePayload;

    const SymbolFunction* currentFn = sema.currentFunction();
    if (!currentFn)
        return nullptr;

    return Sema::inlinePayload(*currentFn);
}

IdentifierRef SemaHelpers::resolveCodeParamIdentifier(const Sema& sema, const uint32_t slot)
{
    const auto* inlinePayload = sema.frame().currentInlinePayload();
    if (!inlinePayload)
        inlinePayload = effectiveInlinePayload(sema);
    if (!inlinePayload)
        return IdentifierRef::invalid();

    // Call-site renames (foreach names, '#code(a, b)' binder) win, walking the
    // payload chain so forwarding a code value keeps the outermost rename.
    for (const auto* payload = inlinePayload; payload; payload = payload->parentInlinePayload)
    {
        const SemaInlineCodeData* codeData = payload->codeData;
        if (codeData && slot < codeData->aliasIdentifiers.size() && codeData->aliasIdentifiers[slot].isValid())
            return codeData->aliasIdentifiers[slot];
    }

    // No rename anywhere in the chain: fall back to the declared '#code' parameter
    // name ('stmt: #code(v, dbl)' names slot 0 'v', slot 1 'dbl').
    for (const auto* payload = inlinePayload; payload; payload = payload->parentInlinePayload)
    {
        const SemaInlineCodeData* codeData = payload->codeData;
        if (codeData && slot < codeData->codeParamNames.size() && codeData->codeParamNames[slot].isValid())
            return codeData->codeParamNames[slot];
    }

    return IdentifierRef::invalid();
}

namespace
{
    uint32_t uniqSlotIndex(const TokenId tokenId)
    {
        SWC_ASSERT(Token::isCompilerUniq(tokenId));
        return static_cast<uint32_t>(tokenId) - static_cast<uint32_t>(TokenId::CompilerUniq0);
    }
}

namespace
{
    AstNodeRef uniqSyntaxScopeNodeRef(Sema& sema)
    {
        return sema.frame().syntaxScopeNodeRef();
    }
}

namespace
{
    SemaInlinePayload* mixinInlinePayloadForUniq(Sema& sema)
    {
        auto* inlinePayload = sema.frame().currentInlinePayload();
        if (!inlinePayload || !inlinePayload->sourceFunction)
            return nullptr;
        if (!inlinePayload->sourceFunction->attributes().hasRtFlag(RtAttributeFlagsE::Mixin))
            return nullptr;
        if (uniqSyntaxScopeNodeRef(sema) != inlinePayload->inlineRootRef)
            return nullptr;
        return inlinePayload;
    }
}

namespace
{
    const SemaInlinePayload* mixinInlinePayloadForNestedUniqUse(Sema& sema)
    {
        const auto* inlinePayload = sema.frame().currentInlinePayload();
        if (!inlinePayload || !inlinePayload->sourceFunction)
            return nullptr;
        if (inlinePayload->inlineRootRef.isInvalid())
            return nullptr;
        if (!inlinePayload->sourceFunction->attributes().hasRtFlag(RtAttributeFlagsE::Mixin))
            return nullptr;
        if (sema.frame().inlineContextRootRef() != inlinePayload->inlineRootRef)
            return nullptr;
        return inlinePayload;
    }
}

IdentifierRef SemaHelpers::ensureCurrentScopeUniqIdentifier(Sema& sema, const TokenId tokenId)
{
    SWC_ASSERT(Token::isCompilerUniq(tokenId));
    const uint32_t slot = uniqSlotIndex(tokenId);
    if (auto* inlinePayload = mixinInlinePayloadForUniq(sema))
    {
        // Every mixin expansion owns code data.
        SWC_ASSERT(inlinePayload->codeData != nullptr);
        auto&               uniqIdentifiers = inlinePayload->codeData->uniqIdentifiers;
        const IdentifierRef done            = uniqIdentifiers[slot];
        if (done.isValid())
            return done;

        const IdentifierRef idRef = getUniqueIdentifier(sema, std::format("__uniq{}", slot));
        uniqIdentifiers[slot]     = idRef;
        return idRef;
    }

    auto&               scope = sema.curScope();
    const IdentifierRef done  = scope.uniqIdentifier(slot);
    if (done.isValid())
        return done;

    const IdentifierRef idRef = getUniqueIdentifier(sema, std::format("__uniq{}", slot));
    scope.setUniqIdentifier(slot, idRef);
    return idRef;
}

IdentifierRef SemaHelpers::resolveUniqIdentifier(Sema& sema, const TokenId tokenId)
{
    SWC_ASSERT(Token::isCompilerUniq(tokenId));

    const uint32_t slot = uniqSlotIndex(tokenId);
    for (const SemaScope* scope = sema.lookupScope(); scope; scope = scope->lookupParent())
    {
        const IdentifierRef idRef = scope->uniqIdentifier(slot);
        if (idRef.isValid())
            return idRef;
    }

    if (const auto* inlinePayload = mixinInlinePayloadForNestedUniqUse(sema))
    {
        SWC_ASSERT(inlinePayload->codeData != nullptr);
        const IdentifierRef idRef = inlinePayload->codeData->uniqIdentifiers[slot];
        if (idRef.isValid())
            return idRef;
    }

    return ensureCurrentScopeUniqIdentifier(sema, tokenId);
}

Result SemaHelpers::checkBinaryOperandTypes(Sema& sema, AstNodeRef nodeRef, TokenId op, AstNodeRef leftRef, AstNodeRef rightRef, const SemaNodeView& leftView, const SemaNodeView& rightView)
{
    switch (op)
    {
        case TokenId::SymPlus:
        case TokenId::SymMinus:
        {
            const TypeInfo& leftType  = aliasEnumType(sema, leftView);
            const TypeInfo& rightType = aliasEnumType(sema, rightView);
            SWC_RESULT(checkPointerOperandPair(sema, nodeRef, leftRef, rightRef, leftView, rightView, leftType, rightType));
            SWC_RESULT(checkPointerArithmeticOperand(sema, nodeRef, leftRef, leftView, leftType));
            SWC_RESULT(checkPointerArithmeticOperand(sema, nodeRef, rightRef, rightView, rightType));

            if (leftType.isBlockPointer() && aliasType(sema, rightView).isIntLike())
                return Result::Continue;
            if (leftType.isBlockPointer() && rightType.isBlockPointer())
            {
                if (op == TokenId::SymMinus && blockPointerPayloadsMatch(sema, leftType, rightType))
                    return Result::Continue;
                return SemaError::raiseBinaryOperandType(sema, nodeRef, rightRef, leftView.typeRef(), rightView.typeRef());
            }
            if (op == TokenId::SymPlus && aliasType(sema, leftView).isIntLike() && rightType.isBlockPointer())
                return Result::Continue;
            break;
        }

        default:
            break;
    }

    // Element-wise simd arithmetic: both sides carry the same vector type, or
    // one side is a scalar broadcasting over the other's lanes (a shift count
    // stays a plain integer). Each operator is limited to the lane set the
    // hardware provides on every target.
    const TypeInfo& leftAliasType  = aliasType(sema, leftView);
    const TypeInfo& rightAliasType = aliasType(sema, rightView);
    if (leftAliasType.isSimd() || rightAliasType.isSimd())
    {
        const bool      leftSimd   = leftAliasType.isSimd();
        const bool      rightSimd  = rightAliasType.isSimd();
        const TypeInfo& vecType    = leftSimd ? leftAliasType : rightAliasType;
        const TypeInfo& laneType   = sema.typeMgr().get(vecType.payloadSimdLaneTypeRef());
        const bool      floatLanes = laneType.isFloat();

        const bool isShift = op == TokenId::SymLowerLower || op == TokenId::SymGreaterGreater;
        if (isShift)
        {
            if (!leftSimd || rightSimd || !rightAliasType.isIntLike())
                return SemaError::raiseBinaryOperandType(sema, nodeRef, rightRef, leftView.typeRef(), rightView.typeRef());
        }
        else if (leftSimd && rightSimd)
        {
            const bool sameShape = leftAliasType.payloadSimdLaneTypeRef() == rightAliasType.payloadSimdLaneTypeRef() &&
                                   leftAliasType.payloadSimdLaneCount() == rightAliasType.payloadSimdLaneCount();
            if (!sameShape)
                return SemaError::raiseBinaryOperandType(sema, nodeRef, rightRef, leftView.typeRef(), rightView.typeRef());
        }
        else
        {
            const TypeInfo&  scalarType = leftSimd ? rightAliasType : leftAliasType;
            const AstNodeRef scalarRef  = leftSimd ? rightRef : leftRef;
            if (!scalarType.isScalarNumeric())
                return SemaError::raiseBinaryOperandType(sema, nodeRef, scalarRef, leftView.typeRef(), rightView.typeRef());
        }

        // The lane legality of each operator. Operations without one packed
        // instruction are accepted when the backend has a portable lowering.
        bool legal = true;
        switch (op)
        {
            case TokenId::SymPercent:
            case TokenId::SymSlash:
            {
                if (floatLanes && op == TokenId::SymSlash)
                    break;

                const uint32_t laneBits       = laneType.isInt() ? laneType.payloadIntBits() : 0;
                const bool     packedDivision = laneBits == 16 || laneBits == 32;
                const bool     qwordDivision  = laneBits == 64;
                if (leftSimd && rightSimd && (packedDivision || qwordDivision) && rightView.hasConstant())
                {
                    const auto   bytes     = rightView.cst()->getArray();
                    const size_t laneBytes = laneBits / 8;
                    SWC_ASSERT(bytes.size() == leftAliasType.payloadSimdLaneCount() * laneBytes);
                    for (size_t index = 0; index < bytes.size(); index += laneBytes)
                    {
                        const auto lane = bytes.subspan(index, laneBytes);
                        if (std::ranges::all_of(lane, [](std::byte byte) { return byte == std::byte{}; }))
                        {
                            auto diag = SemaError::reportFoldSafety(sema, Math::FoldStatus::DivisionByZero, nodeRef, SemaError::ReportLocation::Token);
                            diag.addArgument(Diagnostic::ARG_INDEX, index / laneBytes);
                            diag.last().addSpan(sema.node(rightRef).codeRangeWithChildren(sema.ctx(), sema.ast()), DiagnosticId::sema_note_zero_divisor_here, DiagnosticSeverity::Note);
                            diag.report(sema.ctx());
                            return Result::Error;
                        }

                        if (qwordDivision)
                        {
                            uint64_t bits;
                            std::memcpy(&bits, lane.data(), sizeof(bits));
                            const bool negative = laneType.isIntSigned() && std::bit_cast<int64_t>(bits) < 0;
                            legal &= std::has_single_bit(negative ? uint64_t{0} - bits : bits);
                        }
                    }
                    break;
                }

                const bool scalarInt             = leftSimd && !rightSimd && rightAliasType.isIntLike();
                const bool constantQwordDivision = scalarInt && qwordDivision && rightView.hasConstant();
                legal                            = (scalarInt && packedDivision) || constantQwordDivision;
                if (legal && rightView.hasConstant())
                {
                    const ApsInt divisor = rightView.cst()->getIntLike();
                    if (divisor.isZero())
                        return SemaError::raiseDivZero(sema, nodeRef, rightRef);
                    if (constantQwordDivision)
                    {
                        const bool negative = !divisor.isUnsigned() && divisor.isNegative();
                        legal               = negative ? divisor.fits64() && std::has_single_bit(uint64_t{0} - static_cast<uint64_t>(divisor.asI64()))
                                                       : divisor.fit64() && std::has_single_bit(divisor.as64());
                    }
                }
                break;
            }
            case TokenId::SymAsterisk:
                legal = true;
                break;
            case TokenId::SymAmpersand:
            case TokenId::SymPipe:
            case TokenId::SymCircumflex:
                legal = !floatLanes;
                break;
            case TokenId::SymLowerLower:
                legal = !floatLanes;
                break;
            case TokenId::SymGreaterGreater:
                legal = !floatLanes;
                break;
            default:
                break;
        }

        if (!legal)
        {
            auto diag = SemaError::report(sema, DiagnosticId::sema_err_simd_operator, nodeRef, SemaError::ReportLocation::Token);
            diag.addArgument(Diagnostic::ARG_TYPE, (leftSimd ? leftView : rightView).typeRef());
            diag.report(sema.ctx());
            return Result::Error;
        }

        return Result::Continue;
    }

    // Arithmetic works on any scalar number, apart from the remainder, which needs integers as it
    // does on vector lanes. The bitwise operators need integers too, except when both sides are
    // the very same flags enum, where they combine enumerators.
    if (Token::isOpArithmetic(op))
    {
        const bool isRemainder = op == TokenId::SymPercent;
        if (!leftAliasType.isScalarNumeric() || (isRemainder && leftAliasType.isFloat()))
            return SemaError::raiseBinaryOperandType(sema, nodeRef, leftRef, leftView.typeRef(), rightView.typeRef());
        if (!rightAliasType.isScalarNumeric() || (isRemainder && rightAliasType.isFloat()))
            return SemaError::raiseBinaryOperandType(sema, nodeRef, rightRef, leftView.typeRef(), rightView.typeRef());
    }
    else if (Token::isOpBitwise(op))
    {
        const bool sameFlagsEnum = op != TokenId::SymGreaterGreater && op != TokenId::SymLowerLower &&
                                   leftAliasType.isEnumFlags() && rightAliasType.isEnumFlags() &&
                                   leftView.typeRef() == rightView.typeRef();
        if (!sameFlagsEnum)
        {
            if (!leftAliasType.isIntLike())
                return SemaError::raiseBinaryOperandType(sema, nodeRef, leftRef, leftView.typeRef(), rightView.typeRef());
            if (!rightAliasType.isIntLike())
                return SemaError::raiseBinaryOperandType(sema, nodeRef, rightRef, leftView.typeRef(), rightView.typeRef());
        }
    }

    return Result::Continue;
}

Result SemaHelpers::castBinaryRightToLeft(Sema& sema, TokenId op, AstNodeRef nodeRef, const SemaNodeView& leftView, SemaNodeView& rightView, CastKind castKind)
{
    SWC_UNUSED(nodeRef);
    switch (op)
    {
        case TokenId::SymPlus:
        case TokenId::SymMinus:
        {
            const TypeInfo& leftType  = aliasEnumType(sema, leftView);
            const TypeInfo& rightType = aliasEnumType(sema, rightView);
            if (leftType.isAnyPointer() && aliasType(sema, rightView).isIntLike())
            {
                if (rightView.type()->isScalarNumeric())
                    SWC_RESULT(Cast::cast(sema, rightView, sema.typeMgr().typeS64(), CastKind::Implicit));
                return Result::Continue;
            }
            if (aliasType(sema, leftView).isIntLike() && rightType.isAnyPointer())
            {
                return Result::Continue;
            }
            if (leftType.isAnyPointer() && rightType.isAnyPointer())
            {
                return Result::Continue;
            }
            break;
        }

        default:
            break;
    }

    if (op == TokenId::SymGreaterGreater || op == TokenId::SymLowerLower)
        return Result::Continue;

    SWC_RESULT(Cast::cast(sema, rightView, leftView.typeRef(), castKind));
    return Result::Continue;
}

Result SemaHelpers::resolveCountOfResult(Sema& sema, CountOfResultInfo& outResult, AstNodeRef exprRef)
{
    outResult               = {};
    auto               ctx  = sema.ctx();
    const SemaNodeView view = sema.viewTypeConstant(exprRef);

    if (!view.type())
        return SemaError::raise(sema, DiagnosticId::sema_err_not_value_expr, view.nodeRef());

    if (view.cst())
    {
        if (view.cst()->isString())
        {
            outResult.cstRef  = sema.cstMgr().addInt(ctx, view.cst()->getString().length());
            outResult.typeRef = sema.cstMgr().get(outResult.cstRef).typeRef();
            return Result::Continue;
        }

        if (view.cst()->isSlice())
        {
            const uint64_t count = view.cst()->getSliceCount();
            outResult.cstRef     = sema.cstMgr().addInt(ctx, count);
            outResult.typeRef    = sema.cstMgr().get(outResult.cstRef).typeRef();
            return Result::Continue;
        }

        if (view.cst()->isInt())
        {
            const ApsInt& countValue = view.cst()->getInt();
            if (!countValue.isUnsigned() && countValue.isNegative())
            {
                auto diag = SemaError::report(sema, DiagnosticId::sema_err_count_negative, view.nodeRef());
                diag.addArgument(Diagnostic::ARG_VALUE, view.cst()->toString(ctx));
                diag.report(ctx);
                return Result::Error;
            }

            SWC_RESULT(Cast::concretizeConstant(sema, outResult.cstRef, view.nodeRef(), view.cstRef(), TypeInfo::Sign::Unsigned));
            outResult.typeRef = sema.cstMgr().get(outResult.cstRef).typeRef();
            return Result::Continue;
        }
    }

    const TypeRef   countTypeRef = unwrapAliasRefType(ctx, view.typeRef());
    const TypeInfo& countType    = sema.typeMgr().get(countTypeRef);

    if (countType.isEnum())
    {
        SWC_RESULT(sema.waitSemaCompleted(&countType, view.nodeRef()));
        outResult.cstRef  = sema.cstMgr().addInt(ctx, countType.payloadSymEnum().count());
        outResult.typeRef = sema.cstMgr().get(outResult.cstRef).typeRef();
        return Result::Continue;
    }

    if (countType.isCString())
    {
        outResult.typeRef = sema.typeMgr().typeU64();
        return Result::Continue;
    }

    if (countType.isString())
    {
        outResult.typeRef = sema.typeMgr().typeU64();
        return Result::Continue;
    }

    if (countType.isArray())
    {
        const uint64_t  sizeOf     = countType.sizeOf(ctx);
        const TypeRef   typeRef    = countType.payloadArrayElemTypeRef();
        const TypeInfo& ty         = sema.typeMgr().get(typeRef);
        const uint64_t  sizeOfElem = ty.sizeOf(ctx);
        SWC_ASSERT(sizeOfElem > 0);
        outResult.cstRef  = sema.cstMgr().addInt(ctx, sizeOf / sizeOfElem);
        outResult.typeRef = sema.cstMgr().get(outResult.cstRef).typeRef();
        return Result::Continue;
    }

    if (countType.isAggregateArray())
    {
        outResult.cstRef  = sema.cstMgr().addInt(ctx, countType.payloadAggregate().types.size());
        outResult.typeRef = sema.cstMgr().get(outResult.cstRef).typeRef();
        return Result::Continue;
    }

    if (countType.isSlice() || countType.isAnyVariadic())
    {
        outResult.typeRef = sema.typeMgr().typeU64();
        return Result::Continue;
    }

    if (countType.isInt())
    {
        outResult.typeRef = countOfPassthroughTypeRef(ctx, view.typeRef());
        if (!outResult.typeRef.isValid())
            outResult.typeRef = countTypeRef;
        return Result::Continue;
    }

    bool            handledSpecOp = false;
    SymbolFunction* calledFn      = nullptr;
    SWC_RESULT(SemaSpecOp::tryResolveCountOf(sema, exprRef, calledFn, handledSpecOp));
    if (handledSpecOp)
    {
        const SemaNodeView resultView = sema.viewNodeTypeConstant(sema.curNodeRef());
        outResult.typeRef             = resultView.typeRef();
        outResult.cstRef              = resultView.cstRef();
        outResult.calledFn            = calledFn;
        if (!outResult.typeRef.isValid() && calledFn)
            outResult.typeRef = calledFn->returnTypeRef();
        return Result::Continue;
    }

    auto diag = SemaError::report(sema, DiagnosticId::sema_err_invalid_countof_type, view.nodeRef());
    diag.addArgument(Diagnostic::ARG_TYPE, view.typeRef());
    diag.report(ctx);
    return Result::Error;
}

Result SemaHelpers::intrinsicCountOf(Sema& sema, AstNodeRef targetRef, AstNodeRef exprRef)
{
    CountOfResultInfo result;
    SWC_RESULT(resolveCountOfResult(sema, result, exprRef));
    if (result.calledFn != nullptr)
    {
        auto& payload    = sema.ensureSemaPayload<CountOfSpecOpPayload>(targetRef);
        payload.calledFn = result.calledFn;
    }

    if (result.cstRef.isValid())
    {
        sema.setConstant(targetRef, result.cstRef);
        return Result::Continue;
    }

    sema.setType(targetRef, result.typeRef);
    sema.setIsValue(targetRef);
    return Result::Continue;
}

void SemaHelpers::handleSymbolRegistration(Sema& sema, SymbolMap* symbolMap, Symbol* sym)
{
    SWC_ASSERT(symbolMap != nullptr);
    SWC_ASSERT(sym != nullptr);

    if (sym->isVariable())
    {
        auto& symVar = sym->cast<SymbolVariable>();
        if (symbolMap->isStruct())
            symbolMap->cast<SymbolStruct>().addField(&symVar);

        if (sema.curScope().isParameters())
        {
            symVar.addExtraFlag(SymbolVariableFlagsE::Parameter);

            const AstNode* decl = sym->decl();
            if (decl && decl->is(AstNodeId::SingleVarDecl) && decl->cast<AstSingleVarDecl>().hasFlag(AstVarDeclFlagsE::FwdCopy))
                symVar.addExtraFlag(SymbolVariableFlagsE::FwdCopy);
            else if (decl && decl->is(AstNodeId::MultiVarDecl) && decl->cast<AstMultiVarDecl>().hasFlag(AstVarDeclFlagsE::FwdCopy))
                symVar.addExtraFlag(SymbolVariableFlagsE::FwdCopy);

            if (symbolMap->isFunction())
                symbolMap->cast<SymbolFunction>().addParameter(&symVar);
        }
    }

    if (sym->isFunction())
    {
        auto& symFunc = sym->cast<SymbolFunction>();
        if (symbolMap->isInterface())
            symbolMap->cast<SymbolInterface>().addFunction(&symFunc);
        if (symbolMap->isImpl())
            symbolMap->cast<SymbolImpl>().addFunction(sema.ctx(), &symFunc);
    }
}

namespace
{
    bool hasImmediatePostfixCall(const Sema& sema, const AstMemberAccessExpr& node)
    {
        if (node.nodeRightRef.isInvalid())
            return false;

        const TokenRef tokRightRef = sema.node(node.nodeRightRef).tokRef();
        if (!tokRightRef.isValid())
            return false;

        const SourceView& srcView   = sema.srcView(node.srcViewRef());
        const uint32_t    nextIndex = tokRightRef.get() + 1;
        if (nextIndex >= srcView.numTokens())
            return false;

        return srcView.token(TokenRef{nextIndex}).id == TokenId::SymLeftParen;
    }

    const SymbolStruct* resolveGenericRootStructAlias(const Symbol* symbol)
    {
        const Symbol* current = symbol;
        while (current && current->isAlias())
        {
            const auto& alias = current->cast<SymbolAlias>();
            if (alias.isStrict())
                return nullptr;

            const Symbol* next = alias.aliasedSymbol();
            if (!next || next == current)
                return nullptr;

            current = next;
        }

        if (!current || !current->isStruct())
            return nullptr;

        const auto& st = current->cast<SymbolStruct>();
        return st.isGenericRoot() && !st.isGenericInstance() ? &st : nullptr;
    }

    const SymbolStruct* genericStructRootFromQuotedBase(Sema& sema, AstNodeRef exprRef)
    {
        const SemaNodeView view = sema.viewNodeTypeSymbol(exprRef);
        for (const Symbol* sym : view.symbols())
        {
            if (!sym)
                continue;

            if (const auto* genericRoot = resolveGenericRootStructAlias(sym))
                return genericRoot;
        }

        return nullptr;
    }

    bool canSplitQuotedSuffixArgument(Sema& sema, const SymbolStruct& genericRoot, const SemaNodeView& leftView)
    {
        const AstNode* decl = genericRoot.decl();
        if (!decl)
            return false;

        SpanRef spanGenericParamsRef = SpanRef::invalid();
        if (const auto* structDecl = decl->safeCast<AstStructDecl>())
            spanGenericParamsRef = structDecl->spanGenericParamsRef;
        else if (const auto* unionDecl = decl->safeCast<AstUnionDecl>())
            spanGenericParamsRef = unionDecl->spanGenericParamsRef;

        if (!spanGenericParamsRef.isValid())
            return false;

        SmallVector<SemaGeneric::GenericParamDesc> params;
        SemaGeneric::appendGenericParams(sema, *decl, spanGenericParamsRef, params);
        if (params.empty())
            return false;

        switch (params.front().kind)
        {
            case SemaGeneric::GenericParamKind::Type:
                return leftView.typeRef().isValid();
            case SemaGeneric::GenericParamKind::Value:
                return leftView.cstRef().isValid();
        }

        return false;
    }

    Result substituteQuotedGenericMemberCall(Sema& sema, AstNodeRef parentRef, AstNodeRef currentRef, TokenRef tokNameRef, std::span<const Symbol*> symbols, bool& outHandled)
    {
        if (symbols.empty())
            return Result::Continue;

        auto [calleeRef, calleePtr] = sema.ast().makeNode<AstNodeId::Identifier>(tokNameRef);
        SWC_RESULT(SemaSymbolLookup::bindResolvedSymbols(sema, calleeRef, true, symbols));
        sema.setSubstitute(parentRef, calleeRef);
        sema.setSubstitute(currentRef, calleeRef);
        sema.setIsValue(*calleePtr);
        outHandled = true;
        return Result::Continue;
    }

    Result tryLiftQuotedGenericStructMemberAccess(Sema& sema, AstNodeRef currentRef, const AstMemberAccessExpr& node, bool& outHandled)
    {
        outHandled                 = false;
        const AstNodeRef parentRef = sema.visit().parentNodeRef();
        if (parentRef.isInvalid())
            return Result::Continue;

        AstNode&    parentNode = sema.node(parentRef);
        const auto* quotedExpr = parentNode.safeCast<AstQuotedExpr>();
        if (!quotedExpr || quotedExpr->nodeSuffixRef != currentRef)
            return Result::Continue;
        if (!hasImmediatePostfixCall(sema, node))
            return Result::Continue;

        const SymbolStruct* genericRoot = genericStructRootFromQuotedBase(sema, quotedExpr->nodeExprRef);
        if (!genericRoot)
            return Result::Continue;

        const SemaNodeView leftView = sema.viewNodeTypeConstant(node.nodeLeftRef);
        if (!canSplitQuotedSuffixArgument(sema, *genericRoot, leftView))
            return Result::Continue;

        const auto* identRight = sema.node(node.nodeRightRef).safeCast<AstIdentifier>();
        if (!identRight)
            return Result::Continue;

        const IdentifierRef idRef      = SemaHelpers::resolveIdentifier(sema, identRight->codeRef());
        const TokenRef      tokNameRef = identRight->tokRef();
        const SourceCodeRef memberCode{node.srcViewRef(), tokNameRef};

        const AstNodeRef           genericArgRef = node.nodeLeftRef;
        SmallVector<const Symbol*> specializedFunctions;
        for (const SymbolImpl* symImpl : genericRoot->impls())
        {
            if (!symImpl)
                continue;

            // Homonyms stay in declaration order, so this is the ordered subset of getAllSymbols.
            for (const Symbol* sym = symImpl->findFirstSymbol(idRef); sym; sym = sym->nextHomonym())
            {
                if (sym->isIgnored() || !sym->isFunction())
                    continue;

                SymbolFunction* instance = nullptr;
                auto&           fn       = const_cast<SymbolFunction&>(sym->cast<SymbolFunction>());
                SWC_RESULT(SemaGeneric::instantiateFunctionExplicit(sema, fn, std::span{&genericArgRef, 1}, instance));
                if (instance)
                    specializedFunctions.push_back(instance);
            }
        }

        // `Type!{Arg}.member()` is parsed as `Type!{Arg.member}()`. When `member`
        // resolves to a generic static function of the generic root, reinterpret
        // that syntax as an explicit specialization of the function itself.
        if (!specializedFunctions.empty())
            return substituteQuotedGenericMemberCall(sema, parentRef, currentRef, tokNameRef, specializedFunctions.span(), outHandled);

        // For a concrete generic struct specialization, reinterpret the suffix
        // as member lookup on the specialized struct instead of on the suffix argument.
        SymbolStruct* specializedStruct = nullptr;
        auto&         genericRootRef    = const_cast<SymbolStruct&>(*genericRoot);
        SWC_RESULT(SemaGeneric::instantiateStructExplicit(sema, genericRootRef, std::span{&genericArgRef, 1}, specializedStruct));
        if (!specializedStruct)
            return Result::Continue;

        MatchContext lookUpCxt;
        lookUpCxt.codeRef       = memberCode;
        lookUpCxt.noWaitOnEmpty = true;
        lookUpCxt.symMapHint    = specializedStruct;
        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (lookUpCxt.empty())
            return Result::Continue;

        SmallVector<const Symbol*> specializedMembers;
        specializedMembers.reserve(lookUpCxt.count());
        for (const Symbol* sym : lookUpCxt.symbols())
            specializedMembers.push_back(sym);

        return substituteQuotedGenericMemberCall(sema, parentRef, currentRef, tokNameRef, specializedMembers.span(), outHandled);
    }

    bool needsStructMemberRuntimeStorage(Sema& sema, const AstMemberAccessExpr& node, const SemaNodeView& nodeLeftView)
    {
        if (sema.isGlobalScope())
            return false;
        if (!nodeLeftView.type())
            return false;
        if (nodeLeftView.type()->isReference())
            return false;
        if (!sema.isLValue(node.nodeLeftRef))
            return true;

        const SemaNodeView leftSymbolView = sema.viewSymbol(node.nodeLeftRef);
        if (!leftSymbolView.sym() || !leftSymbolView.sym()->isVariable())
            return false;

        const auto& leftSymVar = leftSymbolView.sym()->cast<SymbolVariable>();
        return leftSymVar.hasExtraFlag(SymbolVariableFlagsE::Parameter);
    }

    Result ensureMemberRuntimeStorage(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node)
    {
        auto& payload = SemaHelpers::ensureCodeGenLoweringPayload(sema, targetNodeRef);
        if (payload.runtimeStorageSym == nullptr)
        {
            if (SymbolVariable* boundStorage = SemaHelpers::currentRuntimeStorage(sema))
                payload.runtimeStorageSym = boundStorage;
            else
                payload.runtimeStorageSym = &SemaHelpers::registerUniqueRuntimeStorageSymbol(sema, node, "__member_runtime_storage");
        }

        SmallVector<uint64_t> storageDims;
        storageDims.push_back(8);
        const TypeRef storageTypeRef = sema.typeMgr().addArrayType(storageDims.span(), sema.typeMgr().typeU8());
        return SemaHelpers::ensureRuntimeStorageDeclaredAndCompleted(sema, *payload.runtimeStorageSym, storageTypeRef);
    }

    Result bindMatchedMemberSymbols(Sema& sema, AstNodeRef targetNodeRef, AstNodeRef rightNodeRef, bool allowOverloadSet, std::span<const Symbol*> matchedSymbols)
    {
        SWC_RESULT(SemaSymbolLookup::bindResolvedSymbols(sema, targetNodeRef, allowOverloadSet, matchedSymbols));
        SWC_RESULT(SemaSymbolLookup::bindSymbolList(sema, rightNodeRef, allowOverloadSet, matchedSymbols));
        return Result::Continue;
    }

    Result tryFoldTypeValueKind(Sema& sema, bool& handled, AstNodeRef memberRef, const AstMemberAccessExpr& node, const SemaNodeView& left, IdentifierRef name)
    {
        handled = false;
        if (!sema.isConstExprRequired() || !left.hasConstant() || !left.cst()->isTypeValue() || sema.idMgr().get(name).name != "kind")
            return Result::Continue;

        // The descriptor kind is known from the compiler type alone. Materializing
        // the descriptor here can wait on fields or methods gated by this condition.
        const TypeInfo& underlying = sema.typeMgr().get(left.cst()->getTypeValue());
        const auto      kind       = TypeGen::runtimeKindOf(underlying);
        if (kind == Runtime::TypeInfoKind::Invalid)
            return Result::Continue;

        const SourceCodeRef codeRef = sema.node(node.nodeRightRef).codeRef();
        TypeRef             descriptorTypeRef;
        SWC_RESULT(sema.waitPredefined(IdentifierManager::PredefinedName::TypeInfo, descriptorTypeRef, codeRef));
        const SymbolStruct& descriptor = sema.typeMgr().get(descriptorTypeRef).payloadSymStruct();
        SWC_RESULT(sema.waitSemaCompleted(&descriptor, codeRef));
        const SymbolVariable* field = descriptor.findFieldByName(name);
        if (!field)
            return Result::Continue;

        TypeRef enumTypeRef;
        SWC_RESULT(sema.waitPredefined(IdentifierManager::PredefinedName::TypeInfoKind, enumTypeRef, codeRef));
        if (field->typeRef() != enumTypeRef)
            return Result::Continue;

        const Symbol* fieldSymbol = field;
        SWC_RESULT(bindMatchedMemberSymbols(sema, memberRef, node.nodeRightRef, false, std::span{&fieldSymbol, 1}));
        SWC_RESULT(SemaAccess::checkMemberAccess(sema, *field, codeRef));

        TaskContext&      ctx      = sema.ctx();
        const ConstantRef rawValue = sema.cstMgr().addConstant(ctx, ConstantValue::makeIntSized(ctx, std::to_underlying(kind)));
        sema.setConstant(memberRef, sema.cstMgr().addConstant(ctx, ConstantValue::makeEnumValue(ctx, rawValue, enumTypeRef)));
        handled = true;
        return Result::Continue;
    }

    bool canBeNonNamespaceMemberAccessLeft(const Symbol& symbol)
    {
        return symbol.isType() || symbol.isValueExpr();
    }

    bool namespaceContainsMember(Sema& sema, const SymbolNamespace& namespaceSym, IdentifierRef idRef, const SourceCodeRef& codeRef)
    {
        MatchContext lookUpCxt;
        lookUpCxt.codeRef                = codeRef;
        lookUpCxt.symMapHint             = namespaceSym.asSymMap();
        lookUpCxt.noWaitOnEmpty          = true;
        lookUpCxt.noWaitOnPendingSymbols = true;

        const Result result = Match::match(sema, lookUpCxt, idRef);
        return result == Result::Continue && !lookUpCxt.empty();
    }

    Result trySelectNamespaceMemberAccessLeft(Sema& sema, AstNodeRef leftRef, SemaNodeView& leftView, IdentifierRef idRef, const SourceCodeRef& codeRef)
    {
        if (!leftView.hasSymbolList() || leftView.symList().size() <= 1)
            return Result::Continue;

        SmallVector<const SymbolNamespace*> namespaces;
        for (const Symbol* symbol : leftView.symList())
        {
            if (!symbol)
                continue;

            if (symbol->isNamespace())
            {
                namespaces.push_back(&symbol->cast<SymbolNamespace>());
                continue;
            }

            if (canBeNonNamespaceMemberAccessLeft(*symbol))
                return Result::Continue;
        }

        if (namespaces.empty())
            return Result::Continue;

        const SymbolNamespace* selected = nullptr;
        if (namespaces.size() == 1)
        {
            selected = namespaces.front();
        }
        else
        {
            for (const SymbolNamespace* namespaceSym : namespaces)
            {
                if (!namespaceContainsMember(sema, *namespaceSym, idRef, codeRef))
                    continue;

                if (selected)
                    return Result::Continue;

                selected = namespaceSym;
            }
        }

        if (!selected)
            return Result::Continue;

        sema.setSymbol(leftRef, selected);
        leftView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        return Result::Continue;
    }

    Result reportAmbiguousMemberAccessLeft(Sema& sema, AstNodeRef leftRef, const SemaNodeView& leftView)
    {
        SmallVector<const Symbol*> symbols;
        for (const Symbol* symbol : leftView.symList())
            if (symbol)
                symbols.push_back(symbol);

        return SemaError::raiseAmbiguousSymbol(sema, leftRef, symbols.span());
    }

    Result reportUnknownMemberSymbol(Sema& sema, const AstMemberAccessExpr& node, IdentifierRef idRef, TokenRef tokNameRef, const SymbolMap* owner = nullptr, TypeRef ownerTypeRef = TypeRef::invalid())
    {
        const SourceCodeRef codeRef{node.srcViewRef(), tokNameRef};
        if (owner && owner->isNamespace() && SemaError::reportForeignPrivate(sema, sema.ctx(), codeRef, idRef, owner))
            return Result::Error;

        auto diag = SemaError::report(sema, SemaError::unknownMemberDiagnosticId(sema, owner), codeRef);
        diag.addArgument(Diagnostic::ARG_SYM, idRef);
        if (owner)
        {
            SemaError::addUnknownMemberArguments(sema, diag, idRef, *owner);
        }
        else if (ownerTypeRef.isValid())
        {
            // A type that has no scope of its own ('s32', a slice) still names what was searched.
            diag.addArgument(Diagnostic::ARG_WHAT, Utf8{"type"});
            diag.addArgument(Diagnostic::ARG_TYPE, ownerTypeRef);
        }
        diag.report(sema.ctx());
        return Result::Error;
    }

    bool isCompilerDefinedMemberAccess(Sema& sema, const AstMemberAccessExpr& node)
    {
        const auto* ident = sema.node(node.nodeRightRef).safeCast<AstIdentifier>();
        return ident && ident->hasFlag(AstIdentifierFlagsE::InCompilerDefined);
    }

    Result bindMissingCompilerDefinedMember(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node, bool& outHandled)
    {
        outHandled = false;
        if (!isCompilerDefinedMemberAccess(sema, node))
            return Result::Continue;

        constexpr std::span<const Symbol*> empty;
        sema.setSymbolList(targetNodeRef, empty);
        sema.setSymbolList(node.nodeRightRef, empty);
        outHandled = true;
        return Result::Continue;
    }

    Result tryBindUfcsFreeFunctions(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node, IdentifierRef idRef, TokenRef tokNameRef, bool allowOverloadSet, bool& outHandled)
    {
        outHandled = false;
        if (!allowOverloadSet)
            return Result::Continue;

        MatchContext lookUpCxt;
        lookUpCxt.codeRef              = SourceCodeRef{node.srcViewRef(), tokNameRef};
        lookUpCxt.noWaitOnEmpty        = true;
        lookUpCxt.keepOutrankedSymbols = true;
        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));

        SmallVector<const Symbol*> callableSymbols;
        lookUpCxt.appendCallableSymbols(callableSymbols);
        if (callableSymbols.empty())
            return Result::Continue;

        for (const Symbol* other : callableSymbols)
        {
            SWC_RESULT(sema.waitDeclared(other, lookUpCxt.codeRef));
            if (other->isFunction() && other->cast<SymbolFunction>().isGenericRoot())
                continue;
            SWC_RESULT(sema.waitTyped(other, lookUpCxt.codeRef));
        }

        SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, true, callableSymbols.span()));
        outHandled = true;
        return Result::SkipChildren;
    }

    Result matchScopedMemberSymbols(Sema& sema, SmallVector<const Symbol*>& outSymbols, const AstMemberAccessExpr& node, const SymbolMap& symMap, const IdentifierRef& idRef, TokenRef tokNameRef, bool noWaitOnEmpty)
    {
        MatchContext lookUpCxt;
        lookUpCxt.codeRef       = SourceCodeRef{node.srcViewRef(), tokNameRef};
        lookUpCxt.symMapHint    = &symMap;
        lookUpCxt.noWaitOnEmpty = noWaitOnEmpty;

        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (lookUpCxt.empty())
            return Result::Continue;

        outSymbols.reserve(lookUpCxt.count());
        for (const Symbol* symbol : lookUpCxt.symbols())
            outSymbols.push_back(symbol);
        return Result::Continue;
    }

    Result lookupScopedMember(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node, const SymbolMap& symMap, const IdentifierRef& idRef, TokenRef tokNameRef, bool allowOverloadSet)
    {
        SmallVector<const Symbol*> matchedSymbols;
        SWC_RESULT(matchScopedMemberSymbols(sema, matchedSymbols, node, symMap, idRef, tokNameRef, false));
        if (matchedSymbols.empty())
            return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef, &symMap);

        if (sema.node(node.nodeRightRef).is(AstNodeId::QuotedExpr) || sema.node(node.nodeRightRef).is(AstNodeId::GenericArgListExpr))
        {
            const AstNodeRef calleeRef = SemaHelpers::unwrapCallCalleeRef(sema, node.nodeRightRef);
            SWC_RESULT(SemaSymbolLookup::bindResolvedSymbols(sema, targetNodeRef, allowOverloadSet, matchedSymbols.span()));
            SWC_RESULT(SemaSymbolLookup::bindSymbolList(sema, calleeRef, allowOverloadSet, matchedSymbols.span()));
            sema.setSubstitute(targetNodeRef, node.nodeRightRef);
            return Result::Continue;
        }
        SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, allowOverloadSet, matchedSymbols.span()));

        // A qualified 'late' global ('Namespace.global') is guarded like a bare one.
        if (matchedSymbols.size() == 1 && matchedSymbols[0]->isVariable() &&
            matchedSymbols[0]->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::LateInit))
            SWC_RESULT(SemaHelpers::setupRuntimeSafetyPanic(sema, targetNodeRef, Runtime::SafetyWhat::Null, SourceCodeRef{node.srcViewRef(), tokNameRef}));

        return Result::SkipChildren;
    }

    Result memberNamespace(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node, const SemaNodeView& nodeLeftView, const IdentifierRef& idRef, TokenRef tokNameRef, bool allowOverloadSet)
    {
        const SymbolNamespace& namespaceSym = nodeLeftView.sym()->cast<SymbolNamespace>();
        return lookupScopedMember(sema, targetNodeRef, node, namespaceSym, idRef, tokNameRef, allowOverloadSet);
    }

    Result lowerProjectionByName(Sema& sema, AstMemberAccessExpr& node, IdentifierRef idRef, bool& outHandled);

    Result memberEnum(Sema& sema, AstNodeRef targetNodeRef, AstMemberAccessExpr& node, const SymbolEnum& enumSym, const IdentifierRef& idRef, TokenRef tokNameRef, bool allowOverloadSet)
    {
        const SourceCodeRef codeRef{node.srcViewRef(), tokNameRef};
        SWC_RESULT(sema.waitSemaCompleted(&enumSym, codeRef));

        MatchContext lookUpCxt;
        lookUpCxt.codeRef       = codeRef;
        lookUpCxt.symMapHint    = &enumSym;
        lookUpCxt.noWaitOnEmpty = true;

        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (lookUpCxt.empty())
        {
            if (sema.compiler().pendingImplRegistrations(enumSym.idRef()) != 0)
                return sema.waitImplRegistrations(enumSym.idRef(), codeRef);

            bool handled = false;
            SWC_RESULT(tryBindUfcsFreeFunctions(sema, targetNodeRef, node, idRef, tokNameRef, allowOverloadSet, handled));
            if (handled)
                return Result::SkipChildren;
            SWC_RESULT(lowerProjectionByName(sema, node, idRef, handled));
            if (handled)
                return Result::SkipChildren;
            return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef, &enumSym);
        }

        SemaAccess::dropUnreachableOverloads(sema, lookUpCxt.symbols(), codeRef.srcViewRef);
        SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, allowOverloadSet, lookUpCxt.symbols().span()));

        const SemaNodeView nodeRightView = sema.viewSymbol(node.nodeRightRef);
        for (const Symbol* memberSym : nodeRightView.symList())
            SWC_RESULT(SemaAccess::checkMemberAccess(sema, *memberSym, codeRef));

        return Result::SkipChildren;
    }

    Result memberInterface(Sema& sema, AstNodeRef targetNodeRef, const AstMemberAccessExpr& node, const SemaNodeView& nodeLeftView, const IdentifierRef& idRef, TokenRef tokNameRef, bool allowOverloadSet)
    {
        const SymbolInterface& symInterface = nodeLeftView.type()->payloadSymInterface();
        const SourceCodeRef    codeRef{node.srcViewRef(), tokNameRef};
        SWC_RESULT(sema.waitSemaCompleted(&symInterface, codeRef));

        if (nodeLeftView.sym() && nodeLeftView.sym()->isImpl())
        {
            const auto& symImpl = nodeLeftView.sym()->cast<SymbolImpl>();

            SmallVector<const Symbol*> matchedSymbols;
            SWC_RESULT(matchScopedMemberSymbols(sema, matchedSymbols, node, symImpl, idRef, tokNameRef, true));
            if (!matchedSymbols.empty())
            {
                SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, allowOverloadSet, matchedSymbols.span()));
                return Result::SkipChildren;
            }

            SWC_RESULT(matchScopedMemberSymbols(sema, matchedSymbols, node, symInterface, idRef, tokNameRef, true));
            if (matchedSymbols.empty())
                return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef, &symInterface);

            SmallVector<const Symbol*> resolvedSymbols;
            resolvedSymbols.reserve(matchedSymbols.size());
            for (const Symbol* symbol : matchedSymbols)
            {
                if (symbol && symbol->isFunction())
                {
                    const SymbolFunction* target = symImpl.resolveInterfaceMethodTarget(sema.ctx(), symbol->cast<SymbolFunction>());
                    if (target)
                    {
                        resolvedSymbols.push_back(target);
                        continue;
                    }
                }

                resolvedSymbols.push_back(symbol);
            }

            SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, allowOverloadSet, resolvedSymbols.span()));
            return Result::SkipChildren;
        }

        return lookupScopedMember(sema, targetNodeRef, node, symInterface, idRef, tokNameRef, allowOverloadSet);
    }

    // 'interface I is Base': a member the interface does not declare is read on its base,
    // through the object pointer every 'I' value starts with.
    Result interfaceMemberReadsBase(Sema& sema, const AstMemberAccessExpr& node, SemaNodeView& ioLeftView, const IdentifierRef& idRef, TokenRef tokNameRef, bool& outReadsBase)
    {
        outReadsBase = false;
        if (ioLeftView.sym() && ioLeftView.sym()->isImpl())
            return Result::Continue;

        // The base is recorded before the interface type exists; only a based interface waits
        // for its members, which the lookup below needs.
        const SymbolInterface& symInterface = ioLeftView.type()->payloadSymInterface();
        const TypeRef          baseTypeRef  = symInterface.baseTypeRef();
        if (!baseTypeRef.isValid())
            return Result::Continue;
        SWC_RESULT(sema.waitSemaCompleted(&symInterface, SourceCodeRef{node.srcViewRef(), tokNameRef}));

        SmallVector<const Symbol*> matchedSymbols;
        SWC_RESULT(matchScopedMemberSymbols(sema, matchedSymbols, node, symInterface, idRef, tokNameRef, true));
        if (!matchedSymbols.empty())
            return Result::Continue;

        const TypeInfoFlags pointerFlags   = ioLeftView.type()->isConst() ? TypeInfoFlagsE::Const : TypeInfoFlagsE::Zero;
        const TypeRef       basePointerRef = sema.typeMgr().addType(TypeInfo::makeValuePointer(baseTypeRef, pointerFlags));
        SWC_RESULT(Cast::cast(sema, ioLeftView, basePointerRef, CastKind::Implicit));

        outReadsBase = true;
        return Result::Continue;
    }

    Result memberStruct(Sema& sema, AstNodeRef targetNodeRef, AstMemberAccessExpr& node, const SemaNodeView& nodeLeftView, const IdentifierRef& idRef, TokenRef tokNameRef, bool allowOverloadSet, const TypeInfo& typeInfo)
    {
        const SymbolStruct& symStruct = typeInfo.payloadSymStruct();
        const SourceCodeRef codeRef{node.srcViewRef(), tokNameRef};

        // Constants and nested types can be named before the containing struct completes. A
        // default can refer to a constant in its own struct, and a qualified implementation
        // must find its nested type before that type can finish. Fields need a complete layout,
        // and functions may have overloads in an 'impl' that has yet to register. Leave out
        // 'using' fields on the first lookup because the struct may still be adding them.
        const bool throughType = !sema.isValue(node.nodeLeftRef);
        if (!throughType)
            SWC_RESULT(sema.waitSemaCompleted(&symStruct, codeRef));

        MatchContext lookUpCxt;
        lookUpCxt.codeRef               = codeRef;
        lookUpCxt.symMapHint            = &symStruct;
        lookUpCxt.noWaitOnEmpty         = true;
        lookUpCxt.skipUsingFieldMembers = throughType;

        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (throughType && (lookUpCxt.empty() || !std::ranges::all_of(lookUpCxt.symbols().span(), [](const Symbol* sym) { return sym->isConstant() || sym->isType(); })))
        {
            SWC_RESULT(sema.waitSemaCompleted(&symStruct, codeRef));
            lookUpCxt               = {};
            lookUpCxt.codeRef       = codeRef;
            lookUpCxt.symMapHint    = &symStruct;
            lookUpCxt.noWaitOnEmpty = true;
            SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        }

        if (lookUpCxt.empty())
        {
            bool handled = false;
            SWC_RESULT(bindMissingCompilerDefinedMember(sema, targetNodeRef, node, handled));
            if (handled)
                return Result::SkipChildren;
            SWC_RESULT(symStruct.waitPendingImplMembers(sema, codeRef));
            SWC_RESULT(tryBindUfcsFreeFunctions(sema, targetNodeRef, node, idRef, tokNameRef, allowOverloadSet, handled));
            if (handled)
                return Result::SkipChildren;
            SWC_RESULT(lowerProjectionByName(sema, node, idRef, handled));
            if (handled)
                return Result::SkipChildren;
            return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef, &symStruct);
        }

        // Bind member-access node (curNodeRef) and RHS identifier.
        SemaAccess::dropUnreachableOverloads(sema, lookUpCxt.symbols(), codeRef.srcViewRef);
        SWC_RESULT(bindMatchedMemberSymbols(sema, targetNodeRef, node.nodeRightRef, allowOverloadSet, lookUpCxt.symbols().span()));

        // Constant struct member access
        const SemaNodeView             nodeRightView = sema.viewSymbol(node.nodeRightRef);
        const std::span<Symbol* const> symbols       = nodeRightView.symList();
        const size_t                   finalSymCount = symbols.size();

        // Member access control is judged on the resolved member, before constant folding could
        // read through a field this site cannot name.
        for (Symbol* memberSym : symbols)
        {
            SWC_RESULT(SemaAccess::checkMemberAccess(sema, *memberSym, codeRef));
            if (const auto* fieldVar = memberSym->safeCast<SymbolVariable>())
                SemaAccess::markUnwritableMemberAccess(sema, *fieldVar, targetNodeRef, codeRef.srcViewRef);
        }
        // A payload member of a tagged union is reachable only where its case is proven.
        if (!throughType && finalSymCount == 1 && symbols[0]->isVariable())
            SWC_RESULT(SemaTagged::checkPayloadAccess(sema, targetNodeRef, node.nodeLeftRef, nodeLeftView.typeRef(), symbols[0]->cast<SymbolVariable>()));

        const bool           throughPointerOrRef      = isPointerOrReferenceAliasAware(sema, nodeLeftView);
        const ConstantValue* leftConstant             = nodeLeftView.cst();
        bool                 canExtractConstantMember = leftConstant && !throughPointerOrRef;
        if (throughPointerOrRef && leftConstant)
        {
            const ConstantValue& cst = *leftConstant;
            canExtractConstantMember = (cst.isValuePointer() && cst.getValuePointer() != 0) || (cst.isBlockPointer() && cst.getBlockPointer() != 0);
        }

        // A function-typed field holds a code address that is not resolved until link time, so it
        // cannot be const-folded from the (constant) container's bytes — read it at runtime instead
        // of taking the const-extract path, which hard-errors in ConstantExtract::structMember. This
        // surfaces when a const container reaches the member access, e.g. a `typeinfo` cast whose
        // member is TypeInfoStruct.opDrop (`func(*void)`), as produced by auto-inlining such an
        // accessor with a constant type argument.
        if (canExtractConstantMember && finalSymCount == 1 && symbols[0]->isVariable())
        {
            const SymbolVariable& fieldVar      = symbols[0]->cast<SymbolVariable>();
            const TypeInfo&       fieldType     = fieldVar.typeInfo(sema.ctx());
            const TypeInfo&       fieldRealType = fieldType.unwrapAliasTypeOrSelf(sema.ctx());
            if (fieldRealType.isFunction())
                canExtractConstantMember = false;
            // A 'late' field's value only exists at runtime: extracting the
            // constant would leak the null 'unset' state into a non-null type
            // and bypass the read guard.
            if (fieldVar.hasExtraFlag(SymbolVariableFlagsE::LateInit))
                canExtractConstantMember = false;
        }

        if (canExtractConstantMember && finalSymCount == 1 && symbols[0]->isVariable())
        {
            const SymbolVariable& symVar = symbols[0]->cast<SymbolVariable>();
            SWC_RESULT(ConstantExtract::structMember(sema, *leftConstant, symVar, targetNodeRef, node.nodeRightRef));
            if (sema.viewConstant(targetNodeRef).cstRef().isValid())
                return Result::SkipChildren;
        }

        if (throughPointerOrRef || sema.isLValue(node.nodeLeftRef))
            sema.setIsLValue(node);

        // Reading a 'late' field is guarded: its storage stays null until the first
        // assignment while its type is non-null. Request the null-safety payload;
        // consumers that never read the value (pure assignment target, address-of,
        // null comparison) clear it back.
        if (finalSymCount == 1 && symbols[0]->isVariable() &&
            symbols[0]->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::LateInit))
        {
            SWC_RESULT(SemaHelpers::setupRuntimeSafetyPanic(sema, targetNodeRef, Runtime::SafetyWhat::Null, codeRef));
            // Gate the flow post-pass: it proves set-before-read for late fields
            // of locally-constructed values (static error / guard elision).
            if (sema.isCurrentFunction())
                sema.noteInitFlowCandidate();
        }

        if (finalSymCount == 1 && symbols[0]->isVariable() && needsStructMemberRuntimeStorage(sema, node, nodeLeftView))
            SWC_RESULT(ensureMemberRuntimeStorage(sema, targetNodeRef, node));

        return Result::SkipChildren;
    }

    Result memberAggregateStruct(Sema& sema, AstNodeRef targetNodeRef, AstMemberAccessExpr& node, const SemaNodeView& nodeLeftView, IdentifierRef idRef, TokenRef tokNameRef, bool allowOverloadSet, const TypeInfo& typeInfo)
    {
        const auto& aggregate = typeInfo.payloadAggregate();
        const auto& types     = aggregate.types;
        SWC_ASSERT(aggregate.names.size() == types.size());

        size_t memberIndex = 0;
        if (!typeInfo.tryGetAggregateMemberIndexByName(memberIndex, sema.ctx(), idRef))
        {
            bool handled = false;
            SWC_RESULT(tryBindUfcsFreeFunctions(sema, targetNodeRef, node, idRef, tokNameRef, allowOverloadSet, handled));
            if (handled)
                return Result::SkipChildren;
            return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef);
        }

        const TypeRef memberTypeRef = types[memberIndex];
        sema.setType(targetNodeRef, memberTypeRef);
        sema.setType(node.nodeRightRef, memberTypeRef);
        sema.setIsValue(node);
        sema.setIsValue(node.nodeRightRef);
        if (sema.isLValue(node.nodeLeftRef))
            sema.setIsLValue(node);

        if (nodeLeftView.cst() && nodeLeftView.cst()->isAggregateStruct())
        {
            const auto& values = nodeLeftView.cst()->getAggregateStruct();
            SWC_ASSERT(memberIndex < values.size());
            sema.setConstant(targetNodeRef, values[memberIndex]);
        }

        if (needsStructMemberRuntimeStorage(sema, node, nodeLeftView))
            SWC_RESULT(ensureMemberRuntimeStorage(sema, targetNodeRef, node));

        return Result::SkipChildren;
    }

    bool nativeProjectionSupportsCount(const TypeInfo& typeInfo)
    {
        return typeInfo.isString() ||
               typeInfo.isCString() ||
               typeInfo.isSlice() ||
               typeInfo.isArray() ||
               typeInfo.isAggregateArray() ||
               typeInfo.isAnyVariadic() ||
               typeInfo.isInt() ||
               typeInfo.isBool() ||
               typeInfo.isFloat() ||
               typeInfo.isCharRune();
    }

    bool nativeProjectionSupportsBuffer(const TypeInfo& typeInfo)
    {
        return typeInfo.isString() ||
               typeInfo.isCString() ||
               typeInfo.isSlice() ||
               typeInfo.isArray() ||
               typeInfo.isAggregateArray() ||
               typeInfo.isAnyVariadic() ||
               typeInfo.isAny() ||
               typeInfo.isInterface();
    }

    Result tryLowerNativeProjection(Sema& sema, AstMemberAccessExpr& node, const SemaNodeView& leftView, const IdentifierRef idRef, bool& outHandled)
    {
        outHandled = false;
        if (node.hasFlag(AstMemberAccessExprFlagsE::OptionalAccess) || !leftView.typeRef().isValid())
            return Result::Continue;

        const TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), leftView.typeRef());
        if (typeRef.isInvalid())
            return Result::Continue;

        const TypeInfo&        typeInfo = sema.typeMgr().get(typeRef);
        const std::string_view name     = sema.idMgr().get(idRef).name;
        if (name == "count" && nativeProjectionSupportsCount(typeInfo))
            return lowerProjectionByName(sema, node, idRef, outHandled);

        if (name == "buffer" && nativeProjectionSupportsBuffer(typeInfo))
            return lowerProjectionByName(sema, node, idRef, outHandled);

        return Result::Continue;
    }

    Result lowerProjectionByName(Sema& sema, AstMemberAccessExpr& node, const IdentifierRef idRef, bool& outHandled)
    {
        outHandled                  = false;
        const std::string_view name = sema.idMgr().get(idRef).name;
        if (name == "count")
        {
            node.projectionId = TokenId::IntrinsicCountOf;
            outHandled        = true;
        }
        else if (name == "buffer")
        {
            node.projectionId = TokenId::IntrinsicDataOf;
            outHandled        = true;
        }

        return Result::Continue;
    }
}

Result SemaHelpers::resolveMemberAccess(Sema& sema, AstNodeRef memberRef, AstMemberAccessExpr& node, bool allowOverloadSet)
{
    bool handled = false;
    SWC_RESULT(tryLiftQuotedGenericStructMemberAccess(sema, memberRef, node, handled));
    if (handled)
        return Result::SkipChildren;

    SemaNodeView       nodeLeftView      = sema.viewNodeTypeConstantSymbol(node.nodeLeftRef);
    const AstNodeRef   memberNameRef     = unwrapCallCalleeRef(sema, node.nodeRightRef);
    const SemaNodeView nodeRightNameView = sema.viewNode(memberNameRef);
    SWC_ASSERT(nodeRightNameView.node());
    SWC_ASSERT(nodeRightNameView.node()->is(AstNodeId::Identifier));
    const TokenRef      tokNameRef = nodeRightNameView.node()->tokRef();
    const IdentifierRef idRef      = sema.idMgr().addIdentifier(sema.ctx(), nodeRightNameView.node()->codeRef());

    SWC_RESULT(trySelectNamespaceMemberAccessLeft(sema, node.nodeLeftRef, nodeLeftView, idRef, SourceCodeRef{node.srcViewRef(), tokNameRef}));

    // Namespace
    if (nodeLeftView.sym() && nodeLeftView.sym()->isNamespace())
        return memberNamespace(sema, memberRef, node, nodeLeftView, idRef, tokNameRef, allowOverloadSet);

    SWC_RESULT(tryLowerNativeProjection(sema, node, nodeLeftView, idRef, handled));
    if (handled)
        return Result::SkipChildren;

    // Auto-deduce generic arguments for bare generic root structs in expression context.
    // Generic roots have a type payload so they can be used as type values, but member
    // lookup inside a generic impl must still happen on the current specialization.
    SymbolStruct* contextualGenericRoot = nullptr;
    if (nodeLeftView.sym() && nodeLeftView.sym()->isStruct())
    {
        auto& st = nodeLeftView.sym()->cast<SymbolStruct>();
        if (st.isGenericRoot() && !st.isGenericInstance())
            contextualGenericRoot = &st;
    }
    else if (nodeLeftView.sym() && nodeLeftView.sym()->isAlias())
    {
        contextualGenericRoot = const_cast<SymbolStruct*>(resolveGenericRootStructAlias(nodeLeftView.sym()));
    }

    if (contextualGenericRoot)
    {
        SymbolStruct* instance = nullptr;
        SWC_RESULT(SemaGeneric::instantiateStructFromContext(sema, *contextualGenericRoot, instance));
        if (instance)
        {
            const TypeRef specializedTypeRef = ensureStructTypeRef(sema, *instance);
            sema.setSymbol(node.nodeLeftRef, instance);
            if (specializedTypeRef.isValid())
                sema.setType(node.nodeLeftRef, specializedTypeRef);
            nodeLeftView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        }
    }

    if (!nodeLeftView.type())
    {
        if (nodeLeftView.hasSymbolList() && nodeLeftView.symList().size() > 1)
            return reportAmbiguousMemberAccessLeft(sema, node.nodeLeftRef, nodeLeftView);

        return Result::Error;
    }

    // Enum
    if (const SymbolEnum* enumSym = SemaHelpers::enumSymbolFromType(sema, *nodeLeftView.type()))
        return memberEnum(sema, memberRef, node, *enumSym, idRef, tokNameRef, allowOverloadSet);

    // Use-site nullability: reaching a member through a value whose type is still
    // nullable dereferences it (struct receiver, interface itable, typeinfo payload)
    // or binds it as a UFCS receiver. Narrowing was already applied to the live left
    // view, so a remaining 'nullable' means no dominating test proves this access safe.
    if (node.hasFlag(AstMemberAccessExprFlagsE::OptionalAccess))
    {
        // '?.' takes the guarded route: it requires a left side that can actually be
        // null. Legality is judged on the DECLARED type so a redundant '?.' inside a
        // narrowed region stays valid (the flow proof makes the test dead, not wrong). An
        // ordinary inline clone has already passed this check in the callee; its substituted
        // left payload can carry the non-null call-site type instead of the declared one.
        if (!SemaHelpers::nullabilityValidatedBeforeInlining(sema))
        {
            const SemaNodeView storedLeftView = sema.viewStored(node.nodeLeftRef, SemaNodeViewPartE::Type);
            if (!storedLeftView.type() || !SemaHelpers::aliasEnumType(sema, storedLeftView).isNullable())
                return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_optional_access_not_nullable, node.nodeLeftRef, nodeLeftView.typeRef());
        }
    }
    else if (useSiteTypeIsNullable(sema, nodeLeftView) && !SemaHelpers::nullabilityValidatedBeforeInlining(sema))
    {
        // A compile-time constant that is not null is the strongest proof there is:
        // reflection data (e.g. 'typeinfo.fields') is typed nullable but folds to a
        // known value in constant contexts.
        if (!nodeLeftView.hasConstant() || nodeLeftView.cst()->isNull())
            return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_nullable_member_access, node.nodeLeftRef, nodeLeftView.typeRef());
    }

    if (nodeLeftView.type()->isInterface())
    {
        bool readsBase = false;
        SWC_RESULT(interfaceMemberReadsBase(sema, node, nodeLeftView, idRef, tokNameRef, readsBase));
        if (!readsBase)
            return memberInterface(sema, memberRef, node, nodeLeftView, idRef, tokNameRef, allowOverloadSet);
    }

    if (nodeLeftView.type()->isAggregateStruct() && !nodeLeftView.hasConstant())
    {
        // An untyped number has no slot in a runtime record. Give it its default type before a
        // field is read, as a declaration without a type does.
        const TypeRef concreteTypeRef = SemaHelpers::deduceConcretizedAggregateLiteralType(sema, nodeLeftView.typeRef(), ConstantRef::invalid());
        SWC_RESULT(Cast::castIfNeeded(sema, nodeLeftView, concreteTypeRef, CastKind::Implicit));
    }

    if (nodeLeftView.type()->isAggregateStruct())
        return memberAggregateStruct(sema, memberRef, node, nodeLeftView, idRef, tokNameRef, allowOverloadSet, *nodeLeftView.type());

    // Normalize type values and reference layers before member lookup.
    const TypeInfo* typeInfo = nodeLeftView.type();
    if (typeInfo->isTypeValue())
    {
        if (!allowOverloadSet)
        {
            SWC_RESULT(tryFoldTypeValueKind(sema, handled, memberRef, node, nodeLeftView, idRef));
            if (handled)
                return Result::SkipChildren;
        }

        const TypeRef typeInfoRef = sema.typeMgr().typeTypeInfo();
        SWC_RESULT(Cast::cast(sema, nodeLeftView, typeInfoRef, CastKind::Explicit));

        // Resolve the derived TypeInfo struct that matches the underlying type,
        // so that type-specific fields (e.g. TypeInfoArray.count) are accessible.
        const TypeInfo& underlying = sema.typeMgr().get(typeInfo->payloadTypeRef());
        TypeRef         structRef  = sema.typeMgr().structTypeInfo();
        if (underlying.isArrayOrAggregateArray())
            structRef = sema.typeMgr().structTypeInfoArray();
        else if (underlying.isStructOrAggregateStruct())
            structRef = sema.typeMgr().structTypeInfoStruct();
        else if (underlying.isEnum())
            structRef = sema.typeMgr().structTypeInfoEnum();
        else if (underlying.isFunction())
            structRef = sema.typeMgr().structTypeInfoFunc();
        else if (underlying.isSlice())
            structRef = sema.typeMgr().structTypeInfoSlice();
        else if (underlying.isAnyPointer())
            structRef = sema.typeMgr().structTypeInfoPointer();
        else if (underlying.isAlias())
            structRef = sema.typeMgr().structTypeInfoAlias();
        else if (underlying.isAnyVariadic())
            structRef = sema.typeMgr().structTypeInfoVariadic();
        else if (underlying.isCodeBlock())
            structRef = sema.typeMgr().structTypeInfoCodeBlock();

        typeInfo = &sema.typeMgr().get(structRef);
    }
    else if (typeInfo->isTypeInfo())
    {
        TypeRef typeInfoRef = sema.typeMgr().structTypeInfo();
        if (!typeInfoRef.isValid())
            SWC_RESULT(sema.waitPredefined(IdentifierManager::PredefinedName::TypeInfo, typeInfoRef, {node.srcViewRef(), tokNameRef}));

        SWC_ASSERT(typeInfoRef.isValid());
        typeInfo = &sema.typeMgr().get(typeInfoRef);
    }
    else
    {
        typeInfo = &aliasEnumType(sema, nodeLeftView);

        // References are transparent, so every reference layer is peeled; a pointer is
        // dereferenced exactly once. Both peels are needed for a binding to a pointer slot
        // ('&*T', what an 'opIndex' hands back), while '**T' must still stop after one.
        while (typeInfo->isReference())
        {
            const TypeRef typeRef = aliasEnumTypeRef(sema, typeInfo->payloadTypeRef());
            typeInfo              = &sema.typeMgr().get(typeRef);
        }

        if (typeInfo->isAnyPointer())
        {
            const TypeRef typeRef = aliasEnumTypeRef(sema, typeInfo->payloadTypeRef());
            typeInfo              = &sema.typeMgr().get(typeRef);
        }
    }

    // Aggregate struct through pointer/reference
    if (typeInfo->isAggregateStruct())
        return memberAggregateStruct(sema, memberRef, node, nodeLeftView, idRef, tokNameRef, allowOverloadSet, *typeInfo);

    // Struct
    if (typeInfo->isStruct())
        return memberStruct(sema, memberRef, node, nodeLeftView, idRef, tokNameRef, allowOverloadSet, *typeInfo);

    // Member lookup consumed the outer indirection, but another pointer layer
    // remains. An arbitrary member name cannot stand in for a dereference: no
    // RHS symbol or lowering payload would be produced for code generation.
    if (typeInfo->isPointerOrReference())
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_member_needs_deref, SourceCodeRef{node.srcViewRef(), tokNameRef});
        diag.addArgument(Diagnostic::ARG_SYM, idRef);
        diag.addArgument(Diagnostic::ARG_TYPE, nodeLeftView.typeRef());
        diag.report(sema.ctx());
        return Result::Error;
    }

    bool ufcsHandled = false;
    SWC_RESULT(bindMissingCompilerDefinedMember(sema, memberRef, node, ufcsHandled));
    if (ufcsHandled)
        return Result::SkipChildren;

    SWC_RESULT(tryBindUfcsFreeFunctions(sema, memberRef, node, idRef, tokNameRef, allowOverloadSet, ufcsHandled));
    if (ufcsHandled)
        return Result::SkipChildren;
    return reportUnknownMemberSymbol(sema, node, idRef, tokNameRef, nullptr, nodeLeftView.typeRef());
}

SWC_END_NAMESPACE();
