#include "pch.h"
#include "Compiler/Sema/Helpers/SemaPurity.h"
#include "Compiler/Sema/Ast/Sema.Index.h"
#include "Compiler/Sema/Ast/Sema.Loop.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Main/CompilerInstance.h"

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

    using PurityCallees = std::vector<const SymbolFunction*>;

    // A callee's own purity is not read here: it depends on which bodies are finished. The
    // body only records it, and 'SemaPurity::waitCallPurity' settles the closure once the
    // functions it reaches are analyzed.
    void notePurityCallee(PurityCallees& callees, const SymbolFunction& callee)
    {
        if (std::ranges::find(callees, &callee) == callees.end())
            callees.push_back(&callee);
    }

    bool isPureCall(Sema& sema, const SymbolFunction& fn, AstNodeRef callRef, PurityCallees& callees)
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

        notePurityCallee(callees, calledFn);
        return true;
    }

    bool isPureHiddenCall(const SymbolFunction& fn, const SymbolFunction* calledFn, PurityCallees& callees)
    {
        if (!calledFn)
            return true;
        if (calledFn == &fn)
            return true;
        if (calledFn->isForeign())
            return false;

        notePurityCallee(callees, *calledFn);
        return true;
    }

    template<typename T>
    bool isPureHiddenSpecOpPayload(Sema& sema, const SymbolFunction& fn, AstNodeRef nodeRef, PurityCallees& callees)
    {
        const auto* payload = sema.semaPayload<T>(nodeRef);
        if (!payload)
            return true;

        return isPureHiddenCall(fn, payload->calledFn, callees);
    }

    bool isPureHiddenSpecOpCalls(Sema& sema, const SymbolFunction& fn, AstNodeRef nodeRef, const AstNode& node, PurityCallees& callees)
    {
        switch (node.id())
        {
            case AstNodeId::AssignStmt:
                return isPureHiddenSpecOpPayload<AssignSpecOpPayload>(sema, fn, nodeRef, callees);

            case AstNodeId::SingleVarDecl:
            case AstNodeId::MultiVarDecl:
                return isPureHiddenSpecOpPayload<VarInitSpecOpPayload>(sema, fn, nodeRef, callees);

            default:
                return true;
        }
    }

    bool isPureFunctionBody(Sema& sema, const SymbolFunction& fn, AstNodeRef rootRef, uint32_t& budget, PurityCallees& callees)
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
            if (!isPureHiddenSpecOpCalls(sema, fn, currentRef, node, callees))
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
                if (!isPureCall(sema, fn, currentRef, callees))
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

namespace
{
    // Whether a function body writes memory its caller can see, decided from the body alone.
    // The proof is a whitelist: every construct it does not know writes. A write is accepted
    // only into a local the body declares itself (through struct fields and fixed array
    // elements, never through a pointer, slice, string or reference), and a call only to a
    // function the module drain proves to have the same fact. The result storage of the function
    // is written freely: the caller hands it a slot that nothing else names.
    class WriteScan
    {
    public:
        WriteScan(Sema& sema, const SymbolFunction& fn) :
            sema_(sema),
            fn_(fn)
        {
        }

        bool run(AstNodeRef bodyRef)
        {
            const TypeRef returnTypeRef = fn_.returnTypeRef();
            if (returnTypeRef.isValid() && SemaHelpers::typeHasLifecycle(sema_.ctx(), returnTypeRef))
                return false;
            for (const SymbolVariable* param : fn_.parameters())
            {
                if (!param || SemaHelpers::typeHasLifecycle(sema_.ctx(), param->typeRef()))
                    return false;
            }
            for (const SymbolVariable* local : fn_.localVariables())
            {
                if (local && SemaHelpers::typeHasLifecycle(sema_.ctx(), local->typeRef()))
                    return false;
            }

            SmallVector<AstNodeRef> pending;
            SmallVector<AstNodeRef> children;
            RefSet<AstNodeRef>      visited;
            pending.push_back(bodyRef);

            uint32_t budget = 16384;
            while (!pending.empty())
            {
                if (!budget--)
                    return false;

                const AstNodeRef raw = pending.back();
                pending.pop_back();
                AstNodeRef ref = sema_.resolvedNodeRef(raw);
                if (ref.isInvalid())
                    continue;

                // An implicit conversion replaces its operand by itself: the operand is then reached
                // under its own reference.
                if (!visited.insert(ref))
                {
                    if (raw == ref || !visited.insert(raw))
                        continue;
                    ref = raw;
                }

                bool descend = true;
                if (!scanNode(ref, descend))
                    return false;
                if (!descend)
                    continue;

                children.clear();
                sema_.node(ref).collectChildrenFromAst(children, sema_.ast());
                for (const AstNodeRef child : children)
                {
                    if (child.isValid())
                        pending.push_back(child);
                }
            }

            return true;
        }

        std::vector<const SymbolFunction*>& callees() { return callees_; }
        std::vector<const SymbolFunction*>& unprovenCallees() { return unprovenCallees_; }

        // The by-value parameters whose every use comes before anything the body does that may write
        // memory a caller can see, and that the body never exposes by address. A use after such an
        // operation, a use of unknown form and an unknown construct all leave the parameter out.
        // Order is textual; sibling operands of one expression have no order, so one that holds an
        // effect puts every read of the expression after it; a loop that holds an effect puts all
        // its reads after it; a deferred read runs last.

        // A callee proven by attributes writes nothing in every schedule. Whether another one
        // is proven yet depends on which bodies other workers have completed, so the scan takes
        // it as writing ('optimistic' false) or as writing nothing ('optimistic' true), and
        // records it for the module-wide drain to settle.
        uint64_t runEarly(AstNodeRef bodyRef, bool optimistic)
        {
            earlyMode_       = true;
            earlyOptimistic_ = optimistic;
            visit(bodyRef, false, 0);
            if (bail_ || unknownNode_)
                return 0;
            if (everWritten_)
                bad_ |= deferReads_;

            uint64_t       mask  = 0;
            const uint64_t count = std::min<uint64_t>(fn_.parameters().size(), 64);
            for (uint64_t i = 0; i < count; ++i)
            {
                if (!((bad_ >> i) & 1))
                    mask |= uint64_t{1} << i;
            }
            return mask;
        }

