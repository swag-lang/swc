#include "pch.h"
#include "Compiler/Sema/Helpers/SemaPurity.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbols.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_PURITY_BUDGET = 64;

    bool resolveFunctionDeclInCurrentAst(const Sema& sema, const SymbolFunction& fn, const AstFunctionDecl*& outDecl)
    {
        outDecl = nullptr;

        const AstNode* declNode = fn.decl();
        if (!declNode || !declNode->is(AstNodeId::FunctionDecl))
            return false;

        // Expansion clones belong to the destination AST while retaining their
        // original source locations. Check node ownership, not source provenance.
        if (!sema.ast().tryFindNodeRef(declNode).isValid())
            return false;

        outDecl = &declNode->cast<AstFunctionDecl>();
        return true;
    }

    AstNodeRef functionBodyRef(const AstFunctionDecl& decl)
    {
        if (decl.nodeBodyRef.isInvalid())
            return AstNodeRef::invalid();

        return decl.nodeBodyRef;
    }

    bool isWritableLocalVariable(const SymbolFunction& fn, const Symbol* sym)
    {
        if (!sym || !sym->isVariable())
            return false;

        const auto* var = &sym->cast<SymbolVariable>();
        if (var->hasExtraFlag(SymbolVariableFlagsE::Let))
            return false;

        return var->isFunctionLocalVariable(fn);
    }

    bool isFunctionParameter(const SymbolFunction& fn, const SymbolVariable& var)
    {
        const auto& params = fn.parameters();
        const auto  index  = var.parameterIndex();
        if (index < params.size() && params[index] == &var)
            return true;

        return std::ranges::find(params, &var) != params.end();
    }

    bool isFunctionLocalVariable(const SymbolFunction& fn, const SymbolVariable& var)
    {
        if (var.isFunctionLocalVariable(fn))
            return true;

        return fn.containsLocalVariable(var);
    }

    bool isFunctionInputOrLocalVariable(const SymbolFunction& fn, const SymbolVariable& var)
    {
        return isFunctionParameter(fn, var) || isFunctionLocalVariable(fn, var);
    }

    bool isPureVariableRead(Sema& sema, const SymbolFunction& fn, AstNodeRef nodeRef)
    {
        const SemaNodeView view = sema.viewSymbol(nodeRef);
        if (!view.hasSymbol() || !view.sym() || !view.sym()->isVariable())
            return true;

        const auto& var = view.sym()->cast<SymbolVariable>();
        return isFunctionInputOrLocalVariable(fn, var);
    }

    bool isPureMemberAccessBase(Sema& sema, const SymbolFunction& fn, AstNodeRef memberRef)
    {
        const SemaNodeView view = sema.viewSymbol(memberRef);
        if (!view.hasSymbol() || !view.sym() || !view.sym()->isVariable())
            return true;

        const auto& var = view.sym()->cast<SymbolVariable>();
        if (isFunctionInputOrLocalVariable(fn, var))
            return true;

        const SymbolMap* owner = var.ownerSymMap();
        if (!owner)
            return false;

        return owner->isStruct() || owner->isInterface();
    }

    bool isWritableAssignmentTarget(Sema& sema, const SymbolFunction& fn, AstNodeRef leftRef)
    {
        if (leftRef.isInvalid())
            return false;

        const AstNodeRef resolvedLeftRef = sema.resolvedNodeRef(leftRef);
        if (resolvedLeftRef.isInvalid())
            return false;

        const AstNode& leftNode = sema.node(resolvedLeftRef);
        if (!leftNode.is(AstNodeId::Identifier))
            return false;

        const SemaNodeView leftView = sema.viewSymbol(resolvedLeftRef);
        if (!leftView.hasSymbol())
            return false;

        return isWritableLocalVariable(fn, leftView.sym());
    }

    bool isPureCall(Sema& sema, const SymbolFunction& fn, AstNodeRef callRef)
    {
        const SemaNodeView callView = sema.viewSymbol(callRef);
        if (!callView.hasSymbol())
            return false;

        Symbol* calledSymbol = callView.sym();
        if (!calledSymbol || !calledSymbol->isFunction())
            return false;

        const auto& calledFn = calledSymbol->cast<SymbolFunction>();
        if (&calledFn == &fn)
            return true;

        if (calledFn.isForeign())
            return false;

        return calledFn.isPure();
    }

    bool isPureHiddenCall(const SymbolFunction& fn, const SymbolFunction* calledFn)
    {
        if (!calledFn)
            return true;
        if (calledFn == &fn)
            return true;
        if (calledFn->isForeign())
            return false;

        return calledFn->isPure();
    }

    template<typename T>
    bool isPureHiddenSpecOpPayload(Sema& sema, const SymbolFunction& fn, AstNodeRef nodeRef)
    {
        const auto* payload = sema.semaPayload<T>(nodeRef);
        if (!payload)
            return true;

        return isPureHiddenCall(fn, payload->calledFn);
    }

    bool isPureHiddenSpecOpCalls(Sema& sema, const SymbolFunction& fn, AstNodeRef nodeRef, const AstNode& node)
    {
        switch (node.id())
        {
            case AstNodeId::AssignStmt:
                return isPureHiddenSpecOpPayload<AssignSpecOpPayload>(sema, fn, nodeRef);

            case AstNodeId::SingleVarDecl:
            case AstNodeId::MultiVarDecl:
                return isPureHiddenSpecOpPayload<VarInitSpecOpPayload>(sema, fn, nodeRef);

            default:
                return true;
        }
    }

    bool isPureFunctionBody(Sema& sema, const SymbolFunction& fn, AstNodeRef rootRef, uint32_t& budget)
    {
        if (rootRef.isInvalid())
            return false;

        SmallVector<AstNodeRef> toScan;
        toScan.push_back(rootRef);

        while (!toScan.empty())
        {
            if (!budget)
                return false;

            budget--;

            const AstNodeRef currentRef = sema.resolvedNodeRef(toScan.back());
            toScan.pop_back();
            if (currentRef.isInvalid())
                return false;

            // Lifecycle hooks are calls no node shows: a local's drop at scope exit, a copy or
            // move hook on a transfer. A body handling such a value is not pure.
            const SemaNodeView typeView = sema.viewType(currentRef);
            if (typeView.typeRef().isValid() && SemaHelpers::typeHasLifecycle(sema.ctx(), typeView.typeRef()))
                return false;

            const AstNode& node = sema.node(currentRef);
            if (!isPureHiddenSpecOpCalls(sema, fn, currentRef, node))
                return false;
            if (node.is(AstNodeId::Identifier) && !isPureVariableRead(sema, fn, currentRef))
                return false;

            if (const auto* castNode = node.safeCast<AstCastExpr>())
            {
                const auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(currentRef);
                if (lowering && lowering->fallibleDynamicCast)
                    return false;

                const SemaNodeView result = sema.viewTypeConstant(currentRef);
                if (!result.hasType())
                    return false;
                if (!result.hasConstant() && (result.type()->isIntLike() || result.type()->isAnyPointer()))
                {
                    const AstNodeRef   operandRef = castNode->nodeExprRef;
                    const SemaNodeView operand    = sema.viewType(operandRef);
                    if (!operand.hasType())
                        return false;

                    // Integer addresses and opaque function pointers lose their relocation
                    // when returned as JIT bytes. They must use the loaded program's address.
                    const TypeRef   operandTypeRef = operand.type()->unwrap(sema.ctx(), operand.typeRef(), TypeExpandE::Alias);
                    const TypeInfo& operandType    = sema.typeMgr().get(operandTypeRef);
                    if (operandType.isFunction() || (result.type()->isIntLike() && operandType.isAnyPointer()))
                        return false;
                }
            }

            if (node.is(AstNodeId::AssignStmt))
            {
                const auto& assignStmt = node.cast<AstAssignStmt>();
                if (!isWritableAssignmentTarget(sema, fn, assignStmt.nodeLeftRef))
                    return false;

                if (assignStmt.nodeRightRef.isValid())
                    toScan.push_back(assignStmt.nodeRightRef);

                continue;
            }

            if (node.is(AstNodeId::MemberAccessExpr))
            {
                if (!isPureMemberAccessBase(sema, fn, currentRef))
                    return false;

                const auto& memberAccess = node.cast<AstMemberAccessExpr>();
                if (memberAccess.nodeLeftRef.isValid())
                    toScan.push_back(memberAccess.nodeLeftRef);

                continue;
            }

            if (node.is(AstNodeId::CallExpr) || node.is(AstNodeId::IntrinsicCallExpr))
            {
                if (!isPureCall(sema, fn, currentRef))
                    return false;
            }

            SmallVector<AstNodeRef> children;
            node.collectChildrenFromAst(children, sema.ast());

            for (const AstNodeRef childRef : std::ranges::reverse_view(children))
            {
                if (childRef.isValid())
                    toScan.push_back(childRef);
            }
        }

        return true;
    }
}

