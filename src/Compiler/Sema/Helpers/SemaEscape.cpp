#include "pch.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

// Borrow validity is a language rule, independent of '#[Swag.Sanity]' and
// 'buildCfg.sanityGuards': views must never outlive their backing storage.
//
// Backend .Lifecycle checks separately prove runtime faults such as use after free,
// use after move and uninitialized reads. Their proof coverage depends on the compiler.

namespace
{
    // Bound recursive shape probes. Exhausting a budget conservatively declines
    // to infer a borrow carrier rather than performing an unbounded walk.
    constexpr uint32_t K_TYPE_BUDGET = 128;
    constexpr uint32_t K_EXPR_BUDGET = 128;

    // One walk of a function body and of the macros it expands. Stopping early would misplace the
    // variables of the macros left out, so the limit is above any real function.
    constexpr uint32_t K_MACRO_SITE_BUDGET = 1U << 20;

    TypeRef unwrapAliasEnum(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return TypeRef::invalid();

        const TypeRef unwrapped = sema.typeMgr().unwrapAliasEnum(sema.ctx(), typeRef);
        return unwrapped.isValid() ? unwrapped : typeRef;
    }

    TypeRef expressionTypeRef(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return TypeRef::invalid();

        return sema.viewType(nodeRef).typeRef();
    }

    bool isDirectBorrowCarrier(const TypeInfo& type)
    {
        return type.isString() ||
               type.isCString() ||
               type.isSlice() ||
               type.isAnyPointer() ||
               type.isReference() ||
               type.isInterface() ||
               type.isAny() ||
               type.isLambdaClosure();
    }

    bool isDirectBorrowCarrier(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return false;

        return isDirectBorrowCarrier(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef));
    }

    bool localProjectionRootCanReceiveLocalStore(Sema& sema, const SymbolVariable& root)
    {
        if (!isDirectBorrowCarrier(sema, root.typeRef()))
            return true;

        const SemaEscapeInfo* info = sema.variableEscapeInfo(root);
        return !info || info->isLocalBorrow() || info->isMaterializedBorrow();
    }

    bool hasOwningLifecycle(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return false;

        const TypeGen::LifecycleFlags lifecycle = TypeGen::lifecycleFlagsOfTypeRef(sema.ctx(), typeRef);
        return lifecycle.hasDrop || lifecycle.hasPostCopy || lifecycle.hasPostMove || !lifecycle.canCopy;
    }

    bool designatedStorageHasOwningLifecycle(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return false;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        typeRef              = type.typeRef();
        if (type.isPointerOrReference())
            typeRef = unwrapAliasEnum(sema, type.payloadTypeRef());

        return hasOwningLifecycle(sema, typeRef);
    }

    bool typeCanCarryBorrowRec(Sema& sema, TypeRef typeRef, RefSet<TypeRef>& visiting, uint32_t& budget)
    {
        if (!budget || !typeRef.isValid())
            return false;

        budget--;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        typeRef              = type.typeRef();
        if (isDirectBorrowCarrier(type))
            return true;

        // Recursive types can revisit a carrier still being inspected. Treat back-edges
        // as neutral so another path can establish whether the type carries a borrow.
        if (!visiting.insert(typeRef))
            return false;

        if (type.isArray())
            return typeCanCarryBorrowRec(sema, type.payloadArrayElemTypeRef(), visiting, budget);

        if (type.isAggregate())
        {
            for (const TypeRef fieldTypeRef : type.payloadAggregate().types)
            {
                if (typeCanCarryBorrowRec(sema, fieldTypeRef, visiting, budget))
                    return true;
            }

            return false;
        }

        if (!type.isStruct())
            return false;

        // Scanning an owner's raw pointers would confuse ownership with borrowing.
        if (hasOwningLifecycle(sema, typeRef))
            return false;

        // Incomplete structs may grow their fields concurrently. Skip tracking rather
        // than race on the vector or produce a false positive.
        if (!type.payloadSymStruct().isSemaCompleted())
            return false;

        for (const SymbolVariable* field : type.payloadSymStruct().fields())
        {
            if (field && typeCanCarryBorrowRec(sema, field->typeRef(), visiting, budget))
                return true;
        }

        return false;
    }

    bool typeCanCarryBorrowImpl(Sema& sema, TypeRef typeRef)
    {
        RefSet<TypeRef> visiting;
        uint32_t        budget = K_TYPE_BUDGET;
        return typeCanCarryBorrowRec(sema, typeRef, visiting, budget);
    }

    SemaEscapeInfo mergeEscapeInfo(const Sema& sema, const SemaEscapeInfo& left, const SemaEscapeInfo& right)
    {
        SemaEscapeInfo result = left;
        sema.mergeEscapeInfo(result, right);
        return result;
    }

    // A by-value parameter is a copy living in the callee frame: its storage behaves
    // exactly like a local. Only pointer/reference parameters reach caller-owned data.
    bool isByValueParameterStorage(Sema& sema, const SymbolVariable& symVar)
    {
        if (!symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return false;

        const TypeRef paramTypeRef = symVar.typeRef();
        if (!paramTypeRef.isValid())
            return false;

        const TypeInfo& paramType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), paramTypeRef);
        return !paramType.isPointerOrReference() && !paramType.isAnyVariadic();
    }

    // Owning value parameters are neither copied nor dropped by the callee: only their
    // slot is frame-local. Root their payload at the signature so callers check the
    // argument's real lifetime instead of rejecting every by-value owner accessor.
    bool isFrameLocalParameterStorage(Sema& sema, const SymbolVariable& symVar)
    {
        return isByValueParameterStorage(sema, symVar) && !hasOwningLifecycle(sema, symVar.typeRef());
    }

    bool isExplicitCopyStorage(Sema& sema, const SymbolVariable& symVar)
    {
        return symVar.hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage) && symVar.decl() &&
               symVar.decl()->is(AstNodeId::UnaryExpr) && sema.token(symVar.decl()->codeRef()).id == TokenId::ModifierCopy;
    }

    bool isLocalVariableStorage(Sema& sema, const SymbolVariable& symVar)
    {
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage) ||
            symVar.hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage) ||
            symVar.hasExtraFlag(SymbolVariableFlagsE::RetVal))
            return false;

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return isFrameLocalParameterStorage(sema, symVar);

        if (const SymbolFunction* currentFn = sema.currentFunction())
        {
            if (symVar.isFunctionLocalVariable(*currentFn))
                return true;
            if (currentFn->containsLocalVariable(symVar))
                return true;
        }

        return symVar.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal);
    }

    void setParameterOrigin(Sema& sema, SemaEscapeInfo& info, const SymbolVariable& parameter)
    {
        const SymbolFunction* currentFn = sema.currentFunction();
        if (!currentFn)
            return;

        const auto& params = currentFn->parameters();

        for (size_t i = 0; i < params.size() && i < 64; ++i)
        {
            if (params[i] == &parameter)
            {
                info.parameterOriginsMask = 1ULL << i;
                return;
            }
        }
    }

    // An expansion evaluates an argument once into an unnamed variable, which the body then
    // reads in place of the parameter. Other anonymous slots belong to an expression.
    bool isExpandedArgument(const SymbolVariable& symVar)
    {
        return symVar.hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage) && symVar.decl() && symVar.decl()->is(AstNodeId::SingleVarDecl);
    }

    SemaEscapeInfo variableStorageInfo(Sema& sema, const SymbolVariable& symVar, AstNodeRef sourceRef, TypeRef typeRef)
    {
        if (symVar.isClosureCapture())
        {
            // By-reference captures alias their source. Without explicit escape info,
            // follow that symbol so closure copies identify the storage that actually dies.
            if (const SemaEscapeInfo* existing = sema.variableEscapeInfo(symVar))
                return *existing;

            if (symVar.closureCaptureByRef() && symVar.closureCapturedSource())
                return variableStorageInfo(sema, *symVar.closureCapturedSource(), sourceRef, typeRef);
        }

        SemaEscapeInfo info;
        info.sourceVar = &symVar;
        info.sourceRef = sourceRef;
        info.typeRef   = typeRef;

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage))
            info.kind = SemaEscapeKind::Static;
        else if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            info.kind = isFrameLocalParameterStorage(sema, symVar) ? SemaEscapeKind::Local : SemaEscapeKind::Parameter;
            if (info.kind == SemaEscapeKind::Parameter)
                setParameterOrigin(sema, info, symVar);
        }
        else if (isExplicitCopyStorage(sema, symVar))
            info.kind = SemaEscapeKind::Temporary;
        else if (isLocalVariableStorage(sema, symVar))
            info.kind = SemaEscapeKind::Local;
        else
        {
            // An implicit field access reaches caller-owned storage through 'me'.
            // Root it at the receiver so returned borrows feed the function summary. The
            // variable that holds the argument of an expansion is no such field.
            const SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn &&
                !isExpandedArgument(symVar) &&
                currentFn->hasExtraFlag(SymbolFunctionFlagsE::Method) &&
                !currentFn->parameters().empty())
            {
                info.sourceVar = currentFn->parameters().front();
                info.kind      = SemaEscapeKind::Parameter;
                setParameterOrigin(sema, info, *info.sourceVar);
            }
            else
                info.kind = SemaEscapeKind::Unknown;
        }

        return info;
    }

    const SymbolVariable* identifierVariable(Sema& sema, AstNodeRef nodeRef)
    {
        SemaNodeView view = sema.viewSymbol(nodeRef);
        if (!view.hasSymbol() || !view.sym())
        {
            // A substituted node (an implicit cast wrapper, ...) has no symbol of its own:
            // fall back to the symbol stored on the original node.
            view = sema.viewStored(nodeRef, SemaNodeViewPartE::Symbol);
        }

        if (!view.hasSymbol() || !view.sym() || !view.sym()->isVariable())
            return nullptr;

        return &view.sym()->cast<SymbolVariable>();
    }

    // Cast::createCast substitutes the source with its wrapper, so resolving the operand
    // loops back to the cast. Use the operand's stored node and type in that case.
    bool castOperandSelfSubstituted(Sema& sema, AstNodeRef castRef, AstNodeRef operandRef)
    {
        return operandRef.isValid() && sema.resolvedNodeRef(operandRef) == castRef;
    }

    TypeRef castOperandTypeRef(Sema& sema, AstNodeRef castRef, AstNodeRef operandRef)
    {
        if (operandRef.isInvalid())
            return TypeRef::invalid();
        if (castOperandSelfSubstituted(sema, castRef, operandRef))
            return sema.viewStored(operandRef, SemaNodeViewPartE::Type).typeRef();

        return expressionTypeRef(sema, operandRef);
    }

    bool isArrayStorageExpr(Sema& sema, AstNodeRef nodeRef)
    {
        const TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, nodeRef));
        return typeRef.isValid() && sema.typeMgr().get(typeRef).isArray();
    }

    // Raw operand edges and substitution hops can form cycles across semantic revisits.
    // Bound recursive storage walks and return a conservative result on exhaustion.
    constexpr uint32_t K_STORAGE_WALK_BUDGET = 64;

    const SymbolVariable* storageRootVariableAt(Sema& sema, AstNodeRef resolvedRef, bool forAssignment, bool& outWholeVariable, uint32_t depth);

    const SymbolVariable* storageRootVariable(Sema& sema, AstNodeRef nodeRef, bool forAssignment, bool& outWholeVariable, uint32_t depth = 0)
    {
        outWholeVariable = false;
        if (nodeRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return nullptr;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return nullptr;

        return storageRootVariableAt(sema, resolvedRef, forAssignment, outWholeVariable, depth + 1);
    }

    bool storageProjectionAt(Sema& sema, AstNodeRef resolvedRef, SemaEscapeProjection& outProjection, uint32_t depth);

    bool storageProjection(Sema& sema, AstNodeRef nodeRef, SemaEscapeProjection& outProjection, uint32_t depth = 0)
    {
        if (nodeRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return false;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return false;

        return storageProjectionAt(sema, resolvedRef, outProjection, depth + 1);
    }

    bool storageProjectionAt(Sema& sema, AstNodeRef resolvedRef, SemaEscapeProjection& outProjection, uint32_t depth)
    {
        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::Identifier:
                outProjection.root = identifierVariable(sema, resolvedRef);
                return outProjection.root != nullptr;

            case AstNodeId::ParenExpr:
                return storageProjection(sema, node.cast<AstParenExpr>().nodeExprRef, outProjection, depth + 1);

            case AstNodeId::InitializerExpr:
                return storageProjection(sema, node.cast<AstInitializerExpr>().nodeExprRef, outProjection, depth + 1);

            case AstNodeId::AsCastExpr:
                return storageProjection(sema, node.cast<AstAsCastExpr>().nodeExprRef, outProjection, depth + 1);

            case AstNodeId::ErrorManagementExpr:
                if (Token::isPresenceAssertion(sema.token(node.codeRef()).id))
                    return storageProjection(sema, node.cast<AstErrorManagementExpr>().nodeExprRef, outProjection, depth + 1);

                return false;

            case AstNodeId::CastExpr:
            {
                // Implicit conversions, including nullable widening after flow narrowing,
                // stay transparent to field-sensitive borrow tracking.
                const AstNodeRef operandRef      = node.cast<AstCastExpr>().nodeExprRef;
                const bool       selfSubstituted = castOperandSelfSubstituted(sema, resolvedRef, operandRef);
                const TypeRef    operandTypeRef  = selfSubstituted ? sema.viewStored(operandRef, SemaNodeViewPartE::Type).typeRef() : expressionTypeRef(sema, operandRef);
                const TypeRef    resultTypeRef   = expressionTypeRef(sema, resolvedRef);

                // Decoding an integer address designates its pointee, not the
                // integer's local slot. It cannot preserve a storage projection.
                if (resultTypeRef.isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), resultTypeRef).isAnyPointer() &&
                    (!operandTypeRef.isValid() || !sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), operandTypeRef).isAnyPointer()))
                    return false;

                if (selfSubstituted)
                    return storageProjectionAt(sema, operandRef, outProjection, depth + 1);

                return storageProjection(sema, operandRef, outProjection, depth + 1);
            }

            case AstNodeId::MemberAccessExpr:
            {
                if (!storageProjection(sema, node.cast<AstMemberAccessExpr>().nodeLeftRef, outProjection, depth + 1))
                    return false;

                const SymbolVariable* field = identifierVariable(sema, resolvedRef);
                if (!field || field == outProjection.root)
                    return false;

                outProjection.components.push_back({.kind = SemaEscapeProjectionKind::Field, .field = field});
                return true;
            }

            case AstNodeId::IndexExpr:
            {
                const auto& index = node.cast<AstIndexExpr>();
                if (!storageProjection(sema, index.nodeExprRef, outProjection, depth + 1))
                    return false;

                const SemaNodeView indexView = sema.viewConstant(index.nodeArgRef);
                if (indexView.hasConstant() && indexView.cst()->isInt() && indexView.cst()->getInt().fits64() && !indexView.cst()->getInt().isNegative())
                    outProjection.components.push_back({.kind = SemaEscapeProjectionKind::ConstantIndex, .index = static_cast<uint64_t>(indexView.cst()->getInt().asI64())});
                else
                    outProjection.components.push_back({.kind = SemaEscapeProjectionKind::AnyIndex});

                return true;
            }

            default:
                return false;
        }
    }

    // A block pointer ('[*] T') inside an owner denotes a buffer released with that owner.
    // Plain '*T' fields may be back-references to parents or callback targets; rooting
    // those at the holder would invent ownership and report nonexistent borrows. Such a
    // field is an owner only when its declaration says so with 'Swag.Owns'.
    bool isOwnedPayloadCarrier(Sema& sema, TypeRef typeRef, const SymbolVariable* field = nullptr)
    {
        if (!typeRef.isValid())
            return false;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        return type.isBlockPointer() || (field && type.isAnyPointer() && field->attributes().hasRtFlag(RtAttributeFlagsE::Owns));
    }

    // Find the owner whose payload a carrier expression addresses. Reads borrow that
    // owner and writes target it. Non-owning carriers have no known payload root.
    const SymbolVariable* carrierBaseStorageRoot(Sema& sema, AstNodeRef baseRef, bool forAssignment, uint32_t depth);

    const SymbolVariable* ownedPayloadStorageRootAt(Sema& sema, AstNodeRef resolvedRef, bool forAssignment, uint32_t depth);
    const SymbolVariable* signatureParameterFor(Sema& sema, const SymbolVariable& symVar);

    const SymbolVariable* ownedPayloadStorageRoot(Sema& sema, AstNodeRef carrierRef, bool forAssignment, uint32_t depth)
    {
        if (carrierRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return nullptr;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(carrierRef);
        if (resolvedRef.isInvalid())
            return nullptr;

        return ownedPayloadStorageRootAt(sema, resolvedRef, forAssignment, depth);
    }

    // Enter on an already resolved node. Resolving again could replace a stored
    // member-access operand with its self-substituted cast wrapper.
    const SymbolVariable* ownedPayloadStorageRootAt(Sema& sema, AstNodeRef resolvedRef, bool forAssignment, uint32_t depth)
    {
        if (resolvedRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return nullptr;

        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::ParenExpr:
                return ownedPayloadStorageRoot(sema, node.cast<AstParenExpr>().nodeExprRef, forAssignment, depth + 1);

            case AstNodeId::InitializerExpr:
                return ownedPayloadStorageRoot(sema, node.cast<AstInitializerExpr>().nodeExprRef, forAssignment, depth + 1);

            case AstNodeId::AsCastExpr:
                return ownedPayloadStorageRoot(sema, node.cast<AstAsCastExpr>().nodeExprRef, forAssignment, depth + 1);

            case AstNodeId::ErrorManagementExpr:
                return ownedPayloadStorageRoot(sema, node.cast<AstErrorManagementExpr>().nodeExprRef, forAssignment, depth + 1);

            case AstNodeId::CastExpr:
            {
                const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;
                if (castOperandSelfSubstituted(sema, resolvedRef, operandRef))
                    return nullptr;

                return ownedPayloadStorageRoot(sema, operandRef, forAssignment, depth + 1);
            }

            case AstNodeId::MemberAccessExpr:
                break;

            default:
                return nullptr;
        }

        // Implicit conversion changes the expression's resolved type (for example,
        // '[*] u8' becomes '*void'). Ownership follows the field's declared type;
        // use the expression type only when the field symbol is unavailable.
        const SymbolVariable* memberField   = identifierVariable(sema, resolvedRef);
        const TypeRef         memberTypeRef = memberField ? memberField->typeRef() : expressionTypeRef(sema, resolvedRef);
        if (!isOwnedPayloadCarrier(sema, memberTypeRef, memberField))
            return nullptr;

        // The value the member was read out of, seen through the pointer or reference
        // used to reach it ('me' is a '*Vec', the owning type is 'Vec').
        const AstNodeRef leftRef       = node.cast<AstMemberAccessExpr>().nodeLeftRef;
        TypeRef          leftTypeRef   = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, leftRef));
        bool             leftIsCarrier = false;
        if (leftTypeRef.isValid())
        {
            const TypeInfo& leftType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), leftTypeRef);
            leftIsCarrier            = isDirectBorrowCarrier(leftType);
            leftTypeRef              = leftType.typeRef();
            if (leftType.isAnyPointer())
                leftTypeRef = unwrapAliasEnum(sema, leftType.payloadTypeRef());
        }

        if (!hasOwningLifecycle(sema, leftTypeRef))
            return nullptr;

        // A pointer reaches the designated owner, not its own slot. A frame-local
        // '*Array' pointing to caller storage must not root the payload at this frame.
        if (leftIsCarrier)
            return carrierBaseStorageRoot(sema, leftRef, forAssignment, depth + 1);

        bool leftWhole = false;
        return storageRootVariable(sema, leftRef, forAssignment, leftWhole, depth + 1);
    }

    // Follow a carrier to tracked storage: a local borrow, a pointer parameter,
    // a local bound to either, or a known owner's payload.
    const SymbolVariable* carrierBaseStorageRoot(Sema& sema, AstNodeRef baseRef, bool forAssignment, uint32_t depth)
    {
        bool                  baseWhole = false;
        const SymbolVariable* baseVar   = storageRootVariable(sema, baseRef, forAssignment, baseWhole, depth + 1);
        if (baseVar && baseWhole)
        {
            const SemaEscapeInfo* baseInfo = sema.variableEscapeInfo(*baseVar);
            if (baseInfo && baseInfo->isLocalBorrow())
                return baseInfo->sourceVar;

            // Pointer/reference parameters, including 'me', designate caller storage.
            // Root returns at the parameter, including locals bound to that pointer.
            if (!forAssignment)
            {
                if (baseInfo && baseInfo->kind == SemaEscapeKind::Parameter && baseInfo->sourceVar)
                    return baseInfo->sourceVar;

                const SemaEscapeInfo baseStorage = variableStorageInfo(sema, *baseVar, baseRef, TypeRef::invalid());
                if (baseStorage.kind == SemaEscapeKind::Parameter && baseStorage.sourceVar)
                    return baseStorage.sourceVar;
            }

            return nullptr;
        }

        return ownedPayloadStorageRoot(sema, baseRef, forAssignment, depth);
    }

    // The storage root of 'base[i]'. Indexing a builtin array or slice stays inside the
    // indexed storage; indexing a raw pointer is a dereference and follows the carrier
    // rules.
    const SymbolVariable* indexedStorageRoot(Sema& sema, AstNodeRef indexedRef, bool forAssignment, uint32_t depth)
    {
        if (isArrayStorageExpr(sema, indexedRef))
        {
            bool indexedWhole = false;
            return storageRootVariable(sema, indexedRef, forAssignment, indexedWhole, depth + 1);
        }

        const TypeRef indexedTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, indexedRef));
        if (!isDirectBorrowCarrier(sema, indexedTypeRef))
            return nullptr;

        return carrierBaseStorageRoot(sema, indexedRef, forAssignment, depth);
    }

    const SymbolVariable* storageRootVariableAt(Sema& sema, AstNodeRef resolvedRef, bool forAssignment, bool& outWholeVariable, uint32_t depth)
    {
        outWholeVariable = false;

        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::Identifier:
                outWholeVariable = true;
                return identifierVariable(sema, resolvedRef);

            case AstNodeId::ParenExpr:
                return storageRootVariable(sema, node.cast<AstParenExpr>().nodeExprRef, forAssignment, outWholeVariable, depth + 1);

            case AstNodeId::InitializerExpr:
                return storageRootVariable(sema, node.cast<AstInitializerExpr>().nodeExprRef, forAssignment, outWholeVariable, depth + 1);

            case AstNodeId::AsCastExpr:
                return storageRootVariable(sema, node.cast<AstAsCastExpr>().nodeExprRef, forAssignment, outWholeVariable, depth + 1);

            // 'p!' only asserts non-nullness, and 'try'/'catch'/'expect' hand back the
            // value of their operand: none of them changes what storage is designated.
            case AstNodeId::ErrorManagementExpr:
                return storageRootVariable(sema, node.cast<AstErrorManagementExpr>().nodeExprRef, forAssignment, outWholeVariable, depth + 1);

            case AstNodeId::CastExpr:
            {
                const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;
                if (castOperandSelfSubstituted(sema, resolvedRef, operandRef))
                    return storageRootVariableAt(sema, operandRef, forAssignment, outWholeVariable, depth + 1);

                return storageRootVariable(sema, operandRef, forAssignment, outWholeVariable, depth + 1);
            }

            case AstNodeId::MemberAccessExpr:
            {
                const AstNodeRef leftRef     = node.cast<AstMemberAccessExpr>().nodeLeftRef;
                const TypeRef    leftTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, leftRef));
                if (isDirectBorrowCarrier(sema, leftTypeRef))
                {
                    outWholeVariable = false;
                    return carrierBaseStorageRoot(sema, leftRef, forAssignment, depth);
                }

                // A field access never designates the whole variable, even if its left side does.
                bool                  leftWhole = false;
                const SymbolVariable* leftRoot  = storageRootVariable(sema, leftRef, forAssignment, leftWhole, depth + 1);

                outWholeVariable = false;
                return leftRoot;
            }

            case AstNodeId::IndexExpr:
                outWholeVariable = false;
                return indexedStorageRoot(sema, node.cast<AstIndexExpr>().nodeExprRef, forAssignment, depth);

            case AstNodeId::IndexListExpr:
                outWholeVariable = false;
                return indexedStorageRoot(sema, node.cast<AstIndexListExpr>().nodeExprRef, forAssignment, depth);

            case AstNodeId::UnaryExpr:
            {
                const auto& unary = node.cast<AstUnaryExpr>();
                if (sema.token(node.codeRef()).id == TokenId::ModifierCopy)
                {
                    const auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(resolvedRef);
                    outWholeVariable     = true;
                    return lowering ? lowering->runtimeStorageSym : nullptr;
                }

                // Follow the carrier to its pointee storage instead of rooting the borrow
                // at the pointer variable.
                if (Token::isDeref(sema.token(node.codeRef()).id))
                {
                    outWholeVariable = false;
                    return carrierBaseStorageRoot(sema, unary.nodeExprRef, forAssignment, depth);
                }

                return forAssignment ? nullptr : storageRootVariable(sema, unary.nodeExprRef, forAssignment, outWholeVariable, depth + 1);
            }

            default:
                return nullptr;
        }
    }

    SemaEscapeInfo storageBorrowInfo(Sema& sema, AstNodeRef sourceRef, TypeRef typeRef, bool allowDirectCarrier = false)
    {
        const TypeRef rawSourceTypeRef = expressionTypeRef(sema, sourceRef);
        if (!allowDirectCarrier && isDirectBorrowCarrier(sema, rawSourceTypeRef))
            return {};

        bool                  wholeVariable = false;
        const SymbolVariable* sourceVar     = storageRootVariable(sema, sourceRef, false, wholeVariable);
        if (sourceVar)
        {
            // Reference variables designate their bound storage. Use the declared type:
            // implicit receiver conversion may replace the operand's resolved type.
            if (wholeVariable && sourceVar->typeRef().isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceVar->typeRef()).isReference())
            {
                if (const SemaEscapeInfo* existing = sema.variableEscapeInfo(*sourceVar))
                {
                    SemaEscapeInfo info = *existing;
                    info.typeRef        = typeRef;
                    return info;
                }

                return {};
            }

            return variableStorageInfo(sema, *sourceVar, sourceRef, typeRef);
        }

        return {};
    }

    SemaEscapeInfo directTargetStorageBorrowInfo(Sema& sema, AstNodeRef sourceRef, TypeRef targetTypeRef)
    {
        if (!isDirectBorrowCarrier(sema, targetTypeRef) || sourceRef.isInvalid())
            return {};

        AstNodeRef candidateRef = sourceRef;
        TypeRef    candidateTypeRef;

        uint32_t unwrapGuard = 8;
        while (candidateRef.isValid() && unwrapGuard--)
        {
            const AstNode& candidateNode = sema.node(candidateRef);
            if (candidateNode.is(AstNodeId::InitializerExpr))
                candidateRef = candidateNode.cast<AstInitializerExpr>().nodeExprRef;
            else if (candidateNode.is(AstNodeId::AsCastExpr))
                candidateRef = candidateNode.cast<AstAsCastExpr>().nodeExprRef;
            else if (candidateNode.is(AstNodeId::ParenExpr))
                candidateRef = candidateNode.cast<AstParenExpr>().nodeExprRef;
            else
                break;
        }

        AstNodeRef candidateResolvedRef = sema.resolvedNodeRef(candidateRef);
        if (candidateResolvedRef.isValid() && sema.node(candidateResolvedRef).is(AstNodeId::CastExpr))
        {
            const auto& cast     = sema.node(candidateResolvedRef).cast<AstCastExpr>();
            candidateRef         = cast.nodeExprRef;
            candidateTypeRef     = SemaHelpers::unwrapAliasRefType(sema.ctx(), castOperandTypeRef(sema, candidateResolvedRef, cast.nodeExprRef));
            candidateResolvedRef = sema.resolvedNodeRef(candidateRef);
        }
        else
        {
            candidateTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, sourceRef));
        }

        if (candidateResolvedRef.isValid() && sema.node(candidateResolvedRef).is(AstNodeId::Identifier))
        {
            if (const SymbolVariable* candidateVar = identifierVariable(sema, candidateResolvedRef))
                candidateTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), candidateVar->typeRef());
        }

        if (!candidateTypeRef.isValid())
            return {};

        const TypeInfo& candidateType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), candidateTypeRef);
        if (isDirectBorrowCarrier(candidateType) || !SemaHelpers::isByValueAggregateType(candidateType))
            return {};

        return storageBorrowInfo(sema, candidateRef, targetTypeRef, true);
    }

    SemaEscapeInfo expressionEscapeInfoRec(Sema& sema, AstNodeRef nodeRef, uint32_t& budget);
    SemaEscapeInfo expressionEscapeInfoAt(Sema& sema, AstNodeRef resolvedRef, uint32_t& budget);
    SemaEscapeInfo expressionEscapeInfoWithTarget(Sema& sema, AstNodeRef nodeRef, TypeRef targetTypeRef, uint32_t& budget);
    SemaEscapeInfo deferredCallBorrowInfo(Sema& sema, AstNodeRef exprRef);
    bool           captureOpaqueCallBorrows(Sema& sema, AstNodeRef exprRef, bool collectPairs, SemaEscapeDeferredCallSnapshot& outCapture, uint32_t& budget);
    bool           onlyOwnedStorageBorrow(const SemaEscapeInfo& info);

    AstNodeRef argumentValueRef(Sema& sema, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(argRef);
        if (resolvedRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& node = sema.node(resolvedRef);
        if (node.is(AstNodeId::NamedArgument))
            return node.cast<AstNamedArgument>().nodeArgRef;

        return resolvedRef;
    }

    TypeRef structLikeChildTargetType(Sema& sema, std::span<const AstNodeRef> children, AstNodeRef childRef, TypeRef targetTypeRef)
    {
        const TypeRef targetRef = SemaHelpers::unwrapBindingType(sema.ctx(), targetTypeRef);
        if (!targetRef.isValid())
            return TypeRef::invalid();

        SemaHelpers::AggregateChildSlot slot;
        if (!SemaHelpers::resolveAggregateChildSlot(sema, slot, sema.typeMgr().get(targetRef), children, childRef))
            return TypeRef::invalid();

        return slot.typeRef;
    }

    bool structLikeChildProjectionComponent(Sema& sema, SemaEscapeProjectionComponent& outComponent, std::span<const AstNodeRef> children, AstNodeRef childRef, TypeRef targetTypeRef)
    {
        const TypeRef targetRef = SemaHelpers::unwrapBindingType(sema.ctx(), targetTypeRef);
        if (!targetRef.isValid())
            return false;

        SemaHelpers::AggregateChildSlot slot;
        if (!SemaHelpers::resolveAggregateChildSlot(sema, slot, sema.typeMgr().get(targetRef), children, childRef))
            return false;

        if (slot.field)
            outComponent = {.kind = SemaEscapeProjectionKind::Field, .field = slot.field};
        else
            outComponent = {.kind = SemaEscapeProjectionKind::ConstantIndex, .index = slot.index};

        return true;
    }

    bool aggregateLiteralChildren(Sema& sema, SmallVector<AstNodeRef>& outChildren, AstNodeRef exprRef)
    {
        if (exprRef.isInvalid())
            return false;

        const AstNode& rawNode = sema.node(exprRef);
        if (rawNode.is(AstNodeId::InitializerExpr))
            return aggregateLiteralChildren(sema, outChildren, rawNode.cast<AstInitializerExpr>().nodeExprRef);
        if (rawNode.is(AstNodeId::NamedArgument))
            return aggregateLiteralChildren(sema, outChildren, rawNode.cast<AstNamedArgument>().nodeArgRef);
        if (rawNode.is(AstNodeId::CastExpr))
            return aggregateLiteralChildren(sema, outChildren, rawNode.cast<AstCastExpr>().nodeExprRef);

        if (rawNode.is(AstNodeId::StructLiteral))
        {
            rawNode.cast<AstStructLiteral>().collectChildren(outChildren, sema.ast());
            return true;
        }

        if (rawNode.is(AstNodeId::StructInitializerList))
        {
            AstNode::collectChildren(outChildren, sema.ast(), rawNode.cast<AstStructInitializerList>().spanArgsRef);
            return true;
        }

        return false;
    }

    SemaEscapeInfo childrenEscapeInfo(Sema& sema, const AstNode& node, uint32_t& budget)
    {
        SemaEscapeInfo result;
        for (const AstNodeRef childRef : sema.ast().childrenOf(node))
            result = mergeEscapeInfo(sema, result, expressionEscapeInfoRec(sema, childRef, budget));

        return result;
    }

    SemaEscapeInfo inlineReturnEscapeInfo(Sema& sema, AstNodeRef nodeRef, uint32_t& budget)
    {
        if (!budget || nodeRef.isInvalid())
            return {};

        --budget;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::ReturnStmt))
            return expressionEscapeInfoRec(sema, node.cast<AstReturnStmt>().nodeExprRef, budget);
        if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
            return {};

        // Only returned values flow out of an expansion. Receiver homes, local
        // initializers and expressions used for side effects do not all escape with it.
        SemaEscapeInfo result;
        for (const AstNodeRef childRef : sema.ast().childrenOf(node))
            result = mergeEscapeInfo(sema, result, inlineReturnEscapeInfo(sema, childRef, budget));

        return result;
    }

    SemaEscapeInfo argumentEscapeInfo(Sema& sema, AstNodeRef argRef, uint32_t& budget)
    {
        return expressionEscapeInfoRec(sema, argumentValueRef(sema, argRef), budget);
    }

    // Implicit carrier bindings borrow composite storage; scalar-to-pointer casts
    // reinterpret values without borrowing their slots. Owners also expose storage:
    // local views expire with the owner, while parameter/global owners remain rooted
    // at caller/static storage and produce no local escape report.
    bool expressionMayExposeStorageBorrow(Sema& sema, AstNodeRef exprRef)
    {
        const TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, exprRef));
        if (typeRef.isInvalid())
            return false;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        return !isDirectBorrowCarrier(type) && SemaHelpers::isByValueAggregateType(type);
    }

    const TypeInfo* structuralBorrowCarrierType(Sema& sema, TypeRef typeRef, bool deferIncomplete = false)
    {
        if (typeRef.isInvalid())
            return nullptr;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        if (!type.isStructOrArray())
            return nullptr;

        // A call snapshot can keep a possible route until the callee's final
        // indirect summary says whether the aggregate actually carries a borrow.
        if (deferIncomplete && !type.isCompleted(sema.ctx()))
            return &type;

        return typeCanCarryBorrowImpl(sema, type.typeRef()) ? &type : nullptr;
    }

    // Copying a value out of a temporary leaves its storage behind. The copy still holds what
    // the temporary was given when a call built it.
    SemaEscapeInfo temporaryContentsBorrowInfo(Sema& sema, const SemaEscapeInfo& info)
    {
        if (info.isTemporaryBorrow())
            return deferredCallBorrowInfo(sema, info.sourceRef);

        const auto borrowsTemporary = [](const SemaEscapeDeferredCheck& check) {
            return check.diagId == DiagnosticId::sanity_err_borrow_temporary && check.sourceRef.isValid();
        };

        SemaEscapeInfo result = info;
        result.deferredCalls.clear();
        for (const auto& snapshot : info.deferredCalls)
        {
            if (!snapshot || std::ranges::none_of(snapshot->checks, borrowsTemporary))
            {
                result.deferredCalls.push_back(snapshot);
                continue;
            }

            auto kept   = std::make_shared<SemaEscapeDeferredCallSnapshot>();
            kept->edges = snapshot->edges;
            for (const SemaEscapeDeferredCheck& check : snapshot->checks)
            {
                if (borrowsTemporary(check))
                    result.mergeFrom(deferredCallBorrowInfo(sema, check.sourceRef));
                else
                    kept->checks.push_back(check);
            }

            if (!kept->checks.empty() || !kept->edges.empty())
                result.deferredCalls.push_back(std::move(kept));
        }

        return result.deferredCalls.empty() ? SemaEscapeInfo{} : result;
    }

    // A copied aggregate keeps the borrows in its fields, not the address used to
    // reach its slot. Unknown/deeper routes retain the original conservative borrow.
    SemaEscapeInfo aggregatePointeeBorrowInfo(Sema& sema, AstNodeRef pointerRef, TypeRef valueTypeRef, uint32_t& budget, const TypeInfo* knownCarrier = nullptr)
    {
        pointerRef             = argumentValueRef(sema, pointerRef);
        SemaEscapeInfo pointer = expressionEscapeInfoRec(sema, pointerRef, budget);

        // A may-return summary cannot prove exclusive aliasing of the input slot.
        // Keep opaque result snapshots as conservative bounds on pointee lifetimes.
        if (!pointer.hasBorrow())
        {
            auto snapshot = std::make_shared<SemaEscapeDeferredCallSnapshot>();
            if (captureOpaqueCallBorrows(sema, pointerRef, false, *snapshot, budget))
            {
                pointer.kind = SemaEscapeKind::DeferredCall;
                pointer.deferredCalls.push_back(std::move(snapshot));
            }
        }

        const AstNodeRef resolvedPointer = sema.resolvedNodeRef(pointerRef);
        // A deeper dereference may lose an independent carrier. Keep that route
        // conservative without inventing a borrow of an untracked pointer's slot.
        if (!pointer.hasBorrow() && resolvedPointer.isValid() &&
            (sema.node(resolvedPointer).is(AstNodeId::IndexExpr) || sema.node(resolvedPointer).is(AstNodeId::IndexListExpr)))
            pointer = storageBorrowInfo(sema, pointerRef, valueTypeRef);

        if (pointer.viaErasedPayload)
            return pointer;

        const TypeInfo* valueType = knownCarrier ? knownCarrier : structuralBorrowCarrierType(sema, valueTypeRef);
        if (!valueType)
            return pointer;

        // An aggregate result is its own contents. Only a load through a pointer copies them.
        const TypeRef pointerTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), sema.viewStored(pointerRef, SemaNodeViewPartE::Type).typeRef());
        const bool    isAggregate    = pointerTypeRef.isValid() && SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), pointerTypeRef));
        if (pointer.isTemporaryBorrow() || (pointer.isDeferredCallBorrow() && !isAggregate))
        {
            pointer = temporaryContentsBorrowInfo(sema, pointer);
            if (!pointer.hasBorrow())
                return {};
        }

        const TypeRef normalizedValueTypeRef = valueType->typeRef();
        const TypeRef sourceTypeRef          = pointer.sourceVar ? unwrapAliasEnum(sema, pointer.sourceVar->typeRef()) : TypeRef::invalid();

        // Loading an aggregate subobject follows its original value projection, including
        // through local pointer aliases. Match the projected value type as well to exclude
        // casts that reinterpret an unrelated enclosing object.
        if (pointer.sourceRef.isValid() && structuralBorrowCarrierType(sema, sourceTypeRef) &&
            sourceTypeRef != normalizedValueTypeRef &&
            unwrapAliasEnum(sema, expressionTypeRef(sema, pointer.sourceRef)) == normalizedValueTypeRef)
        {
            SemaEscapeProjection projection;
            if (storageProjection(sema, pointer.sourceRef, projection) && projection.root == pointer.sourceVar && !projection.components.empty())
                return expressionEscapeInfoWithTarget(sema, pointer.sourceRef, valueTypeRef, budget);
        }

        // The runtime interface view exposes the carrier's two stored pointers,
        // not the address of the local interface slot used to inspect them.
        const bool interfaceContents = sourceTypeRef.isValid() && sema.typeMgr().get(sourceTypeRef).isInterface() &&
                                       normalizedValueTypeRef == sema.typeMgr().structInterface();
        if (pointer.sourceVar && (sourceTypeRef == normalizedValueTypeRef || interfaceContents))
        {
            SemaEscapeInfo contents = sema.variableEscapeInfoIncludingProjections(*pointer.sourceVar);
            if (!contents.hasBorrow() && pointer.sourceVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
            {
                contents.kind      = SemaEscapeKind::Parameter;
                contents.sourceVar = pointer.sourceVar;
                contents.sourceRef = pointerRef;
                setParameterOrigin(sema, contents, *pointer.sourceVar);
            }

            contents.typeRef = valueTypeRef;
            return contents;
        }

        if (pointer.kind == SemaEscapeKind::Parameter && !pointer.viaOwnedPayload && !pointer.viaStoredField &&
            !pointer.parameterIndirectOriginsMask)
        {
            const TypeRef pointerTypeRef = expressionTypeRef(sema, pointerRef);
            if (pointerTypeRef.isValid())
            {
                const TypeInfo& pointerType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), pointerTypeRef);
                if (pointerType.isPointerOrReference() &&
                    pointer.sourceVar && sourceTypeRef == pointerType.typeRef() &&
                    unwrapAliasEnum(sema, pointerType.payloadTypeRef()) == normalizedValueTypeRef)
                {
                    pointer.parameterIndirectOriginsMask = pointer.parameterOriginsMask;
                    pointer.parameterOriginsMask         = 0;
                    pointer.viaStoredField               = true;
                }
            }
        }

        // An owning buffer's slot does not bound the lifetime of copied contents.
        // Exact field provenance was handled by the earlier returns.
        if (onlyOwnedStorageBorrow(pointer))
            return {};

        // Only the fallback still describes the slot used for the read. Exact projections
        // and known aggregate contents retain their own allocation identity above.
        if (pointer.hasBorrow())
            pointer.markStoredFieldBorrow();

        pointer.typeRef = valueTypeRef;
        return pointer;
    }

    bool onlyOwnedStorageBorrow(const SemaEscapeInfo& info)
    {
        if (info.viaOwnedPayload || info.detachedOwnedPayload)
            return true;
        if (!info.isDeferredCallBorrow())
            return false;

        bool hasOwner = false;
        for (const auto& snapshot : info.deferredCalls)
        {
            if (!snapshot)
                continue;

            for (const SemaEscapeDeferredCheck& check : snapshot->checks)
            {
                if (!check.ownerSource || check.viaStoredField || check.indirect)
                    return false;

                hasOwner = true;
            }

            for (const SemaEscapeSummaryEdge& edge : snapshot->edges)
            {
                if (!edge.viaOwnedPayload || edge.viaStoredField || edge.calleeIndirect || edge.callerIndirect)
                    return false;

                hasOwner = true;
            }
        }

        return hasOwner;
    }

    // Read the type the call itself has, not the one a conversion or an expansion that
    // stands in for it gives.
    bool isResultReturnedByValue(Sema& sema, AstNodeRef nodeRef)
    {
        const TypeRef typeRef = sema.viewStored(nodeRef, SemaNodeViewPartE::Type).typeRef();
        if (typeRef.isInvalid())
            return false;

        return SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef));
    }

    // A call returning an aggregate leaves it in an anonymous slot, and its fields and array
    // elements live there too. Find that call. Judge it as written: an expanded call
    // produces the same slot, and expansion depends on the build.
    SemaEscapeInfo temporaryStorageInfo(Sema& sema, AstNodeRef nodeRef, uint32_t depth = 0)
    {
        if (nodeRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return {};

        // Walk the written syntax: a conversion or an expansion replaces the node it applies to.
        const AstNode& node = sema.node(nodeRef);
        switch (node.id())
        {
            case AstNodeId::CallExpr:
            {
                if (!isResultReturnedByValue(sema, nodeRef))
                    return {};

                SemaEscapeInfo info;
                info.kind             = SemaEscapeKind::Temporary;
                info.sourceRef        = nodeRef;
                info.sourceScopeDepth = sema.currentScopeDepth();
                if (const SemaInlinePayload* inlinePayload = SemaHelpers::effectiveInlinePayload(sema))
                    info.sourceExpansionRef = inlinePayload->inlineRootRef;

                return info;
            }

            case AstNodeId::ParenExpr:
                return temporaryStorageInfo(sema, node.cast<AstParenExpr>().nodeExprRef, depth + 1);

            case AstNodeId::InitializerExpr:
                return temporaryStorageInfo(sema, node.cast<AstInitializerExpr>().nodeExprRef, depth + 1);

            case AstNodeId::NamedArgument:
                return temporaryStorageInfo(sema, node.cast<AstNamedArgument>().nodeArgRef, depth + 1);

            // 'try f()' hands back the value of its operand.
            case AstNodeId::ErrorManagementExpr:
                return temporaryStorageInfo(sema, node.cast<AstErrorManagementExpr>().nodeExprRef, depth + 1);

            case AstNodeId::MemberAccessExpr:
            {
                const AstNodeRef leftRef     = node.cast<AstMemberAccessExpr>().nodeLeftRef;
                const TypeRef    leftTypeRef = unwrapAliasEnum(sema, sema.viewStored(leftRef, SemaNodeViewPartE::Type).typeRef());
                if (!isDirectBorrowCarrier(sema, leftTypeRef))
                    return temporaryStorageInfo(sema, leftRef, depth + 1);

                // A view read out of the result leads to other storage, while the receiver
                // of an expansion points to the result itself.
                if (!sema.typeMgr().get(leftTypeRef).isPointerOrReference())
                    return {};

                const SymbolVariable* pointerVar  = identifierVariable(sema, sema.resolvedNodeRef(leftRef));
                const SemaEscapeInfo* pointerInfo = pointerVar ? sema.variableEscapeInfo(*pointerVar) : nullptr;
                return pointerInfo && pointerInfo->isTemporaryBorrow() ? *pointerInfo : SemaEscapeInfo{};
            }

            case AstNodeId::IndexExpr:
            {
                const AstNodeRef indexedRef     = node.cast<AstIndexExpr>().nodeExprRef;
                const TypeRef    indexedTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), sema.viewStored(indexedRef, SemaNodeViewPartE::Type).typeRef());
                if (indexedTypeRef.isInvalid() || !sema.typeMgr().get(indexedTypeRef).isArray())
                    return {};

                return temporaryStorageInfo(sema, indexedRef, depth + 1);
            }

            default:
            {
                const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
                return resolvedRef != nodeRef ? temporaryStorageInfo(sema, resolvedRef, depth + 1) : SemaEscapeInfo{};
            }
        }
    }

    SemaEscapeInfo temporaryBorrowInfo(Sema& sema, AstNodeRef sourceRef, TypeRef typeRef)
    {
        SemaEscapeInfo info = temporaryStorageInfo(sema, sourceRef);
        if (info.hasBorrow())
            info.typeRef = typeRef;

        return info;
    }

    // Built-in conversions keep a plain result in the frame, but an owning one is dropped at
    // the end of its statement wherever it was put.
    SemaEscapeInfo owningTemporaryBorrowInfo(Sema& sema, AstNodeRef sourceRef, TypeRef typeRef)
    {
        SemaEscapeInfo info = temporaryBorrowInfo(sema, sourceRef, typeRef);
        if (info.hasBorrow() && !hasOwningLifecycle(sema, sema.viewStored(info.sourceRef, SemaNodeViewPartE::Type).typeRef()))
            return {};

        return info;
    }

    // A temporary built as the argument of an expansion ends after it. Whatever that
    // expansion runs can bind it, as long as the binding does not outlive the expansion.
    bool isTemporaryAliveFor(Sema& sema, AstNodeRef sourceExpansionRef, uint32_t sourceScopeDepth, const SymbolVariable& destination)
    {
        if (sourceExpansionRef.isInvalid())
            return false;

        for (size_t up = 0;; ++up)
        {
            const AstNodeRef parentRef = sema.visit().parentNodeRef(up);
            if (parentRef.isInvalid())
                return false;
            if (parentRef == sourceExpansionRef)
                break;
        }

        // The locals of an expanded body open their own scopes, whose depths do not compare.
        if (SemaHelpers::effectiveInlinePayload(sema))
            return true;

        const uint32_t destinationDepth = sema.variableScopeDepth(destination);
        return !destinationDepth || destinationDepth >= sourceScopeDepth;
    }

    bool isTemporaryAliveFor(Sema& sema, const SemaEscapeInfo& info, const SymbolVariable& destination)
    {
        return isTemporaryAliveFor(sema, info.sourceExpansionRef, info.sourceScopeDepth, destination);
    }

    SemaEscapeInfo borrowInfoFromCallArgument(Sema& sema, const ResolvedCallArgument& arg, TypeRef resultTypeRef, uint32_t& budget)
    {
        // A by-value aggregate argument copies its fields, including when the
        // expression is a member reached through a pointer to its parent.
        if (structuralBorrowCarrierType(sema, resultTypeRef))
            return expressionEscapeInfoWithTarget(sema, argumentValueRef(sema, arg.argRef), resultTypeRef, budget);

        SemaEscapeInfo info = argumentEscapeInfo(sema, arg.argRef, budget);
        if (info.hasBorrow())
        {
            info.typeRef = resultTypeRef;
            return info;
        }

        const AstNodeRef valueRef = argumentValueRef(sema, arg.argRef);
        if (!expressionMayExposeStorageBorrow(sema, valueRef))
            return {};

        info = storageBorrowInfo(sema, valueRef, resultTypeRef);
        if (info.hasBorrow())
            return info;

        // A move parameter takes the contents of the result over, wherever they were built.
        if (resultTypeRef.isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), resultTypeRef).isMoveReference())
            return {};

        return temporaryBorrowInfo(sema, valueRef, resultTypeRef);
    }

    SemaEscapeInfo borrowInfoFromStorageExpression(Sema& sema, AstNodeRef exprRef, TypeRef resultTypeRef, uint32_t& budget)
    {
        SemaEscapeInfo info = expressionEscapeInfoRec(sema, exprRef, budget);
        if (info.hasBorrow())
        {
            info.typeRef = resultTypeRef;
            return info;
        }

        const AstNodeRef valueRef = argumentValueRef(sema, exprRef);
        if (!expressionMayExposeStorageBorrow(sema, valueRef))
            return {};

        return storageBorrowInfo(sema, valueRef, resultTypeRef);
    }

    SemaEscapeInfo intrinsicCallEscapeInfo(Sema& sema, AstNodeRef intrinsicRef, const AstIntrinsicCall& intrinsic, uint32_t& budget)
    {
        if (intrinsic.intrinsicId != TokenId::IntrinsicMakeString &&
            intrinsic.intrinsicId != TokenId::IntrinsicMakeSlice &&
            intrinsic.intrinsicId != TokenId::IntrinsicDataOf)
            return {};

        const AstNodeRef storageRef = sema.ast().nthNode(intrinsic.spanChildrenRef, 0);
        if (storageRef.isInvalid())
            return {};

        SemaEscapeInfo info = borrowInfoFromStorageExpression(sema, storageRef, expressionTypeRef(sema, intrinsicRef), budget);
        if (info.hasBorrow() && intrinsic.intrinsicId == TokenId::IntrinsicDataOf)
        {
            // `any.buffer` opens the same erased payload as a dynamic cast. A raw
            // pointer cast after this projection must not erase that lifetime.
            const TypeRef operandTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, storageRef));
            if (operandTypeRef.isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), operandTypeRef).isAny())
                info.viaErasedPayload = true;
        }

        return info;
    }

    SemaEscapeInfo opCastEscapeInfo(Sema& sema, AstNodeRef castRef, AstNodeRef operandRef, TypeRef resultTypeRef, uint32_t& budget)
    {
        const auto* payload = sema.semaPayload<CastSpecOpPayload>(castRef);
        if (!payload || payload->kind != CastSpecialOpPayloadKind::OpCast || !payload->calledFn)
            return {};

        // An implicit conversion substitutes its source node with this wrapper: the resolved
        // 'self' argument loops back here, so analyze the stored operand instead.
        if (castOperandSelfSubstituted(sema, castRef, operandRef))
        {
            const TypeRef operandTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), sema.viewStored(operandRef, SemaNodeViewPartE::Type).typeRef());
            if (!operandTypeRef.isValid() || isDirectBorrowCarrier(sema, operandTypeRef) ||
                !SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), operandTypeRef)))
                return {};

            return storageBorrowInfo(sema, operandRef, resultTypeRef, true);
        }

        const auto arg = sema.tryGetResolvedCallArgument(castRef, 0);
        if (arg && arg->argRef.isValid())
            return borrowInfoFromCallArgument(sema, *arg, resultTypeRef, budget);

        if (expressionMayExposeStorageBorrow(sema, operandRef))
            return storageBorrowInfo(sema, operandRef, resultTypeRef);

        return {};
    }

    SemaEscapeInfo anyBoxEscapeInfo(Sema& sema, AstNodeRef castRef, AstNodeRef operandRef, TypeRef resultTypeRef)
    {
        // Constant boxes live in the compiler data segment. Runtime boxes point at an
        // lvalue or hidden frame storage, which must outlive the outer 'any' even when
        // the boxed value points to longer-lived data.
        if (sema.viewConstant(castRef).hasConstant())
            return {};

        const AstNodeRef      sourceRef     = operandRef;
        bool                  wholeVariable = false;
        const SymbolVariable* sourceVar     = storageRootVariable(sema, sourceRef, false, wholeVariable);

        // Boxing a pointer/reference parameter points at the cast's local value copy,
        // rather than the caller-owned pointee described by its ordinary borrow info.
        bool valueBackedParameter = false;
        if (sourceVar && wholeVariable && sourceVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            const TypeRef sourceTypeRef = castOperandTypeRef(sema, castRef, sourceRef);
            if (sourceTypeRef.isValid())
            {
                const TypeInfo& sourceType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef);
                valueBackedParameter       = sourceType.isPointerOrReference();
            }
        }

        SemaEscapeInfo info;
        if (!valueBackedParameter)
        {
            info = storageBorrowInfo(sema, sourceRef, resultTypeRef, true);
            if (info.hasBorrow())
                return info;
        }

        // The box points at the result itself, which an owner releases with its statement.
        info = owningTemporaryBorrowInfo(sema, sourceRef, resultTypeRef);
        if (info.hasBorrow())
            return info;

        const AstNodeRef resolvedSourceRef = sema.resolvedNodeRef(sourceRef);

        info.kind             = SemaEscapeKind::Materialized;
        info.sourceRef        = resolvedSourceRef.isValid() ? resolvedSourceRef : sourceRef;
        info.typeRef          = resultTypeRef;
        info.sourceScopeDepth = sema.currentScopeDepth();

        return info;
    }

    SemaEscapeInfo castEscapeInfo(Sema& sema, AstNodeRef castRef, AstNodeRef operandRef, uint32_t& budget)
    {
        const TypeRef resultTypeRef    = expressionTypeRef(sema, castRef);
        const bool    operandSelfSubst = castOperandSelfSubstituted(sema, castRef, operandRef);

        if (const auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(castRef); lowering && lowering->runtimeValueCast)
        {
            // A target chosen at runtime can produce an interface view in this cast's storage.
            SemaEscapeInfo info;
            info.kind      = SemaEscapeKind::Local;
            info.sourceRef = castRef;
            info.sourceVar = lowering->runtimeStorageSym;
            info.typeRef   = resultTypeRef;
            return info;
        }

        const TypeRef         operandTypeRef     = operandSelfSubst ? sema.viewStored(operandRef, SemaNodeViewPartE::Type).typeRef() : expressionTypeRef(sema, operandRef);
        const TypeRef         sourceTypeRef      = SemaHelpers::unwrapAliasRefType(sema.ctx(), operandTypeRef);
        const SymbolVariable* indexedStorageRoot = nullptr;
        if (resultTypeRef.isValid() && sourceTypeRef.isValid() &&
            sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), resultTypeRef).isSlice() &&
            sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef).isArray())
        {
            SemaEscapeProjection arrayProjection;
            if (storageProjection(sema, operandRef, arrayProjection) && arrayProjection.components.empty())
                indexedStorageRoot = arrayProjection.root;
        }

        if (resultTypeRef.isValid() &&
            sourceTypeRef.isValid() &&
            sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), resultTypeRef).isAny() &&
            !sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef).isAny())
            return anyBoxEscapeInfo(sema, castRef, operandRef, resultTypeRef);

        SemaEscapeInfo info = operandSelfSubst ? expressionEscapeInfoAt(sema, operandRef, budget) : expressionEscapeInfoRec(sema, operandRef, budget);
        if (info.hasBorrow())
        {
            info.typeRef            = resultTypeRef;
            info.indexedStorageRoot = indexedStorageRoot;
            if (sourceTypeRef.isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef).isAny())
                info.viaErasedPayload = true;

            return info;
        }

        if (!typeCanCarryBorrowImpl(sema, resultTypeRef))
            return {};

        info = opCastEscapeInfo(sema, castRef, operandRef, resultTypeRef, budget);
        if (info.hasBorrow())
            return info;

        // Casting composite storage to a carrier aliases that storage: array decay to a
        // slice, building an interface from a struct, ...
        if (sourceTypeRef.isValid() &&
            isDirectBorrowCarrier(sema, resultTypeRef) &&
            !isDirectBorrowCarrier(sema, sourceTypeRef) &&
            SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef)))
        {
            info = storageBorrowInfo(sema, operandRef, resultTypeRef, operandSelfSubst);
            if (info.hasBorrow())
            {
                info.indexedStorageRoot = indexedStorageRoot;
                return info;
            }

            // No variable roots the storage: an rvalue produced by a call or materialized
            // from a literal is a temporary destroyed at the end of the statement.
            const AstNodeRef resolvedOperandRef = operandSelfSubst ? operandRef : sema.resolvedNodeRef(operandRef);
            if (resolvedOperandRef.isValid())
            {
                // The home of an inlined receiver holds the address of the caller's temporary,
                // which keeps its own release at the end of the statement. A field selected from
                // a result is likewise addressed in place, never copied to the frame.
                const auto*    lowering    = sema.loweringPayload<CodeGenLoweringPayload>(castRef);
                const AstNode& operandNode = sema.node(resolvedOperandRef);
                if ((lowering && lowering->ufcsReceiverAddress) || operandNode.is(AstNodeId::MemberAccessExpr) || operandNode.is(AstNodeId::IndexExpr))
                    return temporaryBorrowInfo(sema, operandRef, resultTypeRef);

                info = owningTemporaryBorrowInfo(sema, operandRef, resultTypeRef);
                if (info.hasBorrow())
                    return info;

                if (operandNode.is(AstNodeId::CallExpr) ||
                    operandNode.is(AstNodeId::IntrinsicCallExpr) ||
                    operandNode.is(AstNodeId::StructLiteral) ||
                    operandNode.is(AstNodeId::StructInitializerList))
                {
                    // Built-in structural casts materialize rvalue sources in frame-lifetime
                    // storage, so local bindings remain safe until that frame dies. User opCast
                    // instead stores its result and borrows the source rvalue, whose lifetime
                    // ends with the statement.
                    const auto* specOp   = sema.semaPayload<CastSpecOpPayload>(castRef);
                    const bool  isOpCast = specOp && specOp->kind == CastSpecialOpPayloadKind::OpCast && specOp->calledFn;

                    info.kind      = isOpCast ? SemaEscapeKind::Temporary : SemaEscapeKind::Materialized;
                    info.sourceRef = resolvedOperandRef;
                    info.typeRef   = resultTypeRef;

                    // The anonymous storage belongs to this scope; shallower destinations outlive it.
                    info.sourceScopeDepth = sema.currentScopeDepth();

                    return info;
                }
            }

            return {};
        }

        return {};
    }

    // Read the resolved array/slice type: implicit opCast may decay a struct container
    // to a slice while the raw identifier still has the struct type.
    TypeRef indexedElementTypeRef(Sema& sema, AstNodeRef indexedRef)
    {
        const TypeRef indexedTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, indexedRef));
        if (!indexedTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& indexedType = sema.typeMgr().get(indexedTypeRef);
        if (indexedType.isArray())
            return indexedType.payloadArrayElemTypeRef();
        if (indexedType.isSlice())
            return indexedType.payloadTypeRef();

        return TypeRef::invalid();
    }

    // A whole element copied by value keeps its own pointee, independent of the
    // container's storage. References and results of a different carrier type
    // (sub-slices) still alias the container and retain its borrow.
    bool indexReadsElementByValue(Sema& sema, TypeRef resultTypeRef, AstNodeRef indexedRef)
    {
        if (!resultTypeRef.isValid())
            return false;

        const TypeInfo& resultType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), resultTypeRef);
        if (!isDirectBorrowCarrier(resultType) || resultType.isReference())
            return false;

        // The elements of a string are bytes: a carrier read out of it is a part of the string.
        // Behind a pointer, the borrow known here is the one of the slot that holds the string.
        const TypeRef indexedTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, indexedRef));
        if (indexedTypeRef.isValid() && sema.typeMgr().get(indexedTypeRef).isAnyString())
        {
            AstNodeRef valueRef = sema.resolvedNodeRef(indexedRef);
            while (valueRef.isValid() && sema.node(valueRef).is(AstNodeId::ParenExpr))
                valueRef = sema.resolvedNodeRef(sema.node(valueRef).cast<AstParenExpr>().nodeExprRef);

            return valueRef.isValid() && sema.node(valueRef).is(AstNodeId::UnaryExpr) && Token::isDeref(sema.token(sema.node(valueRef).codeRef()).id);
        }

        // A struct container reached through 'opIndex', or a raw pointer opened with
        // 'expr[]', has no element type of its own here: a non-reference carrier result is
        // the element loaded out by value.
        const TypeRef elemTypeRef = indexedElementTypeRef(sema, indexedRef);
        if (!elemTypeRef.isValid())
            return true;

        // A builtin array or slice: the element VALUE read copies. A contextual
        // pointer conversion can change the result type without changing that read.
        const TypeInfo& elemType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), elemTypeRef);
        return elemType.typeRef() == resultType.typeRef() || (elemType.isAnyPointer() && resultType.isAnyPointer());
    }

    SemaEscapeInfo indexEscapeInfo(Sema& sema, AstNodeRef indexRef, AstNodeRef indexedRef, uint32_t& budget)
    {
        const TypeRef resultTypeRef = expressionTypeRef(sema, indexRef);

        SemaEscapeProjection projection;
        if (storageProjection(sema, indexRef, projection))
        {
            SemaEscapeInfo projectedInfo = sema.projectionEscapeInfoIncludingWildcards(projection);

            // Copying a slot preserves the borrow of the value stored there, but not
            // a borrow of the container storage holding that slot.
            const bool viewOfContainerStorage = projectedInfo.viaOwnedPayload && !projectedInfo.viaErasedPayload &&
                                                indexReadsElementByValue(sema, resultTypeRef, indexedRef);
            if (projectedInfo.hasBorrow() && !viewOfContainerStorage)
                return projectedInfo;

            // A slice bound to an array still reads that array's elements. Its
            // sourceVar may name a borrow carried by an element, so use the
            // separately recorded storage root for the exact element lookup.
            const TypeRef indexedTypeRef = unwrapAliasEnum(sema, SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, indexedRef)));
            if (projection.components.size() == 1 && indexedTypeRef.isValid() && sema.typeMgr().get(indexedTypeRef).isSlice() &&
                indexReadsElementByValue(sema, resultTypeRef, indexedRef))
            {
                const SemaEscapeInfo* sliceInfo = sema.variableEscapeInfo(*projection.root);
                if (sliceInfo && sliceInfo->indexedStorageRoot)
                {
                    projection.root = sliceInfo->indexedStorageRoot;
                    projectedInfo   = sema.projectionEscapeInfoIncludingWildcards(projection);
                    if (projectedInfo.hasBorrow())
                        return projectedInfo;
                }
            }
        }

        SemaEscapeInfo info = expressionEscapeInfoRec(sema, indexedRef, budget);
        if (structuralBorrowCarrierType(sema, resultTypeRef) && !info.viaErasedPayload)
            return aggregatePointeeBorrowInfo(sema, indexedRef, resultTypeRef, budget);

        // A slot copy normally has an independent pointee. An erased payload's
        // elements may point back into the payload, so retain its lifetime instead.
        if (indexReadsElementByValue(sema, resultTypeRef, indexedRef) && !info.viaErasedPayload)
            return {};

        if (info.hasBorrow())
        {
            info.typeRef = resultTypeRef;
            return info;
        }

        if (!isDirectBorrowCarrier(sema, resultTypeRef))
            return {};

        if (!isArrayStorageExpr(sema, indexedRef))
            return {};

        return storageBorrowInfo(sema, indexedRef, resultTypeRef);
    }

    // Dereferencing a pointer parameter loads what the caller's slot holds. Releasing
    // that value does not release the slot itself. Track an exact pointee origin only
    // for direct parameter reads; derived offsets cannot be named at the call site.
    void parameterPointeeBorrowInfo(Sema& sema, SemaEscapeInfo& ioInfo, AstNodeRef derefRef, AstNodeRef pointerRef)
    {
        if (ioInfo.kind != SemaEscapeKind::Parameter || ioInfo.viaOwnedPayload || ioInfo.viaStoredField)
            return;

        const bool            freshDirect = ioInfo.parameterOriginsMask && !ioInfo.parameterIndirectOriginsMask;
        const SymbolVariable* pointerVar  = identifierVariable(sema, sema.resolvedNodeRef(pointerRef));
        const TypeRef         valueType   = expressionTypeRef(sema, derefRef);
        if (freshDirect && pointerVar && pointerVar == ioInfo.sourceVar && pointerVar->hasExtraFlag(SymbolVariableFlagsE::Parameter) &&
            valueType.isValid() && sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), valueType).isAnyPointer())
        {
            ioInfo.parameterIndirectOriginsMask = ioInfo.parameterOriginsMask;
            ioInfo.viaParameterPointee          = true;
        }

        ioInfo.markStoredFieldBorrow();
    }

    SemaEscapeInfo unaryEscapeInfo(Sema& sema, AstNodeRef unaryRef, const AstUnaryExpr& unary, uint32_t& budget)
    {
        const Token& tok = sema.token(sema.node(unaryRef).codeRef());
        if (tok.id == TokenId::KwdRef)
        {
            const AstNodeRef operandRef = sema.resolvedNodeRef(unary.nodeExprRef);
            const auto*      index      = operandRef.isValid() ? sema.node(operandRef).safeCast<AstIndexExpr>() : nullptr;
            AstNodeRef       carrierRef = index ? index->nodeExprRef : AstNodeRef::invalid();
            AstNodeRef       memberRef  = operandRef;

            for (uint32_t depth = 0; memberRef.isValid() && depth < K_STORAGE_WALK_BUDGET; ++depth)
            {
                const auto* member = sema.node(memberRef).safeCast<AstMemberAccessExpr>();
                if (!member)
                {
                    // A field inside an indexed pointee still belongs to the
                    // pointer's allocation, not the slot that holds the pointer.
                    if (const auto* memberIndex = sema.node(memberRef).safeCast<AstIndexExpr>())
                        carrierRef = memberIndex->nodeExprRef;

                    break;
                }

                const TypeRef leftTypeRef = unwrapAliasEnum(sema, expressionTypeRef(sema, member->nodeLeftRef));
                if (leftTypeRef.isValid() && sema.typeMgr().get(leftTypeRef).isAnyPointer())
                {
                    carrierRef = member->nodeLeftRef;
                    break;
                }

                if (isDirectBorrowCarrier(sema, leftTypeRef))
                    break;

                memberRef = sema.resolvedNodeRef(member->nodeLeftRef);
            }

            if (carrierRef.isValid() && isDirectBorrowCarrier(sema, expressionTypeRef(sema, carrierRef)))
            {
                // An element or field address preserves the pointer's borrow, including
                // its parameter origin; the parameter's own slot is different storage.
                SemaEscapeInfo info = expressionEscapeInfoRec(sema, carrierRef, budget);
                if (info.hasBorrow())
                {
                    info.typeRef = expressionTypeRef(sema, unaryRef);
                    return info;
                }
            }

            SemaEscapeInfo info = storageBorrowInfo(sema, unary.nodeExprRef, expressionTypeRef(sema, unaryRef), true);
            return info.hasBorrow() ? info : temporaryBorrowInfo(sema, unary.nodeExprRef, expressionTypeRef(sema, unaryRef));
        }

        SemaEscapeInfo info = expressionEscapeInfoRec(sema, unary.nodeExprRef, budget);
        if (Token::isDeref(tok.id) && structuralBorrowCarrierType(sema, expressionTypeRef(sema, unaryRef)) && !info.viaErasedPayload)
            return aggregatePointeeBorrowInfo(sema, unary.nodeExprRef, expressionTypeRef(sema, unaryRef), budget);

        if (Token::isDeref(tok.id))
            parameterPointeeBorrowInfo(sema, info, unaryRef, unary.nodeExprRef);

        if (info.hasBorrow())
            info.typeRef = expressionTypeRef(sema, unaryRef);

        return info;
    }

    // By-reference captures borrow source storage; by-value captures propagate borrows
    // already in the value. Diagnose only when the closure escapes, not at capture time.
    SemaEscapeInfo closureEscapeInfo(Sema& sema, AstNodeRef closureRef, const AstClosureExpr& closure, uint32_t& budget)
    {
        SmallVector<AstNodeRef> captures;
        sema.ast().appendNodes(captures, closure.nodeCaptureArgsRef);

        const TypeRef  closureTypeRef = expressionTypeRef(sema, closureRef);
        SemaEscapeInfo result;
        for (const AstNodeRef captureRef : captures)
        {
            const auto& captureArg = sema.node(captureRef).cast<AstClosureArgument>();

            // An initialized capture names an expression, not necessarily a variable. Follow
            // its value or designated storage just as a normal initializer or address would.
            if (captureArg.hasFlag(AstClosureArgumentFlagsE::Address))
            {
                result = mergeEscapeInfo(sema, result, storageBorrowInfo(sema, captureArg.nodeIdentifierRef, closureTypeRef, true));
                continue;
            }

            // Loading a scalar through a reference copies the value into the closure; the
            // address used for that load does not become part of its environment.
            const TypeRef captureTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, captureArg.nodeIdentifierRef));
            if (!typeCanCarryBorrowImpl(sema, captureTypeRef))
                continue;

            SemaEscapeInfo info = expressionEscapeInfoRec(sema, captureArg.nodeIdentifierRef, budget);
            if (!info.hasBorrow())
                info = deferredCallBorrowInfo(sema, captureArg.nodeIdentifierRef);

            result = mergeEscapeInfo(sema, result, info);
        }

        if (result.hasBorrow())
            result.typeRef = closureTypeRef;

        return result;
    }

    SemaEscapeInfo expressionEscapeInfoRec(Sema& sema, AstNodeRef nodeRef, uint32_t& budget)
    {
        if (!budget || nodeRef.isInvalid())
            return {};

        budget--;

        const AstNode& rawNode = sema.node(nodeRef);
        if (rawNode.is(AstNodeId::ClosureExpr))
            return closureEscapeInfo(sema, nodeRef, rawNode.cast<AstClosureExpr>(), budget);

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return {};

        return expressionEscapeInfoAt(sema, resolvedRef, budget);
    }

    const SymbolFunction* resolvedCallFunction(Sema& sema, AstNodeRef callRef, AstNodeRef calleeRef)
    {
        if (const SymbolFunction* fn = sema.viewSymbol(callRef).singleFunction())
            return fn;
        if (calleeRef.isValid())
        {
            if (const SymbolFunction* fn = sema.viewSymbol(calleeRef).singleFunction())
                return fn;
        }

        return nullptr;
    }

    const SymbolFunction* knownInterfaceMethodTarget(Sema&                                    sema,
                                                     const SymbolFunction&                    interfaceMethod,
                                                     const SmallVector<ResolvedCallArgument>& args)
    {
        for (const ResolvedCallArgument& arg : args)
        {
            if (arg.passKind != CallArgumentPassKind::InterfaceObject || arg.argRef.isInvalid())
                continue;

            const TypeRef receiverTypeRef = expressionTypeRef(sema, arg.argRef);
            if (!receiverTypeRef.isValid())
                return nullptr;

            const TypeInfo& receiverType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), receiverTypeRef);
            if (!receiverType.isInterface())
                return nullptr;

            const SymbolInterface& interfaceSym = receiverType.payloadSymInterface();
            const SymbolFunction*  prototype    = nullptr;
            for (const SymbolFunction* candidate : interfaceSym.functions())
            {
                if (!candidate || candidate->idRef() != interfaceMethod.idRef())
                    continue;

                const auto&  candidateParams = candidate->parameters();
                const auto&  selectedParams  = interfaceMethod.parameters();
                const size_t offset          = selectedParams.size() == candidateParams.size() + 1 ? 1 : 0;
                if (selectedParams.size() != candidateParams.size() + offset ||
                    candidate->returnTypeRef() != interfaceMethod.returnTypeRef())
                    continue;

                bool sameSignature = true;
                for (size_t i = 0; i < candidateParams.size(); ++i)
                {
                    if (!candidateParams[i] || !selectedParams[i + offset] ||
                        unwrapAliasEnum(sema, candidateParams[i]->typeRef()) !=
                            unwrapAliasEnum(sema, selectedParams[i + offset]->typeRef()))
                    {
                        sameSignature = false;
                        break;
                    }
                }

                if (!sameSignature)
                    continue;
                if (prototype)
                    return nullptr;
                prototype = candidate;
            }
            if (!prototype)
                return nullptr;

            const SymbolVariable* receiver = identifierVariable(sema, sema.resolvedNodeRef(arg.argRef));
            if (!receiver)
                return nullptr;

            // A mutable binding is concrete only while its storage cannot be reassigned
            // or exposed through an alias. Writes and address-taking mark it addressable.
            if (!receiver->hasExtraFlag(SymbolVariableFlagsE::Let) &&
                (!receiver->isFrameVariable() || receiver->hasExtraFlag(SymbolVariableFlagsE::NeedsAddressableStorage)))
                return nullptr;

            const auto* declaration = receiver->declAs<AstSingleVarDecl>();
            if (!declaration || declaration->nodeInitRef.isInvalid())
                return nullptr;

            const AstNodeRef sourceRef = SemaHelpers::resolveTransparentExprSourceRef(sema, declaration->nodeInitRef);
            if (sourceRef.isInvalid())
                return nullptr;

            const SymbolVariable* sourceVar = identifierVariable(sema, sourceRef);
            if (!sourceVar)
                sourceVar = identifierVariable(sema, sema.resolvedNodeRef(sourceRef));
            TypeRef sourceTypeRef = sourceVar ? sourceVar->typeRef() : expressionTypeRef(sema, sourceRef);
            if (!sourceTypeRef.isValid())
                return nullptr;

            const TypeInfo* sourceType = &sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef);
            if (sourceType->isPointerOrReference())
                sourceType = &sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceType->payloadTypeRef());
            if (!sourceType->isStruct())
                return nullptr;

            const SymbolImpl* interfaceImpl = sourceType->payloadSymStruct().findInterfaceImplOrUsingFields(
                sema.ctx(), interfaceSym);
            return interfaceImpl ? interfaceImpl->resolveInterfaceMethodTarget(sema.ctx(), *prototype) : nullptr;
        }

        return nullptr;
    }

    bool isIndirectCallResult(Sema& sema, AstNodeRef exprRef)
    {
        if (exprRef.isInvalid())
            return false;

        AstNodeRef resolvedRef = sema.resolvedNodeRef(exprRef);
        uint32_t   unwrapGuard = 8;
        while (resolvedRef.isValid() && unwrapGuard--)
        {
            const AstNode& node     = sema.node(resolvedRef);
            AstNodeRef     innerRef = AstNodeRef::invalid();
            if (node.is(AstNodeId::ParenExpr))
                innerRef = node.cast<AstParenExpr>().nodeExprRef;
            else if (node.is(AstNodeId::InitializerExpr))
                innerRef = node.cast<AstInitializerExpr>().nodeExprRef;
            else if (node.is(AstNodeId::AsCastExpr))
                innerRef = node.cast<AstAsCastExpr>().nodeExprRef;
            else
                break;

            resolvedRef = sema.resolvedNodeRef(innerRef);
        }

        if (resolvedRef.isInvalid() || !sema.node(resolvedRef).is(AstNodeId::CallExpr))
            return false;

        const auto& call = sema.node(resolvedRef).cast<AstCallExpr>();
        return identifierVariable(sema, call.nodeExprRef) != nullptr;
    }

    // Returned-parameter summaries must not be consumed during semantic analysis:
    // job order would change diagnostics, while waiting for callees would deadlock
    // legal mutual recursion. Snapshot argument borrows at escaping call sites and
    // check them after the module's semantic jobs complete.
    SemaEscapeInfo callResultEscapeInfo(const Sema& sema, AstNodeRef callRef, const AstCallExpr& call, const uint32_t& budget)
    {
        SWC_UNUSED(call);
        SWC_UNUSED(callRef);
        SWC_UNUSED(sema);
        SWC_UNUSED(budget);

        return {};
    }

    // Whether the opaque result escapes through a return/store, or only arguments matter.
    enum class DeferredCallUse : uint8_t
    {
        Return,
        Store,
        Argument,
    };

    // The body's 'me' binding lacks Parameter: map it to the method's signature receiver.
    const SymbolVariable* signatureParameterFor(Sema& sema, const SymbolVariable& symVar)
    {
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return &symVar;

        if (symVar.idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me))
        {
            const SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn && currentFn->hasExtraFlag(SymbolFunctionFlagsE::Method) && !currentFn->parameters().empty())
                return currentFn->parameters().front();
        }

        return nullptr;
    }

    void normalizeProjectionRoot(Sema& sema, SemaEscapeProjection& projection)
    {
        if (!projection.root)
            return;

        if (const SymbolVariable* parameter = signatureParameterFor(sema, *projection.root))
            projection.root = parameter;
    }

    const SymbolVariable* firstProjectionField(const SemaEscapeProjection& projection)
    {
        for (const SemaEscapeProjectionComponent& component : projection.components)
        {
            if (component.kind == SemaEscapeProjectionKind::Field)
                return component.field;
        }

        return nullptr;
    }

    AstNodeRef syntacticMethodReceiverRef(Sema& sema, AstNodeRef callRef);

    const SymbolVariable* callerArgumentProjectionField(Sema& sema, AstNodeRef callRef, const SymbolFunction& callee, size_t paramIndex, AstNodeRef argRef)
    {
        AstNodeRef projectedRef = AstNodeRef::invalid();
        if (paramIndex == 0 && callee.isMethod())
            projectedRef = syntacticMethodReceiverRef(sema, callRef);
        if (projectedRef.isInvalid())
            projectedRef = argumentValueRef(sema, argRef);

        SemaEscapeProjection projection;
        if (!storageProjection(sema, projectedRef, projection))
            return nullptr;

        normalizeProjectionRoot(sema, projection);
        return firstProjectionField(projection);
    }

    bool projectionComponentsMatch(const SemaEscapeProjectionComponent& left, const SemaEscapeProjectionComponent& right)
    {
        if (left.kind == SemaEscapeProjectionKind::AnyIndex || right.kind == SemaEscapeProjectionKind::AnyIndex)
            return left.kind != SemaEscapeProjectionKind::Field && right.kind != SemaEscapeProjectionKind::Field;

        return left == right;
    }

    bool projectionIsPrefixOf(const SemaEscapeProjection& prefix, const SemaEscapeProjection& value)
    {
        if (!prefix.root || prefix.root != value.root || prefix.components.size() > value.components.size())
            return false;

        for (size_t i = 0; i < prefix.components.size(); ++i)
        {
            if (!projectionComponentsMatch(prefix.components[i], value.components[i]))
                return false;
        }

        return true;
    }

    bool ownedPayloadProjection(Sema& sema, const SemaEscapeInfo& info, SemaEscapeProjection& outProjection)
    {
        if (!info.viaOwnedPayload || info.sourceRef.isInvalid() || !storageProjection(sema, info.sourceRef, outProjection))
            return false;

        normalizeProjectionRoot(sema, outProjection);
        return outProjection.root != nullptr && !outProjection.components.empty();
    }

    // Replacing an owning field detaches views of its old allocation. Those views remain
    // valid until that allocation is released; growing the new payload cannot invalidate
    // them. Collection copy hooks use this boundary to retain and copy the old buffer.
    void detachReplacedOwnedPayloadViews(Sema& sema, const SemaEscapeProjection& rawProjection, TypeRef targetTypeRef)
    {
        SemaEscapeProjection replaced = rawProjection;
        normalizeProjectionRoot(sema, replaced);
        if (!replaced.root || replaced.components.empty())
            return;

        const SymbolVariable* replacedField = firstProjectionField(replaced);
        if (!replacedField)
            return;
        if (!isOwnedPayloadCarrier(sema, targetTypeRef, replacedField) && !hasOwningLifecycle(sema, targetTypeRef))
            return;

        SmallVector<const SymbolVariable*> detachedViews;

        struct DeferredDetachment
        {
            const SymbolVariable* viewVar = nullptr;
            const SymbolVariable* owner   = nullptr;
            const SymbolVariable* field   = nullptr;
        };

        SmallVector<DeferredDetachment> detachedDeferredViews;

        for (const auto& [viewVar, info] : sema.variableEscapeInfos())
        {
            if (!viewVar)
                continue;

            if (info.viaOwnedPayload)
            {
                SemaEscapeProjection source;
                if (ownedPayloadProjection(sema, info, source) && projectionIsPrefixOf(replaced, source))
                    detachedViews.push_back(viewVar);

                continue;
            }

            if (!info.isDeferredCallBorrow())
                continue;

            for (const auto& snapshot : info.deferredCalls)
            {
                if (!snapshot)
                    continue;

                for (const SemaEscapeDeferredCheck& check : snapshot->checks)
                {
                    if (check.borrowedVar != replaced.root)
                        continue;
                    if (check.borrowedPayloadField && check.borrowedPayloadField != replacedField)
                        continue;

                    detachedDeferredViews.push_back({viewVar, replaced.root, check.borrowedPayloadField ? check.borrowedPayloadField : replacedField});
                }
            }
        }

        for (const SymbolVariable* viewVar : detachedViews)
            sema.detachVariableOwnedPayload(*viewVar);

        for (const DeferredDetachment& detached : detachedDeferredViews)
            sema.detachVariableOwnedPayloadField(*detached.viewVar, *detached.owner, *detached.field);
    }

    // Maps a Parameter-kind borrow source to its index in the function's signature.
    bool findCallerParameterIndex(const SymbolFunction& fn, const SymbolVariable& sourceVar, size_t& outIndex)
    {
        const auto& params = fn.parameters();
        const auto  index  = sourceVar.parameterIndex();
        if (index < params.size() && params[index] == &sourceVar)
        {
            outIndex = index;
            return true;
        }

        for (size_t i = 0; i < params.size(); ++i)
        {
            if (params[i] == &sourceVar)
            {
                outIndex = i;
                return true;
            }
        }

        return false;
    }

    void markBorrowedParameterField(Sema& sema, SemaEscapeInfo& info, AstNodeRef memberRef)
    {
        if (!info.viaStoredField || !info.parameterIndirectOriginsMask)
            return;

        SemaEscapeProjection projection;
        if (!storageProjection(sema, memberRef, projection) || projection.components.size() != 1)
            return;

        normalizeProjectionRoot(sema, projection);
        if (!projection.root)
            return;

        if (projection.root != info.sourceVar)
        {
            const SemaEscapeInfo* rootInfo = sema.variableEscapeInfo(*projection.root);
            if (!rootInfo || rootInfo->kind != SemaEscapeKind::Parameter || rootInfo->sourceVar != info.sourceVar)
                return;
        }

        const auto& component = projection.components.front();
        if (component.kind == SemaEscapeProjectionKind::Field)
            info.borrowedParameterField = component.field;
    }

    void markWrittenParameterField(Sema& sema, const SemaEscapeProjection& rawProjection)
    {
        if (rawProjection.components.size() != 1 || rawProjection.components.front().kind != SemaEscapeProjectionKind::Field || !rawProjection.components.front().field)
            return;

        SemaEscapeProjection projection = rawProjection;
        normalizeProjectionRoot(sema, projection);
        SymbolFunction* function = sema.currentFunction();
        if (!function || !projection.root)
            return;

        const SymbolVariable* parameter = signatureParameterFor(sema, *projection.root);
        uint64_t              origins   = 0;
        if (parameter)
        {
            size_t index = 0;
            if (findCallerParameterIndex(*function, *parameter, index) && index < 64)
                origins = 1ULL << index;
        }
        else
        {
            const SemaEscapeInfo* rootInfo = sema.variableEscapeInfo(*projection.root);
            if (rootInfo && rootInfo->kind == SemaEscapeKind::Parameter)
                origins = rootInfo->parameterOriginsMask | rootInfo->parameterIndirectOriginsMask;
        }

        for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
        {
            const size_t i = std::countr_zero(remaining);
            function->markParamFieldPossiblyWritten(i, projection.components.front().field->name(sema.ctx()));
        }
    }

    bool markWrittenParameterCarrier(Sema& sema, const SymbolVariable& root, TypeRef carrierTypeRef)
    {
        SymbolFunction* function = sema.currentFunction();
        if (!function || !carrierTypeRef.isValid())
            return false;

        const TypeInfo& carrierValueType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), carrierTypeRef);
        const TypeInfo& carrierType      = carrierValueType.isPointerOrReference() ? sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), carrierValueType.payloadTypeRef()) : carrierValueType;
        if (!carrierType.isStruct())
            return false;

        uint64_t origins = 0;
        if (const SymbolVariable* parameter = signatureParameterFor(sema, root))
        {
            const TypeInfo& parameterType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), parameter->typeRef());
            if (!parameterType.isPointerOrReference())
                return false;
            size_t index = 0;
            if (findCallerParameterIndex(*function, *parameter, index) && index < 64)
                origins = 1ULL << index;
        }
        else if (const SemaEscapeInfo* rootInfo = sema.variableEscapeInfo(root); rootInfo && rootInfo->kind == SemaEscapeKind::Parameter)
            origins = rootInfo->parameterOriginsMask | rootInfo->parameterIndirectOriginsMask;

        // Some aggregate projections (notably `ptr[] = value`) resolve to a
        // temporary storage root that has lost its parameter provenance. Keep
        // the summary conservative by attributing the whole-carrier write to
        // every compatible reference parameter in that case.
        if (!origins)
        {
            for (size_t index = 0; index < function->parameters().size() && index < 64; ++index)
            {
                const SymbolVariable* parameter = function->parameters()[index];
                if (!parameter || !parameter->typeRef().isValid())
                    continue;
                const TypeInfo& parameterType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), parameter->typeRef());
                if (!parameterType.isPointerOrReference())
                    continue;
                const TypeInfo& payloadType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), parameterType.payloadTypeRef());
                if (payloadType.isStruct() && &payloadType.payloadSymStruct() == &carrierType.payloadSymStruct())
                    origins |= 1ULL << index;
            }
        }

        bool markedAnyField = false;
        for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
        {
            const size_t index = std::countr_zero(remaining);
            if (index >= function->parameters().size() || !function->parameters()[index])
                continue;
            const TypeInfo& parameterType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), function->parameters()[index]->typeRef());
            if (!parameterType.isPointerOrReference())
                continue;
            const TypeInfo& payloadType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), parameterType.payloadTypeRef());
            if (!payloadType.isStruct() || &payloadType.payloadSymStruct() != &carrierType.payloadSymStruct())
                continue;
            if (!carrierType.payloadSymStruct().isSemaCompleted())
            {
                // Rebinding a pointer does not require its pointee's layout. Preserve
                // this conservative write summary without reading unpublished fields.
                sema.ctx().compiler().addEscapeFieldSummaryForwarding({.caller = function, .callerParamIndex = static_cast<uint32_t>(index), .payloadStruct = &carrierType.payloadSymStruct()});
                markedAnyField = true;
                continue;
            }
            for (const SymbolVariable* field : carrierType.payloadSymStruct().fields())
                if (field)
                {
                    function->markParamFieldPossiblyWritten(index, field->name(sema.ctx()));
                    markedAnyField = true;
                }
        }
        return markedAnyField;
    }

    uint64_t parameterOriginsMask(const SymbolFunction& fn, const SemaEscapeInfo& info)
    {
        if (info.parameterOriginsMask || info.parameterIndirectOriginsMask)
            return info.parameterOriginsMask | info.parameterIndirectOriginsMask;

        if (!info.sourceVar)
            return 0;

        size_t paramIndex = 0;
        if (!findCallerParameterIndex(fn, *info.sourceVar, paramIndex) || paramIndex >= 64)
            return 0;

        return 1ULL << paramIndex;
    }

    uint64_t directParameterOriginsMask(const SymbolFunction& fn, const SemaEscapeInfo& info)
    {
        if (info.parameterOriginsMask || info.parameterIndirectOriginsMask)
            return info.parameterOriginsMask;

        return parameterOriginsMask(fn, info);
    }

    uint64_t returnBorrowMask(const SymbolFunction& fn, bool indirect)
    {
        return indirect ? fn.returnsIndirectParamsMask() : fn.returnBorrowsParamsMask();
    }

    uint64_t storedBorrowMask(const SymbolFunction& fn, bool indirect)
    {
        return indirect ? fn.storesIndirectParamsMask() : fn.storesParamsMask();
    }

    uint64_t storedBorrowPairs(const SymbolFunction& fn, bool indirect)
    {
        return indirect ? fn.storesIndirectIntoParamPairs() : fn.storesIntoParamPairs();
    }

    void addReturnBorrowOrigins(Sema& sema, SymbolFunction& fn, const SemaEscapeInfo& info)
    {
        SemaEscapeProjection  payloadProjection;
        const SymbolVariable* payloadField = ownedPayloadProjection(sema, info, payloadProjection) ? firstProjectionField(payloadProjection) : nullptr;

        const uint64_t origins = parameterOriginsMask(fn, info);

        for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
        {
            const size_t i = std::countr_zero(remainingOrigins);
            if (info.parameterIndirectOriginsMask & (1ULL << i))
                fn.addReturnBorrowsParam(i, true);
            if (!(directParameterOriginsMask(fn, info) & (1ULL << i)))
                continue;

            fn.addReturnBorrowsParam(i);
            if (!info.viaStoredField)
                fn.addReturnsStorageParam(i);

            // Reallocation invalidates views of the owned payload, but not independent
            // objects that merely hold back-references to the parameter. Preserve that distinction.
            if (info.viaOwnedPayload)
            {
                if (payloadField)
                    fn.addReturnsPayloadParamField(i, *payloadField);
                else
                    fn.addReturnsPayloadParam(i);
            }
        }
    }

    void addReturnFieldOrigins(Sema& sema, SymbolFunction& fn, AstNodeRef exprRef, TypeRef returnTypeRef)
    {
        if (sema.projectionEscapeInfos().empty())
            return;
        const TypeInfo& returnType     = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), returnTypeRef);
        const TypeRef   carrierTypeRef = returnType.isPointerOrReference() ? returnType.payloadTypeRef() : returnTypeRef;
        if (!structuralBorrowCarrierType(sema, carrierTypeRef))
            return;

        SemaEscapeProjection returned;
        if (!storageProjection(sema, exprRef, returned) || !returned.root || !returned.components.empty())
            return;

        for (const auto& [projection, fieldInfo] : sema.projectionEscapeInfos())
        {
            if (projection.root != returned.root || projection.components.size() != 1 ||
                projection.components[0].kind != SemaEscapeProjectionKind::Field ||
                !projection.components[0].field || fieldInfo.kind != SemaEscapeKind::Parameter)
                continue;

            const uint64_t origins = directParameterOriginsMask(fn, fieldInfo);
            for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
            {
                const size_t i = std::countr_zero(remaining);
                fn.addReturnFieldBorrowParam(i, projection.components[0].field->name(sema.ctx()));
            }
        }
    }

    void addStoredBorrowOrigins(SymbolFunction& fn, const SemaEscapeInfo& info)
    {
        const uint64_t origins = parameterOriginsMask(fn, info);

        for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
        {
            const size_t i = std::countr_zero(remainingOrigins);
            if (directParameterOriginsMask(fn, info) & (1ULL << i))
                fn.addStoresParam(i);
            if (info.parameterIndirectOriginsMask & (1ULL << i))
                fn.addStoresParam(i, true);
        }
    }

    // A value that stands for the parameter's storage frees the parameter. One read out
    // of the box the parameter designates frees only what that box holds.
    void addFreedBorrowOrigins(SymbolFunction& fn, const SemaEscapeInfo& info)
    {
        const bool     indirect = info.viaParameterPointee;
        const uint64_t origins  = indirect ? info.parameterIndirectOriginsMask : directParameterOriginsMask(fn, info);
        if (!indirect && info.viaStoredField)
            return;

        for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
        {
            const size_t i = std::countr_zero(remainingOrigins);
            fn.addFreesParam(i, indirect);
        }
    }

    // Fills the diagnostic payload of a check template from the borrowed argument's
    // info (identity of the borrowed source; site and wording are stamped at commit).
    void fillDeferredCheckDiag(Sema& sema, SemaEscapeDeferredCheck& check, const SemaEscapeInfo& info)
    {
        check.typeRef        = info.typeRef;
        check.viaStoredField = info.viaStoredField;

        if (info.isLocalBorrow())
        {
            check.diagId      = DiagnosticId::sanity_err_borrow_escape;
            check.symName     = info.sourceVar->name(sema.ctx());
            check.noteId      = DiagnosticId::sema_note_borrow_source_declared_here;
            check.noteSymName = check.symName;
            check.noteRange   = info.sourceVar->codeRange(sema.ctx());
            check.ownerSource = hasOwningLifecycle(sema, info.sourceVar->typeRef());
            check.borrowedVar = info.sourceVar;
            return;
        }

        check.diagId = info.isTemporaryBorrow() ? DiagnosticId::sanity_err_borrow_temporary : DiagnosticId::sanity_err_borrow_materialized;
        if (info.sourceRef.isValid())
        {
            check.noteId    = DiagnosticId::sema_note_borrow_temporary_here;
            check.noteRange = sema.node(info.sourceRef).codeRange(sema.ctx());
        }

        check.sourceRef          = info.sourceRef;
        check.sourceExpansionRef = info.sourceExpansionRef;
        check.sourceScopeDepth   = info.sourceScopeDepth;
    }

    // 'outsideInline' is set by a caller that has just found no inline context, so the visit
    // path is not searched for one a second time.
    bool localStorageOutlivesBorrow(Sema& sema, const SymbolVariable& destination, const SymbolVariable& source, bool outsideInline = false)
    {
        const uint32_t sourceDepth      = sema.variableScopeDepth(source);
        const uint32_t destinationDepth = sema.variableScopeDepth(destination);

        // A destructor can observe its fields after a later declaration was destroyed.
        // Trivial carriers have no such reader at block exit. Inline expansions have
        // their own local ordering, which does not compare with the enclosing function.
        if (sourceDepth == destinationDepth && ((!outsideInline && SemaHelpers::effectiveInlinePayload(sema)) || !TypeGen::lifecycleFlagsOfTypeRef(sema.ctx(), destination.typeRef()).hasDrop))
            return false;

        return sema.localStorageOutlives(destination, source);
    }

    // Report stores only when the destination remains readable after the borrowed source
    // dies. Globals and caller storage outlive frame values; shallower locals outlive
    // nested scopes. Within a scope, destructors observe reverse declaration order.
    // Parameter-to-parameter stores propagate to callers, where lifetimes are known.
    bool intoArgumentOutlivesStored(Sema& sema, const SemaEscapeInfo& intoInfo, const SemaEscapeInfo& storedInfo)
    {
        if (intoInfo.kind == SemaEscapeKind::Static)
            return true;

        if (intoInfo.kind == SemaEscapeKind::Parameter)
            return storedInfo.isLocalBorrow() || storedInfo.isTemporaryBorrow() || storedInfo.isMaterializedBorrow();

        if (!intoInfo.isLocalBorrow())
            return false;

        // Feeding a container from its own storage is not an escape.
        if (storedInfo.sourceVar == intoInfo.sourceVar)
            return false;

        const uint32_t intoDepth = sema.variableScopeDepth(*intoInfo.sourceVar);
        if (!intoDepth)
            return false;

        // A temporary dies with the statement that built it; the named container is
        // still there on the next one.
        if (storedInfo.isTemporaryBorrow())
            return !isTemporaryAliveFor(sema, storedInfo, *intoInfo.sourceVar);

        // Inline expansions open their own scopes: their depths do not compare with the
        // enclosing function's.
        if (SemaHelpers::effectiveInlinePayload(sema))
            return false;

        if (storedInfo.isLocalBorrow())
            return localStorageOutlivesBorrow(sema, *intoInfo.sourceVar, *storedInfo.sourceVar, true);

        const uint32_t storedDepth = storedInfo.isMaterializedBorrow() ? storedInfo.sourceScopeDepth : (storedInfo.sourceVar ? sema.variableScopeDepth(*storedInfo.sourceVar) : 0);
        return storedDepth && storedDepth > intoDepth;
    }

    void appendGuardedCallBorrows(SemaEscapeDeferredCallSnapshot& outCapture, const SemaEscapeDeferredCallSnapshot& snapshot, const SymbolFunction& callee, uint32_t paramIndex, bool indirect = false)
    {
        for (const SemaEscapeDeferredCheck& inner : snapshot.checks)
        {
            SemaEscapeDeferredCheck check = inner;
            check.guards.push_back({inner.callee, inner.paramIndex, false, inner.indirect});
            check.callee     = &callee;
            check.paramIndex = paramIndex;
            check.indirect   = indirect;

            outCapture.checks.push_back(std::move(check));
        }

        for (const SemaEscapeSummaryEdge& inner : snapshot.edges)
        {
            SemaEscapeSummaryEdge edge = inner;
            edge.returnGuards.push_back({inner.callee, inner.calleeParamIndex, false, inner.calleeIndirect});
            edge.callee           = &callee;
            edge.calleeParamIndex = paramIndex;
            edge.calleeIndirect   = indirect;

            outCapture.edges.push_back(std::move(edge));
        }
    }

    bool summaryGuardsMatch(const SemaEscapeSummaryEdge& edge, bool requireStorage)
    {
        for (const SemaEscapeDeferredGuard& guard : edge.returnGuards)
        {
            const uint64_t mask = requireStorage ? (guard.indirect ? 0 : guard.callee->returnsStorageParamsMask()) : returnBorrowMask(*guard.callee, guard.indirect);
            if (!(mask & (1ULL << guard.paramIndex)))
                return false;
        }

        return true;
    }

    const SemaEscapeDeferredGuard* summaryPayloadGuard(const SemaEscapeSummaryEdge& edge)
    {
        for (const SemaEscapeDeferredGuard& guard : edge.returnGuards)
        {
            if (!guard.indirect && (guard.callee->returnsPayloadParamsMask() & (1ULL << guard.paramIndex)))
                return &guard;
        }

        return nullptr;
    }

    // The operand whose view an expression hands over as it is, or in part: 'try f().view()'
    // and 'f().view()[1 to]'.
    AstNodeRef forwardedViewOperand(Sema& sema, AstNodeRef exprRef)
    {
        const AstNode& node = sema.node(exprRef);
        if (const auto* management = node.safeCast<AstErrorManagementExpr>())
            return management->nodeFallbackRef.isInvalid() ? management->nodeExprRef : AstNodeRef::invalid();

        AstNodeRef indexedRef = AstNodeRef::invalid();
        if (const auto* index = node.safeCast<AstIndexExpr>())
            indexedRef = index->nodeExprRef;
        else if (const auto* list = node.safeCast<AstIndexListExpr>())
            indexedRef = list->nodeExprRef;
        if (indexedRef.isInvalid())
            return AstNodeRef::invalid();

        const TypeRef resultTypeRef = expressionTypeRef(sema, exprRef);
        return isDirectBorrowCarrier(sema, resultTypeRef) && !indexReadsElementByValue(sema, resultTypeRef, indexedRef) ? indexedRef : AstNodeRef::invalid();
    }

    // Snapshot arguments while their flow state is valid; read final callee summaries
    // after semantic jobs complete. Capture checks for escaping borrows and summary
    // edges for caller parameters. The once-per-call Argument hook also collects
    // stores-into-parameter pairs when collectPairs is set.
    bool captureOpaqueCallBorrows(Sema& sema, AstNodeRef exprRef, bool collectPairs, SemaEscapeDeferredCallSnapshot& outCapture, uint32_t& budget)
    {
        if (exprRef.isInvalid() || !budget)
            return false;

        --budget;

        AstNodeRef resolvedRef = sema.resolvedNodeRef(exprRef);
        uint32_t   unwrapGuard = 8;
        while (resolvedRef.isValid() && unwrapGuard--)
        {
            const AstNode& node = sema.node(resolvedRef);
            if (node.is(AstNodeId::ParenExpr))
                resolvedRef = sema.resolvedNodeRef(node.cast<AstParenExpr>().nodeExprRef);
            else if (node.is(AstNodeId::InitializerExpr))
                resolvedRef = sema.resolvedNodeRef(node.cast<AstInitializerExpr>().nodeExprRef);
            else if (node.is(AstNodeId::NamedArgument))
                resolvedRef = sema.resolvedNodeRef(node.cast<AstNamedArgument>().nodeArgRef);
            else if (node.is(AstNodeId::CastExpr))
            {
                // A cast (e.g. the implicit widening to a nullable destination) preserves
                // borrow provenance: look through it to reach the call.
                const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;
                if (castOperandSelfSubstituted(sema, resolvedRef, operandRef))
                    resolvedRef = operandRef;
                else
                    resolvedRef = sema.resolvedNodeRef(operandRef);
            }
            else if (node.is(AstNodeId::AsCastExpr))
                resolvedRef = sema.resolvedNodeRef(node.cast<AstAsCastExpr>().nodeExprRef);
            else if (node.is(AstNodeId::ErrorManagementExpr) && Token::isPresenceAssertion(sema.token(node.codeRef()).id))
                resolvedRef = sema.resolvedNodeRef(node.cast<AstErrorManagementExpr>().nodeExprRef);
            else if (const AstNodeRef viewedRef = forwardedViewOperand(sema, resolvedRef); viewedRef.isValid())
            {
                // The view leaves the statement that drops the result it reads. Other borrows
                // stay out: a receiver is judged as a whole here, and correct code changes one
                // of its fields while a view of another is in use.
                SemaEscapeDeferredCallSnapshot result;
                if (!captureOpaqueCallBorrows(sema, viewedRef, false, result, budget))
                    return false;

                for (SemaEscapeDeferredCheck& check : result.checks)
                {
                    if (check.diagId == DiagnosticId::sanity_err_borrow_temporary)
                        outCapture.checks.push_back(std::move(check));
                }

                return !outCapture.checks.empty();
            }
            else
                break;
        }

        if (resolvedRef.isInvalid() || !sema.node(resolvedRef).is(AstNodeId::CallExpr))
            return false;

        const auto&           call = sema.node(resolvedRef).cast<AstCallExpr>();
        const SymbolFunction* fn   = resolvedCallFunction(sema, resolvedRef, call.nodeExprRef);
        if (!fn)
            return false;

        const SymbolFunction*             summaryFn          = fn;
        size_t                            summaryParamOffset = 0;
        SmallVector<ResolvedCallArgument> args;
        sema.appendResolvedCallArguments(resolvedRef, args);
        if (const SymbolFunction* target = knownInterfaceMethodTarget(sema, *fn, args))
        {
            if (target->parameters().size() != fn->parameters().size() + 1)
                return false;

            summaryFn          = target;
            summaryParamOffset = 1;
        }

        // Expanded calls no longer resolve to CallExpr. Do not use Inline attributes
        // to decide this: expansion depends on build settings, and imported inline
        // bodies are unavailable even though their generated foreign APIs keep the attribute.
        // Macro/mixin parameters represent source code rather than values, so they
        // have no call summary to match here.
        if (fn->attributes().hasMacroOrMixin())
            return false;

        const auto& params = fn->parameters();
        if (params.empty() && summaryFn == fn)
            return false;
        const auto& summaryParams = summaryFn->parameters();

        // Allocator free/realloc invalidate the pointer in the request's address field.
        const bool calleeIsAllocFree = summaryFn->isAllocatorRelease(sema.ctx());

        struct ArgumentBorrow
        {
            uint32_t       parameter;
            SemaEscapeInfo info;
            bool           indirect;
        };

        struct ParameterMapping
        {
            uint32_t caller;
            uint32_t callee;
            bool     callerIndirect;
            bool     calleeIndirect;
        };

        SmallVector<ArgumentBorrow>   argBorrows;
        SmallVector<ParameterMapping> parameterMappings;

        size_t paramIndex = 0;
        for (const ResolvedCallArgument& arg : args)
        {
            size_t                thisParam = 0;
            const SymbolVariable* param     = nullptr;
            if (arg.passKind == CallArgumentPassKind::InterfaceObject)
            {
                // A known concrete target has a receiver parameter that the interface
                // prototype omits. Include it so retaining the receiver is checked too.
                if (summaryFn == fn || summaryParams.empty())
                    continue;
                param = summaryParams.front();
            }
            else
            {
                if (paramIndex >= params.size())
                    break;

                thisParam = paramIndex++;
                param     = params[thisParam];
            }

            if (arg.argRef.isInvalid() || !param)
                continue;

            const size_t summaryParam = arg.passKind == CallArgumentPassKind::InterfaceObject ? 0 : thisParam + summaryParamOffset;
            if (summaryParam >= summaryParams.size() || summaryParam >= 64 || !summaryParams[summaryParam])
                continue;
            const SymbolVariable* summaryParamSym = summaryParams[summaryParam];

            // A variadic tail bundles its values into a temporary slice: the pairing
            // with a single summary bit stops there.
            const TypeRef paramTypeRef = unwrapAliasEnum(sema, summaryParamSym->typeRef());
            if (paramTypeRef.isValid() && sema.typeMgr().get(paramTypeRef).isAnyVariadic())
                break;

            // Owner fields are excluded from structural borrow scans to avoid confusing
            // ownership with borrowing. A by-value owner can still lend its payload,
            // so include it when propagating accessor results.
            const bool paramIsByValueOwner = paramTypeRef.isValid() &&
                                             SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), paramTypeRef)) &&
                                             hasOwningLifecycle(sema, paramTypeRef);
            if (paramTypeRef.isValid() && !typeCanCarryBorrowImpl(sema, paramTypeRef) && !paramIsByValueOwner)
                continue;

            uint32_t             argumentBudget = K_EXPR_BUDGET;
            const SemaEscapeInfo directInfo     = borrowInfoFromCallArgument(sema, arg, summaryParamSym->typeRef(), argumentBudget);
            SemaEscapeInfo       indirectInfo;
            if (paramTypeRef.isValid())
            {
                const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
                const TypeInfo* carrier   = paramType.isPointerOrReference() ? structuralBorrowCarrierType(sema, paramType.payloadTypeRef(), true) : nullptr;
                if (carrier)
                    indirectInfo = aggregatePointeeBorrowInfo(sema, arg.argRef, paramType.payloadTypeRef(), budget, carrier);
                else if (directInfo.kind == SemaEscapeKind::Parameter && !directInfo.viaStoredField &&
                         !directInfo.viaOwnedPayload && !directInfo.parameterIndirectOriginsMask &&
                         paramType.isPointerOrReference() &&
                         sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), paramType.payloadTypeRef()).isAnyPointer() &&
                         identifierVariable(sema, sema.resolvedNodeRef(arg.argRef)) == directInfo.sourceVar)
                {
                    // Passing the box parameter itself also forwards the identity of its
                    // pointer contents. Do not infer this route from an enclosing carrier.
                    indirectInfo                              = directInfo;
                    indirectInfo.typeRef                      = paramType.payloadTypeRef();
                    indirectInfo.parameterIndirectOriginsMask = directInfo.parameterOriginsMask;
                    indirectInfo.parameterOriginsMask         = 0;
                    indirectInfo.viaParameterPointee          = true;
                    indirectInfo.markStoredFieldBorrow();
                }
            }

            for (const bool indirect : {false, true})
            {
                const SemaEscapeInfo& info = indirect ? indirectInfo : directInfo;
                if (indirect && !info.hasBorrow())
                    continue;
                if (!info.hasBorrow())
                {
                    // Nested calls have no local binding for deferred provenance. Snapshot
                    // them within this budget, then let guards consult final return summaries.
                    SemaEscapeDeferredCallSnapshot nested;
                    if (captureOpaqueCallBorrows(sema, arg.argRef, false, nested, budget))
                        appendGuardedCallBorrows(outCapture, nested, *summaryFn, static_cast<uint32_t>(summaryParam), indirect);
                }

                if (collectPairs && info.hasBorrow())
                    argBorrows.push_back({static_cast<uint32_t>(summaryParam), info, indirect});

                // Allocator release follows the request's address borrow. Caller parameters
                // seed the frees summary; releasing a non-owning frame borrow is a fault.
                // An owner's payload is heap storage: releasing it invalidates payload views,
                // without marking the caller's owner object itself as freed.
                if (calleeIsAllocFree && collectPairs && !indirect)
                {
                    // Only the address field identifies the released block. Merging all fields
                    // would also mark unrelated borrows, such as the diagnostic hint string, freed.
                    const AstNodeRef      reqValueRef = argumentValueRef(sema, arg.argRef);
                    bool                  reqWhole    = false;
                    const SymbolVariable* reqVar      = reqValueRef.isValid() ? storageRootVariable(sema, reqValueRef, false, reqWhole) : nullptr;
                    const SemaEscapeInfo  carried     = reqVar ? sema.variableFieldEscapeInfo(*reqVar, "address") : SemaEscapeInfo{};

                    if (carried.viaOwnedPayload || carried.detachedOwnedPayload)
                    {
                        // Releasing an owner's payload invalidates its views, not the owner
                        // pointer. Record this separately from ordinary field reads and writes.
                        if (carried.kind == SemaEscapeKind::Parameter)
                        {
                            if (SymbolFunction* callerFn = sema.currentFunction())
                            {
                                SemaEscapeProjection  carriedProjection;
                                const SymbolVariable* reallocatedField = ownedPayloadProjection(sema, carried, carriedProjection) ? firstProjectionField(carriedProjection) : nullptr;
                                const uint64_t        origins          = parameterOriginsMask(*callerFn, carried);

                                for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
                                {
                                    const size_t i = std::countr_zero(remainingOrigins);
                                    if (reallocatedField)
                                        callerFn->addReallocatesParamField(i, *reallocatedField);
                                    else
                                        callerFn->addReallocatesParam(i);

                                    // An owning pointer names one allocation, where a buffer
                                    // is regrown in place: its release is also the fate of the
                                    // field, which a second release or a later read must see.
                                    if (reallocatedField && reallocatedField->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                                        callerFn->addFreedParamField(i, reallocatedField->name(sema.ctx()));
                                }
                            }
                        }
                    }
                    else if (carried.kind == SemaEscapeKind::Parameter)
                    {
                        SymbolFunction* callerFn = sema.currentFunction();
                        if (callerFn)
                        {
                            if (carried.borrowedParameterField && carried.parameterIndirectOriginsMask)
                            {
                                for (uint64_t remaining = carried.parameterIndirectOriginsMask; remaining; remaining &= remaining - 1)
                                {
                                    const size_t i = std::countr_zero(remaining);
                                    callerFn->addFreedParamField(i, carried.borrowedParameterField->name(sema.ctx()));
                                }
                            }
                            else
                                addFreedBorrowOrigins(*callerFn, carried);
                        }
                    }
                    else if (carried.isLocalBorrow() && !carried.viaStoredField && !hasOwningLifecycle(sema, carried.sourceVar->typeRef()))
                    {
                        SemaEscapeDeferredCheck check;
                        check.callee      = summaryFn;
                        check.paramIndex  = static_cast<uint32_t>(summaryParam);
                        check.judgeAlways = true;
                        fillDeferredCheckDiag(sema, check, carried);
                        check.diagId    = DiagnosticId::sanity_err_free_borrowed;
                        check.siteRange = sema.node(arg.argRef).codeRangeWithChildren(sema.ctx(), sema.ast());

                        outCapture.checks.push_back(std::move(check));
                    }
                }

                // Forwarded caller parameters chain summaries. Record edges for the fixpoint;
                // the callee's masks are not final yet, and commit chooses the edge kind.
                if (info.kind == SemaEscapeKind::Parameter)
                {
                    SymbolFunction* callerFn = sema.currentFunction();
                    if (!callerFn)
                        continue;

                    const SymbolVariable* callerField = arg.passKind == CallArgumentPassKind::InterfaceObject
                                                            ? nullptr
                                                            : callerArgumentProjectionField(sema, resolvedRef, *fn, thisParam, arg.argRef);
                    if (info.sourceVar)
                    {
                        SemaEscapeDeferredCheck route;
                        route.callee               = summaryFn;
                        route.paramIndex           = static_cast<uint32_t>(summaryParam);
                        route.indirect             = indirect;
                        route.borrowedVar          = info.sourceVar;
                        route.borrowedPayloadField = callerField;
                        route.routeOnly            = true;

                        outCapture.checks.push_back(std::move(route));
                    }

                    const uint64_t origins = parameterOriginsMask(*callerFn, info);

                    for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
                    {
                        const size_t callerParamIndex = std::countr_zero(remainingOrigins);
                        for (const bool callerIndirect : {false, true})
                        {
                            const uint64_t routeOrigins = callerIndirect ? info.parameterIndirectOriginsMask : directParameterOriginsMask(*callerFn, info);
                            if (!(routeOrigins & (1ULL << callerParamIndex)))
                                continue;

                            SemaEscapeSummaryEdge edge;
                            edge.caller                = callerFn;
                            edge.callee                = summaryFn;
                            edge.callerParamIndex      = static_cast<uint32_t>(callerParamIndex);
                            edge.calleeParamIndex      = static_cast<uint32_t>(summaryParam);
                            edge.callerIndirect        = callerIndirect;
                            edge.calleeIndirect        = indirect;
                            edge.viaOwnedPayload       = info.viaOwnedPayload || info.detachedOwnedPayload;
                            edge.viaStoredField        = info.viaStoredField;
                            edge.viaParameterPointee   = callerIndirect && info.viaParameterPointee;
                            edge.callerProjectionField = callerField;

                            outCapture.edges.push_back(edge);
                            parameterMappings.push_back({static_cast<uint32_t>(callerParamIndex), static_cast<uint32_t>(summaryParam), callerIndirect, indirect});
                        }
                    }

                    continue;
                }

                // Compose forwarded opaque calls, such as 'p = f(&v); g(p)'. Each wrapper
                // adds a return guard: the borrow escapes only if f returns it and g keeps
                // or returns it. Chained guards avoid a fixed wrapper-depth limit.
                if (info.isDeferredCallBorrow())
                {
                    for (const auto& snapshot : info.deferredCalls)
                    {
                        if (!snapshot)
                            continue;

                        appendGuardedCallBorrows(outCapture, *snapshot, *summaryFn, static_cast<uint32_t>(summaryParam), indirect);
                    }

                    continue;
                }

                // Global arguments outlive every frame, but their payloads can be invalidated.
                // Retain the result's route to its global owner for invalidation checks;
                // commitDeferredCallBorrows skips escape diagnostics for these records.
                // A global is no parameter of the caller, so it contributes no summary edge.
                if (info.kind == SemaEscapeKind::Static && info.sourceVar)
                {
                    SemaEscapeDeferredCheck check;
                    check.callee       = summaryFn;
                    check.paramIndex   = static_cast<uint32_t>(summaryParam);
                    check.indirect     = indirect;
                    check.borrowedVar  = info.sourceVar;
                    check.staticSource = true;

                    outCapture.checks.push_back(std::move(check));
                    continue;
                }

                if (!info.isLocalBorrow() && !info.isTemporaryBorrow() && !info.isMaterializedBorrow())
                    continue;

                // Site, wording and judged summary are stamped when the borrow provably
                // escapes (commitDeferredCallBorrows).
                SemaEscapeDeferredCheck check;
                check.callee     = summaryFn;
                check.paramIndex = static_cast<uint32_t>(summaryParam);
                check.indirect   = indirect;
                if (arg.passKind != CallArgumentPassKind::InterfaceObject)
                    check.argumentField = callerArgumentProjectionField(sema, resolvedRef, *fn, thisParam, arg.argRef);

                fillDeferredCheckDiag(sema, check, info);

                outCapture.checks.push_back(std::move(check));
            }
        }

        // A cross-argument store escapes only if the destination container outlives
        // the stored borrow, as in 'container.add(&local)'.
        if (collectPairs)
        {
            for (const auto& [callerInto, calleeInto, callerIntoIndirect, calleeIntoIndirect] : parameterMappings)
            {
                if (callerIntoIndirect || calleeIntoIndirect)
                    continue;

                for (const auto& [callerStored, calleeStored, callerStoredIndirect, calleeStoredIndirect] : parameterMappings)
                {
                    if (callerInto == callerStored || calleeInto == calleeStored)
                        continue;

                    SemaEscapeSummaryEdge edge;
                    edge.caller               = sema.currentFunction();
                    edge.callee               = summaryFn;
                    edge.callerParamIndex     = callerStored;
                    edge.calleeParamIndex     = calleeStored;
                    edge.callerIntoParamIndex = callerInto;
                    edge.calleeIntoParamIndex = calleeInto;
                    edge.callerIndirect       = callerStoredIndirect;
                    edge.calleeIndirect       = calleeStoredIndirect;
                    edge.kind                 = SemaEscapeSummaryEdgeKind::PairToPair;

                    outCapture.edges.push_back(edge);
                }
            }

            for (const auto& [intoParam, intoInfo, intoIndirect] : argBorrows)
            {
                if (intoParam >= 8 || intoIndirect)
                    continue;

                for (const auto& [storedParam, storedInfo, storedIndirect] : argBorrows)
                {
                    if (storedParam == intoParam || storedParam >= 8)
                        continue;

                    if (storedInfo.isDeferredCallBorrow())
                    {
                        for (const auto& snapshot : storedInfo.deferredCalls)
                        {
                            if (!snapshot)
                                continue;

                            SemaEscapeDeferredCallSnapshot forwarded;
                            appendGuardedCallBorrows(forwarded, *snapshot, *summaryFn, storedParam, storedIndirect);
                            for (SemaEscapeDeferredCheck& check : forwarded.checks)
                            {
                                if (check.staticSource || check.routeOnly)
                                    continue;

                                SemaEscapeInfo source;
                                source.sourceVar = check.borrowedVar;
                                source.kind      = source.sourceVar
                                                       ? SemaEscapeKind::Local
                                                   : check.diagId == DiagnosticId::sanity_err_borrow_temporary
                                                       ? SemaEscapeKind::Temporary
                                                       : SemaEscapeKind::Materialized;
                                if (!intoArgumentOutlivesStored(sema, intoInfo, source))
                                    continue;

                                check.judgePairs     = true;
                                check.intoParamIndex = intoParam;
                                outCapture.checks.push_back(std::move(check));
                            }

                            for (const auto& mapping : parameterMappings)
                            {
                                if (mapping.callee != intoParam || mapping.callerIndirect || mapping.calleeIndirect)
                                    continue;

                                for (const SemaEscapeSummaryEdge& forwardedEdge : forwarded.edges)
                                {
                                    if (forwardedEdge.callerParamIndex == mapping.caller)
                                        continue;

                                    SemaEscapeSummaryEdge edge = forwardedEdge;
                                    edge.kind                  = SemaEscapeSummaryEdgeKind::PairToPair;
                                    edge.callerIntoParamIndex  = mapping.caller;
                                    edge.calleeIntoParamIndex  = intoParam;
                                    outCapture.edges.push_back(std::move(edge));
                                }
                            }
                        }

                        continue;
                    }

                    if (!storedInfo.isLocalBorrow() && !storedInfo.isTemporaryBorrow() && !storedInfo.isMaterializedBorrow())
                        continue;
                    if (!intoArgumentOutlivesStored(sema, intoInfo, storedInfo))
                        continue;

                    SemaEscapeDeferredCheck check;
                    check.callee         = fn;
                    check.paramIndex     = storedParam;
                    check.judgePairs     = true;
                    check.intoParamIndex = intoParam;
                    check.indirect       = storedIndirect;
                    fillDeferredCheckDiag(sema, check, storedInfo);

                    outCapture.checks.push_back(std::move(check));
                }
            }
        }

        return !outCapture.checks.empty() || !outCapture.edges.empty();
    }

    // Attach the escape site for final checking. judgeStores selects the callee summary;
    // edgeKind selects propagation of caller parameters. No edge kind means the destination
    // does not provably outlive this frame, so those edges are dropped.
    void commitDeferredCallBorrows(Sema& sema, const SemaEscapeDeferredCallSnapshot& capture, AstNodeRef atNodeRef, std::string_view what, bool judgeStores, std::optional<SemaEscapeSummaryEdgeKind> edgeKind)
    {
        if (atNodeRef.isInvalid())
            return;

        const FileRef         fileRef   = sema.srcView(sema.node(atNodeRef).srcViewRef()).fileRef();
        const SourceCodeRange siteRange = sema.node(atNodeRef).codeRangeWithChildren(sema.ctx(), sema.ast());

        for (const SemaEscapeDeferredCheck& checkTemplate : capture.checks)
        {
            // A route back to a global is not an escape route: it is only ever read by
            // the invalidation check, straight off the snapshot.
            if (checkTemplate.staticSource || checkTemplate.routeOnly)
                continue;

            SemaEscapeDeferredCheck check = checkTemplate;
            check.judgeStores             = judgeStores;
            check.what                    = what;
            check.fileRef                 = fileRef;
            if (!check.siteRange.srcView)
                check.siteRange = siteRange;

            sema.ctx().compiler().addDeferredEscapeCheck(std::move(check));
        }

        if (!edgeKind.has_value())
            return;

        for (const SemaEscapeSummaryEdge& protoEdge : capture.edges)
        {
            SemaEscapeSummaryEdge edge = protoEdge;
            if (edge.kind != SemaEscapeSummaryEdgeKind::PairToPair)
                edge.kind = edgeKind.value();

            sema.ctx().compiler().addEscapeSummaryEdge(edge);
        }
    }

    void recordDeferredCallBorrow(Sema& sema, AstNodeRef exprRef, AstNodeRef atNodeRef, std::string_view what, DeferredCallUse use, bool durableDest)
    {
        SemaEscapeDeferredCallSnapshot capture;
        uint32_t                       budget = K_EXPR_BUDGET;
        if (!captureOpaqueCallBorrows(sema, exprRef, use == DeferredCallUse::Argument, capture, budget))
            return;

        switch (use)
        {
            case DeferredCallUse::Return:
                commitDeferredCallBorrows(sema, capture, atNodeRef, what, false, SemaEscapeSummaryEdgeKind::ReturnToReturn);
                break;

            case DeferredCallUse::Store:
            {
                std::optional<SemaEscapeSummaryEdgeKind> edgeKind;
                if (durableDest)
                    edgeKind = SemaEscapeSummaryEdgeKind::ReturnToStores;

                commitDeferredCallBorrows(sema, capture, atNodeRef, what, false, edgeKind);
                break;
            }

            case DeferredCallUse::Argument:
                commitDeferredCallBorrows(sema, capture, atNodeRef, what, true, SemaEscapeSummaryEdgeKind::StoresToStores);
                break;
        }
    }

    // Locals and initialized captures snapshot call-argument borrows while flow state is
    // available. The call result is judged only when it escapes and summaries are final.
    SemaEscapeInfo deferredCallBorrowInfo(Sema& sema, AstNodeRef exprRef)
    {
        SemaEscapeDeferredCallSnapshot capture;
        uint32_t                       budget = K_EXPR_BUDGET;
        if (!captureOpaqueCallBorrows(sema, exprRef, false, capture, budget))
            return {};

        SemaEscapeInfo info;
        info.kind      = SemaEscapeKind::DeferredCall;
        info.sourceRef = exprRef;
        info.deferredCalls.push_back(std::make_shared<const SemaEscapeDeferredCallSnapshot>(std::move(capture)));

        return info;
    }

    // A call result that borrows a temporary argument is already dangling once its statement
    // ends, whatever becomes of the variable holding it. Judge those borrows at the binding
    // and keep only the ones that can still escape later. An expansion's own bindings end
    // within the caller's statement, so they pass the borrow on untouched.
    void settleTemporaryCallBorrows(Sema& sema, SemaEscapeInfo& ioInfo, const SymbolVariable* destination, AstNodeRef atNodeRef, std::string_view what)
    {
        if (!ioInfo.isDeferredCallBorrow() || SemaHelpers::effectiveInlinePayload(sema))
            return;

        const auto borrowsTemporary = [&](const SemaEscapeDeferredCheck& check) {
            return check.diagId == DiagnosticId::sanity_err_borrow_temporary && !check.staticSource && !check.routeOnly &&
                   !(destination && isTemporaryAliveFor(sema, check.sourceExpansionRef, check.sourceScopeDepth, *destination));
        };

        for (auto& snapshot : ioInfo.deferredCalls)
        {
            if (!snapshot || std::ranges::none_of(snapshot->checks, borrowsTemporary))
                continue;

            SemaEscapeDeferredCallSnapshot expired;
            auto                           remaining = std::make_shared<SemaEscapeDeferredCallSnapshot>();
            remaining->edges                         = snapshot->edges;
            for (const SemaEscapeDeferredCheck& check : snapshot->checks)
                (borrowsTemporary(check) ? expired.checks : remaining->checks).push_back(check);

            commitDeferredCallBorrows(sema, expired, atNodeRef, what, false, std::nullopt);
            snapshot = std::move(remaining);
        }

        if (std::ranges::all_of(ioInfo.deferredCalls, [](const auto& snapshot) { return !snapshot || (snapshot->checks.empty() && snapshot->edges.empty()); }))
            ioInfo = {};
    }

    void bindDeferredCallBorrow(Sema& sema, const SymbolVariable& symVar, AstNodeRef exprRef, std::string_view what, const SemaEscapeProjection* projection = nullptr)
    {
        SemaEscapeInfo info = deferredCallBorrowInfo(sema, exprRef);
        settleTemporaryCallBorrows(sema, info, &symVar, exprRef, what);
        if (!info.hasBorrow())
        {
            if (projection)
                sema.clearProjectionEscapeInfo(*projection);
            else
                sema.clearVariableEscapeInfo(symVar);

            return;
        }

        if (projection)
            sema.setProjectionEscapeInfo(*projection, info);
        else
            sema.setVariableEscapeInfo(symVar, info);
    }

    // Follow destination syntax regardless of proven provenance: 'table[i].key' roots
    // at 'table', the innermost identifier in its member/index/dereference chain.
    const SymbolVariable* destinationBaseVariable(Sema& sema, AstNodeRef nodeRef, uint32_t depth = 0)
    {
        if (nodeRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return nullptr;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return nullptr;

        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::Identifier:
                return identifierVariable(sema, resolvedRef);

            case AstNodeId::ParenExpr:
                return destinationBaseVariable(sema, node.cast<AstParenExpr>().nodeExprRef, depth + 1);

            case AstNodeId::InitializerExpr:
                return destinationBaseVariable(sema, node.cast<AstInitializerExpr>().nodeExprRef, depth + 1);

            case AstNodeId::AsCastExpr:
                return destinationBaseVariable(sema, node.cast<AstAsCastExpr>().nodeExprRef, depth + 1);

            case AstNodeId::ErrorManagementExpr:
                return destinationBaseVariable(sema, node.cast<AstErrorManagementExpr>().nodeExprRef, depth + 1);

            case AstNodeId::CastExpr:
            {
                const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;
                if (castOperandSelfSubstituted(sema, resolvedRef, operandRef))
                    return nullptr;

                return destinationBaseVariable(sema, operandRef, depth + 1);
            }

            case AstNodeId::MemberAccessExpr:
                return destinationBaseVariable(sema, node.cast<AstMemberAccessExpr>().nodeLeftRef, depth + 1);

            case AstNodeId::IndexExpr:
                return destinationBaseVariable(sema, node.cast<AstIndexExpr>().nodeExprRef, depth + 1);

            case AstNodeId::IndexListExpr:
                return destinationBaseVariable(sema, node.cast<AstIndexListExpr>().nodeExprRef, depth + 1);

            case AstNodeId::UnaryExpr:
                if (Token::isDeref(sema.token(node.codeRef()).id))
                    return destinationBaseVariable(sema, node.cast<AstUnaryExpr>().nodeExprRef, depth + 1);

                return nullptr;

            default:
                return nullptr;
        }
    }

    // A store through an accessor result reaches its receiver only if the final summary
    // says it returns that storage. Record the parameter-store edge for the fixpoint.
    void recordAccessorStoreIntoParamPair(Sema& sema, AstNodeRef leftRef, const SemaEscapeInfo& info)
    {
        const SymbolFunction* currentFn = sema.currentFunction();
        if (!currentFn)
            return;

        const SymbolVariable* baseVar = destinationBaseVariable(sema, leftRef);
        if (!baseVar)
            return;

        const SemaEscapeInfo* baseInfo = sema.variableEscapeInfo(*baseVar);
        if (!baseInfo || !baseInfo->isDeferredCallBorrow())
            return;

        const uint64_t origins = parameterOriginsMask(*currentFn, info);
        if (!origins)
            return;

        for (const auto& snapshot : baseInfo->deferredCalls)
        {
            if (!snapshot)
                continue;

            for (const SemaEscapeSummaryEdge& protoEdge : snapshot->edges)
            {
                if (protoEdge.caller != currentFn || !protoEdge.callee)
                    continue;
                if (protoEdge.callerParamIndex >= 8 || protoEdge.callerIndirect || protoEdge.calleeIndirect)
                    continue;

                for (size_t storedIndex = 0; storedIndex < 8; ++storedIndex)
                {
                    if (!(origins & (1ULL << storedIndex)) || storedIndex == protoEdge.callerParamIndex)
                        continue;

                    for (const bool indirect : {false, true})
                    {
                        const uint64_t routeOrigins = indirect ? info.parameterIndirectOriginsMask : directParameterOriginsMask(*currentFn, info);
                        if (!(routeOrigins & (1ULL << storedIndex)))
                            continue;

                        SemaEscapeSummaryEdge edge = protoEdge;
                        edge.kind                  = SemaEscapeSummaryEdgeKind::ReturnToPair;
                        edge.callerIntoParamIndex  = protoEdge.callerParamIndex;
                        edge.callerParamIndex      = static_cast<uint32_t>(storedIndex);
                        edge.callerIndirect        = indirect;

                        sema.ctx().compiler().addEscapeSummaryEdge(edge);
                    }
                }
            }
        }
    }

    // Attach a deferred borrow's captured checks and edges to its proven escape site.
    void emitDeferredCallEscape(Sema& sema, const SemaEscapeInfo& info, AstNodeRef atNodeRef, std::string_view what, std::optional<SemaEscapeSummaryEdgeKind> edgeKind)
    {
        for (const auto& snapshot : info.deferredCalls)
        {
            if (snapshot)
                commitDeferredCallBorrows(sema, *snapshot, atNodeRef, what, false, edgeKind);
        }
    }

    SemaEscapeInfo expressionEscapeInfoAt(Sema& sema, AstNodeRef resolvedRef, uint32_t& budget)
    {
        if (!budget)
            return {};

        const AstNode&           node          = sema.node(resolvedRef);
        const SemaInlinePayload* inlinePayload = node.is(AstNodeId::EmbeddedBlock) ? sema.inlinePayload(resolvedRef) : nullptr;
        if (inlinePayload && inlinePayload->inlineRootRef == resolvedRef)
            return inlineReturnEscapeInfo(sema, resolvedRef, budget);

        switch (node.id())
        {
            case AstNodeId::Identifier:
            {
                const SymbolVariable* symVar = identifierVariable(sema, resolvedRef);
                if (!symVar)
                    return {};

                SemaEscapeInfo trackedInfo = sema.variableEscapeInfoIncludingProjections(*symVar);
                if (trackedInfo.hasBorrow())
                    return trackedInfo;

                // A carrier-typed parameter value transports caller-owned data: synthesize
                // its borrow so copies and returns feed the per-function borrow summaries.
                if (symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
                {
                    const TypeRef paramTypeRef = unwrapAliasEnum(sema, symVar->typeRef());
                    if (paramTypeRef.isValid() && typeCanCarryBorrowImpl(sema, paramTypeRef))
                    {
                        SemaEscapeInfo info;
                        info.kind      = SemaEscapeKind::Parameter;
                        info.sourceVar = symVar;
                        info.sourceRef = resolvedRef;
                        info.typeRef   = symVar->typeRef();
                        setParameterOrigin(sema, info, *symVar);
                        return info;
                    }
                }

                if (symVar->hasGlobalStorage() && symVar->typeRef().isValid())
                {
                    const TypeInfo& globalType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), symVar->typeRef());
                    if (globalType.isPointerOrReference())
                    {
                        SemaEscapeInfo info;
                        info.kind                  = SemaEscapeKind::Static;
                        info.sourceVar             = symVar;
                        info.sourceRef             = resolvedRef;
                        info.typeRef               = symVar->typeRef();
                        info.borrowedGlobalPointer = symVar;
                        return info;
                    }
                }

                // The body's 'me' symbol differs from the signature receiver. Map it back
                // so forwarding 'me' contributes parameter origins to the summary.
                if (symVar->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me))
                {
                    const SymbolFunction* currentFn = sema.currentFunction();
                    if (currentFn &&
                        currentFn->hasExtraFlag(SymbolFunctionFlagsE::Method) &&
                        !currentFn->parameters().empty())
                    {
                        SemaEscapeInfo info;
                        info.kind      = SemaEscapeKind::Parameter;
                        info.sourceVar = currentFn->parameters().front();
                        info.sourceRef = resolvedRef;
                        info.typeRef   = symVar->typeRef();
                        setParameterOrigin(sema, info, *info.sourceVar);
                        return info;
                    }
                }

                return {};
            }

            case AstNodeId::ParenExpr:
                return expressionEscapeInfoRec(sema, node.cast<AstParenExpr>().nodeExprRef, budget);

            case AstNodeId::InitializerExpr:
                return expressionEscapeInfoRec(sema, node.cast<AstInitializerExpr>().nodeExprRef, budget);

            case AstNodeId::AsCastExpr:
            {
                SemaEscapeInfo info = expressionEscapeInfoRec(sema, node.cast<AstAsCastExpr>().nodeExprRef, budget);
                if (info.hasBorrow())
                    info.typeRef = expressionTypeRef(sema, resolvedRef);

                return info;
            }

            case AstNodeId::CastExpr:
                return castEscapeInfo(sema, resolvedRef, node.cast<AstCastExpr>().nodeExprRef, budget);

            case AstNodeId::IntrinsicCall:
                return intrinsicCallEscapeInfo(sema, resolvedRef, node.cast<AstIntrinsicCall>(), budget);

            case AstNodeId::CallExpr:
                return callResultEscapeInfo(sema, resolvedRef, node.cast<AstCallExpr>(), budget);

            case AstNodeId::IntrinsicCallExpr:
                return {};

            case AstNodeId::NamedArgument:
                return expressionEscapeInfoRec(sema, node.cast<AstNamedArgument>().nodeArgRef, budget);

            // Inline calls resolve to expansion blocks; their return statements carry
            // the value and borrow produced by the callee body.
            case AstNodeId::ReturnStmt:
                return expressionEscapeInfoRec(sema, node.cast<AstReturnStmt>().nodeExprRef, budget);

            case AstNodeId::MemberAccessExpr:
            {
                SemaEscapeProjection projection;
                if (storageProjection(sema, resolvedRef, projection))
                {
                    SemaEscapeInfo projectedInfo = sema.projectionEscapeInfoIncludingWildcards(projection);
                    if (projectedInfo.hasBorrow())
                        return projectedInfo;
                }

                // Reading an owner's payload borrows that owner, independently of the
                // borrow used to reach the owner through the left side.
                if (const SymbolVariable* ownedRoot = ownedPayloadStorageRootAt(sema, resolvedRef, false, 0))
                {
                    // The body-local 'me' lacks Parameter. Map it to the signature receiver
                    // so the summary can express this origin instead of dropping the edge.
                    const SymbolVariable* sigParam = signatureParameterFor(sema, *ownedRoot);
                    const SymbolVariable& ownerVar = sigParam ? *sigParam : *ownedRoot;

                    const TypeRef  memberTypeRef = expressionTypeRef(sema, resolvedRef);
                    SemaEscapeInfo ownedInfo     = variableStorageInfo(sema, ownerVar, resolvedRef, memberTypeRef);
                    if (ownedInfo.hasBorrow())
                    {
                        // Only an owning value parameter's slot is frame-local. Its payload
                        // remains caller-owned and must contribute a parameter borrow.
                        if (ownedInfo.kind == SemaEscapeKind::Local && ownerVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
                            ownedInfo.kind = SemaEscapeKind::Parameter;

                        if (ownedInfo.kind == SemaEscapeKind::Parameter)
                            setParameterOrigin(sema, ownedInfo, ownerVar);

                        ownedInfo.typeRef         = memberTypeRef;
                        ownedInfo.viaOwnedPayload = true;
                        return ownedInfo;
                    }
                }

                const AstNodeRef leftRef     = node.cast<AstMemberAccessExpr>().nodeLeftRef;
                const TypeRef    leftTypeRef = unwrapAliasEnum(sema, expressionTypeRef(sema, leftRef));

                // The buffer of an owning result is released with it.
                if (isOwnedPayloadCarrier(sema, expressionTypeRef(sema, resolvedRef), identifierVariable(sema, resolvedRef)) && hasOwningLifecycle(sema, leftTypeRef))
                {
                    const SemaEscapeInfo temporaryInfo = temporaryBorrowInfo(sema, leftRef, expressionTypeRef(sema, resolvedRef));
                    if (temporaryInfo.hasBorrow())
                        return temporaryInfo;
                }

                SemaEscapeInfo info = expressionEscapeInfoRec(sema, leftRef, budget);
                if (!info.hasBorrow() && structuralBorrowCarrierType(sema, leftTypeRef))
                    info = deferredCallBorrowInfo(sema, leftRef);

                if (info.hasBorrow())
                {
                    // Ordinary carrier members copy independent pointees. Erased payloads can
                    // contain views into themselves or their owned storage, so copies retain that lifetime.
                    const TypeRef memberTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), expressionTypeRef(sema, resolvedRef));
                    if (isDirectBorrowCarrier(sema, memberTypeRef) && !info.viaErasedPayload)
                    {
                        // The address of a temporary leads to what the call that built it
                        // returned: a buffer it owns ends with it, a view keeps its own source.
                        if (info.isTemporaryBorrow() && leftTypeRef.isValid() && sema.typeMgr().get(leftTypeRef).isPointerOrReference())
                        {
                            const TypeRef ownerTypeRef = unwrapAliasEnum(sema, sema.typeMgr().get(leftTypeRef).payloadTypeRef());
                            if (!isOwnedPayloadCarrier(sema, expressionTypeRef(sema, resolvedRef), identifierVariable(sema, resolvedRef)) || !hasOwningLifecycle(sema, ownerTypeRef))
                                info = deferredCallBorrowInfo(sema, info.sourceRef);
                            if (info.hasBorrow())
                                info.typeRef = memberTypeRef;

                            return info;
                        }

                        if (leftTypeRef.isValid())
                        {
                            const TypeInfo& leftType = sema.typeMgr().get(leftTypeRef);
                            if (leftType.isPointerOrReference() && structuralBorrowCarrierType(sema, leftType.payloadTypeRef()))
                            {
                                // A copied pointer does not alias its source slot. Aggregate
                                // contents retain the borrows carried by their fields.
                                info = aggregatePointeeBorrowInfo(sema, leftRef, leftType.payloadTypeRef(), budget);
                                markBorrowedParameterField(sema, info, resolvedRef);
                            }
                            else if (!structuralBorrowCarrierType(sema, leftTypeRef))
                                return {};
                            else if (info.kind == SemaEscapeKind::Parameter && info.sourceVar &&
                                     structuralBorrowCarrierType(sema, info.sourceVar->typeRef()))
                            {
                                // A by-value carrier parameter supplies field contents, not
                                // its own storage. Keep exact pointer origins from tracked
                                // projections and locally assembled carriers unchanged.
                                info.markStoredFieldBorrow();
                            }

                            if (info.hasBorrow())
                                info.typeRef = memberTypeRef;

                            if (info.isDeferredCallBorrow())
                            {
                                if (const SymbolVariable* field = identifierVariable(sema, resolvedRef))
                                    info.markSelectedReturnField(*field, leftTypeRef);
                            }

                            return info;
                        }

                        return {};
                    }

                    info.typeRef = expressionTypeRef(sema, resolvedRef);
                }

                return info;
            }

            case AstNodeId::IndexExpr:
                return indexEscapeInfo(sema, resolvedRef, node.cast<AstIndexExpr>().nodeExprRef, budget);

            case AstNodeId::ErrorManagementExpr:
            {
                const auto&    expression = node.cast<AstErrorManagementExpr>();
                SemaEscapeInfo info       = expressionEscapeInfoRec(sema, expression.nodeExprRef, budget);
                if (expression.nodeFallbackRef.isValid() && sema.node(expression.nodeFallbackRef).isNot(AstNodeId::EmbeddedBlock))
                    info = mergeEscapeInfo(sema, info, expressionEscapeInfoRec(sema, expression.nodeFallbackRef, budget));
                return info;
            }

            case AstNodeId::IndexListExpr:
                return indexEscapeInfo(sema, resolvedRef, node.cast<AstIndexListExpr>().nodeExprRef, budget);

            case AstNodeId::UnaryExpr:
                return unaryEscapeInfo(sema, resolvedRef, node.cast<AstUnaryExpr>(), budget);

            case AstNodeId::ClosureExpr:
                return closureEscapeInfo(sema, resolvedRef, node.cast<AstClosureExpr>(), budget);

            default:
                if (typeCanCarryBorrowImpl(sema, expressionTypeRef(sema, resolvedRef)))
                    return childrenEscapeInfo(sema, node, budget);

                return {};
        }
    }

    SemaEscapeInfo aggregateChildrenEscapeInfoWithTarget(Sema& sema, std::span<const AstNodeRef> children, TypeRef targetTypeRef, uint32_t& budget)
    {
        SemaEscapeInfo result;
        for (const AstNodeRef childRef : children)
        {
            const TypeRef childTargetTypeRef = structLikeChildTargetType(sema, children, childRef, targetTypeRef);
            if (!childTargetTypeRef.isValid())
                continue;

            SemaEscapeInfo info = expressionEscapeInfoWithTarget(sema, childRef, childTargetTypeRef, budget);
            if (!info.hasBorrow() && typeCanCarryBorrowImpl(sema, childTargetTypeRef))
                info = deferredCallBorrowInfo(sema, childRef);

            result = mergeEscapeInfo(sema, result, info);
        }

        return result;
    }

    SemaEscapeInfo expressionEscapeInfoWithTarget(Sema& sema, AstNodeRef nodeRef, TypeRef targetTypeRef, uint32_t& budget)
    {
        if (!budget || nodeRef.isInvalid())
            return {};

        const AstNode& rawNode = sema.node(nodeRef);
        switch (rawNode.id())
        {
            case AstNodeId::InitializerExpr:
                return expressionEscapeInfoWithTarget(sema, rawNode.cast<AstInitializerExpr>().nodeExprRef, targetTypeRef, budget);

            case AstNodeId::ClosureExpr:
                return closureEscapeInfo(sema, nodeRef, rawNode.cast<AstClosureExpr>(), budget);

            case AstNodeId::NamedArgument:
                return expressionEscapeInfoWithTarget(sema, rawNode.cast<AstNamedArgument>().nodeArgRef, targetTypeRef, budget);

            case AstNodeId::StructLiteral:
            {
                SmallVector<AstNodeRef> children;
                rawNode.cast<AstStructLiteral>().collectChildren(children, sema.ast());

                return aggregateChildrenEscapeInfoWithTarget(sema, children.span(), targetTypeRef, budget);
            }

            case AstNodeId::StructInitializerList:
            {
                SmallVector<AstNodeRef> children;
                AstNode::collectChildren(children, sema.ast(), rawNode.cast<AstStructInitializerList>().spanArgsRef);

                return aggregateChildrenEscapeInfoWithTarget(sema, children.span(), targetTypeRef, budget);
            }

            default:
                break;
        }

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return {};

        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::InitializerExpr:
                return expressionEscapeInfoWithTarget(sema, node.cast<AstInitializerExpr>().nodeExprRef, targetTypeRef, budget);

            case AstNodeId::MemberAccessExpr:
            {
                // Value copies follow field contents. Forming slices or element addresses
                // still borrows parent storage through expressionEscapeInfoRec.
                if (!structuralBorrowCarrierType(sema, targetTypeRef) ||
                    unwrapAliasEnum(sema, expressionTypeRef(sema, resolvedRef)) != unwrapAliasEnum(sema, targetTypeRef))
                    break;

                SemaEscapeProjection projection;
                if (storageProjection(sema, resolvedRef, projection))
                {
                    SemaEscapeInfo projectedInfo = sema.projectionEscapeInfoIncludingWildcards(projection);
                    if (projectedInfo.hasBorrow())
                        return projectedInfo;
                }

                const AstNodeRef leftRef     = node.cast<AstMemberAccessExpr>().nodeLeftRef;
                const TypeRef    leftTypeRef = unwrapAliasEnum(sema, expressionTypeRef(sema, leftRef));
                if (leftTypeRef.isInvalid())
                    break;

                const TypeInfo& leftType = sema.typeMgr().get(leftTypeRef);
                SemaEscapeInfo  info;
                if (leftType.isPointerOrReference() && structuralBorrowCarrierType(sema, leftType.payloadTypeRef()))
                {
                    info = aggregatePointeeBorrowInfo(sema, leftRef, leftType.payloadTypeRef(), budget);
                    markBorrowedParameterField(sema, info, resolvedRef);
                }
                else if (structuralBorrowCarrierType(sema, leftTypeRef))
                {
                    info = expressionEscapeInfoWithTarget(sema, leftRef, leftTypeRef, budget);
                    if (!info.hasBorrow())
                        info = deferredCallBorrowInfo(sema, leftRef);
                }
                else
                    break;

                if (info.hasBorrow())
                    info.typeRef = targetTypeRef;

                return info;
            }

            case AstNodeId::CastExpr:
            {
                const auto&    castNode = node.cast<AstCastExpr>();
                SemaEscapeInfo info     = castEscapeInfo(sema, resolvedRef, castNode.nodeExprRef, budget);
                if (info.hasBorrow())
                {
                    info.typeRef = targetTypeRef;
                    return info;
                }

                // A self-substituted operand resolves back to this wrapper: recursing would
                // loop. castEscapeInfo already analyzed the stored operand, except for the
                // literal shapes the raw switch above handles directly.
                if (castOperandSelfSubstituted(sema, resolvedRef, castNode.nodeExprRef))
                {
                    const TypeRef operandTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), sema.viewStored(castNode.nodeExprRef, SemaNodeViewPartE::Type).typeRef());
                    if (isDirectBorrowCarrier(sema, targetTypeRef) &&
                        operandTypeRef.isValid() &&
                        !isDirectBorrowCarrier(sema, operandTypeRef) &&
                        SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), operandTypeRef)))
                        return storageBorrowInfo(sema, castNode.nodeExprRef, targetTypeRef, true);

                    const AstNode& rawOperand = sema.node(castNode.nodeExprRef);
                    if (rawOperand.isNot(AstNodeId::InitializerExpr) &&
                        rawOperand.isNot(AstNodeId::ClosureExpr) &&
                        rawOperand.isNot(AstNodeId::NamedArgument) &&
                        rawOperand.isNot(AstNodeId::StructLiteral) &&
                        rawOperand.isNot(AstNodeId::StructInitializerList))
                        return {};
                }

                return expressionEscapeInfoWithTarget(sema, castNode.nodeExprRef, targetTypeRef, budget);
            }

            case AstNodeId::NamedArgument:
                return expressionEscapeInfoWithTarget(sema, node.cast<AstNamedArgument>().nodeArgRef, targetTypeRef, budget);

            case AstNodeId::StructLiteral:
            {
                SmallVector<AstNodeRef> children;
                node.cast<AstStructLiteral>().collectChildren(children, sema.ast());

                return aggregateChildrenEscapeInfoWithTarget(sema, children.span(), targetTypeRef, budget);
            }

            case AstNodeId::StructInitializerList:
            {
                SmallVector<AstNodeRef> children;
                AstNode::collectChildren(children, sema.ast(), node.cast<AstStructInitializerList>().spanArgsRef);

                return aggregateChildrenEscapeInfoWithTarget(sema, children.span(), targetTypeRef, budget);
            }

            default:
                break;
        }

        SemaEscapeInfo info = expressionEscapeInfoRec(sema, resolvedRef, budget);
        if (info.hasBorrow())
        {
            info.typeRef = targetTypeRef;
            return info;
        }

        if (!isDirectBorrowCarrier(sema, targetTypeRef))
            return {};

        if (!expressionMayExposeStorageBorrow(sema, resolvedRef))
            return {};

        return storageBorrowInfo(sema, resolvedRef, targetTypeRef);
    }

    TypeRef destinationTypeRef(Sema& sema, AstNodeRef leftRef)
    {
        const SemaNodeView leftView = sema.viewType(leftRef);
        const TypeRef      typeRef  = leftView.typeRef();
        if (!typeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& type = sema.typeMgr().get(typeRef);
        return type.isReference() ? type.payloadTypeRef() : typeRef;
    }

    bool callerBorrowHandledByInlineSummary(Sema& sema, const SymbolVariable& sourceVar)
    {
        const SemaInlinePayload* inlinePayload = SemaHelpers::effectiveInlinePayload(sema);
        if (!inlinePayload)
            return false;

        for (const SemaInlinePayload* payload = inlinePayload; payload; payload = payload->parentInlinePayload)
        {
            const SymbolFunction* sourceFunction = payload->sourceFunction;
            if (!sourceFunction ||
                sourceFunction->attributes().hasMacroOrMixin() ||
                sourceVar.isFunctionLocalVariable(*sourceFunction) ||
                sourceFunction->containsLocalVariable(sourceVar))
                return false;
        }

        return true;
    }

    Result reportBorrowEscape(Sema& sema, AstNodeRef atNodeRef, const SemaEscapeInfo& info, std::string_view what)
    {
        if (info.isTemporaryBorrow() || info.isMaterializedBorrow())
        {
            const DiagnosticId diagId = info.isTemporaryBorrow() ? DiagnosticId::sanity_err_borrow_temporary : DiagnosticId::sanity_err_borrow_materialized;

            auto diag = SemaError::report(sema, diagId, atNodeRef);
            diag.addArgument(Diagnostic::ARG_WHAT, what);
            if (info.typeRef.isValid())
                diag.addArgument(Diagnostic::ARG_TYPE, info.typeRef);

            if (info.sourceRef.isValid())
            {
                diag.addNote(DiagnosticId::sema_note_borrow_temporary_here);
                diag.last().addSpan(sema.node(info.sourceRef).codeRange(sema.ctx()));
            }

            diag.report(sema.ctx());
            return Result::Error;
        }

        if (!info.isLocalBorrow())
            return Result::Continue;
        if (callerBorrowHandledByInlineSummary(sema, *info.sourceVar))
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sanity_err_borrow_escape, atNodeRef);
        diag.addArgument(Diagnostic::ARG_SYM, info.sourceVar->name(sema.ctx()));
        diag.addArgument(Diagnostic::ARG_WHAT, what);
        if (info.typeRef.isValid())
            diag.addArgument(Diagnostic::ARG_TYPE, info.typeRef);

        SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_borrow_source_declared_here, *info.sourceVar);

        diag.report(sema.ctx());
        return Result::Error;
    }

    Result reportBorrowScopeEscape(Sema& sema, AstNodeRef atNodeRef, const SemaEscapeInfo& info, const SymbolVariable& dstVar)
    {
        if (callerBorrowHandledByInlineSummary(sema, *info.sourceVar))
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sanity_err_borrow_scope_escape, atNodeRef);
        diag.addArgument(Diagnostic::ARG_SYM, info.sourceVar->name(sema.ctx()));
        diag.addArgument(Diagnostic::ARG_VALUE, dstVar.name(sema.ctx()));

        SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_borrow_source_declared_here, *info.sourceVar);

        SourceCodeRange destinationRange;
        if (dstVar.decl() && sema.compiler().tryTokenCodeRange(sema.ctx(), destinationRange, dstVar.codeRef()))
        {
            diag.addNote(DiagnosticId::sema_note_borrow_destination_declared_here);
            diag.last().addArgument(Diagnostic::ARG_VALUE, dstVar.name(sema.ctx()));
            diag.last().addSpan(destinationRange);
        }

        diag.report(sema.ctx());
        return Result::Error;
    }

    void recordDeferredScopeEscape(Sema& sema, const SymbolVariable& destination, AstNodeRef atNodeRef, const SemaEscapeInfo& info, std::string_view what)
    {
        SemaEscapeDeferredCallSnapshot escaping;
        for (const auto& snapshot : info.deferredCalls)
        {
            if (!snapshot)
                continue;
            for (const SemaEscapeDeferredCheck& candidate : snapshot->checks)
            {
                if (candidate.staticSource || candidate.routeOnly || !candidate.borrowedVar || !isLocalVariableStorage(sema, *candidate.borrowedVar))
                    continue;
                if (!localStorageOutlivesBorrow(sema, destination, *candidate.borrowedVar))
                    continue;

                SemaEscapeDeferredCheck check = candidate;
                check.diagId                  = DiagnosticId::sanity_err_borrow_scope_escape;
                check.valueName               = destination.name(sema.ctx());
                escaping.checks.push_back(std::move(check));
            }
        }
        commitDeferredCallBorrows(sema, escaping, atNodeRef, what, false, std::nullopt);
    }

    // Collect the values an expression can produce.
    void collectValueOutcomes(Sema& sema, AstNodeRef exprRef, SmallVector<AstNodeRef>& outcomes, uint32_t depth = 0)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(exprRef);
        if (resolvedRef.isInvalid())
            return;

        if (depth <= K_STORAGE_WALK_BUDGET)
        {
            const AstNode& node = sema.node(resolvedRef);
            if (const auto* paren = node.safeCast<AstParenExpr>())
                return collectValueOutcomes(sema, paren->nodeExprRef, outcomes, depth + 1);
            if (const auto* init = node.safeCast<AstInitializerExpr>())
                return collectValueOutcomes(sema, init->nodeExprRef, outcomes, depth + 1);

            if (const auto* conditional = node.safeCast<AstConditionalExpr>())
            {
                collectValueOutcomes(sema, conditional->nodeTrueRef, outcomes, depth + 1);
                collectValueOutcomes(sema, conditional->nodeFalseRef, outcomes, depth + 1);
                return;
            }

            if (const auto* coalescing = node.safeCast<AstNullCoalescingExpr>())
            {
                collectValueOutcomes(sema, coalescing->nodeLeftRef, outcomes, depth + 1);
                collectValueOutcomes(sema, coalescing->nodeRightRef, outcomes, depth + 1);
                return;
            }

            const auto* management = node.safeCast<AstErrorManagementExpr>();
            if (management && management->nodeFallbackRef.isValid() && sema.node(management->nodeFallbackRef).isNot(AstNodeId::EmbeddedBlock))
            {
                collectValueOutcomes(sema, management->nodeExprRef, outcomes, depth + 1);
                collectValueOutcomes(sema, management->nodeFallbackRef, outcomes, depth + 1);
                return;
            }
        }

        outcomes.push_back(exprRef);
    }

    // A box describes the storage of its value. Return what the value itself borrows.
    SemaEscapeInfo boxedValueEscapeInfo(Sema& sema, AstNodeRef exprRef)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(exprRef);
        const auto*      cast        = resolvedRef.isValid() ? sema.node(resolvedRef).safeCast<AstCastExpr>() : nullptr;
        if (!cast)
            return {};

        const TypeRef resultTypeRef = unwrapAliasEnum(sema, expressionTypeRef(sema, resolvedRef));
        if (resultTypeRef.isInvalid() || !(sema.typeMgr().get(resultTypeRef).isAny() || sema.typeMgr().get(resultTypeRef).isInterface()))
            return {};
        if (!typeCanCarryBorrowImpl(sema, castOperandTypeRef(sema, resolvedRef, cast->nodeExprRef)))
            return {};

        uint32_t             budget          = K_EXPR_BUDGET;
        const bool           selfSubstituted = castOperandSelfSubstituted(sema, resolvedRef, cast->nodeExprRef);
        const SemaEscapeInfo info            = selfSubstituted ? expressionEscapeInfoAt(sema, cast->nodeExprRef, budget) : expressionEscapeInfoRec(sema, cast->nodeExprRef, budget);
        return info.hasBorrow() ? info : deferredCallBorrowInfo(sema, exprRef);
    }

    // Provenance keeps one representative of the outcomes of an expression. A temporary is
    // already dead at the binding, so judge there the ones the representative leaves out.
    Result checkTemporaryOutcomes(Sema& sema, const SymbolVariable* destination, AstNodeRef exprRef, AstNodeRef atNodeRef, std::string_view what)
    {
        if (destination && isExpandedArgument(*destination))
            return Result::Continue;

        SmallVector<AstNodeRef> outcomes;
        collectValueOutcomes(sema, exprRef, outcomes);
        for (const AstNodeRef outcomeRef : outcomes)
        {
            if (!typeCanCarryBorrowImpl(sema, expressionTypeRef(sema, outcomeRef)))
                continue;

            SemaEscapeInfo info = boxedValueEscapeInfo(sema, outcomeRef);
            if (!info.hasBorrow() && outcomes.size() > 1)
            {
                uint32_t budget = K_EXPR_BUDGET;
                info            = expressionEscapeInfoRec(sema, outcomeRef, budget);
                if (!info.hasBorrow())
                    info = deferredCallBorrowInfo(sema, outcomeRef);
            }

            if (info.isTemporaryBorrow() && !(destination && isTemporaryAliveFor(sema, info, *destination)))
                return reportBorrowEscape(sema, atNodeRef, info, what);

            settleTemporaryCallBorrows(sema, info, destination, atNodeRef, what);
        }

        return Result::Continue;
    }

    Result storeOrReportDestinationInfo(Sema& sema, const SymbolVariable& dstVar, AstNodeRef atNodeRef, const SemaEscapeInfo& info, std::string_view what, const SemaEscapeProjection* projection = nullptr)
    {
        // A borrow of a temporary outlives it as soon as it is bound anywhere, except in a
        // local of the expansion that took it as an argument.
        if (info.isTemporaryBorrow() && !(isLocalVariableStorage(sema, dstVar) && isTemporaryAliveFor(sema, info, dstVar)))
            return reportBorrowEscape(sema, atNodeRef, info, what);

        if (info.sourceVar == &dstVar)
        {
            // A self-reference is valid while the carrier stays here, but copying
            // the carrier does not relocate its pointee. Keep the field's provenance
            // so returning the carrier or reading that field can still escape it.
            if (projection && !projection->components.empty())
                sema.setProjectionEscapeInfo(*projection, info);
            else
                sema.clearVariableEscapeInfo(dstVar);

            return Result::Continue;
        }

        if (info.hasBorrow() && isLocalVariableStorage(sema, dstVar))
        {
            // Lexical nesting and destructor order can both make a local destination
            // outlive the borrowed storage within the same function frame.
            if (info.isLocalBorrow() && localStorageOutlivesBorrow(sema, dstVar, *info.sourceVar))
                return reportBorrowScopeEscape(sema, atNodeRef, info, dstVar);

            // Accessor results can still have an unresolved return summary. Record the
            // lexical escape now, while both local scopes are known, and judge its guards later.
            if (info.isDeferredCallBorrow())
                recordDeferredScopeEscape(sema, dstVar, atNodeRef, info, what);

            // Materialized cast storage belongs to its creation scope; a shallower destination
            // outlives it. Inline expansions materialize in the enclosing statement with
            // their own scopes, whose depths cannot be compared here.
            if (info.isMaterializedBorrow() && info.sourceScopeDepth)
            {
                const uint32_t dstDepth = sema.variableScopeDepth(dstVar);
                if (dstDepth && info.sourceScopeDepth > dstDepth && !SemaHelpers::effectiveInlinePayload(sema))
                    return reportBorrowEscape(sema, atNodeRef, info, what);
            }

            SemaEscapeInfo kept = info;
            settleTemporaryCallBorrows(sema, kept, &dstVar, atNodeRef, what);
            if (projection && !projection->components.empty())
                sema.setProjectionEscapeInfo(*projection, kept);
            else
                sema.setVariableEscapeInfo(dstVar, kept);

            return Result::Continue;
        }

        // Check escaping opaque-call borrows against final summaries. Propagate edges
        // only through globals (stored onward) and retval storage (returned onward).
        if (info.isDeferredCallBorrow())
        {
            std::optional<SemaEscapeSummaryEdgeKind> edgeKind;
            if (dstVar.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage))
                edgeKind = SemaEscapeSummaryEdgeKind::ReturnToStores;
            else if (dstVar.hasExtraFlag(SymbolVariableFlagsE::RetVal))
                edgeKind = SemaEscapeSummaryEdgeKind::ReturnToReturn;

            emitDeferredCallEscape(sema, info, atNodeRef, what, edgeKind);
            return Result::Continue;
        }

        if (info.isLocalBorrow() || info.isMaterializedBorrow())
            return reportBorrowEscape(sema, atNodeRef, info, what);

        return Result::Continue;
    }

    struct AggregateBorrowBinding
    {
        SemaEscapeProjection projection;
        SemaEscapeInfo       info;
        AstNodeRef           sourceRef;
    };

    bool collectAggregateCopyBorrows(Sema& sema, SmallVector<AggregateBorrowBinding>& outBindings, const SemaEscapeProjection& destination, AstNodeRef exprRef, TypeRef targetTypeRef)
    {
        if (sema.projectionEscapeInfos().empty())
            return false;

        const TypeRef targetRef = SemaHelpers::unwrapBindingType(sema.ctx(), targetTypeRef);
        const TypeRef sourceRef = SemaHelpers::unwrapBindingType(sema.ctx(), expressionTypeRef(sema, exprRef));
        if (targetRef.isInvalid() || targetRef != sourceRef)
            return false;

        const TypeInfo& type = sema.typeMgr().get(targetRef);
        if (!type.isStruct() && !type.isArray())
            return false;

        SemaEscapeProjection source;
        if (!storageProjection(sema, exprRef, source) || !source.root)
            return false;

        // A whole-value borrow can describe fields whose provenance is opaque. A
        // few explicit field writes do not replace that incomplete description.
        if (sema.variableEscapeInfo(*source.root))
            return false;
        if (!source.components.empty() && sema.projectionEscapeInfoIncludingWildcards(source).hasBorrow())
            return false;

        bool handled = false;
        for (const auto& [projection, info] : sema.projectionEscapeInfos())
        {
            if (projection.components.size() <= source.components.size() || !projectionIsPrefixOf(source, projection))
                continue;

            AggregateBorrowBinding binding{.projection = destination, .info = info, .sourceRef = exprRef};
            for (size_t i = source.components.size(); i < projection.components.size(); ++i)
                binding.projection.components.push_back(projection.components[i]);

            // A dynamic element read can bring several source elements to the same
            // destination field. Retain every possible lifetime at that join.
            const auto existing = std::ranges::find_if(outBindings, [&binding](const auto& other) { return other.projection == binding.projection; });
            if (existing != outBindings.end())
                sema.mergeEscapeInfo(existing->info, binding.info);
            else
                outBindings.push_back(std::move(binding));

            handled = true;
        }

        return handled;
    }

    bool collectAggregateBorrows(Sema& sema, SmallVector<AggregateBorrowBinding>& outBindings, const SemaEscapeProjection& baseProjection, AstNodeRef exprRef, TypeRef targetTypeRef)
    {
        SmallVector<AstNodeRef> children;
        if (!aggregateLiteralChildren(sema, children, exprRef))
            return collectAggregateCopyBorrows(sema, outBindings, baseProjection, exprRef, targetTypeRef);

        for (const AstNodeRef childRef : children)
        {
            SemaEscapeProjectionComponent component;
            if (!structLikeChildProjectionComponent(sema, component, children.span(), childRef, targetTypeRef))
                continue;

            const TypeRef childTypeRef = structLikeChildTargetType(sema, children.span(), childRef, targetTypeRef);
            if (!childTypeRef.isValid())
                continue;

            SemaEscapeProjection projection = baseProjection;
            projection.components.push_back(component);

            const AstNodeRef childValueRef = argumentValueRef(sema, childRef);
            if (collectAggregateBorrows(sema, outBindings, projection, childValueRef, childTypeRef))
                continue;

            uint32_t       budget = K_EXPR_BUDGET;
            SemaEscapeInfo info   = expressionEscapeInfoWithTarget(sema, childValueRef, childTypeRef, budget);
            if (!info.hasBorrow() && typeCanCarryBorrowImpl(sema, childTypeRef))
                info = deferredCallBorrowInfo(sema, childValueRef);

            if (info.hasBorrow())
                outBindings.push_back({.projection = projection, .info = std::move(info), .sourceRef = childRef});
        }

        return true;
    }

    Result bindAggregateProjections(Sema& sema, bool& outHandled, const SemaEscapeProjection& destination, AstNodeRef exprRef, TypeRef targetTypeRef, std::string_view what)
    {
        // The right side reads the old value, including in 'x = {field: x.field}'.
        // Snapshot every borrow before replacing any part of the destination.
        SmallVector<AggregateBorrowBinding> bindings;
        outHandled = collectAggregateBorrows(sema, bindings, destination, exprRef, targetTypeRef);
        if (!outHandled)
            return Result::Continue;

        if (destination.components.empty())
            sema.clearVariableEscapeInfo(*destination.root);
        else
            sema.clearProjectionEscapeInfo(destination);

        for (const auto& binding : bindings)
            SWC_RESULT(storeOrReportDestinationInfo(sema, *destination.root, binding.sourceRef, binding.info, what, &binding.projection));

        return Result::Continue;
    }

    bool variableInitializerCanEscape(const SymbolVariable& symVar)
    {
        return symVar.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage) ||
               symVar.hasExtraFlag(SymbolVariableFlagsE::RetVal);
    }

    // Match iterated storage and mutating receivers through the same root rules.
    // Resolve syntax first, then borrow provenance for implicit carrier conversions
    // such as array-to-slice decay or opCast.
    const SymbolVariable* rootStorageOf(Sema& sema, AstNodeRef exprRef)
    {
        bool whole = false;
        if (const SymbolVariable* var = storageRootVariable(sema, exprRef, false, whole))
        {
            // Follow whole-variable aliases so 'p = &v; p.add()' mutates the same root
            // as an iteration over v.
            if (whole)
            {
                if (const SemaEscapeInfo* varInfo = sema.variableEscapeInfo(*var); varInfo && varInfo->isLocalBorrow() && varInfo->sourceVar)
                    return varInfo->sourceVar;
            }

            return var;
        }

        uint32_t       budget = K_EXPR_BUDGET;
        SemaEscapeInfo info   = expressionEscapeInfoRec(sema, exprRef, budget);
        if (!info.hasBorrow() && expressionMayExposeStorageBorrow(sema, exprRef))
            info = storageBorrowInfo(sema, exprRef, TypeRef::invalid());

        return info.hasBorrow() ? info.sourceVar : nullptr;
    }

    // Record a storage root and field/index path, looking through mutable-receiver
    // casts so 'holder.other.add' retains the 'other' field. ok is false when no
    // whole-storage path can be recovered.
    void iterationProjectionAt(Sema& sema, AstNodeRef resolvedRef, SemaEscapeProjection& out, bool& ok, uint32_t depth);

    void iterationProjection(Sema& sema, AstNodeRef nodeRef, SemaEscapeProjection& out, bool& ok, uint32_t depth = 0)
    {
        ok = false;
        if (nodeRef.isInvalid() || depth > K_STORAGE_WALK_BUDGET)
            return;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return;

        iterationProjectionAt(sema, resolvedRef, out, ok, depth + 1);
    }

    void iterationProjectionAt(Sema& sema, AstNodeRef resolvedRef, SemaEscapeProjection& out, bool& ok, uint32_t depth)
    {
        const AstNode& node = sema.node(resolvedRef);
        switch (node.id())
        {
            case AstNodeId::Identifier:
                out.root = identifierVariable(sema, resolvedRef);
                ok       = out.root != nullptr;
                return;

            case AstNodeId::ParenExpr:
                iterationProjection(sema, node.cast<AstParenExpr>().nodeExprRef, out, ok, depth + 1);
                return;

            case AstNodeId::InitializerExpr:
                iterationProjection(sema, node.cast<AstInitializerExpr>().nodeExprRef, out, ok, depth + 1);
                return;

            case AstNodeId::AsCastExpr:
                iterationProjection(sema, node.cast<AstAsCastExpr>().nodeExprRef, out, ok, depth + 1);
                return;

            case AstNodeId::CastExpr:
            {
                const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;
                if (castOperandSelfSubstituted(sema, resolvedRef, operandRef))
                    iterationProjectionAt(sema, operandRef, out, ok, depth + 1);
                else
                    iterationProjection(sema, operandRef, out, ok, depth + 1);

                return;
            }

            case AstNodeId::MemberAccessExpr:
            {
                iterationProjection(sema, node.cast<AstMemberAccessExpr>().nodeLeftRef, out, ok, depth + 1);
                if (!ok)
                    return;

                const SymbolVariable* field = identifierVariable(sema, resolvedRef);
                if (!field || field == out.root)
                {
                    ok = false;
                    return;
                }

                out.components.push_back({.kind = SemaEscapeProjectionKind::Field, .field = field});
                return;
            }

            case AstNodeId::IndexExpr:
            {
                const auto& index = node.cast<AstIndexExpr>();
                iterationProjection(sema, index.nodeExprRef, out, ok, depth + 1);
                if (!ok)
                    return;

                const SemaNodeView indexView = sema.viewConstant(index.nodeArgRef);
                if (indexView.hasConstant() && indexView.cst()->isInt() && indexView.cst()->getInt().fits64() && !indexView.cst()->getInt().isNegative())
                    out.components.push_back({.kind = SemaEscapeProjectionKind::ConstantIndex, .index = static_cast<uint64_t>(indexView.cst()->getInt().asI64())});
                else
                    out.components.push_back({.kind = SemaEscapeProjectionKind::AnyIndex});

                return;
            }

            default:
                ok = false;
        }
    }

    // Follow whole-variable aliases in the storage path. If syntax cannot provide
    // a path, retain only the root and clear outExact: an ambiguous empty path must
    // not be mistaken for a proven whole-owner access.
    void resolveIterationProjection(Sema& sema, AstNodeRef exprRef, SemaEscapeProjection& out, bool& outExact)
    {
        out.root = nullptr;
        out.components.clear();
        outExact = false;

        iterationProjection(sema, exprRef, out, outExact);
        if (!outExact || !out.root)
        {
            out.components.clear();
            out.root = rootStorageOf(sema, exprRef);
            outExact = false;
            return;
        }

        if (const SemaEscapeInfo* varInfo = sema.variableEscapeInfo(*out.root); varInfo && varInfo->isLocalBorrow() && varInfo->sourceVar)
            out.root = varInfo->sourceVar;
    }

    // Flag mutations at or below the iterated path. Mutating a broader shared owner
    // may touch unrelated state, so an ancestor receiver does not establish that
    // this collection changed and would produce false positives.
    bool iterationMutationHitsSource(const SemaEscapeProjection& source, bool sourceExact, const SemaEscapeProjection& receiver, bool receiverExact)
    {
        if (!source.root || source.root != receiver.root)
            return false;

        // Whole-variable iteration survives mutations inside individual elements, but
        // not a mutation of the collection itself. An unknown receiver path remains
        // conservatively flagged.
        if (source.components.empty())
            return !receiverExact || receiver.components.empty();

        // For a specific field, require reliable paths on both sides. Sharing an owner
        // does not prove that an unrelated receiver mutates the iterated collection.
        if (!sourceExact || !receiverExact)
            return false;

        if (source.components.size() > receiver.components.size())
            return false;

        for (size_t i = 0; i < source.components.size(); ++i)
        {
            const SemaEscapeProjectionComponent& cs = source.components[i];
            const SemaEscapeProjectionComponent& cr = receiver.components[i];
            if (cs.kind == SemaEscapeProjectionKind::AnyIndex || cr.kind == SemaEscapeProjectionKind::AnyIndex)
                continue;
            if (cs != cr)
                return false;
        }

        return true;
    }

    // Use parsed receiver syntax for field-path matching: resolved arguments may be
    // materialized addresses that lose the path. Invalid for non-method call shapes.
    AstNodeRef syntacticMethodReceiverRef(Sema& sema, AstNodeRef callRef)
    {
        // Raw AST ids preserve the parsed member access. viewZero would substitute
        // the callee and lose the receiver's field path.
        const AstNode& callNode = sema.node(callRef);
        if (!callNode.is(AstNodeId::CallExpr))
            return AstNodeRef::invalid();

        const AstNodeRef calleeRef = callNode.cast<AstCallExpr>().nodeExprRef;
        if (calleeRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& calleeNode = sema.node(calleeRef);
        if (calleeNode.is(AstNodeId::MemberAccessExpr))
            return calleeNode.cast<AstMemberAccessExpr>().nodeLeftRef;

        return AstNodeRef::invalid();
    }

    // Scan the whole declaration to include code after the current node and support
    // functions, test blocks and init/drop blocks through the same root.
    AstNodeRef currentFunctionDeclRef(Sema& sema)
    {
        const SymbolFunction* fn = sema.currentFunction();
        return fn ? fn->declNodeRef() : AstNodeRef::invalid();
    }

    // Use the smallest complete body: inline roots are complete before the caller's
    // substituted tree is. A nested function has its own lifetime boundary and must
    // take precedence over an enclosing expansion's restores and reads.
    AstNodeRef currentAnalysisBodyRef(Sema& sema)
    {
        const AstNodeRef currentDeclRef = currentFunctionDeclRef(sema);
        const auto*      inlinePayload  = SemaHelpers::effectiveInlinePayload(sema);
        if (!inlinePayload || inlinePayload->inlineRootRef.isInvalid())
            return currentDeclRef;

        for (uint32_t up = 0;; up++)
        {
            const AstNodeRef parentRef = sema.visit().parentNodeRef(up);
            if (parentRef.isInvalid())
                break;
            if (parentRef == currentDeclRef || parentRef == inlinePayload->inlineRootRef)
                return parentRef;
        }

        return inlinePayload->inlineRootRef;
    }

    // Treat non-const methods as structural mutations, excluding lifecycle and opVisit
    // hooks inserted by the compiler. Other methods may move or free receiver storage.
    bool isStructuralMutationCallee(Sema& sema, const SymbolFunction& calledFn)
    {
        if (!calledFn.isMethod() || calledFn.isConst())
            return false;

        const std::string_view view = calledFn.name(sema.ctx());
        return view != "opPostCopy" && view != "opPostMove" && view != "opDrop" && view != "opVisit";
    }

    // Views of the variable's own slot survive payload reallocation. A view into
    // storage of a different type (for example, string from String or *u8 from an
    // array buffer) follows the payload instead.
    bool viewAliasesVariableItself(Sema& sema, const SymbolVariable& viewVar, const SymbolVariable& sourceVar)
    {
        const TypeRef viewTypeRef = viewVar.typeRef();
        if (!viewTypeRef.isValid())
            return false;

        const TypeInfo& viewType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), viewTypeRef);
        if (viewType.isInterface() || viewType.isAny())
            return true;

        if (!viewType.isPointerOrReference())
            return false;

        const TypeRef pointeeTypeRef = unwrapAliasEnum(sema, viewType.payloadTypeRef());
        const TypeRef sourceTypeRef  = unwrapAliasEnum(sema, sourceVar.typeRef());
        return pointeeTypeRef.isValid() && pointeeTypeRef == sourceTypeRef;
    }

    // Judge local/global owners and parameter views created in this body, where
    // owned-field projections are known. Caller-only views are absent from flow state.
    bool isInvalidationJudgeableOwner(Sema& sema, const SymbolVariable& symVar)
    {
        return isLocalVariableStorage(sema, symVar) ||
               symVar.hasExtraFlag(SymbolVariableFlagsE::GlobalStorage) ||
               symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter);
    }

    // The storage a method call may change: its normalized signature root plus the
    // syntactic receiver path. Keeping the path is what distinguishes `.left.reserve()`
    // from `.right.reserve()` inside one receiver.
    bool mutatedReceiverProjection(Sema& sema, AstNodeRef callRef, SemaEscapeProjection& outProjection)
    {
        AstNodeRef projectedRef = syntacticMethodReceiverRef(sema, callRef);
        if (projectedRef.isInvalid())
        {
            SmallVector<ResolvedCallArgument> args;
            sema.appendResolvedCallArguments(callRef, args);
            for (const ResolvedCallArgument& arg : args)
            {
                if (arg.passKind == CallArgumentPassKind::InterfaceObject)
                    continue;

                projectedRef = argumentValueRef(sema, arg.argRef);
                break;
            }
        }

        if (projectedRef.isInvalid())
            return false;

        if (!storageProjection(sema, projectedRef, outProjection))
        {
            bool whole         = false;
            outProjection.root = storageRootVariable(sema, projectedRef, false, whole);
            outProjection.components.clear();
        }

        normalizeProjectionRoot(sema, outProjection);
        return outProjection.root != nullptr;
    }

    bool isLoopStatement(const AstNode& node)
    {
        return node.is(AstNodeId::WhileStmt) ||
               node.is(AstNodeId::ForStmt) ||
               node.is(AstNodeId::ForCStyleStmt) ||
               node.is(AstNodeId::ForeachStmt) ||
               node.is(AstNodeId::InfiniteLoopStmt);
    }

    bool hasUnconditionalGlobalResetBody(Sema& sema, const AstNodeRef assignmentRef)
    {
        const SymbolFunction* function = sema.currentFunction();
        const AstNodeRef      declRef  = function ? function->declNodeRef() : AstNodeRef::invalid();
        if (declRef.isInvalid() || sema.node(declRef).isNot(AstNodeId::FunctionDecl))
            return false;
        const AstNodeRef bodyRef = sema.node(declRef).cast<AstFunctionDecl>().nodeBodyRef;
        if (bodyRef.isInvalid())
            return false;
        const SourceCodeRange assignmentRange = sema.node(assignmentRef).codeRange(sema.ctx());

        const auto visit = [&](AstNodeRef ref, const AstNode& node) {
            if (ref != bodyRef && (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr)))
                return Ast::VisitResult::Skip;
            const bool abortingAssertion = node.is(AstNodeId::ErrorManagementExpr) && Token::isPresenceAssertion(sema.token(node.codeRef()).id);
            if (node.is(AstNodeId::IfStmt) || node.is(AstNodeId::IfVarDecl) || node.is(AstNodeId::SwitchStmt) ||
                node.is(AstNodeId::ConditionalExpr) || node.is(AstNodeId::NullCoalescingExpr) || isLoopStatement(node) ||
                node.is(AstNodeId::FailExpr) || node.is(AstNodeId::DeferStmt) ||
                node.is(AstNodeId::ErrorManagementStmt) || (node.is(AstNodeId::ErrorManagementExpr) && !abortingAssertion))
                return Ast::VisitResult::Stop;
            if (node.is(AstNodeId::ReturnStmt))
            {
                const SourceCodeRange returnRange = node.codeRange(sema.ctx());
                if (returnRange.srcView == assignmentRange.srcView && returnRange.offset < assignmentRange.offset)
                    return Ast::VisitResult::Stop;
            }
            return Ast::VisitResult::Continue;
        };

        return Ast::visit(sema.ast(), bodyRef, visit, 8192);
    }

    // Which alternative of one branch statement holds this position. Arms exclude each
    // other by construction, so at most one can contain it.
    size_t armContaining(std::span<const SourceCodeRange> arms, const SourceCodeRange& site)
    {
        for (size_t i = 0; i < arms.size(); ++i)
        {
            if (arms[i].srcView == site.srcView && site.offset >= arms[i].offset && site.offset < arms[i].offset + arms[i].len)
                return i;
        }

        return arms.size();
    }

    // Diagnostic codeRangeWithChildren stays on one line. To find a block's full
    // extent, inspect the furthest token carried by any descendant.
    SourceCodeRange subtreeRange(Sema& sema, AstNodeRef nodeRef)
    {
        SourceCodeRange result = sema.node(nodeRef).codeRange(sema.ctx());
        if (!result.srcView)
            return result;

        uint32_t first = result.offset;
        uint32_t last  = result.offset + result.len;

        const auto visit = [&](AstNodeRef, const AstNode& node) {
            const SourceCodeRange range = node.codeRange(sema.ctx());
            if (range.srcView == result.srcView)
            {
                first = std::min(first, range.offset);
                last  = std::max(last, range.offset + range.len);
            }
            return Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), nodeRef, visit, 8192);

        result.offset = first;
        result.len    = last > first ? last - first : result.len;

        return result;
    }

    bool sourceRangeContains(const SourceCodeRange& outer, const SourceCodeRange& inner)
    {
        return outer.srcView == inner.srcView &&
               inner.offset >= outer.offset &&
               inner.offset + inner.len <= outer.offset + outer.len;
    }

    // The clone that runs in place of a node whose code comes from the caller of a macro: the
    // expansion of the macro, or the code it injects. The written code is analyzed only there.
    AstNodeRef injectedCodeRef(Sema& sema, AstNodeRef nodeRef)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid() || resolvedRef == nodeRef)
            return AstNodeRef::invalid();
        if (sema.node(nodeRef).is(AstNodeId::CompilerInject))
            return resolvedRef;

        const auto* inlinePayload = SemaInline::expansionPayload(sema, resolvedRef);
        const bool  isMacro       = inlinePayload && inlinePayload->sourceFunction && inlinePayload->sourceFunction->attributes().hasMacroOrMixin();
        return isMacro ? resolvedRef : AstNodeRef::invalid();
    }

    // Where a variable is declared, for each one a macro declares: the call or the loop that expands
    // the macro. Its own position is in the source of the macro, away from the code that uses it.
    using MacroVariableSites = std::unordered_map<const AstNode*, SourceCodeRange>;

    MacroVariableSites collectMacroVariableSites(Sema& sema, AstNodeRef bodyRef)
    {
        struct Pending
        {
            AstNodeRef      nodeRef;
            SourceCodeRange writtenRange;
            SourceCodeRange site;
        };

        MacroVariableSites   result;
        SmallVector<Pending> worklist;
        worklist.push_back({.nodeRef = bodyRef});

        const auto bodySrcView = sema.node(bodyRef).codeRange(sema.ctx()).srcView;
        uint32_t   budget      = K_MACRO_SITE_BUDGET;
        while (!worklist.empty() && budget != 0)
        {
            budget--;
            const Pending pending = worklist.back();
            worklist.pop_back();

            const AstNode& node = sema.node(pending.nodeRef);
            if (pending.site.srcView && (node.is(AstNodeId::SingleVarDecl) || node.is(AstNodeId::MultiVarDecl)) &&
                !sourceRangeContains(pending.writtenRange, node.codeRange(sema.ctx())))
                result[&node] = pending.site;

            const AstNodeRef injectedRef = injectedCodeRef(sema, pending.nodeRef);
            if (injectedRef.isValid())
            {
                // A macro used by another macro is declared where the first one is expanded.
                Pending expansion = {.nodeRef = injectedRef, .writtenRange = pending.writtenRange, .site = pending.site};
                const SourceCodeRange range = node.codeRange(sema.ctx());
                if (node.isNot(AstNodeId::CompilerInject) && range.srcView == bodySrcView)
                {
                    expansion.writtenRange = subtreeRange(sema, pending.nodeRef);
                    expansion.site         = range;
                }

                worklist.push_back(expansion);
            }

            for (const AstNodeRef childRef : sema.ast().childrenOf(node))
                worklist.push_back({.nodeRef = childRef, .writtenRange = pending.writtenRange, .site = pending.site});
        }

        return result;
    }

    struct BackEdgeLoop
    {
        AstNodeRef      nodeRef;
        SourceCodeRange range;
    };

    void collectBackEdgeLoops(Sema& sema, AstNodeRef bodyRef, const SourceCodeRange& mutationRange, const SourceCodeRange& declarationRange, SmallVector<BackEdgeLoop>& outLoops)
    {
        const auto visit = [&](AstNodeRef nodeRef, const AstNode& node) {
            if (isLoopStatement(node))
            {
                const SourceCodeRange range = subtreeRange(sema, nodeRef);
                if (sourceRangeContains(range, mutationRange) && !sourceRangeContains(range, declarationRange))
                    outLoops.push_back({nodeRef, range});
            }
            return Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), bodyRef, visit, 8192);

        // The innermost loop takes its back edge first.
        std::ranges::sort(outLoops, [](const BackEdgeLoop& a, const BackEdgeLoop& b) { return a.range.len < b.range.len; });
    }

    // Branch arms exclude the condition, which executes before every alternative.
    void collectBranchArms(Sema& sema, AstNodeRef nodeRef, SmallVector<SourceCodeRange>& outArms)
    {
        outArms.clear();

        const AstNode& node   = sema.node(nodeRef);
        auto           addArm = [&](AstNodeRef armRef) {
            if (armRef.isValid())
                outArms.push_back(subtreeRange(sema, armRef));
        };

        if (node.is(AstNodeId::IfStmt))
        {
            const auto& stmt = node.cast<AstIfStmt>();
            addArm(stmt.nodeIfBlockRef);
            addArm(stmt.nodeElseBlockRef);
            return;
        }

        if (node.is(AstNodeId::IfVarDecl))
        {
            const auto& stmt = node.cast<AstIfVarDecl>();
            addArm(stmt.nodeIfBlockRef);
            addArm(stmt.nodeElseBlockRef);
            return;
        }

        if (node.is(AstNodeId::SwitchStmt))
        {
            for (const AstNodeRef childRef : sema.ast().childrenOf(node))
            {
                if (sema.node(childRef).is(AstNodeId::SwitchCaseStmt))
                    addArm(childRef);
            }
        }
    }

    // Sibling if/switch arms cannot read storage changed by each other in one pass.
    // Inside a loop, later iterations can connect those paths, so do not exempt them unless each
    // iteration takes the view again.
    bool positionsExcludeEachOther(Sema& sema, AstNodeRef bodyRef, const SourceCodeRange& mutationRange, const SourceCodeRange& readRange, const SourceCodeRange& declarationRange)
    {
        struct Pending
        {
            AstNodeRef nodeRef;
            bool       insideLoop = false;
        };

        SmallVector<Pending> worklist;
        worklist.push_back({bodyRef, false});

        uint32_t                     budget = 8192;
        SmallVector<SourceCodeRange> arms;

        while (!worklist.empty() && budget != 0)
        {
            budget--;
            const Pending pending = worklist.back();
            worklist.pop_back();
            if (pending.nodeRef.isInvalid())
                continue;

            const AstNode& node = sema.node(pending.nodeRef);
            if (!pending.insideLoop)
            {
                collectBranchArms(sema, pending.nodeRef, arms);
                if (arms.size() > 1)
                {
                    const size_t mutationArm = armContaining(arms.span(), mutationRange);
                    const size_t readArm     = armContaining(arms.span(), readRange);
                    if (mutationArm != arms.size() && readArm != arms.size() && mutationArm != readArm)
                        return true;
                }
            }

            const bool insideLoop = pending.insideLoop || (isLoopStatement(node) && !sourceRangeContains(subtreeRange(sema, pending.nodeRef), declarationRange));
            for (const AstNodeRef childRef : sema.ast().childrenOf(node))
                worklist.push_back({childRef, insideLoop});
        }

        return false;
    }

    // A mutation inside one branch cannot reach code after that branch in the same
    // iteration when the arm unconditionally continues, returns or becomes unreachable.
    // Inspect only direct statements after the statement containing the
    // mutation: an exit nested in another conditional is not unconditional.
    bool mutationArmExitsBeforeRead(Sema& sema, AstNodeRef bodyRef, const SourceCodeRange& mutationRange, const SourceCodeRange& readRange, const SourceCodeRange& declarationRange)
    {
        SourceCodeRange innermostLoop;
        SourceCodeRange innermostBreakable;

        const auto findInnermost = [&](AstNodeRef nodeRef, const AstNode& node) {
            if (isLoopStatement(node) || node.is(AstNodeId::SwitchStmt))
            {
                const SourceCodeRange range = subtreeRange(sema, nodeRef);
                if (sourceRangeContains(range, mutationRange))
                {
                    if (!innermostBreakable.srcView || range.len < innermostBreakable.len)
                        innermostBreakable = range;
                    if (isLoopStatement(node) && (!innermostLoop.srcView || range.len < innermostLoop.len))
                        innermostLoop = range;
                }
            }

            return Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), bodyRef, findInnermost, 8192);

        // A continue only makes the view safe when the targeted loop rebuilds it. A
        // return or unreachable statement ends the path outright, inside a loop or not.
        const bool loopRebuildsView = innermostLoop.srcView && sourceRangeContains(innermostLoop, declarationRange);

        bool                         exits = false;
        SmallVector<SourceCodeRange> arms;
        const auto                   findExit = [&](AstNodeRef nodeRef, const AstNode& node) {
            collectBranchArms(sema, nodeRef, arms);
            for (size_t armIndex = 0; armIndex < arms.size(); ++armIndex)
            {
                const SourceCodeRange& armRange = arms[armIndex];
                if (!sourceRangeContains(armRange, mutationRange) || sourceRangeContains(armRange, readRange))
                    continue;

                AstNodeRef armRef = AstNodeRef::invalid();
                for (const AstNodeRef childRef : sema.ast().childrenOf(node))
                {
                    if (sourceRangeContains(armRange, subtreeRange(sema, childRef)))
                    {
                        armRef = childRef;
                        break;
                    }
                }

                if (armRef.isInvalid())
                    continue;

                for (const AstNodeRef statementRef : sema.ast().childrenOf(armRef))
                {
                    const SourceCodeRange statementRange = subtreeRange(sema, statementRef);
                    if (statementRange.srcView != mutationRange.srcView || statementRange.offset <= mutationRange.offset)
                        continue;

                    const AstNode& statement = sema.node(statementRef);

                    // A break skips later reads inside its target, but a borrow may
                    // still be read after that loop or switch has ended.
                    exits = statement.is(AstNodeId::ReturnStmt) || statement.is(AstNodeId::UnreachableStmt) ||
                            (statement.is(AstNodeId::ContinueStmt) && loopRebuildsView) ||
                            (statement.is(AstNodeId::BreakStmt) && sourceRangeContains(innermostBreakable, readRange));
                    if (exits)
                        return Ast::VisitResult::Stop;
                }
            }

            return Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), bodyRef, findExit, 8192);
        return exits;
    }

    bool mutationFollowedByLoopExit(Sema& sema, AstNodeRef bodyRef, AstNodeRef callRef);

    // Whether 'targetRef' sits in the subtree under 'rootRef'.
    bool subtreeContains(Sema& sema, AstNodeRef rootRef, AstNodeRef targetRef)
    {
        bool       found = false;
        const auto visit = [&](AstNodeRef nodeRef, const AstNode&) {
            found = nodeRef == targetRef;
            return found ? Ast::VisitResult::Stop : Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), rootRef, visit, 4096);
        return found;
    }

    // Find the first read after a mutation; a preceding write refreshes the view.
    // afterRange identifies the file, while afterOffset excludes the call's arguments.
    // Scan the current iteration, then enclosing back edges from inner to outer.
    // Skip sibling arms unless another loop iteration can connect their paths.
    AstNodeRef firstReadAfter(Sema& sema, AstNodeRef bodyRef, AstNodeRef mutationRef, const SourceCodeRange& afterRange, uint32_t afterOffset, const SymbolVariable& symVar, const SourceCodeRange& declarationRange)
    {
        struct Occurrence
        {
            AstNodeRef      nodeRef;
            uint32_t        offset  = 0;
            bool            isWrite = false;
            uint32_t        phase   = 0;
            SourceCodeRange range;
        };

        SmallVector<BackEdgeLoop> backEdgeLoops;
        collectBackEdgeLoops(sema, bodyRef, afterRange, declarationRange, backEdgeLoops);

        SmallVector<Occurrence>                        found;
        SmallVector<std::pair<AstNodeRef, AstNodeRef>> worklist;
        worklist.push_back({bodyRef, AstNodeRef::invalid()});

        uint32_t budget = 16384;

        while (!worklist.empty() && budget != 0)
        {
            budget--;
            const auto [nodeRef, parentRef] = worklist.back();
            worklist.pop_back();
            if (nodeRef.isInvalid())
                continue;

            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::Identifier) && identifierVariable(sema, nodeRef) == &symVar)
            {
                const SourceCodeRange range = node.codeRange(sema.ctx());
                if (range.srcView == afterRange.srcView)
                {
                    uint32_t phase     = 0;
                    bool     candidate = range.offset >= afterOffset;
                    uint32_t offset    = range.offset;

                    // Assigning a mutation's result refreshes the view after the call,
                    // regardless of where the destination name appears in the source.
                    bool assignedFromMutation = false;
                    if (parentRef.isValid())
                    {
                        const AstNode& parent = sema.node(parentRef);
                        if (parent.is(AstNodeId::AssignStmt))
                        {
                            const AstAssignStmt& assign = parent.cast<AstAssignStmt>();
                            if (sema.resolvedNodeRef(assign.nodeLeftRef) == nodeRef && subtreeContains(sema, assign.nodeRightRef, mutationRef))
                            {
                                assignedFromMutation = true;
                                candidate            = true;
                                offset               = afterOffset;
                            }
                        }
                    }

                    if (range.offset < afterRange.offset && !assignedFromMutation)
                    {
                        for (uint32_t i = 0; i < backEdgeLoops.size32(); i++)
                        {
                            const BackEdgeLoop& loop = backEdgeLoops[i];
                            if (sourceRangeContains(loop.range, range) && !mutationFollowedByLoopExit(sema, loop.nodeRef, mutationRef))
                            {
                                phase     = i + 1;
                                candidate = true;
                                break;
                            }
                        }
                    }

                    // The destination of an assignment, or the name being declared, is
                    // where the view is refreshed rather than consumed.
                    bool isWrite = assignedFromMutation;
                    if (candidate && !isWrite && parentRef.isValid())
                    {
                        const AstNode& parent = sema.node(parentRef);
                        if (parent.is(AstNodeId::AssignStmt))
                            isWrite = sema.resolvedNodeRef(parent.cast<AstAssignStmt>().nodeLeftRef) == nodeRef;
                        else if (parent.is(AstNodeId::SingleVarDecl) || parent.is(AstNodeId::MultiVarDecl))
                            isWrite = true;
                    }

                    if (candidate)
                        found.push_back({nodeRef, offset, isWrite, phase, range});
                }
            }

            for (const AstNodeRef childRef : sema.ast().childrenOf(node))
            {
                worklist.push_back({childRef, nodeRef});
                const AstNodeRef injectedRef = injectedCodeRef(sema, childRef);
                if (injectedRef.isValid())
                    worklist.push_back({injectedRef, nodeRef});
            }
        }

        if (found.empty())
            return AstNodeRef::invalid();

        std::ranges::sort(found, [](const Occurrence& a, const Occurrence& b) {
            if (a.phase != b.phase)
                return a.phase < b.phase;

            return a.offset < b.offset;
        });

        // Unreachable occurrences establish neither a stale read nor a prior refresh.
        for (const Occurrence& occurrence : found)
        {
            if (positionsExcludeEachOther(sema, bodyRef, afterRange, occurrence.range, declarationRange))
                continue;
            if (occurrence.phase == 0 && mutationArmExitsBeforeRead(sema, bodyRef, afterRange, occurrence.range, declarationRange))
                continue;

            return occurrence.isWrite ? AstNodeRef::invalid() : occurrence.nodeRef;
        }

        return AstNodeRef::invalid();
    }

    // Direct payload views route to their owner unconditionally. Accessor results are
    // DeferredCall snapshots: retain guards until final summaries prove they read the
    // owner's payload. A weaker may-borrow summary also includes independent objects
    // holding back-references, which remain valid after the receiver reallocates.
    bool viewRoutesToStorage(Sema& sema, const SemaEscapeInfo& info, const SemaEscapeProjection& mutation, SmallVector4<SemaEscapeDeferredGuard>& outGuards, const SymbolVariable*& outBorrowedField)
    {
        SWC_ASSERT(mutation.root);
        const SymbolVariable& root = *mutation.root;
        outBorrowedField           = nullptr;

        // A local and a global owner are the same fault here: what moves is the payload,
        // and the view is stale from that moment whatever outlives what.
        if (info.kind == SemaEscapeKind::Local || info.kind == SemaEscapeKind::Static)
            return info.sourceVar == &root;

        // Views created here have exact paths into caller-owned receivers/parameters.
        // Match that path rather than all fields of 'me'. Replacing the carrier clears
        // viaOwnedPayload, detaching old-buffer copies from the new allocation.
        if (info.kind == SemaEscapeKind::Parameter)
        {
            if (info.sourceVar != &root || !info.viaOwnedPayload)
                return false;

            SemaEscapeProjection source;
            if (!ownedPayloadProjection(sema, info, source) || !projectionIsPrefixOf(mutation, source))
                return false;

            outBorrowedField = firstProjectionField(source);
            return true;
        }

        if (!info.isDeferredCallBorrow())
            return false;

        for (const auto& snapshot : info.deferredCalls)
        {
            if (!snapshot)
                continue;

            for (const SemaEscapeDeferredCheck& check : snapshot->checks)
            {
                if (check.borrowedVar != &root || !check.callee || check.indirect || check.viaStoredField)
                    continue;

                const SymbolVariable* mutationField = firstProjectionField(mutation);
                if (mutationField && check.borrowedPayloadField && mutationField != check.borrowedPayloadField)
                    continue;
                if (mutationField && check.argumentField && mutationField != check.argumentField)
                    continue;

                // Every call must preserve storage or expose its payload. The final
                // invalidation check also requires a payload accessor somewhere along
                // this route, once every callee summary has converged.
                for (const SemaEscapeDeferredGuard& guard : check.guards)
                    outGuards.push_back({guard.callee, guard.paramIndex, true, guard.indirect});

                outGuards.push_back({check.callee, check.paramIndex, true});
                outBorrowedField = check.borrowedPayloadField;
                return true;
            }
        }

        return false;
    }

    // A context value binds by implicit address-of and installs frame storage. Pointer
    // arguments install their pointee instead: a saved Swag.getContext() pointer names
    // runtime storage, so restoring it must not borrow the local pointer's slot.
    bool setContextInstallsFrameStorage(Sema& sema, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return false;

        bool                  whole = false;
        const SymbolVariable* root  = storageRootVariable(sema, argRef, false, whole);
        if (!root || !isLocalVariableStorage(sema, *root))
            return false;

        const TypeRef rootTypeRef = root->typeRef();
        if (!rootTypeRef.isValid())
            return false;

        const TypeInfo& rootType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), rootTypeRef);
        return !rootType.isPointerOrReference();
    }

    // Recognize a restoring setContext call, including deferred and end-of-block forms.
    // This structural check reports bodies that install frame storage without any
    // restore; it does not prove the correct context is restored on every path.
    bool functionRestoresContext(Sema& sema, AstNodeRef declRef, AstNodeRef exceptRef)
    {
        bool       restores = false;
        const auto visit    = [&](AstNodeRef nodeRef, const AstNode& node) {
            if (nodeRef != exceptRef &&
                node.is(AstNodeId::IntrinsicCallExpr) &&
                node.cast<AstIntrinsicCallExpr>().intrinsicId == TokenId::IntrinsicSetContext &&
                !setContextInstallsFrameStorage(sema, sema.ast().nthNode(node.cast<AstIntrinsicCallExpr>().spanChildrenRef, 0)))
            {
                restores = true;
                return Ast::VisitResult::Stop;
            }

            return Ast::VisitResult::Continue;
        };

        Ast::visit(sema.ast(), declRef, visit, 8192);
        return restores;
    }

    // Approximate a safe post-mutation exit by source order, which survives opVisit
    // expansion. A bounded worklist avoids deep recursion and substitution cycles.
    bool mutationFollowedByLoopExit(Sema& sema, AstNodeRef bodyRef, AstNodeRef callRef)
    {
        if (bodyRef.isInvalid() || callRef.isInvalid())
            return false;

        const SourceCodeRange callRange = sema.node(callRef).codeRange(sema.ctx());
        if (!callRange.srcView)
            return false;

        struct Pending
        {
            AstNodeRef nodeRef;
            bool       insideNestedBreakable = false;
        };

        SmallVector<Pending> worklist;
        worklist.push_back({bodyRef, false});

        uint32_t budget = 8192;

        while (!worklist.empty() && budget != 0)
        {
            budget--;
            const Pending pending = worklist.back();
            worklist.pop_back();
            const AstNodeRef nodeRef = pending.nodeRef;
            if (nodeRef.isInvalid())
                continue;

            const AstNode& node          = sema.node(nodeRef);
            const bool     exitsFunction = node.is(AstNodeId::ReturnStmt) || node.is(AstNodeId::UnreachableStmt);
            const bool     exitsThisLoop = node.is(AstNodeId::BreakStmt) && !pending.insideNestedBreakable;
            if (exitsFunction || exitsThisLoop)
            {
                const SourceCodeRange range = node.codeRange(sema.ctx());
                if (range.srcView == callRange.srcView && range.offset > callRange.offset)
                    return true;
            }

            const bool insideNestedBreakable = pending.insideNestedBreakable ||
                                               (nodeRef != bodyRef && (isLoopStatement(node) || node.is(AstNodeId::SwitchStmt)));
            for (const AstNodeRef childRef : sema.ast().childrenOf(node))
                worklist.push_back({childRef, insideNestedBreakable});
        }

        return false;
    }

    void addExternalBorrowEdge(Sema& sema, SymbolFunction& caller, const SymbolFunction& callee, SemaEscapeSummaryEdgeKind kind, uint32_t intoIndex = 0, uint32_t storedIndex = 0)
    {
        SemaEscapeSummaryEdge edge;
        edge.caller               = &caller;
        edge.callee               = &callee;
        edge.kind                 = kind;
        edge.callerIntoParamIndex = intoIndex;
        edge.callerParamIndex     = storedIndex;

        sema.compiler().addEscapeSummaryEdge(edge);
    }

    bool hasUnmodeledBorrowHook(Sema& sema, AstNodeRef ref, const AstNode& node)
    {
        // User-defined operations may call foreign functions omitted from dependency
        // lists. Inspect their payloads rather than infer native operator effects.
        switch (node.id())
        {
            case AstNodeId::AssignStmt:
            case AstNodeId::SingleVarDecl:
            case AstNodeId::MultiVarDecl:
            case AstNodeId::BinaryExpr:
            case AstNodeId::UnaryExpr:
            case AstNodeId::RelationalExpr:
            case AstNodeId::CastExpr:
            case AstNodeId::AsCastExpr:
            case AstNodeId::IndexExpr:
            case AstNodeId::IndexListExpr:
            case AstNodeId::IntrinsicCallExpr:
                return sema.hasSemaPayload(ref);

            default:
                return false;
        }
    }

    void computeExternalBorrowObservation(Sema& sema, SymbolFunction& fn, AstNodeRef bodyRef)
    {
        if (bodyRef.isInvalid() || fn.isForeign())
            return;

        fn.markBorrowEffectsComputed();

        // Include implicit lifecycle/operator calls. Read callee effects only at the
        // module fixpoint, after semantic workers finish computing their summaries.
        SmallVector<SymbolFunction*> dependencies;
        fn.appendCallDependencies(dependencies);
        fn.appendLifecycleEffectDependencies(dependencies);

        for (const SymbolFunction* callee : dependencies)
        {
            if (callee && callee != &fn)
                addExternalBorrowEdge(sema, fn, *callee, SemaEscapeSummaryEdgeKind::ExternalToExternal);
        }

        const auto visit = [&](AstNodeRef ref, const AstNode& node) {
            if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
                return Ast::VisitResult::Skip;

            if (hasUnmodeledBorrowHook(sema, ref, node))
                fn.markExternalBorrowObservation();

            if (const auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(ref))
            {
                if (lowering->runtimeSafetyMask)
                    fn.markExternalBorrowObservation();
                if (lowering->runtimeFunctionSymbol)
                    addExternalBorrowEdge(sema, fn, *lowering->runtimeFunctionSymbol, SemaEscapeSummaryEdgeKind::ExternalToExternal);
            }

            if (node.is(AstNodeId::Identifier))
            {
                const SymbolVariable* var = identifierVariable(sema, ref);
                if (var && (var->hasGlobalStorage() || var->isDeclaredThreadLocal()) &&
                    !sema.viewConstant(ref).hasConstant())
                    fn.markExternalBorrowObservation();
            }

            if (node.is(AstNodeId::CallExpr))
            {
                const SymbolFunction* callee = resolvedCallFunction(sema, ref, node.cast<AstCallExpr>().nodeExprRef);
                if (callee && !callee->hasInterfaceMethodSlot())
                    addExternalBorrowEdge(sema, fn, *callee, SemaEscapeSummaryEdgeKind::ExternalToExternal);
                else
                    fn.markExternalBorrowObservation();
            }

            if (node.is(AstNodeId::IntrinsicCallExpr) && Token::intrinsicObservesExternalBorrows(node.cast<AstIntrinsicCallExpr>().intrinsicId))
                fn.markExternalBorrowObservation();

            if (node.is(AstNodeId::FailExpr) || node.is(AstNodeId::ErrorManagementStmt) ||
                (node.is(AstNodeId::ErrorManagementExpr) && !Token::isPresenceAssertion(sema.token(node.codeRef()).id)))
                fn.markExternalBorrowObservation();
            return Ast::VisitResult::Continue;
        };

        if (!Ast::visit(sema.ast(), bodyRef, visit, 16384))
            fn.markExternalBorrowObservation();
    }

    // A must-clear proof for one exact parameter slot. It never subtracts an
    // already published summary bit: direct stores are delayed until this walk,
    // then observer guards can only add the bit back in the module fixpoint.
    class BorrowStoreRetention
    {
    public:
        BorrowStoreRetention(Sema& sema, SymbolFunction& fn, const SymbolFunction::PendingBorrowStore& store) :
            sema_(&sema),
            fn_(&fn),
            store_(&store)
        {
        }

        bool prove(AstNodeRef bodyRef)
        {
            if (!storageProjection(*sema_, store_->leftRef, slot_))
                return false;

            normalizeProjectionRoot(*sema_, slot_);
            if (!slot_.root || slot_.components.empty())
                return false;

            // Only builtin view assignments qualify. User-defined assignment,
            // conversion and cleanup can invoke observers before a clear takes effect.
            const TypeRef slotType = expressionTypeRef(*sema_, store_->leftRef);
            if (!isDirectBorrowCarrier(*sema_, slotType) || hasOwningLifecycle(*sema_, slotType))
                return false;

            for (const auto& component : slot_.components)
            {
                if (component.kind == SemaEscapeProjectionKind::AnyIndex)
                    return false;
            }

            // A destructor can reinstall an alias after the explicit clear. Until
            // cleanup effects have field paths, keep such bodies conservative.
            for (const SymbolVariable* local : fn_->localVariables())
            {
                if (local && hasOwningLifecycle(*sema_, local->typeRef()))
                    return false;
            }

            State state;
            walk(bodyRef, state);
            if (!valid_ || !sawStore_ || (state.reachable && state.live))
                return false;

            // Implicit initialization and lifecycle calls need not have a source
            // call node. Their position is not recorded here, so guard the whole
            // proof with their final effects, including imported foreign helpers.
            SmallVector<SymbolFunction*> dependencies;
            fn_->appendLifecycleEffectDependencies(dependencies);
            for (const SymbolFunction* callee : dependencies)
            {
                if (callee && callee != fn_)
                    addExternalBorrowEdge(*sema_, *fn_, *callee, SemaEscapeSummaryEdgeKind::ExternalToPair, store_->intoIndex, store_->storedIndex);
            }

            for (const auto& observer : observers_)
                addExternalBorrowEdge(*sema_, *fn_, *observer.first, observer.second ? SemaEscapeSummaryEdgeKind::ExternalToPair : SemaEscapeSummaryEdgeKind::RetentionToPair, store_->intoIndex, store_->storedIndex);

            return true;
        }

    private:
        struct State
        {
            bool live      = false;
            bool reachable = true;
        };

        struct Deferred
        {
            AstNodeRef       bodyRef;
            AstModifierFlags flags;
        };

        struct WalkDepth
        {
            explicit WalkDepth(uint32_t& value) :
                value(&value)
            {
                ++*this->value;
            }

            ~WalkDepth() { --*value; }

            uint32_t* value;
        };

        bool spend()
        {
            if (!budget_ || depth_ >= 128)
                valid_ = false;
            else
                --budget_;

            return valid_;
        }

        bool projection(AstNodeRef ref, SemaEscapeProjection& result)
        {
            if (!storageProjection(*sema_, ref, result))
                return false;

            normalizeProjectionRoot(*sema_, result);
            return true;
        }

        bool exactSlot(const SemaEscapeProjection& value) const
        {
            return slot_.root == value.root && slot_.components == value.components;
        }

        bool overlaps(const SemaEscapeProjection& value) const
        {
            return projectionIsPrefixOf(slot_, value) || projectionIsPrefixOf(value, slot_);
        }

        void call(AstNodeRef ref, const AstCallExpr& node, State& state)
        {
            const SymbolFunction* callee = resolvedCallFunction(*sema_, ref, node.nodeExprRef);
            if (!callee || callee->hasInterfaceMethodSlot())
            {
                // Before the store an opaque call can return or retain an alias;
                // after it, the same alias can reinstall the previously copied value.
                valid_ = false;
            }
            else
            {
                if (typeCanCarryBorrowImpl(*sema_, callee->returnTypeRef()))
                    valid_ = false;

                const std::pair<const SymbolFunction*, bool> guard{callee, state.live};
                if (std::ranges::find(observers_, guard) == observers_.end())
                    observers_.push_back(guard);
            }

            const AstNodeRef receiver = syntacticMethodReceiverRef(*sema_, ref);
            if (receiver.isValid())
                expression(receiver, state, true);
            else if (!callee)
                expression(node.nodeExprRef, state);

            SmallVector<AstNodeRef> arguments;
            node.collectArguments(arguments, sema_->ast());
            for (const AstNodeRef argument : arguments)
                expression(argument, state, true);
        }

        bool plainProjection(AstNodeRef root, bool live)
        {
            SmallVector<AstNodeRef> pending;
            pending.push_back(root);

            while (!pending.empty() && spend())
            {
                const AstNodeRef ref = pending.back();
                pending.pop_back();
                if (ref.isInvalid())
                    continue;

                const AstNode& node = sema_->node(ref);

                // Projection normalization strips casts and follows substituted
                // nodes. It proves identity, not that evaluating that path is inert.
                if (node.is(AstNodeId::CallExpr) || hasUnmodeledBorrowHook(*sema_, ref, node))
                    return false;

                if (live && lowersToRuntimeCall(ref))
                    return false;

                node.collectChildrenFromAst(pending, sema_->ast());
            }

            return valid_;
        }

        // A safety check or a runtime helper runs code the walk does not see.
        bool lowersToRuntimeCall(AstNodeRef ref) const
        {
            const auto* lowering = sema_->loweringPayload<CodeGenLoweringPayload>(ref);
            return lowering && (lowering->runtimeSafetyMask || lowering->runtimeFunctionSymbol);
        }

        void expression(AstNodeRef ref, State& state, bool callArgument = false)
        {
            if (ref.isInvalid() || !spend())
                return;

            const WalkDepth depth(depth_);
            const AstNode&  node = sema_->node(ref);
            if (hasUnmodeledBorrowHook(*sema_, ref, node))
                valid_ = false;

            if (state.live && lowersToRuntimeCall(ref))
                valid_ = false;

            if (node.is(AstNodeId::CallExpr))
            {
                call(ref, node.cast<AstCallExpr>(), state);
                return;
            }

            SemaEscapeProjection value;
            if (projection(ref, value))
            {
                if (!plainProjection(ref, state.live))
                {
                    valid_ = false;
                    return;
                }

                if (value.root == slot_.root)
                {
                    // Reading the whole receiver can create an alias even before
                    // the store. Disjoint fields do not expose this slot.
                    if ((!callArgument && (value.components.empty() || typeCanCarryBorrowImpl(*sema_, expressionTypeRef(*sema_, ref)))) ||
                        (state.live && overlaps(value)))
                        valid_ = false;

                    return;
                }

                if (value.root &&
                    ((value.root->hasGlobalStorage() && !sema_->viewConstant(ref).hasConstant()) ||
                     (!callArgument && signatureParameterFor(*sema_, *value.root) && isDirectBorrowCarrier(*sema_, value.root->typeRef()))))
                    valid_ = false;

                // A projection's index can itself call code; only a field-only
                // path is safe to stop walking here.
                if (std::ranges::all_of(value.components, [](const auto& c) { return c.kind == SemaEscapeProjectionKind::Field; }))
                    return;
            }

            if (state.live && node.is(AstNodeId::IntrinsicCallExpr) && Token::intrinsicObservesExternalBorrows(node.cast<AstIntrinsicCallExpr>().intrinsicId))
                valid_ = false;

            if (node.is(AstNodeId::ErrorManagementExpr) || node.is(AstNodeId::ErrorManagementStmt) || node.is(AstNodeId::FailExpr))
            {
                if (state.live)
                    valid_ = false;
            }

            if (node.is(AstNodeId::ReturnStmt) || node.is(AstNodeId::DeferStmt) || node.is(AstNodeId::AssignStmt) ||
                node.is(AstNodeId::BreakStmt) || node.is(AstNodeId::ContinueStmt) || node.is(AstNodeId::ScopedBreakStmt))
            {
                // These are only legal in the structured walker, never hidden
                // inside a loop/expansion that the proof treats as an expression.
                valid_ = false;
                return;
            }

            for (const AstNodeRef child : sema_->ast().childrenOf(node))
                expression(child, state, callArgument);
        }

        void unwind(State& state, size_t first, bool failed)
        {
            const auto saved = defers_;
            for (size_t i = saved.size(); i > first && valid_; --i)
            {
                const Deferred action = saved[i - 1];
                if ((action.flags.has(AstModifierFlagsE::Fail) && !failed) ||
                    (action.flags.has(AstModifierFlagsE::NoFail) && failed))
                    continue;

                defers_.resize(i - 1);
                ++cleanupDepth_;
                scoped(action.bodyRef, state);
                --cleanupDepth_;
            }

            defers_ = saved;
        }

        void block(const AstNode& node, State& state)
        {
            const size_t first = defers_.size();

            for (const AstNodeRef child : sema_->ast().childrenOf(node))
            {
                if (state.reachable && valid_)
                    walk(child, state);
            }

            if (state.reachable)
                unwind(state, first, false);

            defers_.resize(first);
        }

        void scoped(AstNodeRef ref, State& state)
        {
            const size_t first = defers_.size();
            walk(ref, state);
            if (state.reachable)
                unwind(state, first, false);

            defers_.resize(first);
        }

        void branches(AstNodeRef condition, AstNodeRef yesRef, AstNodeRef noRef, State& state)
        {
            expression(condition, state);

            State yes = state;
            State no  = state;
            scoped(yesRef, yes);
            scoped(noRef, no);

            state.live      = (yes.reachable && yes.live) || (no.reachable && no.live);
            state.reachable = yes.reachable || no.reachable;
        }

        void walk(AstNodeRef ref, State& state)
        {
            if (ref.isInvalid() || !state.reachable || !spend())
                return;

            const WalkDepth depth(depth_);
            const AstNode&  node = sema_->node(ref);
            if (hasUnmodeledBorrowHook(*sema_, ref, node))
                valid_ = false;

            if (state.live && lowersToRuntimeCall(ref))
                valid_ = false;

            switch (node.id())
            {
                case AstNodeId::FunctionBody:
                case AstNodeId::EmbeddedBlock:
                case AstNodeId::TopLevelBlock:
                case AstNodeId::SwitchCaseBody:
                case AstNodeId::ElseStmt:
                case AstNodeId::ElseIfStmt:
                    block(node, state);
                    return;

                case AstNodeId::AssignStmt:
                {
                    if (const auto* payload = sema_->semaPayload<AssignSpecOpPayload>(ref))
                    {
                        if (payload->calledFn)
                        {
                            valid_ = false;
                            return;
                        }
                    }

                    const auto&          assign = node.cast<AstAssignStmt>();
                    SemaEscapeProjection left;
                    const bool           writesSlot = projection(assign.nodeLeftRef, left) && exactSlot(left);
                    if (writesSlot && !plainProjection(assign.nodeLeftRef, state.live))
                        valid_ = false;

                    expression(assign.nodeRightRef, state, writesSlot);
                    if (writesSlot)
                    {
                        const SemaNodeView right = sema_->viewConstant(assign.nodeRightRef);
                        state.live               = !right.hasConstant() || !right.cst()->isNullValue(sema_->ctx());
                        if (ref == store_->nodeRef || assign.nodeLeftRef == store_->leftRef)
                            sawStore_ = true;

                        return;
                    }

                    expression(assign.nodeLeftRef, state);
                    return;
                }

                case AstNodeId::IfStmt:
                {
                    const auto& branch = node.cast<AstIfStmt>();
                    branches(branch.nodeConditionRef, branch.nodeIfBlockRef, branch.nodeElseBlockRef, state);
                    return;
                }

                case AstNodeId::IfVarDecl:
                {
                    const auto& branch = node.cast<AstIfVarDecl>();
                    expression(branch.nodeVarRef, state);
                    branches(branch.nodeWhereRef, branch.nodeIfBlockRef, branch.nodeElseBlockRef, state);
                    return;
                }

                case AstNodeId::DeferStmt:
                {
                    const auto& deferred = node.cast<AstDeferStmt>();
                    defers_.push_back({deferred.nodeBodyRef, deferred.modifierFlags});
                    return;
                }

                case AstNodeId::ReturnStmt:
                case AstNodeId::FailExpr:
                {
                    if (cleanupDepth_)
                    {
                        valid_ = false;
                        return;
                    }

                    const bool failed = node.is(AstNodeId::FailExpr);
                    expression(failed ? node.cast<AstFailExpr>().nodeExprRef : node.cast<AstReturnStmt>().nodeExprRef, state);
                    if (failed && state.live)
                        valid_ = false;

                    unwind(state, 0, failed);
                    if (state.live)
                        valid_ = false;

                    state.reachable = false;
                    return;
                }

                case AstNodeId::FunctionDecl:
                case AstNodeId::FunctionExpr:
                case AstNodeId::ClosureExpr:
                    // Inspect captures conservatively, including aliases created
                    // before the slot becomes live; do not execute their bodies.
                    expression(ref, state);
                    return;

                case AstNodeId::SwitchStmt:
                case AstNodeId::BreakStmt:
                case AstNodeId::ScopedBreakStmt:
                case AstNodeId::ContinueStmt:
                case AstNodeId::UnreachableStmt:
                    valid_ = false;
                    return;

                default:
                    // In particular, a polling loop with no stores or exits cannot
                    // retain a new alias. Unknown loop control is rejected by the
                    // expression walker; an explicit clear after the loop still kills.
                    expression(ref, state);
                    return;
            }
        }

        Sema*           sema_;
        SymbolFunction* fn_;

        const SymbolFunction::PendingBorrowStore* store_;

        SemaEscapeProjection slot_;

        std::vector<Deferred> defers_;

        std::vector<std::pair<const SymbolFunction*, bool>> observers_;

        uint32_t budget_       = 16384;
        uint32_t cleanupDepth_ = 0;
        uint32_t depth_        = 0;

        bool valid_    = true;
        bool sawStore_ = false;
    };

}

void SemaEscapeInfo::markStoredFieldBorrow()
{
    viaStoredField = true;

    // A copied field keeps its lifetime bounds, but no longer aliases the slot
    // used to read it. Clone shared snapshots so other aliases and flow branches
    // retain their own storage route.
    for (auto& snapshot : deferredCalls)
    {
        if (!snapshot)
            continue;

        auto copied = std::make_shared<SemaEscapeDeferredCallSnapshot>(*snapshot);
        for (auto& check : copied->checks)
            check.viaStoredField = true;

        for (auto& edge : copied->edges)
            edge.viaStoredField = true;

        snapshot = std::move(copied);
    }
}

void SemaEscapeInfo::markSelectedReturnField(const SymbolVariable& field, TypeRef carrierType)
{
    for (auto& snapshot : deferredCalls)
    {
        if (!snapshot)
            continue;

        auto copied = std::make_shared<SemaEscapeDeferredCallSnapshot>(*snapshot);
        for (auto& check : copied->checks)
        {
            // Only the first field of an opaque result is described by this summary.
            // A later member selection cannot reuse its first-field provenance.
            if (check.selectedCarrierType.isValid())
            {
                check.selectedReturnField = nullptr;
            }
            else
            {
                check.selectedReturnField = &field;
                check.selectedCarrierType = carrierType;
            }
        }
        snapshot = std::move(copied);
    }
}

namespace SemaEscape
{
    void finalizeBorrowStores(Sema& sema, SymbolFunction& fn, AstNodeRef bodyRef)
    {
        computeExternalBorrowObservation(sema, fn, bodyRef);

        for (const auto& store : fn.takePendingBorrowStores())
        {
            if (store.indirect || !BorrowStoreRetention(sema, fn, store).prove(bodyRef))
                fn.addStoresIntoParam(store.intoIndex, store.storedIndex, store.indirect);
        }
    }

    Result checkVariableInitializer(Sema& sema, const SymbolVariable& symVar, AstNodeRef initRef, TypeRef targetTypeRef)
    {
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter) || symVar.isClosureCapture())
        {
            sema.clearVariableEscapeInfo(symVar);
            return Result::Continue;
        }

        if (!typeCanCarryBorrowImpl(sema, targetTypeRef))
        {
            sema.clearVariableEscapeInfo(symVar);
            return Result::Continue;
        }

        // A copy temporary cannot escape at its construction. Retain the shallow
        // fields' provenance and judge their eventual use, just as for a local copy.
        if (isExplicitCopyStorage(sema, symVar))
        {
            SmallVector<AggregateBorrowBinding> bindings;
            if (collectAggregateBorrows(sema, bindings, {.root = &symVar}, initRef, targetTypeRef))
            {
                for (const auto& binding : bindings)
                    sema.setProjectionEscapeInfo(binding.projection, binding.info);
            }
            else
            {
                uint32_t budget = K_EXPR_BUDGET;
                sema.setVariableEscapeInfo(symVar, expressionEscapeInfoWithTarget(sema, initRef, targetTypeRef, budget));
            }

            return Result::Continue;
        }

        SWC_RESULT(checkTemporaryOutcomes(sema, &symVar, initRef, initRef, "an initializer"));

        bool aggregateHandled = false;
        SWC_RESULT(bindAggregateProjections(sema, aggregateHandled, {.root = &symVar}, initRef, targetTypeRef, "an initializer"));
        if (aggregateHandled)
            return Result::Continue;

        uint32_t       budget = K_EXPR_BUDGET;
        SemaEscapeInfo info   = expressionEscapeInfoWithTarget(sema, initRef, targetTypeRef, budget);
        if (!info.hasBorrow())
        {
            // Indirect callbacks can return heap/global/caller storage. Keep that unknown
            // pointee provenance so writes through a local binding are not treated as frame-local.
            if (isLocalVariableStorage(sema, symVar) && isDirectBorrowCarrier(sema, targetTypeRef) && isIndirectCallResult(sema, initRef))
            {
                SemaEscapeInfo opaquePointee;
                opaquePointee.kind      = SemaEscapeKind::Unknown;
                opaquePointee.sourceRef = initRef;
                opaquePointee.typeRef   = targetTypeRef;
                sema.setVariableEscapeInfo(symVar, opaquePointee);
                return Result::Continue;
            }

            if (variableInitializerCanEscape(symVar))
            {
                // A retval initializer propagates through the return summary.
                const DeferredCallUse use = symVar.hasExtraFlag(SymbolVariableFlagsE::RetVal) ? DeferredCallUse::Return : DeferredCallUse::Store;
                recordDeferredCallBorrow(sema, initRef, initRef, "an initializer", use, true);
                sema.clearVariableEscapeInfo(symVar);
            }
            else if (isLocalVariableStorage(sema, symVar))
            {
                // 'let p = f(&v)': the local may borrow the call's arguments - capture
                // them now, judge only if 'p' later escapes.
                bindDeferredCallBorrow(sema, symVar, initRef, "an initializer");
            }
            else
            {
                sema.clearVariableEscapeInfo(symVar);
            }

            return Result::Continue;
        }

        // A borrow of a temporary outlives it as soon as it is bound to a variable.
        // The locals of the expansion that took it as an argument live within the enclosing
        // statement, exactly like the temporary itself: nothing escapes there, but the
        // expansion can still return the borrow to the caller's own binding.
        if (info.isTemporaryBorrow() && !isExpandedArgument(symVar) && !isTemporaryAliveFor(sema, info, symVar))
        {
            sema.clearVariableEscapeInfo(symVar);
            return reportBorrowEscape(sema, initRef, info, "an initializer");
        }

        settleTemporaryCallBorrows(sema, info, &symVar, initRef, "an initializer");

        // A parameter borrow in retval storage feeds the return summary, like 'return param'.
        if (info.kind == SemaEscapeKind::Parameter && symVar.hasExtraFlag(SymbolVariableFlagsE::RetVal))
        {
            SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn)
                addReturnBorrowOrigins(sema, *currentFn, info);
        }

        if (info.sourceVar == &symVar)
            sema.clearVariableEscapeInfo(symVar);
        else if (isLocalVariableStorage(sema, symVar) || (info.isTemporaryBorrow() && isExpandedArgument(symVar)))
            sema.setVariableEscapeInfo(symVar, info);
        else if ((info.isLocalBorrow() || info.isMaterializedBorrow()) && variableInitializerCanEscape(symVar))
            return reportBorrowEscape(sema, initRef, info, "an initializer");
        else
            sema.clearVariableEscapeInfo(symVar);

        return Result::Continue;
    }

    namespace
    {
        // Global-only snapshots track payload invalidation, not frame borrows. Treating
        // them as local-derived storage would hide escapes through global buffers.
        bool deferredCallCarriesFrameBorrow(const SemaEscapeInfo& info)
        {
            for (const auto& snapshot : info.deferredCalls)
            {
                if (!snapshot)
                    continue;
                if (!snapshot->edges.empty())
                    return true;

                for (const SemaEscapeDeferredCheck& check : snapshot->checks)
                {
                    if (!check.staticSource)
                        return true;
                }
            }

            return false;
        }

        // Stores through pointers derived from frame-local storage remain self-references
        // inside the frame. Parameter/global pointers and unknown opaque pointers may
        // reach longer-lived storage, so their destinations still require escape checks.
        bool destinationBaseIsFrameLocalPointer(Sema& sema, AstNodeRef leftRef)
        {
            AstNodeRef ref   = sema.resolvedNodeRef(leftRef);
            uint32_t   guard = 8;
            while (ref.isValid() && guard--)
            {
                const AstNode& node = sema.node(ref);
                if (node.is(AstNodeId::MemberAccessExpr))
                {
                    ref = sema.resolvedNodeRef(node.cast<AstMemberAccessExpr>().nodeLeftRef);
                    continue;
                }

                if (node.is(AstNodeId::IndexExpr))
                {
                    ref = sema.resolvedNodeRef(node.cast<AstIndexExpr>().nodeExprRef);
                    continue;
                }

                break;
            }

            const SymbolVariable* baseVar = ref.isValid() ? identifierVariable(sema, ref) : nullptr;
            if (!baseVar)
                return false;

            const SemaEscapeInfo* info = sema.variableEscapeInfo(*baseVar);
            if (!info)
                return false;
            if (info->isLocalBorrow())
                return true;

            return info->isDeferredCallBorrow() && deferredCallCarriesFrameBorrow(*info);
        }
    }

    namespace
    {
        // 'owner.field = node' with a field marked 'Swag.Owns' hands the pointee to the
        // owner. A local that still names it is from then on what a read of the field
        // would be: a view of the owner, so returning it tells callers the result dies
        // with the owner, and a later release in the same body invalidates it.
        void adoptPointeeOfOwningField(Sema& sema, AstNodeRef leftRef, AstNodeRef rightRef)
        {
            const AstNodeRef leftResolvedRef = sema.resolvedNodeRef(leftRef);
            if (leftResolvedRef.isInvalid() || sema.node(leftResolvedRef).isNot(AstNodeId::MemberAccessExpr))
                return;

            const SymbolVariable* field = identifierVariable(sema, leftResolvedRef);
            if (!field || !field->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                return;

            const AstNodeRef rightResolvedRef = sema.resolvedNodeRef(rightRef);
            if (rightResolvedRef.isInvalid() || sema.node(rightResolvedRef).isNot(AstNodeId::Identifier))
                return;

            const SymbolVariable* pointerVar = identifierVariable(sema, rightResolvedRef);
            if (!pointerVar || !isLocalVariableStorage(sema, *pointerVar) || pointerVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
                return;

            const SymbolVariable* ownedRoot = ownedPayloadStorageRootAt(sema, leftResolvedRef, false, 0);
            if (!ownedRoot)
                return;

            const SymbolVariable* sigParam = signatureParameterFor(sema, *ownedRoot);
            const SymbolVariable& ownerVar = sigParam ? *sigParam : *ownedRoot;

            SemaEscapeInfo ownedInfo = variableStorageInfo(sema, ownerVar, leftResolvedRef, pointerVar->typeRef());
            if (!ownedInfo.hasBorrow())
                return;

            if (ownedInfo.kind == SemaEscapeKind::Local && ownerVar.hasExtraFlag(SymbolVariableFlagsE::Parameter))
                ownedInfo.kind = SemaEscapeKind::Parameter;
            if (ownedInfo.kind == SemaEscapeKind::Parameter)
                setParameterOrigin(sema, ownedInfo, ownerVar);

            ownedInfo.typeRef         = pointerVar->typeRef();
            ownedInfo.viaOwnedPayload = true;
            sema.setVariableEscapeInfo(*pointerVar, ownedInfo);
        }
    }

    Result applyAssignment(Sema& sema, AstNodeRef leftRef, AstNodeRef rightRef)
    {
        const TypeRef targetTypeRef = destinationTypeRef(sema, leftRef);

        bool                  wholeVariable = false;
        const SymbolVariable* dstVar        = storageRootVariable(sema, leftRef, true, wholeVariable);

        if (dstVar && dstVar->hasGlobalStorage() && dstVar->typeRef().isValid())
        {
            const TypeInfo& globalType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstVar->typeRef());
            if (globalType.isPointerOrReference())
                if (SymbolFunction* function = sema.currentFunction())
                {
                    function->addWrittenGlobal(*dstVar);
                    if (hasUnconditionalGlobalResetBody(sema, rightRef))
                    {
                        uint32_t             budget = K_EXPR_BUDGET;
                        const SemaEscapeInfo source = expressionEscapeInfoWithTarget(sema, rightRef, dstVar->typeRef(), budget);
                        if (!source.hasBorrow())
                            function->addResetGlobalCandidate(*dstVar);
                        else
                            function->removeResetGlobalCandidate(*dstVar);
                    }
                    else
                        function->removeResetGlobalCandidate(*dstVar);
                }
        }

        SemaEscapeProjection projection;
        bool                 hasProjection = dstVar && storageProjection(sema, leftRef, projection) && projection.root == dstVar && !projection.components.empty();
        if (!hasProjection &&
            storageProjection(sema, leftRef, projection) &&
            projection.root &&
            !projection.components.empty() &&
            isLocalVariableStorage(sema, *projection.root) &&
            localProjectionRootCanReceiveLocalStore(sema, *projection.root))
        {
            dstVar        = projection.root;
            wholeVariable = false;
            hasProjection = true;
        }

        SemaEscapeProjection replacedProjection;
        if (storageProjection(sema, leftRef, replacedProjection) && replacedProjection.root && !replacedProjection.components.empty())
        {
            markWrittenParameterField(sema, replacedProjection);
            const bool writesWholeCarrier = targetTypeRef.isValid() &&
                                            sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), targetTypeRef).isStruct() &&
                                            std::ranges::none_of(replacedProjection.components, [](const SemaEscapeProjectionComponent& component) {
                                                return component.kind == SemaEscapeProjectionKind::Field;
                                            });
            if (writesWholeCarrier && !markWrittenParameterCarrier(sema, *replacedProjection.root, targetTypeRef))
            {
                // Do not export a complete empty write set when an aggregate store
                // through a carrier could not be tied back to its parameter.
                if (SymbolFunction* function = sema.currentFunction())
                    function->suppressInferredFreedParamFields();
            }
            detachReplacedOwnedPayloadViews(sema, replacedProjection, targetTypeRef);
        }
        else if (!hasProjection && dstVar)
            markWrittenParameterCarrier(sema, *dstVar, targetTypeRef);

        // A store through a destination that provably stays in this frame (a self-reference
        // through a local-derived pointer) never escapes, whatever borrow it carries.
        const bool destStaysInFrame = destinationBaseIsFrameLocalPointer(sema, leftRef);

        if (isDirectBorrowCarrier(sema, targetTypeRef) && !destStaysInFrame && (!dstVar || !isLocalVariableStorage(sema, *dstVar)))
        {
            bool                  sourceWhole = false;
            const SymbolVariable* sourceVar   = storageRootVariable(sema, rightRef, false, sourceWhole);
            if (sourceVar && sourceWhole && isLocalVariableStorage(sema, *sourceVar) && sourceVar->typeRef().isValid() &&
                SemaHelpers::isByValueAggregateType(sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceVar->typeRef())))
            {
                SemaEscapeInfo info;
                info.kind      = SemaEscapeKind::Local;
                info.sourceVar = sourceVar;
                info.sourceRef = rightRef;
                info.typeRef   = targetTypeRef;

                return reportBorrowEscape(sema, leftRef, info, "an assignment");
            }
        }

        if (!typeCanCarryBorrowImpl(sema, targetTypeRef))
        {
            if (dstVar)
            {
                if (hasProjection)
                    sema.clearProjectionEscapeInfo(projection);
                else if (wholeVariable)
                    sema.clearVariableEscapeInfo(*dstVar);
            }

            return Result::Continue;
        }

        SWC_RESULT(checkTemporaryOutcomes(sema, dstVar, rightRef, leftRef, "an assignment"));

        if (dstVar)
        {
            bool                       aggregateHandled = false;
            const SemaEscapeProjection destination      = hasProjection ? projection : SemaEscapeProjection{.root = dstVar};
            SWC_RESULT(bindAggregateProjections(sema, aggregateHandled, destination, rightRef, targetTypeRef, "an assignment"));
            if (aggregateHandled)
                return Result::Continue;
        }

        uint32_t       budget = K_EXPR_BUDGET;
        SemaEscapeInfo info   = expressionEscapeInfoWithTarget(sema, rightRef, targetTypeRef, budget);
        if (!info.hasBorrow())
            info = directTargetStorageBorrowInfo(sema, rightRef, targetTypeRef);

        // A node made by a helper still carries that call's pending borrow; the store
        // settles whose it is.
        if (!info.hasBorrow() || info.isDeferredCallBorrow())
            adoptPointeeOfOwningField(sema, leftRef, rightRef);

        if (!info.hasBorrow())
        {
            // Defer external destinations to final callee summaries. Only globals are
            // provably durable; dereferences and parameter roots may reach caller-frame
            // storage. Retval destinations propagate through the return summary.
            if (!dstVar || !isLocalVariableStorage(sema, *dstVar))
            {
                const DeferredCallUse use = dstVar && dstVar->hasExtraFlag(SymbolVariableFlagsE::RetVal) ? DeferredCallUse::Return : DeferredCallUse::Store;
                recordDeferredCallBorrow(sema, rightRef, leftRef, "an assignment", use, dstVar && dstVar->hasExtraFlag(SymbolVariableFlagsE::GlobalStorage));
                if (dstVar)
                {
                    if (hasProjection)
                        sema.clearProjectionEscapeInfo(projection);
                    else if (wholeVariable)
                        sema.clearVariableEscapeInfo(*dstVar);
                }
            }
            else if (wholeVariable)
            {
                // 'p = f(&v)' into a local: same deferred capture as an initializer.
                bindDeferredCallBorrow(sema, *dstVar, rightRef, "an assignment");
            }
            else if (hasProjection)
                bindDeferredCallBorrow(sema, *dstVar, rightRef, "an assignment", &projection);

            return Result::Continue;
        }

        // Storing a parameter borrow in a global feeds the stores summary for callers
        // to check against actual arguments. Parameter-rooted destinations have unknown
        // relative lifetimes and need a pair summary instead of this global rule.
        if (info.kind == SemaEscapeKind::Parameter && dstVar && dstVar->hasExtraFlag(SymbolVariableFlagsE::GlobalStorage))
        {
            SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn)
                addStoredBorrowOrigins(*currentFn, info);
        }

        // A parameter borrow stored in retval fields feeds the return summary.
        if (info.kind == SemaEscapeKind::Parameter && dstVar && dstVar->hasExtraFlag(SymbolVariableFlagsE::RetVal))
        {
            SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn)
                addReturnBorrowOrigins(sema, *currentFn, info);
        }

        // A borrow stored through another parameter is checked at call sites, where
        // relative argument lifetimes are known. Read-mode roots retain the signature
        // receiver through member/dereference access. A bare parameter identifier is
        // only rebound locally and does not create a caller-visible store.
        if (info.kind == SemaEscapeKind::Parameter)
        {
            bool                  pairWhole = false;
            const SymbolVariable* pairRoot  = storageRootVariable(sema, leftRef, false, pairWhole);
            SymbolFunction*       currentFn = sema.currentFunction();

            const AstNodeRef leftResolvedRef = sema.resolvedNodeRef(leftRef);
            const bool       leftIsBareVar   = leftResolvedRef.isValid() && sema.node(leftResolvedRef).is(AstNodeId::Identifier);
            if (pairRoot && !leftIsBareVar && currentFn)
            {
                const SymbolVariable* dstParam = signatureParameterFor(sema, *pairRoot);
                if (dstParam && !isByValueParameterStorage(sema, *dstParam))
                {
                    size_t intoIndex = 0;
                    if (findCallerParameterIndex(*currentFn, *dstParam, intoIndex))
                    {
                        const uint64_t origins = parameterOriginsMask(*currentFn, info);

                        for (uint64_t remainingOrigins = origins; remainingOrigins; remainingOrigins &= remainingOrigins - 1)
                        {
                            const size_t storedIndex = std::countr_zero(remainingOrigins);
                            if (storedIndex != intoIndex)
                            {
                                if (directParameterOriginsMask(*currentFn, info) & (1ULL << storedIndex))
                                    currentFn->addPendingBorrowStore(sema.curNodeRef(), leftRef, intoIndex, storedIndex);
                                if (info.parameterIndirectOriginsMask & (1ULL << storedIndex))
                                    currentFn->addPendingBorrowStore(sema.curNodeRef(), leftRef, intoIndex, storedIndex, true);
                            }
                        }
                    }
                }
            }
            else if (!pairRoot && !leftIsBareVar && currentFn)
            {
                // A local accessor result reaches the receiver only if its final return
                // summary says so. Record the edge for the fixpoint to decide.
                recordAccessorStoreIntoParamPair(sema, leftRef, info);
            }
        }

        if (dstVar)
            return storeOrReportDestinationInfo(sema, *dstVar, leftRef, info, "an assignment", hasProjection ? &projection : nullptr);

        // A local self-reference stays in the frame. Temporary/materialized borrows
        // still expire with their statement or scope and cannot escape through it.
        if (info.isLocalBorrow())
            return destStaysInFrame ? Result::Continue : reportBorrowEscape(sema, leftRef, info, "an assignment");
        if (info.isMaterializedBorrow() || info.isTemporaryBorrow())
            return reportBorrowEscape(sema, leftRef, info, "an assignment");

        return Result::Continue;
    }

    // A 'foreach &it' alias points into the iterated storage: bind the alias to that
    // storage's borrow so uses of 'it' escaping the loop are tracked like any pointer.
    void bindForeachAddressAlias(Sema& sema, const SymbolVariable& symVar, AstNodeRef exprRef)
    {
        uint32_t       budget = K_EXPR_BUDGET;
        SemaEscapeInfo info   = expressionEscapeInfoRec(sema, exprRef, budget);
        if (!info.hasBorrow() && expressionMayExposeStorageBorrow(sema, exprRef))
            info = storageBorrowInfo(sema, exprRef, symVar.typeRef());

        // The element of a view that a call returned lives as long as what the view borrows.
        if (!info.hasBorrow())
            info = deferredCallBorrowInfo(sema, exprRef);

        // The loop keeps a temporary it iterates until it ends, so the alias can be bound
        // again inside the body.
        if (info.isTemporaryBorrow())
            info.kind = SemaEscapeKind::Materialized;

        if (info.hasBorrow())
            sema.setVariableEscapeInfo(symVar, info);
        else
            sema.clearVariableEscapeInfo(symVar);
    }

    const SymbolVariable* iterationSourceRoot(Sema& sema, AstNodeRef exprRef)
    {
        if (exprRef.isInvalid())
            return nullptr;

        return rootStorageOf(sema, exprRef);
    }

    // Record structural changes while flow state proves which views are live. Later
    // statements are not resolved yet, so defer checking whether those views are read
    // after the mutation (for example, reading v after 'v = s; s.append(...)').
    namespace
    {
        void recordBorrowInvalidation(Sema& sema, AstNodeRef callRef, const SymbolFunction* calledFn, const SemaEscapeProjection& mutationProjection, bool replacesTaggedPayload)
        {
            const SymbolVariable* root = mutationProjection.root;

            const SourceCodeRange mutationRange = sema.node(callRef).codeRange(sema.ctx());
            if (!mutationRange.srcView)
                return;

            // Arguments and the managed operand run before the mutation. The explicit
            // target is written after that operand, before the fallback that runs after it.
            const AstNode& mutationNode  = sema.node(callRef);
            AstNodeRef     evaluationRef = callRef;
            if (mutationNode.is(AstNodeId::ErrorManagementExpr))
                evaluationRef = mutationNode.cast<AstErrorManagementExpr>().nodeCaptureRef;
            else if (mutationNode.is(AstNodeId::ErrorManagementStmt))
                evaluationRef = mutationNode.cast<AstErrorManagementStmt>().nodeCaptureRef;
            const SourceCodeRange evaluationRange   = evaluationRef == callRef ? mutationNode.codeRangeWithChildren(sema.ctx(), sema.ast()) : subtreeRange(sema, evaluationRef);
            const uint32_t        evaluationEndSpan = evaluationRange.srcView == mutationRange.srcView ? evaluationRange.offset + evaluationRange.len : mutationRange.offset + mutationRange.len;

            // Only owning payloads can move or be freed here. Views of a plain aggregate
            // survive changes to its fields because there is no payload to reallocate.
            if (!replacesTaggedPayload && !designatedStorageHasOwningLifecycle(sema, root->typeRef()))
                return;

            for (const auto& [viewVar, info] : sema.variableEscapeInfos())
            {
                if (!viewVar || viewVar == root)
                    continue;
                if (!isLocalVariableStorage(sema, *viewVar) || !isInvalidationJudgeableOwner(sema, *root))
                    continue;
                if (viewAliasesVariableItself(sema, *viewVar, *root) && !info.viaOwnedPayload && !info.isDeferredCallBorrow())
                    continue;

                // On a path where the view is null, there is nothing left to invalidate.
                const Symbol* const viewPath[] = {viewVar};
                if (sema.frame().queryNarrowFact(viewPath, SemaNarrowFactKind::Null))
                    continue;

                SmallVector4<SemaEscapeDeferredGuard> guards;
                const SymbolVariable*                 borrowedField = nullptr;
                if (!viewRoutesToStorage(sema, info, mutationProjection, guards, borrowedField))
                    continue;

                SemaEscapeProjection   sourceProjection;
                SemaBorrowInvalidation record;
                record.viewVar                 = viewVar;
                record.sourceVar               = root;
                record.callee                  = calledFn;
                record.alwaysInvalidated       = replacesTaggedPayload;
                record.bodyRef                 = currentAnalysisBodyRef(sema);
                record.mutationRef             = callRef;
                record.mutationRange           = mutationRange;
                record.evaluationEndOffset     = evaluationEndSpan;
                const AstNode& mutation        = sema.node(callRef);
                record.mutationName            = mutation.is(AstNodeId::ErrorManagementExpr) || mutation.is(AstNodeId::ErrorManagementStmt) ? std::string_view("catch") : calledFn ? calledFn->name(sema.ctx())
                                                                                                                                                                                   : std::string_view("assignment");
                const bool ownsPayload         = ownedPayloadProjection(sema, info, sourceProjection);
                record.borrowedPayloadField    = borrowedField ? borrowedField : (ownsPayload ? firstProjectionField(sourceProjection) : nullptr);
                record.receiverProjectionField = firstProjectionField(mutationProjection);

                for (const SemaEscapeDetachedPayloadField& detached : info.detachedOwnedPayloadFields)
                {
                    if (detached.owner == mutationProjection.root && detached.field)
                        record.detachedPayloadFields.push_back(detached.field);
                }

                // When the view continues below a field the method is called on, the summary of the
                // method names the fields of that value: compare the path from there. The outer
                // field alone would confuse every buffer of the value.
                const size_t receiverDepth = mutationProjection.components.size();
                if (calledFn && record.receiverProjectionField && record.detachedPayloadFields.empty() &&
                    sourceProjection.components.size() > receiverDepth && projectionIsPrefixOf(mutationProjection, sourceProjection))
                {
                    const SemaEscapeProjectionComponent& next = sourceProjection.components[receiverDepth];
                    if (next.kind == SemaEscapeProjectionKind::Field && next.field && next.field->ownerSymMap() == calledFn->ownerStruct())
                    {
                        record.borrowedPayloadField    = next.field;
                        record.receiverProjectionField = nullptr;
                    }
                }

                record.guards = guards;
                sema.addBorrowInvalidation(record);
            }
        }
    }

    void notePayloadDrop(Sema& sema, AstNodeRef addressRef)
    {
        SymbolFunction* function = sema.currentFunction();
        if (!function)
            return;

        uint32_t             budget = K_EXPR_BUDGET;
        const SemaEscapeInfo info   = expressionEscapeInfoRec(sema, addressRef, budget);
        if (info.kind != SemaEscapeKind::Parameter || (!info.viaOwnedPayload && !info.detachedOwnedPayload))
            return;

        SemaEscapeProjection  projection;
        const SymbolVariable* field = ownedPayloadProjection(sema, info, projection) ? firstProjectionField(projection) : nullptr;
        for (uint64_t remaining = parameterOriginsMask(*function, info); remaining; remaining &= remaining - 1)
        {
            const size_t index = std::countr_zero(remaining);
            if (field)
                function->addReallocatesParamField(index, *field);
            else
                function->addReallocatesParam(index);
        }
    }

    void noteBorrowInvalidation(Sema& sema, AstNodeRef callRef, const SymbolFunction& calledFn)
    {
        if (!isStructuralMutationCallee(sema, calledFn))
            return;
        SemaEscapeProjection projection;
        if (mutatedReceiverProjection(sema, callRef, projection))
            recordBorrowInvalidation(sema, callRef, &calledFn, projection, false);
    }

    void noteBorrowInvalidation(Sema& sema, AstNodeRef mutationRef, AstNodeRef ownerAddressRef, const SymbolFunction& calledFn)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(ownerAddressRef);
        if (resolvedRef.isInvalid())
            return;
        const AstNode&       address  = sema.node(resolvedRef);
        const AstNodeRef     ownerRef = address.is(AstNodeId::UnaryExpr) && sema.token(address.codeRef()).id == TokenId::KwdRef ? address.cast<AstUnaryExpr>().nodeExprRef : resolvedRef;
        SemaEscapeProjection projection;
        if (!storageProjection(sema, ownerRef, projection))
            return;
        normalizeProjectionRoot(sema, projection);
        if (!projection.root)
            return;
        recordBorrowInvalidation(sema, mutationRef, &calledFn, projection, false);

        // Capturing through a caller-owned place replaces its payload on both paths.
        // Publish that effect even though the runtime call is implicit in the AST.
        SymbolFunction*       function  = sema.currentFunction();
        const SymbolVariable* parameter = signatureParameterFor(sema, *projection.root);
        size_t                index     = 0;
        if (function && parameter && findCallerParameterIndex(*function, *parameter, index))
        {
            if (const SymbolVariable* field = firstProjectionField(projection))
                function->addReallocatesParamField(index, *field);
            else
                function->addReallocatesParam(index);
        }
    }

    void noteTaggedUnionAssignment(Sema& sema, AstNodeRef mutationRef, AstNodeRef unionRef)
    {
        SemaEscapeProjection projection;
        if (!storageProjection(sema, unionRef, projection))
            return;

        normalizeProjectionRoot(sema, projection);
        if (projection.root)
            recordBorrowInvalidation(sema, mutationRef, nullptr, projection, true);
    }

    Result reportBorrowInvalidations(Sema& sema, AstNodeRef declRef)
    {
        if (declRef.isInvalid() || sema.borrowInvalidations().empty())
            return Result::Continue;

        const SymbolFunction* currentFn = sema.currentFunction();
        if (!currentFn)
            return Result::Continue;

        // Nested functions judge only their own views. Use symbol ownership: source
        // ranges of test/init blocks may cover only the keyword, not the entire body.
        SmallVector<SemaBorrowInvalidation> mine;
        SmallVector<SemaBorrowInvalidation> rest;
        for (const SemaBorrowInvalidation& record : sema.borrowInvalidations())
        {
            const bool inside = record.viewVar &&
                                (record.viewVar->isFunctionLocalVariable(*currentFn) || currentFn->containsLocalVariable(*record.viewVar));
            (inside ? mine : rest).push_back(record);
        }

        sema.setBorrowInvalidations(rest.span());
        if (mine.empty())
            return Result::Continue;

        // Report in source order, independent of semantic call-analysis order.
        std::ranges::sort(mine, [](const SemaBorrowInvalidation& a, const SemaBorrowInvalidation& b) {
            if (a.mutationRange.offset != b.mutationRange.offset)
                return a.mutationRange.offset < b.mutationRange.offset;

            return a.viewVar < b.viewVar;
        });

        // Reallocation effects depend on final module summaries. Prepare the diagnostic
        // now and let reportDeferredChecks evaluate its conditions after sema completes.
        const SourceCodeRange    declRange  = subtreeRange(sema, declRef);
        const MacroVariableSites macroSites = collectMacroVariableSites(sema, declRef);
        for (SemaBorrowInvalidation& record : mine)
        {
            // Code given to a macro runs in its expansion, but the statements around it are in the
            // declaration that wrote it.
            const bool       writtenHere = sourceRangeContains(declRange, record.mutationRange);
            const AstNodeRef bodyRef     = record.bodyRef.isValid() && !writtenHere ? record.bodyRef : declRef;

            const auto            macroSite        = macroSites.find(record.viewVar->decl());
            const SourceCodeRange declarationRange = macroSite != macroSites.end() ? macroSite->second : record.viewVar->codeRange(sema.ctx());
            const AstNodeRef      readRef          = firstReadAfter(sema, bodyRef, record.mutationRef, record.mutationRange, record.evaluationEndOffset, *record.viewVar, declarationRange);
            if (readRef.isInvalid())
                continue;

            SemaEscapeDeferredCheck check;
            check.callee                  = record.callee;
            check.paramIndex              = 0; // the receiver
            check.judgeReallocates        = true;
            check.alwaysInvalidated       = record.alwaysInvalidated;
            check.borrowedPayloadField    = record.borrowedPayloadField;
            check.receiverProjectionField = record.receiverProjectionField;
            check.detachedPayloadFields   = std::move(record.detachedPayloadFields);
            check.guards                  = std::move(record.guards);

            check.diagId    = DiagnosticId::sanity_err_borrow_invalidated;
            check.fileRef   = sema.srcView(sema.node(declRef).srcViewRef()).fileRef();
            check.siteRange = record.mutationRange;
            check.symName   = record.sourceVar->name(sema.ctx());
            check.valueName = record.mutationName;
            check.what      = record.viewVar->name(sema.ctx());

            check.noteId      = DiagnosticId::sema_note_borrow_taken_here;
            check.noteSymName = record.viewVar->name(sema.ctx());
            check.noteRange   = record.viewVar->codeRange(sema.ctx());

            check.note2Id      = DiagnosticId::sema_note_borrow_read_here;
            check.note2SymName = record.viewVar->name(sema.ctx());
            check.note2Range   = sema.node(readRef).codeRange(sema.ctx());

            sema.ctx().compiler().addDeferredEscapeCheck(std::move(check));
        }

        return Result::Continue;
    }

    Result checkIterationMutation(Sema& sema, AstNodeRef callRef, const SymbolFunction& calledFn)
    {
        // Const methods cannot mutate the collection. Operator methods access elements
        // or views and are excluded from this structural-mutation check.
        if (!calledFn.isMethod() || calledFn.isConst())
            return Result::Continue;

        const std::span<const SemaIterationBorrow> activeBorrows = sema.frame().iterationBorrows();
        if (activeBorrows.empty())
            return Result::Continue;

        const std::string_view calleeView = calledFn.name(sema.ctx());
        if (calleeView.starts_with("op"))
            return Result::Continue;

        // The first non-interface argument is the receiver. Prefer its parsed syntax
        // for projection matching because resolution can lose the original field path.
        SmallVector<ResolvedCallArgument> args;
        sema.appendResolvedCallArguments(callRef, args);

        AstNodeRef receiverRef = AstNodeRef::invalid();
        for (const ResolvedCallArgument& arg : args)
        {
            if (arg.passKind == CallArgumentPassKind::InterfaceObject)
                continue;

            receiverRef = argumentValueRef(sema, arg.argRef);
            break;
        }

        if (receiverRef.isInvalid())
            return Result::Continue;

        AstNodeRef projectedReceiverRef = syntacticMethodReceiverRef(sema, callRef);
        if (projectedReceiverRef.isInvalid())
            projectedReceiverRef = receiverRef;

        SemaEscapeProjection receiverProj;
        bool                 receiverExact = false;
        resolveIterationProjection(sema, projectedReceiverRef, receiverProj, receiverExact);
        if (!receiverProj.root)
            return Result::Continue;

        for (const SemaIterationBorrow& borrow : activeBorrows)
        {
            if (borrow.root != receiverProj.root)
                continue;

            // Iteration is tracked at the storage level, so mutating a sibling field of a
            // shared owner ('holder.other' while iterating 'holder.items') stays silent.
            SemaEscapeProjection sourceProj;
            bool                 sourceExact = false;
            resolveIterationProjection(sema, borrow.sourceRef, sourceProj, sourceExact);
            if (!iterationMutationHitsSource(sourceProj, sourceExact, receiverProj, receiverExact))
                continue;

            // Mutating a different struct changes an element's storage, not the iterated
            // collection itself; that leaves the iteration snapshot valid.
            if (const SymbolStruct* calleeOwner = calledFn.ownerStruct())
            {
                const TypeRef sourceTypeRef = expressionTypeRef(sema, borrow.sourceRef);
                if (sourceTypeRef.isValid())
                {
                    const TypeInfo& sourceType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef);

                    // A fixed array has no method-owned structure to invalidate. A method
                    // reached through its element binding can only change that element.
                    if (sourceType.isArray())
                        continue;
                    if (sourceType.isStruct() && &sourceType.payloadSymStruct() != calleeOwner)
                        continue;
                }
            }

            // A loop exit after removal prevents another read of the iteration snapshot.
            if (mutationFollowedByLoopExit(sema, borrow.bodyRef, callRef))
                continue;

            auto diag = SemaError::report(sema, DiagnosticId::sanity_err_collection_mutated, callRef);
            diag.addArgument(Diagnostic::ARG_SYM, receiverProj.root->name(sema.ctx()));
            diag.addArgument(Diagnostic::ARG_VALUE, calleeView);
            if (borrow.sourceRef.isValid())
            {
                diag.addNote(DiagnosticId::sema_note_iteration_source_here);
                diag.last().addArgument(Diagnostic::ARG_SYM, receiverProj.root->name(sema.ctx()));
                diag.last().addSpan(sema.node(borrow.sourceRef).codeRange(sema.ctx()));
            }

            diag.report(sema.ctx());
            return Result::Error;
        }

        return Result::Continue;
    }

    Result checkReturn(Sema& sema, AstNodeRef returnRef, AstNodeRef exprRef, TypeRef returnTypeRef, const SymbolFunction* inlineSourceFn)
    {
        if (!typeCanCarryBorrowImpl(sema, returnTypeRef))
            return Result::Continue;

        // Each outcome leaves the function on its own path, with its own borrow.
        SmallVector<AstNodeRef> outcomes;
        collectValueOutcomes(sema, exprRef, outcomes);
        if (outcomes.size() > 1)
        {
            for (const AstNodeRef outcomeRef : outcomes)
                SWC_RESULT(checkReturn(sema, returnRef, outcomeRef, returnTypeRef, inlineSourceFn));

            return Result::Continue;
        }

        uint32_t             budget = K_EXPR_BUDGET;
        const SemaEscapeInfo info   = expressionEscapeInfoWithTarget(sema, exprRef, returnTypeRef, budget);

        if (!inlineSourceFn)
        {
            if (SymbolFunction* currentFn = sema.currentFunction())
                addReturnFieldOrigins(sema, *currentFn, exprRef, returnTypeRef);
        }

        // A returned call result may borrow the arguments handed to the callee: defer
        // the judgement to the per-function summaries.
        if (!info.hasBorrow() && !inlineSourceFn)
            recordDeferredCallBorrow(sema, exprRef, returnRef, "a return value", DeferredCallUse::Return, false);

        // A temporary lives until the end of the enclosing statement, and materialized
        // cast storage lives with the frame. An inline-expanded return hands both back
        // within the calling frame, so only a real function return outlives them.
        if (info.isTemporaryBorrow() || info.isMaterializedBorrow())
        {
            if (!inlineSourceFn)
                return reportBorrowEscape(sema, returnRef, info, "a return value");

            return Result::Continue;
        }

        // A local bound to an opaque call result and returned ('let p = f(&v); return
        // p'): judge the captured argument borrows against the callee's summaries.
        if (info.isDeferredCallBorrow())
        {
            if (!inlineSourceFn)
                emitDeferredCallEscape(sema, info, returnRef, "a return value", SemaEscapeSummaryEdgeKind::ReturnToReturn);

            return Result::Continue;
        }

        if (!inlineSourceFn && info.borrowedGlobalPointer)
            if (SymbolFunction* currentFn = sema.currentFunction())
                currentFn->addReturnGlobalKey(info.borrowedGlobalPointer->getFullScopedName(sema.ctx()).view());

        // Inline returns produce intermediate caller values. Only the caller's own
        // return contributes origins after accounting for how it consumes that value.
        if (!inlineSourceFn && info.kind == SemaEscapeKind::Parameter)
        {
            SymbolFunction* currentFn = sema.currentFunction();
            if (currentFn)
                addReturnBorrowOrigins(sema, *currentFn, info);
        }

        if (!info.isLocalBorrow())
            return Result::Continue;

        // A return inside an inline expansion hands the value back to the calling frame:
        // borrowing the caller's own storage does not escape anything. Only storage the
        // inlined callee owns dies with the expansion.
        if (inlineSourceFn && info.sourceVar &&
            !info.sourceVar->isFunctionLocalVariable(*inlineSourceFn) &&
            !inlineSourceFn->containsLocalVariable(*info.sourceVar))
            return Result::Continue;

        return reportBorrowEscape(sema, returnRef, info, "a return value");
    }

    Result checkRaisedError(Sema& sema, AstNodeRef failRef, AstNodeRef exprRef)
    {
        const TypeRef errorTypeRef = expressionTypeRef(sema, exprRef);
        if (errorTypeRef.isInvalid() || !typeCanCarryBorrowImpl(sema, errorTypeRef))
            return Result::Continue;

        // Raising a boxed error copies the value it holds, and a caught one keeps its storage.
        if (sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), errorTypeRef).isAny())
            return Result::Continue;

        // An inline function is judged on its own, where its locals are not the caller's.
        const SemaInlinePayload* inlinePayload = SemaHelpers::effectiveInlinePayload(sema);
        if (inlinePayload && inlinePayload->sourceFunction && !inlinePayload->sourceFunction->attributes().hasMacroOrMixin())
            return Result::Continue;

        SmallVector<AstNodeRef> outcomes;
        collectValueOutcomes(sema, exprRef, outcomes);
        for (const AstNodeRef outcomeRef : outcomes)
        {
            uint32_t             budget = K_EXPR_BUDGET;
            const SemaEscapeInfo info   = expressionEscapeInfoWithTarget(sema, outcomeRef, errorTypeRef, budget);
            if (!info.hasBorrow())
                recordDeferredCallBorrow(sema, outcomeRef, failRef, "an error", DeferredCallUse::Store, false);
            else if (info.isDeferredCallBorrow())
                emitDeferredCallEscape(sema, info, failRef, "an error", std::nullopt);
            else if (info.isTemporaryBorrow() || info.isLocalBorrow())
                return reportBorrowEscape(sema, failRef, info, "an error");
        }

        return Result::Continue;
    }

    void markPassedParameterFieldsWritten(Sema& sema, AstNodeRef callRef)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(callRef);
        if (resolvedRef.isInvalid() || sema.node(resolvedRef).isNot(AstNodeId::CallExpr))
            return;

        const auto&           call   = sema.node(resolvedRef).cast<AstCallExpr>();
        const SymbolFunction* callee = resolvedCallFunction(sema, resolvedRef, call.nodeExprRef);
        SymbolFunction*       caller = sema.currentFunction();
        if (!caller)
            return;
        SemaEscapeGlobalSummaryForwarding globalForwarding;
        globalForwarding.caller = caller;
        globalForwarding.callee = callee;
        globalForwarding.callerWrittenGlobalsBeforeCall.assign(caller->writtenGlobals().begin(), caller->writtenGlobals().end());
        globalForwarding.callerResetGlobalsBeforeCall.assign(caller->resetGlobalCandidates().begin(), caller->resetGlobalCandidates().end());
        globalForwarding.callerResetCallUnconditional = hasUnconditionalGlobalResetBody(sema, resolvedRef);
        if (!callee)
        {
            sema.ctx().compiler().addEscapeGlobalSummaryForwarding(globalForwarding);
            // An unresolved target may write through any caller-owned address it receives.
            caller->suppressInferredFreedParamFields();
            return;
        }

        SmallVector<ResolvedCallArgument> arguments;
        sema.appendResolvedCallArguments(resolvedRef, arguments);
        size_t paramIndex = 0;
        for (const ResolvedCallArgument& argument : arguments)
        {
            if (argument.passKind == CallArgumentPassKind::InterfaceObject)
            {
                uint32_t budget = K_EXPR_BUDGET;
                if (expressionEscapeInfoRec(sema, argument.argRef, budget).kind == SemaEscapeKind::Parameter)
                    caller->suppressInferredFreedParamFields();
                continue;
            }
            if (paramIndex >= callee->parameters().size())
                break;

            const size_t          thisParam   = paramIndex++;
            const SymbolVariable* calleeParam = callee->parameters()[thisParam];
            if (!calleeParam || argument.argRef.isInvalid() || thisParam >= 64)
                continue;

            const TypeRef paramTypeRef = unwrapAliasEnum(sema, calleeParam->typeRef());
            if (paramTypeRef.isInvalid())
                continue;
            const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
            if (!paramType.isPointerOrReference())
                continue;

            uint32_t             budget = K_EXPR_BUDGET;
            const SemaEscapeInfo info   = borrowInfoFromCallArgument(sema, argument, calleeParam->typeRef(), budget);
            if (info.borrowedGlobalPointer)
                globalForwarding.globalArguments.push_back({info.borrowedGlobalPointer, static_cast<uint32_t>(thisParam), false});
            if (info.kind != SemaEscapeKind::Parameter)
                continue;

            const uint64_t        origins        = parameterOriginsMask(*caller, info);
            const SymbolVariable* callerField    = callerArgumentProjectionField(sema, resolvedRef, *callee, thisParam, argument.argRef);
            const SymbolVariable* projectedField = callerField ? callerField : info.borrowedParameterField;
            if (callerField)
            {
                const TypeRef fieldTypeRef   = unwrapAliasEnum(sema, callerField->typeRef());
                const TypeRef payloadTypeRef = unwrapAliasEnum(sema, paramType.payloadTypeRef());
                if (fieldTypeRef == payloadTypeRef)
                {
                    for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
                    {
                        const size_t origin = std::countr_zero(remaining);
                        caller->markParamFieldPossiblyWritten(origin, callerField->name(sema.ctx()));
                    }
                }
            }

            const TypeInfo& payloadType              = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), paramType.payloadTypeRef());
            bool            forwardsProjectedPointer = false;
            if (projectedField)
            {
                const TypeInfo& projectedType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), projectedField->typeRef());
                if (projectedType.isPointerOrReference() && paramType.isPointerOrReference())
                {
                    const TypeInfo& projectedPayload = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), projectedType.payloadTypeRef());
                    forwardsProjectedPointer         = projectedPayload.typeRef() == payloadType.typeRef() || payloadType.isVoid();
                }
            }
            if (!payloadType.isStruct() && forwardsProjectedPointer)
            {
                for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
                {
                    const size_t origin                 = std::countr_zero(remaining);
                    const bool   fieldWrittenBeforeCall = caller->hasPossiblyWrittenParamField(origin, projectedField->name(sema.ctx()));
                    sema.ctx().compiler().addEscapeFieldSummaryForwarding({caller, callee, static_cast<uint32_t>(origin), static_cast<uint32_t>(thisParam), projectedField, true, fieldWrittenBeforeCall});
                }
                continue;
            }

            if (!payloadType.isStruct())
                continue;

            if (!callerField && (info.viaOwnedPayload || info.viaStoredField || info.parameterIndirectOriginsMask))
            {
                caller->suppressInferredFreedParamFields();
                continue;
            }

            const SymbolStruct& payloadStruct = payloadType.payloadSymStruct();
            for (uint64_t remaining = origins; remaining; remaining &= remaining - 1)
            {
                const size_t origin = std::countr_zero(remaining);
                if (callerField)
                {
                    caller->markParamFieldPossiblyWritten(origin, callerField->name(sema.ctx()));
                    continue;
                }

                sema.ctx().compiler().addEscapeFieldSummaryForwarding({.caller           = caller,
                                                                       .callee           = callee,
                                                                       .callerParamIndex = static_cast<uint32_t>(origin),
                                                                       .calleeParamIndex = static_cast<uint32_t>(thisParam),
                                                                       .payloadStruct    = &payloadStruct});
            }
        }
        sema.ctx().compiler().addEscapeGlobalSummaryForwarding(globalForwarding);
    }

    void noteCallArguments(Sema& sema, AstNodeRef callRef)
    {
        markPassedParameterFieldsWritten(sema, callRef);
        recordDeferredCallBorrow(sema, callRef, callRef, "a stored call argument", DeferredCallUse::Argument, false);
    }

    void noteOwningSetConversion(Sema& sema, AstNodeRef callRef, TypeRef resultTypeRef, const SymbolFunction& setter)
    {
        if (!hasOwningLifecycle(sema, resultTypeRef))
            return;

        const auto source = sema.tryGetResolvedCallArgument(callRef, 1);
        if (!source || source->argRef.isInvalid())
            return;

        const TypeRef sourceTypeRef = setter.parameters()[1]->typeRef();
        if (!typeCanCarryBorrowImpl(sema, sourceTypeRef))
            return;

        uint32_t       budget = K_EXPR_BUDGET;
        SemaEscapeInfo info   = borrowInfoFromCallArgument(sema, *source, sourceTypeRef, budget);
        if (!info.hasBorrow())
            info = deferredCallBorrowInfo(sema, source->argRef);

        // Owning values have no structural borrow tracking. A setter that stores a
        // borrowed input in a constructed value would erase its lifetime at conversion.
        // Use the final receiver store summary so helpers called by the setter count too.
        SemaEscapeDeferredCallSnapshot capture;
        if (info.isDeferredCallBorrow())
        {
            for (const auto& snapshot : info.deferredCalls)
            {
                if (snapshot)
                    appendGuardedCallBorrows(capture, *snapshot, setter, 1);
            }
        }
        else if (info.hasBorrow() && info.kind != SemaEscapeKind::Static)
        {
            SemaEscapeDeferredCheck check;
            check.callee     = &setter;
            check.paramIndex = 1;
            if (info.isLocalBorrow() || info.isTemporaryBorrow() || info.isMaterializedBorrow())
                fillDeferredCheckDiag(sema, check, info);
            capture.checks.push_back(std::move(check));
        }

        for (auto& check : capture.checks)
        {
            check.judgePairs     = true;
            check.intoParamIndex = 0;
            check.diagId         = DiagnosticId::sanity_err_borrow_owning_cast;
            check.typeRef        = resultTypeRef;
            check.routeOnly      = false;
        }

        commitDeferredCallBorrows(sema, capture, callRef, "", false, std::nullopt);
    }

    Result checkSetContext(Sema& sema, AstNodeRef intrinsicRef, AstNodeRef argRef)
    {
        if (!setContextInstallsFrameStorage(sema, argRef))
            return Result::Continue;

        if (functionRestoresContext(sema, currentAnalysisBodyRef(sema), intrinsicRef))
            return Result::Continue;

        bool                  whole = false;
        const SymbolVariable* root  = storageRootVariable(sema, argRef, false, whole);
        if (!root)
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sanity_err_context_escape, intrinsicRef);
        diag.addArgument(Diagnostic::ARG_SYM, root->name(sema.ctx()));
        SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_borrow_source_declared_here, *root);

        diag.report(sema.ctx());
        return Result::Error;
    }

    // Propagate ready releases to a fixpoint. Compact pending edges at the front
    // and return their remaining count.
    size_t applyFreesForwardings(std::span<SemaEscapeFreesForwarding> forwardings)
    {
        bool   changed      = true;
        size_t pendingCount = forwardings.size();

        while (changed)
        {
            changed                 = false;
            size_t nextPendingCount = 0;

            for (size_t i = 0; i < pendingCount; ++i)
            {
                const SemaEscapeFreesForwarding& edge = forwardings[i];

                // Another worker can complete a function during propagation. Recheck
                // readiness inside the fixpoint rather than filtering edges once.
                if (edge.callee->isSemaCompleted())
                {
                    const uint64_t calleeBit  = 1ULL << edge.calleeParamIndex;
                    const uint64_t calleeMask = edge.calleeIndirect ? edge.callee->freesIndirectParamsMask() : edge.callee->freesParamsMask();
                    if ((calleeMask & calleeBit) && edge.caller->isSemaCompleted())
                    {
                        const uint64_t callerBit  = 1ULL << edge.callerParamIndex;
                        const uint64_t callerMask = edge.callerIndirect ? edge.caller->freesIndirectParamsMask() : edge.caller->freesParamsMask();
                        if (!(callerMask & callerBit))
                        {
                            edge.caller->addFreesParam(edge.callerParamIndex, edge.callerIndirect);
                            changed = true;
                        }
                        continue;
                    }
                }

                if (nextPendingCount != i)
                    forwardings[nextPendingCount] = edge;
                ++nextPendingCount;
            }

            pendingCount = nextPendingCount;
        }

        return pendingCount;
    }

    void applyGlobalSummaryForwardings(TaskContext& ctx, std::span<const SemaEscapeGlobalSummaryForwarding> forwardings)
    {
        const auto hasBody = [](const SymbolFunction& function) {
            if (function.isForeignOrEmptyOrAttribute())
                return false;
            const auto* decl = function.decl() ? function.decl()->safeCast<AstFunctionDecl>() : nullptr;
            return decl && decl->nodeBodyRef.isValid();
        };

        bool changed = true;
        while (changed)
        {
            changed = false;
            for (const SemaEscapeGlobalSummaryForwarding& forwarding : forwardings)
            {
                if (!forwarding.caller || !forwarding.callee || !forwarding.callee->isSemaCompleted())
                    continue;

                for (const SymbolVariable* global : forwarding.callee->writtenGlobals())
                {
                    if (global && !forwarding.caller->hasWrittenGlobal(*global))
                    {
                        forwarding.caller->addWrittenGlobal(*global);
                        changed = true;
                    }
                }
            }
        }

        changed = true;
        while (changed)
        {
            changed = false;
            for (size_t i = 0; i < forwardings.size(); ++i)
            {
                const SemaEscapeGlobalSummaryForwarding& forwarding = forwardings[i];
                if (!forwarding.caller || !forwarding.callee || !forwarding.callee->isSemaCompleted() || !hasBody(*forwarding.callee))
                    continue;

                const auto forwardRelease = [&](const SymbolVariable* global) {
                    if (!global || std::ranges::find(forwarding.callerWrittenGlobalsBeforeCall, global) != forwarding.callerWrittenGlobalsBeforeCall.end())
                        return;

                    for (size_t previous = 0; previous < i; ++previous)
                    {
                        const SemaEscapeGlobalSummaryForwarding& prior = forwardings[previous];
                        if (prior.caller != forwarding.caller)
                            continue;
                        if (!prior.callee || !hasBody(*prior.callee) || prior.callee->hasWrittenGlobal(*global))
                            return;
                    }

                    if (!forwarding.caller->hasFreedGlobal(*global))
                    {
                        forwarding.caller->addFreedGlobal(*global);
                        changed = true;
                    }
                };

                for (const SymbolVariable* global : forwarding.callee->freedGlobals())
                    forwardRelease(global);

                const uint64_t freedParams         = forwarding.callee->freesParamsMask();
                const uint64_t freedIndirectParams = forwarding.callee->freesIndirectParamsMask();
                for (const auto& argument : forwarding.globalArguments)
                {
                    const uint64_t mask = argument.indirect ? freedIndirectParams : freedParams;
                    if (argument.paramIndex < 64 && (mask & (1ULL << argument.paramIndex)))
                        forwardRelease(argument.global);
                }
            }
        }

        // Resolve reset candidates only after the release fixpoint is known. Calls
        // later in a straight-line body invalidate an earlier reset if they can
        // write, free, or opaquely reach that global again.
        changed = true;
        while (changed)
        {
            changed = false;
            for (const SemaEscapeGlobalSummaryForwarding& forwarding : forwardings)
            {
                if (!forwarding.caller)
                    continue;
                if (!forwarding.callee || !forwarding.callee->isSemaCompleted())
                {
                    for (const SymbolVariable* global : forwarding.callerResetGlobalsBeforeCall)
                        if (global)
                        {
                            const size_t before = forwarding.caller->resetGlobalCandidates().size();
                            forwarding.caller->removeResetGlobalCandidate(*global);
                            forwarding.caller->removeResetGlobalKey(global->getFullScopedName(ctx).view());
                            changed |= before != forwarding.caller->resetGlobalCandidates().size();
                        }
                    continue;
                }

                const auto callMayWrite = [&](const SymbolVariable& global) {
                    const std::string key(global.getFullScopedName(ctx).view());
                    if (forwarding.callee->hasWrittenGlobal(global) || forwarding.callee->hasFreedGlobal(global) ||
                        std::ranges::find(forwarding.callee->importedWriteGlobalKeys(), key) != forwarding.callee->importedWriteGlobalKeys().end() ||
                        std::ranges::find(forwarding.callee->importedFreeGlobalKeys(), key) != forwarding.callee->importedFreeGlobalKeys().end())
                        return true;
                    const uint64_t freedParams         = forwarding.callee->freesParamsMask();
                    const uint64_t freedIndirectParams = forwarding.callee->freesIndirectParamsMask();
                    return std::ranges::any_of(forwarding.globalArguments, [&](const auto& argument) {
                        const uint64_t mask = argument.indirect ? freedIndirectParams : freedParams;
                        return argument.global == &global && argument.paramIndex < 64 && (mask & (1ULL << argument.paramIndex));
                    });
                };

                for (const SymbolVariable* global : forwarding.callerResetGlobalsBeforeCall)
                    if (global && callMayWrite(*global))
                    {
                        const size_t before = forwarding.caller->resetGlobalCandidates().size();
                        forwarding.caller->removeResetGlobalCandidate(*global);
                        forwarding.caller->removeResetGlobalKey(global->getFullScopedName(ctx).view());
                        changed |= before != forwarding.caller->resetGlobalCandidates().size();
                    }

                if (forwarding.callerResetCallUnconditional)
                    for (const SymbolVariable* global : forwarding.callee->resetGlobals())
                        if (global)
                        {
                            const size_t before = forwarding.caller->resetGlobalCandidates().size();
                            forwarding.caller->addResetGlobalCandidate(*global);
                            changed |= before != forwarding.caller->resetGlobalCandidates().size();
                        }
            }

            for (const SemaEscapeGlobalSummaryForwarding& forwarding : forwardings)
                for (SymbolFunction* function : {forwarding.caller, const_cast<SymbolFunction*>(forwarding.callee)})
                    if (function)
                        for (const SymbolVariable* global : function->resetGlobalCandidates())
                            if (global && function->hasFreedGlobal(*global))
                            {
                                function->addResetGlobal(*global);
                                function->addResetGlobalKey(global->getFullScopedName(ctx).view());
                            }
        }
    }

    void propagateCompletedFreesSummaries(TaskContext& ctx, std::span<SymbolFunction* const> completedFunctions, const uint64_t orderFingerprint)
    {
        const size_t forwardingCount = ctx.compiler().freeForwardingEdgeCount();
        if (!forwardingCount)
            return;

        // Cache the fixpoint by edge/release versions and semantic-completion count.
        // Guarded propagation also depends on the supplied call graph. Reuse avoids
        // thousands of repeated walks once a module's graph has stabilized.
        const bool needsReturnSummaries = ctx.compiler().freesPropagationNeedsReturnSummaries();

        uint64_t signature = ctx.compiler().escapeSummaryEdgesVersion();
        signature          = signature * 1099511628211ULL + SymbolFunction::freesMaskVersion();
        signature          = signature * 1099511628211ULL + ctx.compiler().semaCompletedSymbolCount();
        if (needsReturnSummaries)
        {
            if (orderFingerprint)
                signature = signature * 1099511628211ULL + orderFingerprint;
            else
            {
                signature = signature * 1099511628211ULL + completedFunctions.size();
                for (const SymbolFunction* function : completedFunctions)
                    signature = signature * 1099511628211ULL + reinterpret_cast<uintptr_t>(function);
            }
        }

        if (ctx.compiler().freesPropagationAlreadyDone(signature))
            return;

        // Unguarded propagation uses persistent module state; applied edges need no revisit.
        if (!needsReturnSummaries)
        {
            ctx.compiler().withFreesForwardings(applyFreesForwardings);

            ctx.compiler().noteFreesPropagationDone(signature);
            return;
        }

        struct ReturnSummary
        {
            uint64_t borrows = 0;
            uint64_t storage = 0;
            uint64_t payload = 0;

            bool complete         = true;
            bool hasRelevantEdges = false;
        };

        struct ReturnEntry
        {
            const SymbolFunction* function = nullptr;
            ReturnSummary         summary;

            size_t edgeBegin = 0;
            size_t edgeEnd   = 0;
        };

        // Completed functions have published all return edges before the snapshot. Keep
        // this fixpoint local because workers may read their non-atomic published masks.
        // Completeness only falls and masks only grow, making results independent of order.
        std::vector<ReturnEntry>                  returnEntries;
        std::vector<const SemaEscapeSummaryEdge*> returnEdges;
        PointerMap<SymbolFunction, ReturnEntry>   returns;
        returnEntries.reserve(completedFunctions.size());
        returns.reserve(completedFunctions.size());

        for (const SymbolFunction* fn : completedFunctions)
        {
            // Both production callers pass an order deduplicated by the JIT-order walk.
            if (!fn->isSemaCompleted())
                continue;

            returnEntries.push_back({fn, ReturnSummary{fn->returnBorrowsParamsMask(), fn->returnsStorageParamsMask(), fn->returnsPayloadParamsMask()}});
            returns.set(fn, &returnEntries.back());
        }

        ctx.compiler().withReturnEdgesByCaller([&](auto&& edgesOf) {
            // Missing payload bits prove no alias only after all return dependencies close;
            // codegen can remove calls whose semantic edges remain. Snapshot each caller's
            // edges under this shared lock for both reverse-dependency worklists.
            for (ReturnEntry& returnEntry : returnEntries)
            {
                returnEntry.edgeBegin = returnEdges.size();
                edgesOf(returnEntry.function, [&](const SemaEscapeSummaryEdge& edge) {
                    returnEdges.push_back(&edge);
                    if (!edge.callerIndirect && !edge.calleeIndirect)
                        returnEntry.summary.hasRelevantEdges = true;
                });
                returnEntry.edgeEnd = returnEdges.size();
            }

            // Visits the edges of one caller's snapshot range that a summary propagates through.
            const auto forEachDirectEdge = [&returnEdges](const ReturnEntry& caller, auto&& visit) {
                for (size_t edgeIndex = caller.edgeBegin; edgeIndex < caller.edgeEnd; ++edgeIndex)
                {
                    const SemaEscapeSummaryEdge& edge = *returnEdges[edgeIndex];
                    if (!edge.callerIndirect && !edge.calleeIndirect)
                        visit(edgeIndex, edge);
                }
            };

            const auto visitCompletionDependencies = [](const SemaEscapeSummaryEdge& edge, auto&& visit) {
                visit(edge.callee);
                for (const SemaEscapeDeferredGuard& guard : edge.returnGuards)
                    visit(guard.callee);
            };

            // Completeness only falls. Record reverse dependencies once, seed callers whose
            // dependency is outside this completed set, then invalidate their dependents by queue.
            {
                std::vector<size_t> completionOffsets(returnEntries.size() + 1, 0);
                std::vector<size_t> incompleteWorklist;
                incompleteWorklist.reserve(returnEntries.size());
                for (size_t callerIndex = 0; callerIndex < returnEntries.size(); ++callerIndex)
                {
                    ReturnEntry& caller = returnEntries[callerIndex];
                    if (!caller.summary.hasRelevantEdges)
                        continue;

                    forEachDirectEdge(caller, [&](size_t, const SemaEscapeSummaryEdge& edge) {
                        visitCompletionDependencies(edge, [&](const SymbolFunction* function) {
                            if (const ReturnEntry* dependency = returns.find(function))
                                ++completionOffsets[static_cast<size_t>(dependency - returnEntries.data()) + 1];
                            else
                                caller.summary.complete = false;
                        });
                    });

                    if (!caller.summary.complete)
                        incompleteWorklist.push_back(callerIndex);
                }

                // With no missing dependency, every summary is complete already.
                if (!incompleteWorklist.empty())
                {
                    for (size_t i = 1; i < completionOffsets.size(); ++i)
                        completionOffsets[i] += completionOffsets[i - 1];

                    // The counted fill assigns every edge before propagation reads its range.
                    const size_t        completionDependentCount = completionOffsets.back();
                    const auto          completionDependents     = completionDependentCount ? std::make_unique_for_overwrite<size_t[]>(completionDependentCount) : nullptr;
                    std::vector<size_t> completionCursor(completionOffsets.begin(), completionOffsets.end() - 1);
                    for (size_t callerIndex = 0; callerIndex < returnEntries.size(); ++callerIndex)
                    {
                        const ReturnEntry& caller = returnEntries[callerIndex];
                        if (!caller.summary.hasRelevantEdges)
                            continue;

                        forEachDirectEdge(caller, [&](size_t, const SemaEscapeSummaryEdge& edge) {
                            visitCompletionDependencies(edge, [&](const SymbolFunction* function) {
                                if (const ReturnEntry* dependency = returns.find(function))
                                {
                                    const size_t dependencyIndex = static_cast<size_t>(dependency - returnEntries.data());

                                    completionDependents[completionCursor[dependencyIndex]++] = callerIndex;
                                }
                            });
                        });
                    }

                    size_t incompleteCursor = 0;
                    while (incompleteCursor < incompleteWorklist.size())
                    {
                        const size_t dependencyIndex = incompleteWorklist[incompleteCursor++];
                        for (size_t dependentIndex = completionOffsets[dependencyIndex]; dependentIndex < completionOffsets[dependencyIndex + 1]; ++dependentIndex)
                        {
                            const size_t   callerIndex = completionDependents[dependentIndex];
                            ReturnSummary& caller      = returnEntries[callerIndex].summary;
                            if (caller.complete)
                            {
                                caller.complete = false;

                                // Only the transition to incomplete enqueues a caller, so it enters once.
                                incompleteWorklist.push_back(callerIndex);
                            }
                        }
                    }
                }
            }

            struct DependentReturnEdge
            {
                size_t edgeIndex;
                size_t callerIndex;
            };

            const auto visitDependencies = [&returns, &returnEntries](const SemaEscapeSummaryEdge& edge, auto&& visit) {
                if (const ReturnEntry* callee = returns.find(edge.callee))
                    visit(static_cast<size_t>(callee - returnEntries.data()));
                for (const SemaEscapeDeferredGuard& guard : edge.returnGuards)
                {
                    if (guard.indirect)
                        continue;

                    if (const ReturnEntry* source = returns.find(guard.callee))
                        visit(static_cast<size_t>(source - returnEntries.data()));
                }
            };

            // Store reverse dependencies contiguously: one offsets table and one edge table avoid
            // a separately allocated vector for every completed function.
            std::vector<size_t> dependentOffsets(returnEntries.size() + 1, 0);
            for (size_t callerIndex = 0; callerIndex < returnEntries.size(); ++callerIndex)
            {
                const ReturnEntry& caller = returnEntries[callerIndex];
                if (!caller.summary.complete || !caller.summary.hasRelevantEdges)
                    continue;

                forEachDirectEdge(caller, [&](size_t, const SemaEscapeSummaryEdge& edge) {
                    visitDependencies(edge, [&](size_t dependencyIndex) { ++dependentOffsets[dependencyIndex + 1]; });
                });
            }

            for (size_t i = 1; i < dependentOffsets.size(); ++i)
                dependentOffsets[i] += dependentOffsets[i - 1];

            // The same counted fill covers the whole edge table, including both record fields.
            const size_t dependentEdgeCount = dependentOffsets.back();
            const auto   dependentEdges     = dependentEdgeCount ? std::make_unique_for_overwrite<DependentReturnEdge[]>(dependentEdgeCount) : nullptr;
            {
                std::vector<size_t> dependentCursor(dependentOffsets.begin(), dependentOffsets.end() - 1);
                for (size_t callerIndex = 0; callerIndex < returnEntries.size(); ++callerIndex)
                {
                    const ReturnEntry& caller = returnEntries[callerIndex];
                    if (!caller.summary.complete || !caller.summary.hasRelevantEdges)
                        continue;

                    forEachDirectEdge(caller, [&](size_t edgeIndex, const SemaEscapeSummaryEdge& edge) {
                        visitDependencies(edge, [&](size_t dependencyIndex) {
                            dependentEdges[dependentCursor[dependencyIndex]++] = {edgeIndex, callerIndex};
                        });
                    });
                }
            }

            std::vector<uint8_t> queued(returnEntries.size(), 0);
            const size_t         worklistCapacity = returnEntries.size();
            // Each ring slot is written by enqueue before a counted entry can read it.
            const auto worklist = worklistCapacity ? std::make_unique_for_overwrite<size_t[]>(worklistCapacity) : nullptr;

            size_t worklistHead  = 0;
            size_t worklistTail  = 0;
            size_t worklistCount = 0;

            const auto enqueue = [&](const size_t index) {
                SWC_ASSERT(worklistCount < worklistCapacity);
                worklist[worklistTail] = index;
                if (++worklistTail == worklistCapacity)
                    worklistTail = 0;
                ++worklistCount;
                queued[index] = 1;
            };

            for (size_t i = 0; i < returnEntries.size(); ++i)
            {
                if (returnEntries[i].summary.complete)
                    enqueue(i);
            }

            while (worklistCount)
            {
                const size_t dependencyIndex = worklist[worklistHead];
                if (++worklistHead == worklistCapacity)
                    worklistHead = 0;
                --worklistCount;
                queued[dependencyIndex] = 0;

                for (size_t dependentIndex = dependentOffsets[dependencyIndex]; dependentIndex < dependentOffsets[dependencyIndex + 1]; ++dependentIndex)
                {
                    const DependentReturnEdge&   dependent = dependentEdges[dependentIndex];
                    const SemaEscapeSummaryEdge& edge      = *returnEdges[dependent.edgeIndex];
                    ReturnSummary&               summary   = returnEntries[dependent.callerIndex].summary;
                    const ReturnEntry&           callee    = *returns.find(edge.callee);

                    const uint64_t calleeBit = 1ULL << edge.calleeParamIndex;
                    const uint64_t callerBit = 1ULL << edge.callerParamIndex;

                    bool borrows = true;
                    bool storage = true;
                    bool payload = edge.viaOwnedPayload;

                    for (const SemaEscapeDeferredGuard& guard : edge.returnGuards)
                    {
                        if (guard.indirect)
                        {
                            borrows = false;
                            storage = false;
                            continue;
                        }

                        const ReturnSummary& source = returns.find(guard.callee)->summary;
                        const uint64_t       bit    = 1ULL << guard.paramIndex;
                        borrows &= (source.borrows & bit) != 0;
                        storage &= (source.storage & bit) != 0;
                        payload |= (source.payload & bit) != 0;
                    }

                    bool changed = false;
                    if (borrows && (callee.summary.borrows & calleeBit) && !(summary.borrows & callerBit))
                    {
                        summary.borrows |= callerBit;
                        changed = true;
                    }

                    if (borrows && storage && !edge.viaStoredField)
                    {
                        if ((callee.summary.storage & calleeBit) && !(summary.storage & callerBit))
                        {
                            summary.storage |= callerBit;
                            changed = true;
                        }

                        if (((callee.summary.payload & calleeBit) || (payload && (callee.summary.storage & calleeBit))) && !(summary.payload & callerBit))
                        {
                            summary.payload |= callerBit;
                            changed = true;
                        }
                    }

                    if (changed && !queued[dependent.callerIndex])
                        enqueue(dependent.callerIndex);
                }
            }
        });

        // Eligibility uses this call's return summaries. Reserve from the source edge count
        // so the eligible prefix can grow without copying the retained entries.
        std::vector<SemaEscapeFreesForwarding> forwardings;
        forwardings.reserve(forwardingCount);
        ctx.compiler().visitFreesPropagationEdges(false, [&](const SemaEscapeSummaryEdge& edge) {
            const bool ineligible = std::ranges::any_of(edge.returnGuards, [&returns](const SemaEscapeDeferredGuard& guard) {
                if (guard.indirect)
                    return true;

                const ReturnEntry* source = returns.find(guard.callee);
                if (!source || !source->summary.complete)
                    return true;

                const uint64_t bit = 1ULL << guard.paramIndex;
                return !(source->summary.borrows & bit) || !(source->summary.storage & bit) || (source->summary.payload & bit);
            });
            if (!ineligible)
                forwardings.emplace_back(edge);
        });

        applyFreesForwardings(forwardings);
        ctx.compiler().noteFreesPropagationDone(signature);
    }

    void reportDeferredChecks(TaskContext& ctx)
    {
        std::vector<SemaEscapeDeferredCheck>                 checks                  = ctx.compiler().takeDeferredEscapeChecks();
        const std::vector<SemaEscapeSummaryEdge>             edges                   = ctx.compiler().takeEscapeSummaryEdges();
        const std::vector<SemaEscapeFieldSummaryForwarding>  pendingFieldForwardings = ctx.compiler().takeEscapeFieldSummaryForwardings();
        const std::vector<SemaEscapeGlobalSummaryForwarding> globalForwardings       = ctx.compiler().takeEscapeGlobalSummaryForwardings();
        applyGlobalSummaryForwardings(ctx, globalForwardings);

        // A pointer argument may have been resolved while its payload declaration
        // was still appending fields. The module drain makes that list stable here.
        std::vector<SemaEscapeFieldSummaryForwarding> fieldForwardings;
        fieldForwardings.reserve(pendingFieldForwardings.size());
        for (const SemaEscapeFieldSummaryForwarding& pending : pendingFieldForwardings)
        {
            if (!pending.payloadStruct)
            {
                fieldForwardings.push_back(pending);
                continue;
            }

            for (const SymbolVariable* field : pending.payloadStruct->fields())
            {
                if (!field)
                    continue;
                if (!pending.callee)
                {
                    // Whole-carrier assignments already establish a write; only its
                    // field names had to wait for the pointed-to declaration.
                    pending.caller->markParamFieldPossiblyWritten(pending.callerParamIndex, field->name(ctx));
                    continue;
                }

                SemaEscapeFieldSummaryForwarding resolved = pending;
                resolved.field                            = field;
                resolved.payloadStruct                    = nullptr;
                fieldForwardings.push_back(resolved);
            }
        }

        // Known body calls need not invalidate every field of a carrier. Propagate their
        // actual possible writes first; bodyless and unknown callees remain conservative.
        auto hasEscapeBody = [](const SymbolFunction& function) {
            if (function.isForeignOrEmptyOrAttribute())
                return false;
            const auto* decl = function.decl() ? function.decl()->safeCast<AstFunctionDecl>() : nullptr;
            return decl && decl->nodeBodyRef.isValid();
        };

        bool writesChanged = true;
        while (writesChanged)
        {
            writesChanged = false;
            for (const SemaEscapeFieldSummaryForwarding& forwarding : fieldForwardings)
            {
                if (!forwarding.caller || !forwarding.callee || !forwarding.field || forwarding.calleeFreesProjectedPointer)
                    continue;

                const std::string_view fieldName = forwarding.field->name(ctx);
                if (forwarding.callee->hasFreedParamField(forwarding.calleeParamIndex, fieldName))
                    continue;

                const bool bodylessMayWrite = !hasEscapeBody(*forwarding.callee) &&
                                              !forwarding.callee->hasCompleteParamFieldWriteSummary();
                if (!bodylessMayWrite && !forwarding.callee->mayWriteUnknownParamFields() &&
                    !forwarding.callee->hasPossiblyWrittenParamField(forwarding.calleeParamIndex, fieldName))
                    continue;

                if (!forwarding.caller->hasPossiblyWrittenParamField(forwarding.callerParamIndex, fieldName))
                {
                    forwarding.caller->markParamFieldPossiblyWritten(forwarding.callerParamIndex, fieldName);
                    writesChanged = true;
                }
            }
        }

        // Field frees can cross wrappers only after every callee has finished sema.
        // Resolve release effects to a fixpoint so wrapper chains are independent of job order.
        bool changed = true;
        while (changed)
        {
            changed = false;
            for (const SemaEscapeFieldSummaryForwarding& forwarding : fieldForwardings)
            {
                if (!forwarding.caller || !forwarding.callee || !forwarding.field)
                    continue;
                if (forwarding.callerFieldWrittenBeforeCall)
                    continue;

                const std::string_view fieldName        = forwarding.field->name(ctx);
                const bool             calleeFreesField = forwarding.calleeFreesProjectedPointer ? (forwarding.callee->freesParamsMask() & (1ULL << forwarding.calleeParamIndex)) != 0 : forwarding.callee->hasFreedParamField(forwarding.calleeParamIndex, fieldName);
                if (!calleeFreesField)
                    continue;

                const size_t beforeFreed = forwarding.caller->freedParamFields().size();
                const size_t beforeReset = forwarding.caller->resetParamFields().size();
                forwarding.caller->addFreedParamField(forwarding.callerParamIndex, fieldName, true);
                if (!forwarding.calleeFreesProjectedPointer && forwarding.callee->hasResetParamField(forwarding.calleeParamIndex, fieldName) &&
                    forwarding.caller->hasFreedParamField(forwarding.callerParamIndex, fieldName))
                    forwarding.caller->addResetParamField(forwarding.callerParamIndex, fieldName);
                changed |= beforeFreed != forwarding.caller->freedParamFields().size() || beforeReset != forwarding.caller->resetParamFields().size();
            }
        }

        // Chain opaque-call summaries before judging escapes: returned and stored
        // parameters propagate through wrappers. Masks only grow, so recursive cycles
        // converge. Semantic jobs are drained here, making mask updates race-free.
        auto propagateReallocation = [](const SemaEscapeSummaryEdge& edge, const SemaEscapeDeferredGuard* payloadGuard) {
            const uint64_t beforeMask    = edge.caller->reallocatesParamsMask();
            const size_t   beforeFields  = edge.caller->reallocatedParamFields().size();
            const bool     beforeUnknown = edge.caller->reallocatesParamProjectionUnknown(edge.callerParamIndex);

            if (edge.callerProjectionField)
            {
                edge.caller->addReallocatesParamField(edge.callerParamIndex, *edge.callerProjectionField);
            }
            else
            {
                const auto     fields      = payloadGuard ? payloadGuard->callee->returnedPayloadParamFields() : edge.callee->reallocatedParamFields();
                const uint32_t sourceParam = payloadGuard ? payloadGuard->paramIndex : edge.calleeParamIndex;
                bool           copiedField = false;
                for (const SymbolFunction::ParamField& entry : fields)
                {
                    if (entry.paramIndex != sourceParam || !entry.field)
                        continue;

                    edge.caller->addReallocatesParamField(edge.callerParamIndex, *entry.field);
                    copiedField = true;
                }

                // Imported/opaque summaries currently carry only the conservative bit.
                if (!copiedField ||
                    (payloadGuard ? payloadGuard->callee->returnsPayloadParamProjectionUnknown(sourceParam) : edge.callee->reallocatesParamProjectionUnknown(sourceParam)))
                    edge.caller->addReallocatesParam(edge.callerParamIndex);
            }

            return beforeMask != edge.caller->reallocatesParamsMask() ||
                   beforeFields != edge.caller->reallocatedParamFields().size() ||
                   beforeUnknown != edge.caller->reallocatesParamProjectionUnknown(edge.callerParamIndex);
        };

        auto propagateReturnedPayload = [](const SemaEscapeSummaryEdge& edge, const SymbolFunction& source, uint32_t sourceParam) {
            const uint64_t beforeMask    = edge.caller->returnsPayloadParamsMask();
            const size_t   beforeFields  = edge.caller->returnedPayloadParamFields().size();
            const bool     beforeUnknown = edge.caller->returnsPayloadParamProjectionUnknown(edge.callerParamIndex);

            if (edge.callerProjectionField)
            {
                edge.caller->addReturnsPayloadParamField(edge.callerParamIndex, *edge.callerProjectionField);
            }
            else
            {
                bool copiedField = false;
                for (const SymbolFunction::ParamField& entry : source.returnedPayloadParamFields())
                {
                    if (entry.paramIndex != sourceParam || !entry.field)
                        continue;

                    edge.caller->addReturnsPayloadParamField(edge.callerParamIndex, *entry.field);
                    copiedField = true;
                }

                if (!copiedField || source.returnsPayloadParamProjectionUnknown(sourceParam))
                    edge.caller->addReturnsPayloadParam(edge.callerParamIndex);
            }

            return beforeMask != edge.caller->returnsPayloadParamsMask() ||
                   beforeFields != edge.caller->returnedPayloadParamFields().size() ||
                   beforeUnknown != edge.caller->returnsPayloadParamProjectionUnknown(edge.callerParamIndex);
        };

        auto propagateReturnedFields = [](const SemaEscapeSummaryEdge& edge, const SymbolFunction& source, uint32_t sourceParam) {
            const size_t before  = edge.caller->returnFieldBorrows().size();
            const auto   forward = [&](std::span<const SymbolFunction::ReturnFieldBorrow> entries) {
                for (const SymbolFunction::ReturnFieldBorrow& entry : entries)
                {
                    if (entry.paramIndex == sourceParam)
                        edge.caller->addReturnFieldBorrowParam(edge.callerParamIndex, entry.fieldName);
                }
            };
            forward(source.returnFieldBorrows());
            forward(source.importedReturnFieldBorrows());
            return before != edge.caller->returnFieldBorrows().size();
        };

        auto propagateStoredPair = [](const SemaEscapeSummaryEdge& edge, const bool indirect) {
            const uint64_t before = storedBorrowPairs(*edge.caller, indirect);
            edge.caller->addStoresIntoParam(edge.callerIntoParamIndex, edge.callerParamIndex, indirect);
            // Parameter pairs outside the packed summary leave it unchanged.
            return storedBorrowPairs(*edge.caller, indirect) != before;
        };

        // Resolve return routes first: discovering later that an intermediate result
        // is an owned payload must not leave an already-published free of its owner.
        for (const bool returnPhase : {true, false})
        {
            bool changed = !edges.empty();

            while (changed)
            {
                changed = false;

                for (const SemaEscapeSummaryEdge& edge : edges)
                {
                    if (edge.kind == SemaEscapeSummaryEdgeKind::ExternalToExternal || edge.kind == SemaEscapeSummaryEdgeKind::ExternalToPair || edge.kind == SemaEscapeSummaryEdgeKind::RetentionToPair)
                    {
                        if (returnPhase || !edge.caller || !edge.callee)
                            continue;

                        const bool observes = edge.kind != SemaEscapeSummaryEdgeKind::RetentionToPair && edge.callee->observesExternalBorrows();

                        const bool retains = edge.kind != SemaEscapeSummaryEdgeKind::ExternalToExternal &&
                                             (edge.callee->returnBorrowsParamsMask() || edge.callee->storesParamsMask() || edge.callee->storesIntoParamPairs() ||
                                              edge.callee->returnsIndirectParamsMask() || edge.callee->storesIndirectParamsMask() || edge.callee->storesIndirectIntoParamPairs());
                        if (!observes && !retains)
                            continue;

                        if (edge.kind == SemaEscapeSummaryEdgeKind::ExternalToExternal)
                        {
                            if (!edge.caller->observesExternalBorrows())
                            {
                                edge.caller->markExternalBorrowObservation();
                                changed = true;
                            }
                        }
                        else if (propagateStoredPair(edge, false))
                        {
                            changed = true;
                        }

                        continue;
                    }

                    if ((edge.kind == SemaEscapeSummaryEdgeKind::ReturnToReturn) != returnPhase || !summaryGuardsMatch(edge, false))
                        continue;

                    const bool                     storageRoute = !edge.callerIndirect && !edge.calleeIndirect && summaryGuardsMatch(edge, true);
                    const SemaEscapeDeferredGuard* payloadGuard = storageRoute ? summaryPayloadGuard(edge) : nullptr;
                    const uint64_t                 calleeBit    = 1ULL << edge.calleeParamIndex;
                    const uint64_t                 callerBit    = 1ULL << edge.callerParamIndex;

                    switch (edge.kind)
                    {
                        case SemaEscapeSummaryEdgeKind::ExternalToExternal:
                        case SemaEscapeSummaryEdgeKind::ExternalToPair:
                        case SemaEscapeSummaryEdgeKind::RetentionToPair:
                            break; // Handled before the parameter-mask edges.

                        case SemaEscapeSummaryEdgeKind::ReturnToReturn:
                            if ((returnBorrowMask(*edge.callee, edge.calleeIndirect) & calleeBit) && !(returnBorrowMask(*edge.caller, edge.callerIndirect) & callerBit))
                            {
                                edge.caller->addReturnBorrowsParam(edge.callerParamIndex, edge.callerIndirect);
                                changed = true;
                            }

                            if (storageRoute && !edge.viaStoredField && (edge.callee->returnsStorageParamsMask() & calleeBit) && !(edge.caller->returnsStorageParamsMask() & callerBit))
                            {
                                edge.caller->addReturnsStorageParam(edge.callerParamIndex);
                                changed = true;
                            }

                            if (!edge.callerIndirect && !edge.calleeIndirect && !edge.viaStoredField)
                            {
                                const bool guardsPreserveStorage = std::ranges::all_of(edge.returnGuards, [](const SemaEscapeDeferredGuard& guard) {
                                    return guard.callee && !guard.indirect && (guard.callee->returnsStorageParamsMask() & (1ULL << guard.paramIndex));
                                });
                                if (guardsPreserveStorage && edge.callee->returnTypeRef() == edge.caller->returnTypeRef() &&
                                    propagateReturnedFields(edge, *edge.callee, edge.calleeParamIndex))
                                    changed = true;

                                if ((edge.callee->returnsStorageParamsMask() & calleeBit) && !edge.returnGuards.empty())
                                {
                                    const SemaEscapeDeferredGuard& source               = edge.returnGuards.front();
                                    const bool                     laterPreserveStorage = std::ranges::all_of(edge.returnGuards.begin() + 1, edge.returnGuards.end(), [](const SemaEscapeDeferredGuard& guard) {
                                        return guard.callee && !guard.indirect && (guard.callee->returnsStorageParamsMask() & (1ULL << guard.paramIndex));
                                    });
                                    if (source.callee && !source.indirect && laterPreserveStorage &&
                                        source.callee->returnTypeRef() == edge.caller->returnTypeRef() &&
                                        propagateReturnedFields(edge, *source.callee, source.paramIndex))
                                        changed = true;
                                }
                            }

                            // Returning an accessor's payload preserves that payload route
                            // only when the forwarded argument was its owner.
                            if (storageRoute && !edge.viaStoredField && payloadGuard && (edge.callee->returnsStorageParamsMask() & calleeBit))
                            {
                                if (propagateReturnedPayload(edge, *payloadGuard->callee, payloadGuard->paramIndex))
                                    changed = true;
                            }
                            else if (storageRoute && !edge.viaStoredField && (edge.callee->returnsPayloadParamsMask() & calleeBit) && propagateReturnedPayload(edge, *edge.callee, edge.calleeParamIndex))
                                changed = true;

                            break;

                        case SemaEscapeSummaryEdgeKind::ReturnToStores:
                            if ((returnBorrowMask(*edge.callee, edge.calleeIndirect) & calleeBit) && !(storedBorrowMask(*edge.caller, edge.callerIndirect) & callerBit))
                            {
                                edge.caller->addStoresParam(edge.callerParamIndex, edge.callerIndirect);
                                changed = true;
                            }
                            break;

                        case SemaEscapeSummaryEdgeKind::StoresToStores:
                            if ((storedBorrowMask(*edge.callee, edge.calleeIndirect) & calleeBit) && !(storedBorrowMask(*edge.caller, edge.callerIndirect) & callerBit))
                            {
                                edge.caller->addStoresParam(edge.callerParamIndex, edge.callerIndirect);
                                changed = true;
                            }

                            // Forward frees through wrappers. Freeing a parameter's owned
                            // payload invalidates its views without freeing the owner itself.
                            // A carrier that merely stores the parameter is a different
                            // allocation, so freeing it establishes no free of that parameter.
                            if (storageRoute && (edge.callee->freesParamsMask() & calleeBit) && !edge.viaStoredField)
                            {
                                if (edge.viaOwnedPayload || payloadGuard)
                                {
                                    if (propagateReallocation(edge, payloadGuard))
                                        changed = true;
                                }
                                else if (!(edge.caller->freesParamsMask() & callerBit))
                                {
                                    edge.caller->addFreesParam(edge.callerParamIndex);
                                    changed = true;
                                }
                            }

                            // A value read out of the parameter's box and handed to a freeing
                            // callee releases what the box holds, never the box.
                            if (edge.callerIndirect && edge.viaParameterPointee && !edge.viaOwnedPayload &&
                                summaryGuardsMatch(edge, true) &&
                                ((edge.calleeIndirect ? edge.callee->freesIndirectParamsMask() : edge.callee->freesParamsMask()) & calleeBit) &&
                                !(edge.caller->freesIndirectParamsMask() & callerBit))
                            {
                                edge.caller->addFreesParam(edge.callerParamIndex, true);
                                changed = true;
                            }

                            // A method that hands its receiver to one that reallocates the
                            // payload reallocates it too: 'append' through 'reserve'.
                            if (storageRoute && (edge.callee->reallocatesParamsMask() & calleeBit) && propagateReallocation(edge, payloadGuard))
                            {
                                changed = true;
                            }
                            break;

                        case SemaEscapeSummaryEdgeKind::PairToPair:
                            if (SymbolFunction::hasStoresIntoPair(storedBorrowPairs(*edge.callee, edge.calleeIndirect), edge.calleeIntoParamIndex, edge.calleeParamIndex) &&
                                propagateStoredPair(edge, edge.callerIndirect))
                            {
                                changed = true;
                            }
                            break;

                        // Stores through an accessor result reach the receiver only when
                        // the final return summary says it returns the receiver's storage.
                        case SemaEscapeSummaryEdgeKind::ReturnToPair:
                            if (!edge.calleeIndirect && summaryGuardsMatch(edge, true) && (edge.callee->returnsStorageParamsMask() & calleeBit) &&
                                propagateStoredPair(edge, edge.callerIndirect))
                            {
                                changed = true;
                            }
                            break;
                    }
                }
            }
        }

        if (checks.empty())
            return;

        // Records were appended by concurrently running sema jobs: sort them so the
        // report order is stable whatever thread analyzed what.
        std::ranges::sort(checks, [](const SemaEscapeDeferredCheck& a, const SemaEscapeDeferredCheck& b) {
            if (a.fileRef != b.fileRef)
                return a.fileRef < b.fileRef;
            if (a.siteRange.offset != b.siteRange.offset)
                return a.siteRange.offset < b.siteRange.offset;
            if (a.paramIndex != b.paramIndex)
                return a.paramIndex < b.paramIndex;
            if (a.indirect != b.indirect)
                return a.indirect < b.indirect;
            if (a.callee != b.callee)
                return std::less<const SymbolFunction*>{}(a.callee, b.callee);
            if (a.judgeStores != b.judgeStores)
                return a.judgeStores < b.judgeStores;
            if (a.judgePairs != b.judgePairs)
                return a.judgePairs < b.judgePairs;
            if (a.intoParamIndex != b.intoParamIndex)
                return a.intoParamIndex < b.intoParamIndex;
            if (a.guards.size() != b.guards.size())
                return a.guards.size() < b.guards.size();

            return a.symName < b.symName;
        });

        const SemaEscapeDeferredCheck* previous = nullptr;
        for (const SemaEscapeDeferredCheck& check : checks)
        {
            if (!check.callee && !check.alwaysInvalidated)
                continue;

            // A site can be recorded once per escape route; a re-run sema node must
            // not report twice.
            if (previous &&
                previous->fileRef == check.fileRef &&
                previous->siteRange.offset == check.siteRange.offset &&
                previous->paramIndex == check.paramIndex &&
                previous->indirect == check.indirect &&
                previous->callee == check.callee &&
                previous->judgeStores == check.judgeStores &&
                previous->judgePairs == check.judgePairs &&
                previous->intoParamIndex == check.intoParamIndex &&
                previous->guards.size() == check.guards.size() &&
                std::equal(previous->guards.begin(), previous->guards.end(), check.guards.begin()) &&
                previous->symName == check.symName &&
                previous->diagId == check.diagId)
                continue;

            previous = &check;

            DiagnosticId diagId = check.diagId;
            if (check.judgeReallocates && !check.alwaysInvalidated)
            {
                // A method that cannot move or release what its receiver owns leaves
                // every view into that payload valid.
                if (!check.alwaysInvalidated && !((check.callee->reallocatesParamsMask() >> check.paramIndex) & 1))
                    continue;

                // An accessor exposes the payload; identity wrappers can forward
                // that storage without introducing another payload of their own.
                // Resolve the complete route only after its summaries converge.
                const auto accessor = std::ranges::find_if(check.guards, [](const SemaEscapeDeferredGuard& guard) {
                    return guard.callee && !guard.indirect && (guard.callee->returnsPayloadParamsMask() & (1ULL << guard.paramIndex));
                });
                if (!check.guards.empty() && accessor == check.guards.end())
                    continue;

                SmallVector4<const SymbolVariable*> borrowedFields;
                bool                                borrowedFieldsUnknown = false;
                if (check.borrowedPayloadField)
                {
                    borrowedFields.push_back(check.borrowedPayloadField);
                }
                else if (!check.guards.empty())
                {
                    if (accessor->callee->returnsPayloadParamProjectionUnknown(accessor->paramIndex))
                    {
                        borrowedFieldsUnknown = true;
                    }
                    else
                    {
                        for (const SymbolFunction::ParamField& entry : accessor->callee->returnedPayloadParamFields())
                        {
                            if (entry.paramIndex == accessor->paramIndex && entry.field)
                                borrowedFields.push_back(entry.field);
                        }

                        borrowedFieldsUnknown = borrowedFields.empty();
                    }
                }
                else
                {
                    borrowedFieldsUnknown = true;
                }

                for (auto it = borrowedFields.begin(); it != borrowedFields.end();)
                {
                    if (std::ranges::find(check.detachedPayloadFields, *it) != check.detachedPayloadFields.end())
                        it = borrowedFields.erase(it);
                    else
                        ++it;
                }

                if (!borrowedFieldsUnknown && borrowedFields.empty())
                    continue;

                SmallVector4<const SymbolVariable*> affectedFields;
                bool                                affectedFieldsUnknown = false;
                if (check.receiverProjectionField)
                {
                    affectedFields.push_back(check.receiverProjectionField);
                }
                else if (check.callee->reallocatesParamProjectionUnknown(check.paramIndex))
                {
                    affectedFieldsUnknown = true;
                }
                else
                {
                    for (const SymbolFunction::ParamField& entry : check.callee->reallocatedParamFields())
                    {
                        if (entry.paramIndex == check.paramIndex && entry.field)
                            affectedFields.push_back(entry.field);
                    }

                    affectedFieldsUnknown = affectedFields.empty();
                }

                // A reallocation the summary cannot place may be any buffer of the owner
                // regrowing, which is why it reaches every buffer view. An owning pointer
                // names one allocation that is never regrown: it ends only where the callee
                // releases, clears or replaces that very field, and those effects carry the
                // field's name even across a module boundary.
                if (affectedFieldsUnknown && !borrowedFieldsUnknown)
                {
                    const bool touchesOwningPointer = std::ranges::any_of(borrowedFields, [&](const SymbolVariable* field) {
                        if (!field->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                            return true;

                        const std::string_view name = field->name(ctx);
                        return check.callee->hasFreedParamField(check.paramIndex, name) ||
                               check.callee->hasResetParamField(check.paramIndex, name) ||
                               check.callee->hasPossiblyWrittenParamField(check.paramIndex, name);
                    });
                    if (!touchesOwningPointer)
                        continue;
                }

                if (!borrowedFieldsUnknown && !affectedFieldsUnknown)
                {
                    const bool fieldHit = std::ranges::any_of(borrowedFields, [&affectedFields](const SymbolVariable* borrowedField) {
                        return std::ranges::find(affectedFields, borrowedField) != affectedFields.end();
                    });
                    if (!fieldHit)
                        continue;
                }
            }
            else if (check.alwaysInvalidated)
            {
                // Tagged-union assignment replaces the payload selected by this path.
            }
            else if (check.judgeAlways)
            {
                // Certain from the callee's identity: no summary to consult.
            }
            else if (check.judgePairs)
            {
                if (!SymbolFunction::hasStoresIntoPair(storedBorrowPairs(*check.callee, check.indirect), check.intoParamIndex, check.paramIndex))
                    continue;
            }
            else if (check.judgeStores)
            {
                // Stored arguments escape; freed arguments are invalidated. Releasing
                // an owner's heap payload is legitimate and checked separately.
                const bool storesHit = (storedBorrowMask(*check.callee, check.indirect) >> check.paramIndex) & 1;
                const bool freesHit  = !check.indirect && ((check.callee->freesParamsMask() >> check.paramIndex) & 1);
                if (!storesHit && !freesHit)
                    continue;

                if (!storesHit)
                {
                    if (check.ownerSource)
                        continue;

                    if (check.selectedCarrierType.isValid())
                    {
                        // One selected field can contain the borrowed pointer even though
                        // the enclosing result is a separately allocated carrier. Every
                        // later wrapper must return that selected pointer's storage.
                        if (!check.selectedReturnField)
                            continue;
                        const std::string_view fieldName        = check.selectedReturnField->name(ctx);
                        bool                   foundFieldOrigin = false;
                        bool                   validFieldRoute  = true;
                        for (const SemaEscapeDeferredGuard& guard : check.guards)
                        {
                            if (!guard.callee || guard.indirect)
                            {
                                validFieldRoute = false;
                                break;
                            }

                            if (!foundFieldOrigin)
                            {
                                if (guard.callee->returnTypeRef() != check.selectedCarrierType ||
                                    !guard.callee->hasReturnFieldBorrowParam(guard.paramIndex, fieldName))
                                {
                                    validFieldRoute = false;
                                    break;
                                }
                                foundFieldOrigin = true;
                            }
                            else if (!(guard.callee->returnsStorageParamsMask() & (1ULL << guard.paramIndex)))
                            {
                                validFieldRoute = false;
                                break;
                            }
                        }
                        if (!foundFieldOrigin || !validFieldRoute)
                            continue;
                    }
                    else if (check.viaStoredField)
                        continue;
                    else if (std::ranges::any_of(check.guards, [](const SemaEscapeDeferredGuard& guard) {
                                 return !guard.callee || guard.indirect || !(guard.callee->returnsStorageParamsMask() & (1ULL << guard.paramIndex));
                             }))
                        continue;

                    diagId = DiagnosticId::sanity_err_free_borrowed;
                }
            }
            else
            {
                if (!(returnBorrowMask(*check.callee, check.indirect) & (1ULL << check.paramIndex)))
                    continue;
            }

            const bool guardMiss = std::ranges::any_of(check.guards, [](const SemaEscapeDeferredGuard& guard) {
                if (!guard.callee)
                    return true;

                const uint64_t mask = guard.requireStorageRoute
                                          ? (guard.indirect
                                                 ? 0
                                                 : guard.callee->returnsStorageParamsMask() | guard.callee->returnsPayloadParamsMask())
                                          : returnBorrowMask(*guard.callee, guard.indirect);
                return !(mask & (1ULL << guard.paramIndex));
            });
            if (guardMiss)
                continue;

            Diagnostic diag = Diagnostic::get(diagId, check.fileRef);
            diag.last().addSpan(check.siteRange);
            if (!check.symName.empty())
                diag.addArgument(Diagnostic::ARG_SYM, check.symName);
            if (!check.valueName.empty())
                diag.addArgument(Diagnostic::ARG_VALUE, check.valueName);

            diag.addArgument(Diagnostic::ARG_WHAT, check.what);
            if (check.typeRef.isValid())
                diag.addArgument(Diagnostic::ARG_TYPE, check.typeRef);

            if (check.noteId != DiagnosticId::None)
            {
                diag.addNote(check.noteId);
                if (!check.noteSymName.empty())
                    diag.last().addArgument(Diagnostic::ARG_SYM, check.noteSymName);
                diag.last().addSpan(check.noteRange);
            }

            if (check.note2Id != DiagnosticId::None)
            {
                diag.addNote(check.note2Id);
                if (!check.note2SymName.empty())
                    diag.last().addArgument(Diagnostic::ARG_SYM, check.note2SymName);
                diag.last().addSpan(check.note2Range);
            }

            for (const SemaEscapeDeferredGuard& guard : check.guards)
            {
                if (!guard.callee)
                    continue;

                SemaError::addSymbolNote(ctx, diag, DiagnosticId::sema_note_borrow_propagated_through, *guard.callee);
            }

            diag.report(ctx);
        }
    }
}

SWC_END_NAMESPACE();