    private:
        bool isScalarExpr(AstNodeRef ref) const
        {
            const TypeInfo* type = storedTypeOf(sema_.resolvedNodeRef(ref));
            return type && (type->isBool() || type->isIntLike() || type->isFloat());
        }

        // Whether evaluating the subtree can write memory a caller can see, or runs code this scan
        // cannot classify.
        bool flags(AstNodeRef ref, uint32_t depth)
        {
            const AstNodeRef raw = ref;
            ref                  = sema_.resolvedNodeRef(raw);
            if (ref.isInvalid())
                return false;
            if (const auto it = flagMemo_.find(ref.get()); it != flagMemo_.end())
                return it->second;
            if (depth > 200)
            {
                bail_ = true;
                return true;
            }

            // An implicit conversion replaces its operand by itself: the operand is then judged
            // under its own reference. Any other node reached again through itself was judged on
            // the way in.
            if (!flagStack_.insert(ref.get()).second)
            {
                if (raw == ref || !flagStack_.insert(raw.get()).second)
                    return false;
                ref = raw;
            }

            bool descend = true;
            bool result  = !scanNode(ref, descend);
            if (!result && descend)
            {
                SmallVector<AstNodeRef> children;
                sema_.node(ref).collectChildrenFromAst(children, sema_.ast());
                for (const AstNodeRef child : children)
                {
                    if (child.isValid() && flags(child, depth + 1))
                    {
                        result = true;
                        break;
                    }
                }
            }

            flagStack_.erase(ref.get());
            flagMemo_[ref.get()] = result;
            return result;
        }

        void noteParameterUse(AstNodeRef ref, bool address)
        {
            const SemaNodeView view(sema_, ref, SemaNodeViewPartE::Symbol, SemaNodeViewResolveE::Stored);
            if (!view.sym() || !view.sym()->isVariable())
                return;

            const auto& var = view.sym()->cast<SymbolVariable>();
            if (!var.hasExtraFlag(SymbolVariableFlagsE::Parameter))
                return;

            const auto& params = fn_.parameters();
            const auto  it     = std::ranges::find(params, &var);
            if (it == params.end())
                return;

            const size_t index = static_cast<size_t>(it - params.begin());
            if (index >= 64)
                return;

            const uint64_t bit = uint64_t{1} << index;
            if (address)
                bad_ |= bit;
            else if (inDefer_)
                deferReads_ |= bit;
            else if (written_)
                bad_ |= bit;
        }

        void visitChildren(AstNodeRef ref, bool address, uint32_t depth)
        {
            SmallVector<AstNodeRef> children;
            sema_.node(ref).collectChildrenFromAst(children, sema_.ast());
            for (const AstNodeRef child : children)
            {
                if (child.isValid())
                    visit(child, address, depth + 1);
            }
        }

        bool flagsInChildren(AstNodeRef ref)
        {
            SmallVector<AstNodeRef> children;
            sema_.node(ref).collectChildrenFromAst(children, sema_.ast());

            // A single operand has no sibling its effect could precede: what it holds is ordered
            // inside it. The nodes that name a type run nothing and are no operand.
            uint32_t operands = 0;
            for (const AstNodeRef child : children)
            {
                if (child.isInvalid())
                    continue;
                switch (sema_.node(child).id())
                {
                    case AstNodeId::NamedType:
                    case AstNodeId::QualifiedType:
                    case AstNodeId::BuiltinType:
                    case AstNodeId::ValuePointerType:
                    case AstNodeId::BlockPointerType:
                    case AstNodeId::MoveRefType:
                    case AstNodeId::SliceType:
                    case AstNodeId::ArrayType:
                    case AstNodeId::TupleType:
                    case AstNodeId::LambdaType:
                        break;
                    default:
                        ++operands;
                        break;
                }
            }

            if (operands < 2)
                return false;

            for (const AstNodeRef child : children)
            {
                if (child.isValid() && flags(child, 0))
                    return true;
            }
            return false;
        }

        // The callee expression and the arguments of a call. A method reached through an address
        // receives the address of its receiver; a call through an interface only reads the interface.
        void visitCall(AstNodeRef ref, uint32_t depth)
        {
            const auto&           call         = sema_.node(ref).cast<AstCallExpr>();
            const SymbolFunction* callee       = calledFunctionOf(ref, call.nodeExprRef);
            const bool            viaInterface = callee && callee->hasInterfaceMethodSlot();

            SmallVector<AstNodeRef> children;
            sema_.node(ref).collectChildrenFromAst(children, sema_.ast());
            const AstNodeRef calleeRef = sema_.resolvedNodeRef(call.nodeExprRef);
            for (const AstNodeRef child : children)
            {
                if (child.isInvalid())
                    continue;
                visit(child, sema_.resolvedNodeRef(child) == calleeRef && !viaInterface, depth + 1);
            }
        }

        static bool isBranchOfIf(int parentId)
        {
            return parentId == static_cast<int>(AstNodeId::IfStmt) || parentId == static_cast<int>(AstNodeId::ElseIfStmt) || parentId == static_cast<int>(AstNodeId::ElseStmt);
        }

        // A block whose last statement is a return: control never reaches what follows the block.
        bool branchAlwaysReturns(AstNodeRef ref) const
        {
            const AstNode& node = sema_.node(ref);
            if (node.is(AstNodeId::ReturnStmt))
                return true;
            if (!node.is(AstNodeId::EmbeddedBlock))
                return false;

            SmallVector<AstNodeRef> statements;
            node.collectChildrenFromAst(statements, sema_.ast());
            return !statements.empty() && statements.back().isValid() && sema_.node(sema_.resolvedNodeRef(statements.back())).is(AstNodeId::ReturnStmt);
        }