namespace
{
    // One node of a function body with the node it was reached from.
    struct BodyVisit
    {
        AstNodeRef ref;
        uint32_t   parent;
        bool       nested;
    };

    constexpr uint32_t K_NO_PARENT = UINT32_MAX;

    AstNodeRef stripParens(Sema& sema, AstNodeRef ref)
    {
        ref = sema.resolvedNodeRef(ref);
        while (ref.isValid() && sema.node(ref).is(AstNodeId::ParenExpr))
            ref = sema.resolvedNodeRef(sema.node(ref).cast<AstParenExpr>().nodeExprRef);
        return ref;
    }

    const TypeInfo* storedType(Sema& sema, AstNodeRef ref)
    {
        const TypeRef typeRef = SemaNodeView(sema, ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        return typeRef.isValid() ? &sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef) : nullptr;
    }

    const SymbolVariable* localOf(Sema& sema, const SymbolFunction& fn, AstNodeRef ref)
    {
        if (ref.isInvalid() || !sema.node(ref).is(AstNodeId::Identifier))
            return nullptr;

        const SemaNodeView view = sema.viewSymbol(ref);
        if (!view.hasSymbol() || !view.sym() || !view.sym()->isVariable())
            return nullptr;

        const auto& var = view.sym()->cast<SymbolVariable>();
        if (var.hasGlobalStorage() || var.isClosureCapture() || var.hasExtraFlag(SymbolVariableFlagsE::Parameter) || var.hasExtraFlag(SymbolVariableFlagsE::RetVal))
            return nullptr;
        return isFunctionLocalVariable(fn, var) ? &var : nullptr;
    }

    void collectLocals(Sema& sema, const SymbolFunction& fn, AstNodeRef rootRef, std::unordered_set<const SymbolVariable*>& out)
    {
        SmallVector<AstNodeRef> pending;
        SmallVector<AstNodeRef> children;
        RefSet<AstNodeRef>      visited;
        pending.push_back(rootRef);
        while (!pending.empty())
        {
            const AstNodeRef ref = sema.resolvedNodeRef(pending.back());
            pending.pop_back();
            if (ref.isInvalid() || !visited.insert(ref))
                continue;
            if (const SymbolVariable* var = localOf(sema, fn, ref))
                out.insert(var);

            children.clear();
            sema.node(ref).collectChildrenFromAst(children, sema.ast());
            for (const AstNodeRef child : children)
                pending.push_back(child);
        }
    }

    // A use of a returned local that leaves its address with this function alone: the local
    // is returned, or one of its scalar fields is read or written in place.
    bool isBlindLocalUse(Sema& sema, const std::vector<BodyVisit>& visits, uint32_t index)
    {
        if (visits[index].nested)
            return false;

        uint32_t top = index;
        for (;;)
        {
            const uint32_t parent = visits[top].parent;
            if (parent == K_NO_PARENT)
                return false;

            const AstNode&  parentNode = sema.node(visits[parent].ref);
            const TypeInfo* topType    = storedType(sema, visits[top].ref);
            if (parentNode.is(AstNodeId::ParenExpr) ||
                (parentNode.is(AstNodeId::MemberAccessExpr) && sema.resolvedNodeRef(parentNode.cast<AstMemberAccessExpr>().nodeLeftRef) == visits[top].ref && topType && topType->isStruct()))
            {
                top = parent;
                continue;
            }

            break;
        }

        const AstNode& parentNode = sema.node(visits[visits[top].parent].ref);
        if (stripParens(sema, visits[top].ref) == visits[index].ref)
            return parentNode.is(AstNodeId::ReturnStmt);

        const TypeInfo* topType = storedType(sema, visits[top].ref);
        if (!topType || !(topType->isBool() || topType->isIntLike() || topType->isFloat()))
            return false;
        return parentNode.is(AstNodeId::AssignStmt) || parentNode.is(AstNodeId::BinaryExpr) || parentNode.is(AstNodeId::RelationalExpr) || parentNode.is(AstNodeId::LogicalExpr);
    }