        // A conversion keeps the address of its operand when its result refers to the operand's
        // storage: an interface, an any or a slice built from a value. A conversion between two
        // values of the same kind copies them.
        bool castMayKeepOperandAddress(AstNodeRef castRef) const
        {
            const auto&     cast = sema_.node(castRef).cast<AstCastExpr>();
            const TypeInfo* dst  = storedTypeOf(castRef);
            const TypeInfo* src  = storedTypeOf(cast.nodeExprRef);
            if (!dst || !src)
                return true;
            if ((src->isInterface() && dst->isInterface()) || (src->isAny() && dst->isAny()) || (src->isString() && dst->isString()) ||
                (src->isSlice() && dst->isSlice()))
                return false;
            if (src->isStruct() && dst->isStruct() && &src->payloadSymStruct() == &dst->payloadSymStruct())
                return false;
            return dst->isInterface() || dst->isAny() || dst->isArrayOrSlice() || dst->isStructOrAggregateStruct() || dst->isPointerOrReference();
        }

        // An argument, or the operand of a cast, that is not a scalar may be handed on by address.
        void visitArgumentLike(AstNodeRef ref, uint32_t depth)
        {
            SmallVector<AstNodeRef> children;
            sema_.node(ref).collectChildrenFromAst(children, sema_.ast());
            for (const AstNodeRef child : children)
            {
                if (child.isInvalid())
                    continue;
                visit(child, argUnsafe_ && !isScalarExpr(child), depth + 1);
            }
        }

        // 'address' is set while visiting a chain of field accesses, indexes and parentheses that
        // some enclosing operation may take the storage of.
        void visit(AstNodeRef ref, bool address, uint32_t depth)
        {
            if (bail_)
                return;
            const AstNodeRef raw = ref;
            ref                  = sema_.resolvedNodeRef(raw);
            if (ref.isInvalid())
                return;

            // An implicit conversion replaces its operand by itself: the operand is then visited
            // under its own reference. Any other node reached again through itself was visited on
            // the way in.
            if (!visitStack_.insert(ref.get()).second)
            {
                if (raw == ref || !visitStack_.insert(raw.get()).second)
                    return;
                ref = raw;
            }

            // A branch that always leaves the function does not carry what it wrote to the code that
            // follows it: that code runs only when the branch was not taken.
            const bool leavesFunction = !trail_.empty() && isBranchOfIf(trail_.back()) && branchAlwaysReturns(ref);
            const bool writtenBefore  = written_;
            trail_.push_back((int) sema_.node(ref).id());
            visitNode(ref, address, depth);
            trail_.pop_back();
            if (leavesFunction)
                written_ = writtenBefore;
            visitStack_.erase(ref.get());
        }

        void visitNode(AstNodeRef ref, bool address, uint32_t depth)
        {
            if (depth > 120)
            {
                bail_ = true;
                return;
            }

            const AstNode& node = sema_.node(ref);
            if (node.is(AstNodeId::Identifier))
            {
                noteParameterUse(ref, address);
                bool descend = true;
                if (!scanNode(ref, descend))
                    written_ = everWritten_ = true;
                return;
            }

            // The expansion of an inline callee names the caller's expressions through its own
            // parameters, which this scan cannot follow: they count as exposed.
            if (const auto* expansion = sema_.inlinePayload(ref); expansion && expansion->inlineRootRef == ref)
            {
                // A plain function's expansion registers the borrow of the storage it reads itself, or
                // proves it never needs one, so the caller only reads the argument here. A macro or a
                // mixin names the caller's expressions anywhere in its body.
                const bool plain = expansion->sourceFunction && !expansion->sourceFunction->attributes().hasMacroOrMixin();
                for (const auto& binding : expansion->argMappings)
                {
                    if (binding.exprRef.isValid())
                        visit(binding.exprRef, !plain, depth + 1);
                }
            }

            bool descend   = true;
            bool selfFlags = !scanNode(ref, descend);

            // A local declared with no initializer runs no hook at its declaration: its drop comes at
            // the end of the scope, after every read of the body. Loops still see the drop through
            // 'flags', which does not make this exception.
            if (selfFlags && !unknownNode_ && node.is(AstNodeId::SingleVarDecl) && node.cast<AstSingleVarDecl>().nodeInitRef.isInvalid())
            {
                skipLifecycle_ = true;
                descend        = true;
                selfFlags      = !scanNode(ref, descend);
                skipLifecycle_ = false;
            }

            if (unknownNode_)
            {
                bail_ = true;
                return;
            }

            if (descend)
            {
                bool       childAddress = false;
                bool       ordered      = false;
                const bool saveUnsafe   = argUnsafe_;
                const bool saveDefer    = inDefer_;
                switch (node.id())
                {
                    case AstNodeId::FunctionBody:
                    case AstNodeId::EmbeddedBlock:
                    case AstNodeId::ScopeStmt:
                    case AstNodeId::SwitchCaseBody:
                    case AstNodeId::IfStmt:
                    case AstNodeId::ElseIfStmt:
                    case AstNodeId::ElseStmt:
                    case AstNodeId::ReturnStmt:
                    case AstNodeId::SingleVarDecl:
                    case AstNodeId::MultiVarDecl:
                    case AstNodeId::IfVarDecl:
                    case AstNodeId::InitializerExpr:
                    case AstNodeId::WithStmt:
                    case AstNodeId::WithVarDecl:
                        ordered = true;
                        break;

                    case AstNodeId::DeferStmt:
                        ordered  = true;
                        inDefer_ = true;
                        break;

                    case AstNodeId::ParenExpr:
                    case AstNodeId::MemberAccessExpr:
                    case AstNodeId::IndexExpr:
                    case AstNodeId::ConditionalExpr:
                    case AstNodeId::NullCoalescingExpr:
                        childAddress = address;
                        break;

                    case AstNodeId::UnaryExpr:
                    {
                        const TokenId id = sema_.token(node.codeRef()).id;
                        childAddress     = !(id == TokenId::SymMinus || id == TokenId::SymPlus || id == TokenId::KwdNot || id == TokenId::SymTilde || id == TokenId::KwdDeref);
                        break;
                    }

                    case AstNodeId::CallExpr:
                    {
                        const SymbolFunction* callee = calledFunctionOf(ref, node.cast<AstCallExpr>().nodeExprRef);
                        bool                  safe   = callee != nullptr;
                        if (callee)
                        {
                            for (const SymbolVariable* param : callee->parameters())
                            {
                                const TypeInfo& paramType = sema_.typeMgr().unwrapAliasEnumTypeOrSelf(sema_.ctx(), param->typeRef());
                                if (paramType.isPointerOrReference() || paramType.isAnyVariadic() || paramType.isCodeBlock())
                                    safe = false;
                            }
                        }

                        argUnsafe_ = !safe;
                        break;
                    }

                    case AstNodeId::CastExpr:
                        argUnsafe_ = castMayKeepOperandAddress(ref);
                        break;

                    case AstNodeId::IntrinsicCallExpr:
                    case AstNodeId::IntrinsicCall:
                    case AstNodeId::AsCastExpr:
                        argUnsafe_ = true;
                        break;

                    default:
                        break;
                }

                if (!ordered && flagsInChildren(ref))
                    written_ = everWritten_ = true;

                if (node.is(AstNodeId::CallExpr))
                    visitCall(ref, depth);
                else if (node.is(AstNodeId::UnnamedArgument) || node.is(AstNodeId::NamedArgument) || node.is(AstNodeId::CastExpr) || node.is(AstNodeId::AsCastExpr))
                    visitArgumentLike(ref, depth);
                else
                    visitChildren(ref, childAddress, depth);

                argUnsafe_ = saveUnsafe;
                inDefer_   = saveDefer;
            }

            if (selfFlags)
                written_ = everWritten_ = true;
        }