    // Every 'return' hands back constant data, a copy of existing storage, or a local that
    // may live in the return storage itself and that only blind uses ever name.
    bool buildsReturnStorageBlind(Sema& sema, const SymbolFunction& fn, AstNodeRef bodyRef)
    {
        const TypeRef returnTypeRef = fn.returnTypeRef();
        if (returnTypeRef.isInvalid() || SemaHelpers::typeHasLifecycle(sema.ctx(), returnTypeRef))
            return false;

        const TypeInfo& returnType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), returnTypeRef);

        std::vector<BodyVisit>                    visits;
        std::vector<uint32_t>                     pending;
        std::unordered_set<const SymbolVariable*> returned;
        std::unordered_set<const SymbolVariable*> hidden;
        RefSet<AstNodeRef>                        visited;
        SmallVector<AstNodeRef>                   children;
        bool                                      hasReturn = false;

        visits.push_back({bodyRef, K_NO_PARENT, false});
        pending.push_back(0);
        while (!pending.empty())
        {
            const uint32_t index = pending.back();
            pending.pop_back();

            const AstNodeRef ref = sema.resolvedNodeRef(visits[index].ref);
            if (ref.isInvalid())
                continue;

            visits[index].ref = ref;
            if (!visited.insert(ref))
            {
                collectLocals(sema, fn, ref, hidden);
                continue;
            }

            const AstNode& node   = sema.node(ref);
            bool           nested = visits[index].nested;
            if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
                nested = true;

            // An inline body names its arguments through its own parameters.
            if (const auto* expansion = sema.inlinePayload(ref); expansion && expansion->inlineRootRef == ref)
            {
                for (const auto& binding : expansion->argMappings)
                {
                    if (binding.exprRef.isValid())
                        collectLocals(sema, fn, binding.exprRef, hidden);
                }
            }

            if (node.is(AstNodeId::ReturnStmt) && !nested)
            {
                hasReturn = true;

                const AstNodeRef exprRef = stripParens(sema, node.cast<AstReturnStmt>().nodeExprRef);
                if (exprRef.isInvalid() || storedType(sema, exprRef) != &returnType)
                    return false;

                if (const SymbolVariable* local = localOf(sema, fn, exprRef))
                    returned.insert(local);
                else if (!sema.viewTypeConstant(exprRef).hasConstant() && !sema.node(exprRef).is(AstNodeId::Identifier) && !sema.node(exprRef).is(AstNodeId::MemberAccessExpr))
                    return false;
            }

            if (node.is(AstNodeId::SingleVarDecl))
            {
                // A returned local must itself be built blind.
                const SemaNodeView declView = sema.viewSymbol(ref);
                const AstNodeRef   initRef  = stripParens(sema, node.cast<AstSingleVarDecl>().nodeInitRef);
                if (declView.hasSymbol() && declView.sym() && declView.sym()->isVariable() && initRef.isValid() &&
                    (storedType(sema, initRef) != &returnType || (!sema.viewTypeConstant(initRef).hasConstant() && !sema.node(initRef).is(AstNodeId::Identifier) && !sema.node(initRef).is(AstNodeId::MemberAccessExpr))))
                    hidden.insert(&declView.sym()->cast<SymbolVariable>());
            }

            children.clear();
            node.collectChildrenFromAst(children, sema.ast());
            for (const AstNodeRef child : children)
            {
                if (child.isInvalid())
                    continue;
                visits.push_back({child, index, nested});
                pending.push_back(static_cast<uint32_t>(visits.size() - 1));
            }
        }

        if (!hasReturn)
            return false;

        for (const SymbolVariable* local : returned)
        {
            if (hidden.contains(local))
                return false;
        }

        for (uint32_t index = 0; index < visits.size(); ++index)
        {
            const SymbolVariable* local = localOf(sema, fn, visits[index].ref);
            if (local && returned.contains(local) && !isBlindLocalUse(sema, visits, index))
                return false;
        }

        return true;
    }
}

namespace SemaPurity
{
    void computeReturnStorageFlag(Sema& sema, SymbolFunction& sym)
    {
        sym.setBuildsReturnStorageBlind(false);

        const AstFunctionDecl* decl = nullptr;
        if (!resolveFunctionDeclInCurrentAst(sema, sym, decl))
            return;

        const AstNodeRef bodyRef = functionBodyRef(*decl);
        if (bodyRef.isValid() && buildsReturnStorageBlind(sema, sym, bodyRef))
            sym.setBuildsReturnStorageBlind(true);
    }

    void computePurityFlag(Sema& sema, SymbolFunction& sym)
    {
        sym.setPure(false);

        const AstFunctionDecl* decl = nullptr;
        if (!resolveFunctionDeclInCurrentAst(sema, sym, decl))
            return;

        const AstNodeRef bodyRef = functionBodyRef(*decl);
        if (bodyRef.isInvalid())
            return;

        uint32_t budget = K_PURITY_BUDGET;
        if (!isPureFunctionBody(sema, sym, bodyRef, budget))
            return;

        sym.setPure(true);
    }
}

SWC_END_NAMESPACE();