    private:
        const TypeInfo* storedTypeOf(AstNodeRef ref) const
        {
            const TypeRef typeRef = SemaNodeView(sema_, ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
            return typeRef.isValid() ? &sema_.typeMgr().unwrapAliasEnumTypeOrSelf(sema_.ctx(), typeRef) : nullptr;
        }

        bool addCallee(const SymbolFunction* callee)
        {
            if (!callee)
                return false;
            if (earlyMode_)
            {
                if (callee->writesNothingVisibleByAttributes())
                    return true;
                if (std::ranges::find(unprovenCallees_, callee) == unprovenCallees_.end())
                    unprovenCallees_.push_back(callee);
                return earlyOptimistic_;
            }
            if (callee != &fn_ && std::ranges::find(callees_, callee) == callees_.end())
                callees_.push_back(callee);
            return true;
        }

        const SymbolFunction* calledFunctionOf(AstNodeRef callRef, AstNodeRef calleeRef) const
        {
            if (const SymbolFunction* fn = sema_.viewSymbol(callRef).singleFunction())
                return fn;
            if (calleeRef.isValid())
            {
                if (const SymbolFunction* fn = sema_.viewSymbol(sema_.resolvedNodeRef(calleeRef)).singleFunction())
                    return fn;
            }
            return nullptr;
        }

        // The user code an operator, a conversion, an index or an assignment resolved to. A payload
        // naming no function, or a form this scan does not know, is code it cannot follow.
        bool followSpecOps(AstNodeRef ref, const AstNode& node)
        {
            // Payloads are untyped: the node kind says which one a node can carry.
            const auto follow = [&](const SymbolFunction* function) {
                return !function || addCallee(function);
            };
            switch (node.id())
            {
                case AstNodeId::AssignStmt:
                    if (const auto* payload = sema_.semaPayload<AssignSpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::SingleVarDecl:
                case AstNodeId::MultiVarDecl:
                    if (const auto* payload = sema_.semaPayload<VarInitSpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::CountOfExpr:
                    if (const auto* payload = sema_.semaPayload<CountOfSpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::IntrinsicCallExpr:
                {
                    const TokenId id = node.cast<AstIntrinsicCallExpr>().intrinsicId;
                    if (id == TokenId::IntrinsicCountOf)
                    {
                        if (const auto* payload = sema_.semaPayload<CountOfSpecOpPayload>(ref))
                            return follow(payload->calledFn);
                    }
                    else if (id == TokenId::IntrinsicDataOf)
                    {
                        if (const auto* payload = sema_.semaPayload<DataOfSpecOpPayload>(ref))
                            return follow(payload->calledFn);
                    }
                    return true;
                }
                case AstNodeId::UnaryExpr:
                    if (const auto* payload = sema_.semaPayload<UnarySpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::BinaryExpr:
                    if (const auto* payload = sema_.semaPayload<BinarySpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::RelationalExpr:
                    if (const auto* payload = sema_.semaPayload<RelationalSpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return true;
                case AstNodeId::CastExpr:
                case AstNodeId::AsCastExpr:
                    // Both cast payloads start with the same two fields; a cast that calls user code
                    // carries resolved arguments, and any other cast keeps an unrelated payload.
                    if (!sema_.currentNodePayloadContext().hasResolvedCallArguments(ref))
                        return true;
                    if (const auto* payload = sema_.semaPayload<CastSpecOpPayload>(ref))
                        return follow(payload->calledFn);
                    return false;
                case AstNodeId::IndexExpr:
                {
                    // Only a user-defined index carries this payload; slicing a builtin keeps another.
                    const TypeInfo* indexed = storedTypeOf(sema_.resolvedNodeRef(node.cast<AstIndexExpr>().nodeExprRef));
                    if (!indexed || !indexed->isStructOrAggregateStruct())
                        return true;
                    const auto* base = sema_.semaPayload<IndexSpecOpPayloadBase>(ref);
                    if (!base)
                        return true;
                    if (base->kind == IndexSpecOpPayloadKind::Read)
                        return follow(static_cast<const IndexSpecOpSemaPayload*>(base)->calledFn);
                    if (base->kind == IndexSpecOpPayloadKind::ReadSlice)
                    {
                        const auto* slice = static_cast<const SliceSpecOpSemaPayload*>(base);
                        return follow(slice->calledFn) && follow(slice->countFn);
                    }
                    return base->kind == IndexSpecOpPayloadKind::None;
                }
                case AstNodeId::CallExpr:
                    return true;
                default:
                    // A node that carries resolved call arguments is a call the switch above does not know.
                    return !sema_.currentNodePayloadContext().hasResolvedCallArguments(ref);
            }
        }

        static bool isWriteFreeIntrinsic(TokenId id)
        {
            if (Token::isCompilerIntrinsic(id))
                return true;
            if (Token::isPortableIntrinsic(id) && Token::isIntrinsicReturn(id))
                return true;

            switch (id)
            {
                case TokenId::IntrinsicGetContext:
                case TokenId::IntrinsicCompiler:
                case TokenId::IntrinsicAssert:
                case TokenId::IntrinsicPanic:
                case TokenId::IntrinsicSafetyPanic:
                case TokenId::IntrinsicKindOf:
                case TokenId::IntrinsicCountOf:
                case TokenId::IntrinsicDataOf:
                case TokenId::IntrinsicMakeSlice:
                case TokenId::IntrinsicMakeString:
                case TokenId::IntrinsicMakeAny:
                case TokenId::IntrinsicMakeInterface:
                case TokenId::IntrinsicTableOf:
                case TokenId::IntrinsicArgs:
                case TokenId::IntrinsicJit:
                case TokenId::IntrinsicRtFlags:
                case TokenId::IntrinsicProcessInfo:
                case TokenId::IntrinsicModules:
                case TokenId::IntrinsicAtomicGet:
                    return true;
                default:
                    return false;
            }
        }

        // A write target the function owns: a local it declares, reached through struct fields and
        // fixed array elements only.
        bool isOwnStorageTarget(AstNodeRef targetRef)
        {
            targetRef = sema_.resolvedNodeRef(targetRef);
            for (uint32_t depth = 0; depth < 32 && targetRef.isValid(); ++depth)
            {
                const AstNode&  node = sema_.node(targetRef);
                const TypeInfo* type = storedTypeOf(targetRef);
                if (!type || type->isMoveReference())
                    return false;

                if (node.is(AstNodeId::ParenExpr))
                {
                    targetRef = sema_.resolvedNodeRef(node.cast<AstParenExpr>().nodeExprRef);
                    continue;
                }

                if (node.is(AstNodeId::MemberAccessExpr))
                {
                    const SemaNodeView member = sema_.viewSymbol(targetRef);
                    if (!member.sym() || !member.sym()->isVariable() || member.sym()->cast<SymbolVariable>().hasGlobalStorage())
                        return false;

                    const AstNodeRef leftRef  = sema_.resolvedNodeRef(node.cast<AstMemberAccessExpr>().nodeLeftRef);
                    const TypeInfo*  leftType = leftRef.isValid() ? storedTypeOf(leftRef) : nullptr;
                    if (!leftType || !leftType->isStructOrAggregateStruct())
                        return false;
                    targetRef = leftRef;
                    continue;
                }

                if (node.is(AstNodeId::IndexExpr))
                {
                    const AstNodeRef baseRef  = sema_.resolvedNodeRef(node.cast<AstIndexExpr>().nodeExprRef);
                    const TypeInfo*  baseType = baseRef.isValid() ? storedTypeOf(baseRef) : nullptr;
                    if (!baseType || !baseType->isArray())
                        return false;
                    targetRef = baseRef;
                    continue;
                }

                if (!node.is(AstNodeId::Identifier))
                    return false;

                const SemaNodeView view = sema_.viewSymbol(targetRef);
                if (!view.sym() || !view.sym()->isVariable())
                    return false;

                const auto& var = view.sym()->cast<SymbolVariable>();
                if (!var.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) || var.hasGlobalStorage() || var.isClosureCapture() ||
                    var.hasExtraFlag(SymbolVariableFlagsE::Parameter) || var.hasExtraFlag(SymbolVariableFlagsE::RetVal))
                    return false;

                // Only a variable declared by a plain 'var' owns its storage: a loop alias or a
                // binding can name the storage of something else.
                const AstNode* decl = var.decl();
                return decl && (decl->is(AstNodeId::SingleVarDecl) || decl->is(AstNodeId::MultiVarDecl));
            }

            return false;
        }

        // A node an implicit conversion replaced, reached under its own reference: its resolved
        // facts belong to the conversion, so only forms that cannot run user code are accepted.
        bool scanReplacedOperand(AstNodeRef ref, bool& descend)
        {
            const AstNode& node = sema_.node(ref);
            descend             = true;
            switch (node.id())
            {
                case AstNodeId::Identifier:
                case AstNodeId::MemberAccessExpr:
                case AstNodeId::AutoMemberAccessExpr:
                case AstNodeId::ParenExpr:
                case AstNodeId::BoolLiteral:
                case AstNodeId::CharacterLiteral:
                case AstNodeId::FloatLiteral:
                case AstNodeId::IntegerLiteral:
                case AstNodeId::BinaryLiteral:
                case AstNodeId::HexaLiteral:
                case AstNodeId::NullLiteral:
                case AstNodeId::StringLiteral:
                    return true;

                case AstNodeId::BinaryExpr:
                case AstNodeId::UnaryExpr:
                case AstNodeId::RelationalExpr:
                case AstNodeId::LogicalExpr:
                case AstNodeId::ConditionalExpr:
                case AstNodeId::IndexExpr:
                case AstNodeId::NullCoalescingExpr:
                {
                    // An operator on a struct can be user code.
                    const TypeInfo* self = storedTypeOf(ref);
                    if (!self || self->isStructOrAggregateStruct())
                        return false;
                    SmallVector<AstNodeRef> children;
                    node.collectChildrenFromAst(children, sema_.ast());
                    for (const AstNodeRef child : children)
                    {
                        if (child.isInvalid())
                            continue;
                        const TypeInfo* operand = storedTypeOf(child);
                        if (operand && operand->isStructOrAggregateStruct())
                            return false;
                    }

                    return true;
                }

                default:
                    return false;
            }
        }

        bool scanNode(AstNodeRef ref, bool& descend)
        {
            if (sema_.resolvedNodeRef(ref) != ref)
                return scanReplacedOperand(ref, descend);

            const AstNode& node = sema_.node(ref);

            // A value known at compile time runs nothing.
            if (sema_.viewTypeConstant(ref).hasConstant())
            {
                descend = false;
                return true;
            }

            // A node that names a type runs nothing, whatever the type it names carries.
            switch (node.id())
            {
                case AstNodeId::NamedType:
                case AstNodeId::QualifiedType:
                case AstNodeId::BuiltinType:
                case AstNodeId::ValuePointerType:
                case AstNodeId::BlockPointerType:
                case AstNodeId::MoveRefType:
                case AstNodeId::SliceType:
                case AstNodeId::ArrayType:
                case AstNodeId::TupleType:
                case AstNodeId::LambdaType:
                case AstNodeId::CurrentReturnType:
                    descend = false;
                    return true;
                default:
                    break;
            }

            // Lifecycle hooks are calls no node shows: a drop at scope exit, a copy or move hook.
            const SemaNodeView typeView = sema_.viewType(ref);
            const bool         hasHooks = typeView.typeRef().isValid() && SemaHelpers::typeHasLifecycle(sema_.ctx(), typeView.typeRef());

            // Naming a field of an object copies neither the object nor the field's container: the
            // base of an access whose own result has no hooks runs none.
            if (!hasHooks && node.is(AstNodeId::MemberAccessExpr))
            {
                const AstNodeRef leftRef = node.cast<AstMemberAccessExpr>().nodeLeftRef;
                if (leftRef.isValid())
                {
                    // Only storage that already exists: a temporary is dropped at the end of its statement.
                    const AstNode& left = sema_.node(sema_.resolvedNodeRef(leftRef));
                    if (left.is(AstNodeId::Identifier) || left.is(AstNodeId::MemberAccessExpr) || left.is(AstNodeId::AutoMemberAccessExpr))
                    {
                        accessBases_.insert(leftRef.get());
                        accessBases_.insert(sema_.resolvedNodeRef(leftRef).get());
                    }
                }
            }

            if (!skipLifecycle_ && hasHooks && !accessBases_.contains(ref.get()))
                return false;
            if (!followSpecOps(ref, node))
                return false;

            if (const auto* expansion = sema_.inlinePayload(ref); expansion && expansion->inlineRootRef == ref)
            {
                if (!addCallee(expansion->sourceFunction))
                    return false;
            }

            switch (node.id())
            {
                // Types, nested declarations and literals run nothing.
                case AstNodeId::NamedType:
                case AstNodeId::QualifiedType:
                case AstNodeId::BuiltinType:
                case AstNodeId::ValuePointerType:
                case AstNodeId::BlockPointerType:
                case AstNodeId::MoveRefType:
                case AstNodeId::SliceType:
                case AstNodeId::ArrayType:
                case AstNodeId::TupleType:
                case AstNodeId::SimdType:
                case AstNodeId::LambdaType:
                case AstNodeId::CurrentReturnType:
                case AstNodeId::VariadicType:
                case AstNodeId::TypedVariadicType:
                case AstNodeId::GenericArgListExpr:
                case AstNodeId::FunctionDecl:
                case AstNodeId::StructDecl:
                case AstNodeId::UnionDecl:
                case AstNodeId::EnumDecl:
                case AstNodeId::InterfaceDecl:
                case AstNodeId::AliasDecl:
                case AstNodeId::UsingDecl:
                case AstNodeId::AttrDecl:
                case AstNodeId::BoolLiteral:
                case AstNodeId::CharacterLiteral:
                case AstNodeId::FloatLiteral:
                case AstNodeId::IntegerLiteral:
                case AstNodeId::BinaryLiteral:
                case AstNodeId::HexaLiteral:
                case AstNodeId::NullLiteral:
                case AstNodeId::StringLiteral:
                case AstNodeId::AssignIgnore:
                case AstNodeId::BreakStmt:
                case AstNodeId::ScopedBreakStmt:
                case AstNodeId::ContinueStmt:
                case AstNodeId::FallThroughStmt:
                case AstNodeId::UnreachableStmt:
                    descend = false;
                    return true;

                // Control flow and plain expressions: the children carry whatever they do.
                case AstNodeId::FunctionBody:
                case AstNodeId::EmbeddedBlock:
                case AstNodeId::ScopeStmt:
                case AstNodeId::IfStmt:
                case AstNodeId::ElseIfStmt:
                case AstNodeId::ElseStmt:
                case AstNodeId::IfVarDecl:
                case AstNodeId::WhileStmt:
                case AstNodeId::ForStmt:
                case AstNodeId::ForCStyleStmt:
                case AstNodeId::InfiniteLoopStmt:
                case AstNodeId::SwitchStmt:
                case AstNodeId::SwitchCaseStmt:
                case AstNodeId::SwitchCaseBody:
                case AstNodeId::ReturnStmt:
                case AstNodeId::WithStmt:
                case AstNodeId::WithVarDecl:
                case AstNodeId::DeferStmt:
                case AstNodeId::ParenExpr:
                case AstNodeId::RangeExpr:
                case AstNodeId::CountOfExpr:
                case AstNodeId::BinaryExpr:
                case AstNodeId::LogicalExpr:
                case AstNodeId::NullCoalescingExpr:
                case AstNodeId::ConditionalExpr:
                case AstNodeId::IndexExpr:
                case AstNodeId::MemberAccessExpr:
                case AstNodeId::AutoMemberAccessExpr:
                case AstNodeId::Identifier:
                case AstNodeId::StructInitializerList:
                case AstNodeId::StructLiteral:
                case AstNodeId::ArrayLiteral:
                case AstNodeId::TaggedUnionLiteral:
                case AstNodeId::SuffixLiteral:
                case AstNodeId::UnnamedArgument:
                case AstNodeId::UnnamedArgumentList:
                case AstNodeId::NamedArgument:
                case AstNodeId::NamedArgumentList:
                case AstNodeId::DiscardExpr:
                case AstNodeId::AsCastExpr:
                case AstNodeId::IsTypeExpr:
                case AstNodeId::CastExpr:
                    return true;

                case AstNodeId::RelationalExpr:
                {
                    // A comparison of aggregates runs the equality of their fields.
                    const auto& relational = node.cast<AstRelationalExpr>();
                    for (const AstNodeRef operandRef : {relational.nodeLeftRef, relational.nodeRightRef})
                    {
                        const TypeInfo* operandType = operandRef.isValid() ? storedTypeOf(sema_.resolvedNodeRef(operandRef)) : nullptr;
                        if (operandType && (operandType->isStructOrAggregateStruct() || operandType->isArray() || operandType->isInterface() || operandType->isAny()))
                            return sema_.semaPayload<RelationalSpecOpPayload>(ref) != nullptr;
                    }
                    return true;
                }

                case AstNodeId::ErrorManagementExpr:
                    // An asserted access or an 'unwrap' reads its operand and panics when it is null; every
                    // other form manages an error the function has to propagate or handle.
                    if (!Token::isPresenceAssertion(sema_.token(node.codeRef()).id))
                    {
                        unknownNode_ = true;
                        return false;
                    }
                    return true;

                case AstNodeId::InitializerExpr:
                    // '#move' and '#relocate' reset the source they take from.
                    return !node.cast<AstInitializerExpr>().modifierFlags.hasAny({AstModifierFlagsE::Move, AstModifierFlagsE::Relocate});

                case AstNodeId::UnaryExpr:
                    // '#move' and its siblings abandon, and may poison, their source.
                    return !Token::isModifier(sema_.token(node.codeRef()).id);

                case AstNodeId::SingleVarDecl:
                case AstNodeId::MultiVarDecl:
                {
                    const SemaNodeView view = sema_.viewSymbol(ref);
                    return !(view.sym() && view.sym()->isVariable() && view.sym()->cast<SymbolVariable>().hasGlobalStorage());
                }

                case AstNodeId::ForeachStmt:
                {
                    const auto* loop = sema_.semaPayload<LoopSemaPayload>(ref);
                    return loop && !loop->usesCustomVisit && !loop->visitFn;
                }

                case AstNodeId::AssignStmt:
                {
                    const auto& assign = node.cast<AstAssignStmt>();
                    if (assign.modifierFlags.hasAny({AstModifierFlagsE::Move, AstModifierFlagsE::Relocate}))
                        return false;

                    const AstNodeRef leftRef = sema_.resolvedNodeRef(assign.nodeLeftRef);
                    if (leftRef.isInvalid())
                        return false;
                    if (sema_.node(leftRef).is(AstNodeId::AssignList))
                    {
                        SmallVector<AstNodeRef> targets;
                        sema_.node(leftRef).collectChildrenFromAst(targets, sema_.ast());
                        for (const AstNodeRef targetRef : targets)
                        {
                            const AstNodeRef resolved = sema_.resolvedNodeRef(targetRef);
                            if (resolved.isInvalid() || (!sema_.node(resolved).is(AstNodeId::AssignIgnore) && !isOwnStorageTarget(resolved)))
                                return false;
                        }
                        return true;
                    }

                    return sema_.node(leftRef).is(AstNodeId::AssignIgnore) || isOwnStorageTarget(leftRef);
                }

                case AstNodeId::CallExpr:
                {
                    const SymbolFunction* callee = calledFunctionOf(ref, node.cast<AstCallExpr>().nodeExprRef);
                    return callee && !callee->hasInterfaceMethodSlot() && addCallee(callee);
                }

                case AstNodeId::IntrinsicCallExpr:
                    return isWriteFreeIntrinsic(node.cast<AstIntrinsicCallExpr>().intrinsicId);

                case AstNodeId::IntrinsicCall:
                    return isWriteFreeIntrinsic(node.cast<AstIntrinsicCall>().intrinsicId);

                // The targets of a multiple assignment are judged by the assignment that holds them.
                case AstNodeId::AssignList:
                    return true;

                // These write through the pointer they are given.
                case AstNodeId::IntrinsicInit:
                case AstNodeId::IntrinsicDrop:
                case AstNodeId::IntrinsicPostCopy:
                case AstNodeId::IntrinsicPostMove:
                    return false;

                // Compile-time directives run no code in the function.
                case AstNodeId::CompilerLiteral:
                case AstNodeId::CompilerExpression:
                case AstNodeId::VarDeclList:
                case AstNodeId::VarDeclDestructuring:
                case AstNodeId::CompilerCallOne:
                case AstNodeId::CompilerCall:
                case AstNodeId::CompilerIf:
                case AstNodeId::CompilerSwitch:
                case AstNodeId::CompilerSwitchCase:
                    return true;

                default:
                    unknownNode_ = true;
                    return false;
            }
        }

        Sema&                              sema_;
        const SymbolFunction&              fn_;
        std::vector<const SymbolFunction*> callees_;

        // State of 'runEarly'.
        bool                               earlyMode_       = false;
        bool                               earlyOptimistic_ = false;
        std::vector<const SymbolFunction*> unprovenCallees_;
        bool                               unknownNode_ = false;
        bool                               bail_        = false;
        bool                               written_     = false;
        bool                               everWritten_ = false;
        bool                               inDefer_     = false;
        bool                               argUnsafe_   = false;
        uint64_t                           bad_         = 0;
        uint64_t                           deferReads_  = 0;
        std::unordered_map<uint32_t, bool> flagMemo_;
        std::unordered_set<uint32_t>       flagStack_;
        std::unordered_set<uint32_t>       visitStack_;
        std::vector<int>                   trail_;
        bool                               skipLifecycle_ = false;
        std::unordered_set<uint32_t>       accessBases_;
    };
}

namespace SemaPurity
{
    void computeWriteSummary(Sema& sema, SymbolFunction& sym)
    {
        if (sym.isForeign() || sym.isEmpty() || sym.attributes().hasMacroOrMixin() || (sym.isGenericRoot() && !sym.isGenericInstance()))
            return;

        const AstFunctionDecl* decl = nullptr;
        if (!resolveFunctionDeclInCurrentAst(sema, sym, decl))
            return;

        const AstNodeRef bodyRef = functionBodyRef(*decl);
        if (bodyRef.isInvalid())
            return;

        WriteScan scan(sema, sym);
        if (!scan.run(bodyRef))
        {
            sym.setWriteSummaryWrites();
            return;
        }

        // The lifecycle calls of its own locals are callees as well.
        SmallVector<SymbolFunction*> lifecycle;
        sym.appendLifecycleEffectDependencies(lifecycle);
        for (const SymbolFunction* callee : lifecycle)
        {
            if (callee && callee != &sym && std::ranges::find(scan.callees(), callee) == scan.callees().end())
                scan.callees().push_back(callee);
        }

        sym.setWriteSummaryCandidate(std::move(scan.callees()));
        sema.compiler().addPendingWriteSummary(&sym);
    }

    void computeEarlyReadParams(Sema& sema, SymbolFunction& sym)
    {
        if (sym.isForeign() || sym.isEmpty() || sym.attributes().hasMacroOrMixin() || (sym.isGenericRoot() && !sym.isGenericInstance()))
            return;
        if (sym.parameters().empty() || sym.writesNothingVisible())
            return;

        const AstFunctionDecl* decl = nullptr;
        if (!resolveFunctionDeclInCurrentAst(sema, sym, decl))
            return;

        const AstNodeRef bodyRef = functionBodyRef(*decl);
        if (bodyRef.isInvalid())
            return;

        // The mask must not depend on how far other bodies have progressed: it is the
        // optimistic one when every unproven callee ends up writing nothing, and the
        // pessimistic one otherwise.
        WriteScan      optimisticScan(sema, sym);
        const uint64_t optimisticMask = optimisticScan.runEarly(bodyRef, true);
        auto&          callees        = optimisticScan.unprovenCallees();
        if (callees.empty())
        {
            sym.setEarlyReadParams(optimisticMask);
            return;
        }

        WriteScan      pessimisticScan(sema, sym);
        const uint64_t pessimisticMask = pessimisticScan.runEarly(bodyRef, false);
        // A proven summary never falls back, so callees proven now are proven at the drain.
        if (optimisticMask == pessimisticMask || std::ranges::all_of(callees, [](const SymbolFunction* callee) { return callee->writesNothingVisible(); }))
        {
            sym.setEarlyReadParams(optimisticMask);
            return;
        }

        sym.setEarlyReadParams(pessimisticMask);
        sema.compiler().addPendingEarlyReadParams({.function = &sym, .mask = optimisticMask, .callees = std::move(callees)});
    }

    void finalizeWriteSummaries(TaskContext& ctx)
    {
        const std::vector<SymbolFunction*> pending = ctx.compiler().takePendingWriteSummaries();

        // A candidate falls when a callee it relies on is neither proven nor still a candidate;
        // the facts only fall, so the loop ends.
        for (bool changed = true; changed;)
        {
            changed = false;
            for (SymbolFunction* function : pending)
            {
                if (function->isWriteSummaryCandidate() && !function->writeSummaryCalleesAreReadOnly())
                {
                    function->setWriteSummaryWrites();
                    changed = true;
                }
            }
        }

        for (SymbolFunction* function : pending)
        {
            if (function->isWriteSummaryCandidate())
                function->finalizeWriteSummaryReadOnly();
        }

        for (const CompilerInstance::PendingEarlyReadParams& early : ctx.compiler().takePendingEarlyReadParams())
        {
            if (std::ranges::all_of(early.callees, [](const SymbolFunction* callee) { return callee->writesNothingVisible(); }))
                early.function->setEarlyReadParams(early.mask);
        }
    }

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
        sym.setPurityCallees({});

        const AstFunctionDecl* decl = nullptr;
        if (!resolveFunctionDeclInCurrentAst(sema, sym, decl))
            return;

        const AstNodeRef bodyRef = functionBodyRef(*decl);
        if (bodyRef.isInvalid())
            return;

        uint32_t      budget = K_PURITY_BUDGET;
        PurityCallees callees;
        if (!isPureFunctionBody(sema, sym, bodyRef, budget, callees))
            return;

        sym.setPure(true);
        sym.setPurityCallees(std::move(callees));
    }

    Result waitCallPurity(Sema& sema, SymbolFunction& root, const SourceCodeRef& codeRef, bool& outPure, bool& outReleased)
    {
        outPure     = false;
        outReleased = false;

        using Closure = SymbolFunction::PurityClosure;
        if (root.purityClosure() != Closure::Unknown)
        {
            outPure = root.purityClosure() == Closure::Pure;
            return Result::Continue;
        }

        // Every function the root reaches must be analyzed and locally pure. A cycle among them
        // is pure when each member is, so a function already visited is not walked again.
        std::vector<SymbolFunction*> visited;
        std::vector<SymbolFunction*> pending;
        visited.push_back(&root);
        pending.push_back(&root);
        while (!pending.empty())
        {
            SymbolFunction* function = pending.back();
            pending.pop_back();

            bool released = false;
            SWC_RESULT(sema.waitSemaCompletedOptional(function, codeRef, released));
            if (released)
            {
                outReleased = true;
                return Result::Continue;
            }

            if (!function->isPure())
            {
                // The facts of a completed body are final: the root is impure for good.
                root.setPurityClosure(Closure::Impure);
                return Result::Continue;
            }

            if (function->purityClosure() == Closure::Pure)
                continue;

            for (const SymbolFunction* callee : function->purityCallees())
            {
                auto* mutableCallee = const_cast<SymbolFunction*>(callee);
                if (std::ranges::find(visited, mutableCallee) != visited.end())
                    continue;
                visited.push_back(mutableCallee);
                pending.push_back(mutableCallee);
            }
        }

        for (SymbolFunction* function : visited)
            function->setPurityClosure(Closure::Pure);

        outPure = true;
        return Result::Continue;
    }
}

SWC_END_NAMESPACE();
