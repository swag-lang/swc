#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Backend/JIT/JITExecManager.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/NodePayload.h"
#include "Compiler/Sema/Core/SemaJob.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Core/SemaScope.h"
#include "Compiler/Sema/Helpers/SemaCycle.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaPurity.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Verify.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

const Runtime::BuildCfg& Sema::buildCfg() const
{
    return buildConfigOverride_ ? *buildConfigOverride_ : compiler().buildCfg();
}

Runtime::SafetyWhat Sema::runtimeSafetyGuards() const
{
    auto guards = buildCfg().safetyGuards;

    // Tests need assertions even with release optimizations. Explicit local safety
    // overrides still apply after this default, as they do for every other guard.
    if (ctx().cmdLine().command == CommandKind::Test)
        guards = static_cast<Runtime::SafetyWhat>(static_cast<uint16_t>(guards) | static_cast<uint16_t>(Runtime::SafetyWhat::Assert));

    return guards;
}

namespace
{
    bool waitHasErrorOnLine(Sema& sema, const SourceCodeRef& waitCodeRef)
    {
        if (!waitCodeRef.isValid())
            return false;

        // A resumed wait may follow another error on this line. Abort it to
        // avoid reporting secondary errors from the same failed expression.
        const SourceView&     srcView    = sema.srcView(waitCodeRef.srcViewRef);
        const SourceFile*     waitFile   = srcView.file();
        const SourceFile*     ownerFile  = sema.ownerSourceFile(waitCodeRef.srcViewRef);
        const SourceCodeRange tokenRange = sema.tokenCodeRange(waitCodeRef);
        return (waitFile && waitFile->hasErrorLineInRange(tokenRange.line, tokenRange.line)) ||
               (ownerFile && ownerFile->hasErrorLineInRange(tokenRange.line, tokenRange.line));
    }

    SemaScope* remapScopeFromParent(const std::vector<SemaScopePtr>& parentScopes, const std::vector<SemaScopePtr>& childScopes, const SemaScope* oldScope)
    {
        if (!oldScope)
            return nullptr;

        // Owned scopes occupy their physical depth in the active stack. An inline
        // caller can have the same depth, so ownership still needs pointer identity.
        const size_t index = oldScope->depth() - 1;
        if (index < parentScopes.size() && parentScopes[index].get() == oldScope)
            return childScopes[index].get();

        return nullptr;
    }

    void cleanupUnvisitedDeclarations(Sema& sema, AstNodeRef nodeRef, const bool excludedByCondition)
    {
        if (nodeRef.isInvalid())
            return;

        AstNode& node = sema.node(nodeRef);
        if (excludedByCondition)
        {
            const SemaNodeView view = sema.viewSymbol(nodeRef);
            for (Symbol* symbol : view.symbols())
            {
                // Namespaces can be shared with another active source file. Only the
                // declarations owned by this skipped subtree are excluded from lookup.
                if (symbol && symbol->decl() == &node && !symbol->isNamespace())
                    symbol->setExcludedByCondition(sema.ctx());
            }
        }

        if (node.is(AstNodeId::Impl))
        {
            const SemaNodeView view = sema.viewSymbol(nodeRef);
            if (view.hasSymbol())
            {
                auto* sym = view.sym();
                if (sym != nullptr && sym->isImpl())
                {
                    auto& symImpl = sym->cast<SymbolImpl>();
                    if (!symImpl.isPendingRegistrationResolved())
                    {
                        const AstNodeIdInfo& info = Ast::nodeIdInfos(node.id());
                        info.semaErrorCleanup(sema, node, nodeRef);

                        if (!symImpl.isSemaCompleted())
                            symImpl.setIgnored(sema.ctx());
                    }
                }
            }
        }

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());

        for (const AstNodeRef childRef : children)
            cleanupUnvisitedDeclarations(sema, childRef, excludedByCondition);
    }

    bool isCompilerRunFunction(const Sema& sema, const AstNode& node)
    {
        if (node.isNot(AstNodeId::CompilerFunc))
            return false;

        return sema.token(node.codeRef()).id == TokenId::CompilerRun;
    }

    bool isCompilerAstFunction(const Sema& sema, const AstNode& node)
    {
        if (node.isNot(AstNodeId::CompilerFunc) && node.isNot(AstNodeId::CompilerShortFunc))
            return false;

        return sema.token(node.codeRef()).id == TokenId::CompilerAst;
    }
}

SymbolMap* Sema::childStartSymMap(Sema& parent, NodePayload& payloadContext)
{
    inheritMissingNamespaces(parent.ctx(), payloadContext);

    // A foreign payload needs its module namespace as the stable root; the
    // parent's current scope belongs to another AST walk.
    if (&payloadContext != parent.nodePayloadContext_)
    {
        if (!payloadContext.moduleNamespace_)
            payloadContext.moduleNamespace_ = parent.nodePayloadContext_->moduleNamespace_;

        return &payloadContext.moduleNamespace();
    }

    if (!parent.curScope_)
        return parent.startSymMap_;

    if (parent.curScope_->isTopLevel())
        return SemaFrame::currentSymMap(parent);

    return parent.curScope_->symMap();
}

void Sema::inheritMissingNamespaces(TaskContext& ctx, NodePayload& payloadContext)
{
    if (payloadContext.moduleNamespace_ && payloadContext.fileNamespace_)
        return;

    // Generated or imported payloads can precede namespace initialization.
    // Recover the owner's namespaces so registration cannot use the caller's.
    if (!payloadContext.ast_.hasSourceView())
        return;

    const SourceFile* ownerSourceFile = ctx.compiler().owningSourceFile(payloadContext.ast_.srcView());
    if (!ownerSourceFile)
        return;

    const NodePayload& ownerPayload = ownerSourceFile->nodePayloadContext();
    if (!payloadContext.moduleNamespace_ && ownerPayload.moduleNamespace_)
        payloadContext.moduleNamespace_ = ownerPayload.moduleNamespace_;
    if (!payloadContext.fileNamespace_ && ownerPayload.fileNamespace_)
        payloadContext.fileNamespace_ = ownerPayload.fileNamespace_;
}

SymbolMap* Sema::topLevelStartSymMap(TaskContext& ctx, NodePayload& payloadContext)
{
    inheritMissingNamespaces(ctx, payloadContext);
    SWC_ASSERT(payloadContext.moduleNamespace_ != nullptr);
    return payloadContext.moduleNamespace_->ownerSymMap();
}

Sema::Sema(TaskContext& ctx, NodePayload& payloadContext, bool declPass) :
    ctx_(&ctx),
    nodePayloadContext_(&payloadContext),
    startSymMap_(topLevelStartSymMap(ctx, payloadContext)),
    declPass_(declPass)
{
    visit_.start(nodePayloadContext_->ast(), nodePayloadContext_->ast().root());
    setVisitors();
    pushFrame({});
}

Sema::Sema(TaskContext& ctx, NodePayload& payloadContext, AstNodeRef root, bool declPass) :
    ctx_(&ctx),
    nodePayloadContext_(&payloadContext),
    startSymMap_(topLevelStartSymMap(ctx, payloadContext)),
    declPass_(declPass)
{
    visit_.start(nodePayloadContext_->ast(), root);
    setVisitors();
    pushFrame({});
}

Sema::Sema(TaskContext& ctx, Sema& parent, AstNodeRef root) :
    Sema(ctx, parent, root, false)
{
}

Sema::Sema(TaskContext& ctx, Sema& parent, AstNodeRef root, bool declPass) :
    Sema(ctx, parent, *parent.nodePayloadContext_, root, declPass)
{
}

Sema::Sema(TaskContext& ctx, Sema& parent, NodePayload& payloadContext, AstNodeRef root) :
    Sema(ctx, parent, payloadContext, root, false)
{
}

Sema::Sema(TaskContext& ctx, Sema& parent, NodePayload& payloadContext, AstNodeRef root, bool declPass) :
    ctx_(&ctx),
    nodePayloadContext_(&payloadContext),
    startSymMap_(childStartSymMap(parent, payloadContext)),
    buildConfigOverride_(parent.buildConfigOverride_),
    declPass_(declPass)
{
    visit_.start(nodePayloadContext_->ast(), root);
    pushFrame(parent.frame());

    // Ancestor-derived contexts are rooted in the active visit subtree. A child sema
    // starts a fresh walk from `root`, so inheriting those markers would leak state
    // outside the original AST branch.
    frame().removeContextFlag(SemaFrameContextFlagsE::CompilerEval);
    frame().removeContextFlag(SemaFrameContextFlagsE::GeneratedTopLevel);
    frame().setSyntaxScopeNodeRef(AstNodeRef::invalid());
    frame().setCurrentNamedScope(nullptr);
    frame().setCurrentInlinePayload(nullptr);
    frame().setInlineContextRootRef(AstNodeRef::invalid());
    setVisitors();
    compilerAstExpansions_ = parent.compilerAstExpansions_;

    scopes_.reserve(parent.scopes_.size());
    for (const auto& scope : parent.scopes_)
    {
        scopes_.emplace_back(scopeArena_.create(*scope));
        if (scopes_.size() > 1)
            scopes_.back()->setParent(scopes_[scopes_.size() - 2].get());
        else
            scopes_.back()->setParent(nullptr);
    }

    for (size_t i = 0; i < parent.scopes_.size(); ++i)
        scopes_[i]->setLookupParent(remapScopeFromParent(parent.scopes_, scopes_, parent.scopes_[i]->lookupParent()));

    curScope_ = scopes_.empty() ? nullptr : scopes_.back().get();
    if (curScope_ && curScope_->isTopLevel())
        curScope_->setSymMap(startSymMap_);

    frame().setLookupScope(remapScopeFromParent(parent.scopes_, scopes_, parent.frame().lookupScope()));
    frame().setUpLookupScope(remapScopeFromParent(parent.scopes_, scopes_, parent.frame().upLookupScope()));

    // Escape facts contain AST-local refs. Preserve them only for the same
    // payload; another declaration or lazy body starts a separate analysis.
    if (&payloadContext == parent.nodePayloadContext_)
    {
        variableEscapeInfos_   = parent.variableEscapeInfos_;
        projectionEscapeInfos_ = parent.projectionEscapeInfos_;
        variableScopeDepths_   = parent.variableScopeDepths_;
        escapeBranchStack_     = parent.escapeBranchStack_;
    }
}

Sema::~Sema() = default;

const std::shared_ptr<Sema::VariableEscapeInfoMap>& Sema::emptyVariableEscapeInfos()
{
    // This reference keeps the count above one, so a writer always copies the shared map.
    static const std::shared_ptr<VariableEscapeInfoMap> EMPTY = std::make_shared<VariableEscapeInfoMap>();
    return EMPTY;
}

const std::shared_ptr<Sema::ProjectionEscapeInfoMap>& Sema::emptyProjectionEscapeInfos()
{
    static const std::shared_ptr<ProjectionEscapeInfoMap> EMPTY = std::make_shared<ProjectionEscapeInfoMap>();
    return EMPTY;
}

Sema::VariableEscapeInfoMap& Sema::mutableVariableEscapeInfos()
{
    if (variableEscapeInfos_.use_count() > 1)
        variableEscapeInfos_ = std::make_shared<VariableEscapeInfoMap>(*variableEscapeInfos_);

    return *variableEscapeInfos_;
}

Sema::ProjectionEscapeInfoMap& Sema::mutableProjectionEscapeInfos()
{
    if (projectionEscapeInfos_.use_count() > 1)
        projectionEscapeInfos_ = std::make_shared<ProjectionEscapeInfoMap>(*projectionEscapeInfos_);

    return *projectionEscapeInfos_;
}

const SemaEscapeInfo* Sema::variableEscapeInfo(const SymbolVariable& symVar) const
{
    const auto it = variableEscapeInfos_->find(&symVar);
    if (it == variableEscapeInfos_->end())
        return nullptr;

    return &it->second;
}

void Sema::setVariableEscapeInfo(const SymbolVariable& symVar, const SemaEscapeInfo& info)
{
    if (!info.hasBorrow())
    {
        clearVariableEscapeInfo(symVar);
        return;
    }

    clearProjectionsOfRoot(symVar);
    mutableVariableEscapeInfos()[&symVar] = info;
}

void Sema::clearProjectionsOfRoot(const SymbolVariable& symVar)
{
    const auto ofRoot = [&symVar](const auto& it) {
        return it.first.root == &symVar;
    };

    if (std::ranges::none_of(*projectionEscapeInfos_, ofRoot))
        return;

    std::erase_if(mutableProjectionEscapeInfos(), ofRoot);
}

void Sema::clearVariableEscapeInfo(const SymbolVariable& symVar)
{
    if (variableEscapeInfos_->contains(&symVar))
        mutableVariableEscapeInfos().erase(&symVar);

    clearProjectionsOfRoot(symVar);
}

void Sema::detachVariableOwnedPayload(const SymbolVariable& symVar)
{
    // Check before writing: a redundant update would copy the shared map.
    const SemaEscapeInfo* current = variableEscapeInfo(symVar);
    if (!current || !current->viaOwnedPayload)
        return;

    SemaEscapeInfo& info      = mutableVariableEscapeInfos().find(&symVar)->second;
    info.detachedOwnedPayload = true;
    info.viaOwnedPayload      = false;
}

void Sema::detachVariableOwnedPayloadField(const SymbolVariable& symVar, const SymbolVariable& owner, const SymbolVariable& field)
{
    const SemaEscapeInfo*                current = variableEscapeInfo(symVar);
    const SemaEscapeDetachedPayloadField detached{&owner, &field};
    if (!current || std::ranges::find(current->detachedOwnedPayloadFields, detached) != current->detachedOwnedPayloadFields.end())
        return;

    mutableVariableEscapeInfos().find(&symVar)->second.detachedOwnedPayloadFields.push_back(detached);
}

SemaEscapeInfo Sema::variableEscapeInfoIncludingProjections(const SymbolVariable& symVar) const
{
    SemaEscapeInfo        result;
    const SemaEscapeInfo* own = variableEscapeInfo(symVar);
    if (own)
        result = *own;

    for (const auto& [projection, info] : *projectionEscapeInfos_)
    {
        if (projection.root == &symVar)
            mergeEscapeInfo(result, info);
    }

    // A field can carry an origin without being its storage. Keep that
    // distinction for the frees summary; other escape checks ignore it.
    if ((result.kind == SemaEscapeKind::Parameter || result.isLocalBorrow()) && (!own || own->kind != result.kind))
        result.viaStoredField = true;

    return result;
}

SemaEscapeInfo Sema::variableFieldEscapeInfo(const SymbolVariable& symVar, const std::string_view fieldName) const
{
    SemaEscapeInfo result;
    for (const auto& [projection, info] : *projectionEscapeInfos_)
    {
        if (projection.root != &symVar || projection.components.empty())
            continue;

        const SemaEscapeProjectionComponent& first = projection.components[0];
        if (first.kind != SemaEscapeProjectionKind::Field || !first.field || first.field->name(ctx()) != fieldName)
            continue;

        mergeEscapeInfo(result, info);
    }

    return result;
}

SemaEscapeInfo Sema::projectionEscapeInfoIncludingWildcards(const SemaEscapeProjection& projection) const
{
    SemaEscapeInfo result;
    for (const auto& [candidate, info] : *projectionEscapeInfos_)
    {
        if (candidate.root != projection.root || candidate.components.size() != projection.components.size())
            continue;

        bool matches = true;
        for (size_t i = 0; i < projection.components.size(); ++i)
        {
            const auto& left  = projection.components[i];
            const auto& right = candidate.components[i];
            if (left == right)
                continue;
            if (left.kind == SemaEscapeProjectionKind::AnyIndex && right.kind != SemaEscapeProjectionKind::Field)
                continue;
            if (right.kind == SemaEscapeProjectionKind::AnyIndex && left.kind != SemaEscapeProjectionKind::Field)
                continue;

            matches = false;
            break;
        }

        if (matches)
            mergeEscapeInfo(result, info);
    }

    return result;
}

void Sema::setProjectionEscapeInfo(const SemaEscapeProjection& projection, const SemaEscapeInfo& info)
{
    if (!projection.root || projection.components.empty())
        return;

    if (!info.hasBorrow())
    {
        clearProjectionEscapeInfo(projection);
        return;
    }

    mutableProjectionEscapeInfos()[projection] = info;
}

void Sema::clearProjectionEscapeInfo(const SemaEscapeProjection& projection)
{
    if (!projection.root)
        return;

    std::erase_if(mutableProjectionEscapeInfos(), [&projection](const auto& it) {
        if (it.first.root != projection.root || it.first.components.size() < projection.components.size())
            return false;

        return std::equal(projection.components.begin(), projection.components.end(), it.first.components.begin());
    });
}

uint32_t Sema::variableScopeDepth(const SymbolVariable& symVar) const
{
    if (!variableScopeDepths_)
        return 0;

    const auto it = variableScopeDepths_->find(&symVar);
    return it == variableScopeDepths_->end() ? 0 : it->second;
}

void Sema::setVariableScopeDepth(const SymbolVariable& symVar, uint32_t depth)
{
    if (!depth)
        return;

    if (!variableScopeDepths_)
        variableScopeDepths_.emplace();

    (*variableScopeDepths_)[&symVar] = depth;
}

uint32_t Sema::currentScopeDepth() const
{
    return curScope_ ? curScope_->depth() : 0;
}

bool Sema::localStorageOutlives(const SymbolVariable& destination, const SymbolVariable& source) const
{
    const uint32_t sourceDepth      = variableScopeDepth(source);
    const uint32_t destinationDepth = variableScopeDepth(destination);
    if (!sourceDepth || !destinationDepth)
        return false;
    if (sourceDepth != destinationDepth)
        return sourceDepth > destinationDepth;

    // Registration order also covers generated declarations whose source offsets
    // cannot be compared. Both variables must belong to this function's local list.
    const auto& locals        = currentFunction()->localVariables();
    const auto  destinationIt = std::ranges::find(locals, &destination);
    const auto  sourceIt      = std::ranges::find(locals, &source);
    return sourceIt != locals.end() && destinationIt < sourceIt;
}

void Sema::mergeEscapeInfo(SemaEscapeInfo& destination, const SemaEscapeInfo& source) const
{
    // A projection may still depend on an erased payload from either alternative,
    // even when the representative origin changes to a shorter ordinary local.
    const bool viaErasedPayload = destination.viaErasedPayload || source.viaErasedPayload;

    // Two local origins need lifetime ordering, not just severity: retain
    // the shorter borrow when captures, aggregate fields, or branches merge.
    if (destination.isLocalBorrow() && source.isLocalBorrow() && destination.sourceVar != source.sourceVar && localStorageOutlives(*destination.sourceVar, *source.sourceVar))
    {
        destination = source;
    }
    else
        destination.mergeFrom(source);

    destination.viaErasedPayload = viaErasedPayload;
}

namespace
{
    template<typename K, typename H>
    void mergeEscapeStates(const Sema& sema, std::optional<std::unordered_map<K, SemaEscapeInfo, H>>& dst, const std::unordered_map<K, SemaEscapeInfo, H>& src)
    {
        if (src.empty())
            return;

        if (!dst)
            dst.emplace();

        for (const auto& [key, info] : src)
        {
            auto [it, inserted] = dst->try_emplace(key, info);
            if (!inserted)
                sema.mergeEscapeInfo(it->second, info);
        }
    }
}

void Sema::pushEscapeBranch()
{
    EscapeBranchState state;
    state.entryState           = variableEscapeInfos_;
    state.entryProjectionState = projectionEscapeInfos_;
    escapeBranchStack_.push_back(std::move(state));
}

void Sema::nextEscapeBranchAlternative()
{
    SWC_ASSERT(!escapeBranchStack_.empty());
    if (escapeBranchStack_.empty())
        return;

    // Branch-local borrow state starts from the same entry snapshot for each
    // alternative; every possible parameter, projection and deferred call survives.
    EscapeBranchState& state = escapeBranchStack_.back();
    mergeEscapeStates(*this, state.mergedState, *variableEscapeInfos_);
    mergeEscapeStates(*this, state.mergedProjectionState, *projectionEscapeInfos_);

    variableEscapeInfos_   = state.entryState;
    projectionEscapeInfos_ = state.entryProjectionState;
}

void Sema::popEscapeBranch(bool mergeEntryState)
{
    SWC_ASSERT(!escapeBranchStack_.empty());
    if (escapeBranchStack_.empty())
        return;

    EscapeBranchState& state = escapeBranchStack_.back();
    mergeEscapeStates(*this, state.mergedState, *variableEscapeInfos_);
    mergeEscapeStates(*this, state.mergedProjectionState, *projectionEscapeInfos_);

    if (mergeEntryState)
    {
        mergeEscapeStates(*this, state.mergedState, *state.entryState);
        mergeEscapeStates(*this, state.mergedProjectionState, *state.entryProjectionState);
    }

    // If nothing merged, every relevant alternative left the current map empty.
    if (state.mergedState)
        variableEscapeInfos_ = std::make_shared<VariableEscapeInfoMap>(std::move(*state.mergedState));
    if (state.mergedProjectionState)
        projectionEscapeInfos_ = std::make_shared<ProjectionEscapeInfoMap>(std::move(*state.mergedProjectionState));

    escapeBranchStack_.pop_back();
}

TypeGen& Sema::typeGen()
{
    return compiler().typeGen();
}

const TypeGen& Sema::typeGen() const
{
    return compiler().typeGen();
}

IdentifierManager& Sema::idMgr()
{
    return compiler().idMgr();
}

const IdentifierManager& Sema::idMgr() const
{
    return compiler().idMgr();
}

SourceView& Sema::srcView(SourceViewRef srcViewRef)
{
    return compiler().srcView(srcViewRef);
}

const SourceView& Sema::srcView(SourceViewRef srcViewRef) const
{
    return compiler().srcView(srcViewRef);
}

const SourceFile* Sema::ownerSourceFile(SourceViewRef srcViewRef) const
{
    return compiler().ownerSourceFile(srcViewRef);
}

NodePayload* Sema::owningNodePayloadContext(SourceViewRef srcViewRef) const
{
    const SourceFile* sourceFile = ownerSourceFile(srcViewRef);
    if (!sourceFile)
        return nullptr;

    return &compiler().file(sourceFile->ref()).nodePayloadContext();
}

SemaInlinePayload* Sema::inlinePayload(const SymbolFunction& function)
{
    const AstNodeRef declRef = function.declNodeRef();
    if (declRef.isInvalid())
        return nullptr;

    const NodePayload* payloadContext = function.declNodePayloadContext();
    if (!payloadContext)
        return nullptr;

    return static_cast<SemaInlinePayload*>(payloadContext->getInlinePayload(declRef));
}

NodePayload* Sema::ownerDeclNodePayloadContext(SourceViewRef srcViewRef, const AstNode* decl, const NodePayload* declPayloadContext) const
{
    if (!decl)
        return declPayloadContext ? const_cast<NodePayload*>(declPayloadContext) : owningNodePayloadContext(srcViewRef);

    // A node reference is an index into one tree, so find the tree that really holds the
    // declaration. Its source view does not answer that: an expansion clones a declaration into
    // the tree it expands in, and the clone keeps the source view of the text it came from. The
    // clone is in this tree when it is read from the expansion, in the symbol's declaration tree
    // when it is read from anywhere else.
    if (nodePayloadContext_->storeOf(decl))
        return nodePayloadContext_;
    if (declPayloadContext && declPayloadContext->storeOf(decl))
        return const_cast<NodePayload*>(declPayloadContext);

    NodePayload* writtenPayloadContext = owningNodePayloadContext(srcViewRef);
    if (writtenPayloadContext && writtenPayloadContext->storeOf(decl))
        return writtenPayloadContext;

    // A symbol's declaration always lives in one of these trees.
    SWC_ASSERT(false);
    return nullptr;
}

AstNodeRef Sema::ownerDeclNodeRef(SourceViewRef srcViewRef, const AstNode* decl, AstNodeRef declRef, const NodePayload* declPayloadContext) const
{
    if (declRef.isValid() || !decl)
        return declRef;

    const NodePayload* payloadContext = ownerDeclNodePayloadContext(srcViewRef, decl, declPayloadContext);
    if (!payloadContext)
        return AstNodeRef::invalid();

    return decl->nodeRef(payloadContext->ast());
}

Sema* Sema::tryCreateDeclSema(std::unique_ptr<Sema>& outOwnedSema, SourceViewRef srcViewRef, const AstNode* decl, AstNodeRef declRef, const NodePayload* declPayloadContext)
{
    NodePayload* payloadContext = ownerDeclNodePayloadContext(srcViewRef, decl, declPayloadContext);
    if (!payloadContext || payloadContext == nodePayloadContext_)
        return nullptr;

    declRef = ownerDeclNodeRef(srcViewRef, decl, declRef, payloadContext);
    SWC_ASSERT(declRef.isValid());
    SWC_ASSERT(!decl || &payloadContext->ast().node(declRef) == decl);
    outOwnedSema = std::make_unique<Sema>(ctx(), *this, *payloadContext, declRef);
    return outOwnedSema.get();
}

bool Sema::usesOwningNodePayloadContext(SourceViewRef srcViewRef) const
{
    const NodePayload* payloadContext = owningNodePayloadContext(srcViewRef);
    return payloadContext != nullptr && payloadContext == nodePayloadContext_;
}

Utf8 Sema::fileName() const
{
    return ast().srcView().file()->pathString();
}

const SourceFile* Sema::file() const
{
    return ast().srcView().file();
}

SemaScope* Sema::resolvedUpLookupScope()
{
    if (auto* scope = upLookupScope())
        return scope;

    const auto* scope = lookupScope();
    return scope ? scope->lookupParent() : nullptr;
}

const SemaScope* Sema::resolvedUpLookupScope() const
{
    if (const auto* scope = upLookupScope())
        return scope;

    const auto* scope = lookupScope();
    return scope ? scope->lookupParent() : nullptr;
}

void Sema::configureLookupFrame(SemaFrame& frame, SemaScope* lookupScope, bool ignoreRuntimeAccess)
{
    frame.setLookupScope(lookupScope);
    frame.setLookupScopeOverrideNodes(nullptr);
    frame.setUpLookupScope(lookupScope ? lookupScope->lookupParent() : nullptr);
    frame.setIgnoreRuntimeAccess(ignoreRuntimeAccess);
    frame.setIgnoreRedirectedLookupSymMaps(false);
}

bool Sema::hasActiveLookupScopeOverride() const
{
    const SemaScope* scope = frame().lookupScope();
    if (!scope)
        return false;

    const auto* overrideNodes = frame().lookupScopeOverrideNodes();
    if (!overrideNodes)
        return true;
    if (overrideNodes->ast != &ast())
        return false;

    return overrideNodes->nodeRefs.contains(curNodeRef());
}

SemaScope* Sema::lookupScope()
{
    return hasActiveLookupScopeOverride() ? frame().lookupScope() : curScope_;
}

const SemaScope* Sema::lookupScope() const
{
    return hasActiveLookupScopeOverride() ? frame().lookupScope() : curScope_;
}

void Sema::restartCurrentNode(AstNodeRef nodeRef)
{
    SWC_ASSERT(nodeRef.isValid());

    const AstNodeRef previousRef = curNodeRef();
    if (previousRef != nodeRef)
    {
        for (auto& entry : deferredPopFrames_)
        {
            if (entry.onPostNode && entry.nodeRef == previousRef)
                entry.nodeRef = nodeRef;
        }

        for (auto& entry : deferredPopScopes_)
        {
            if (entry.onPostNode && entry.nodeRef == previousRef)
                entry.nodeRef = nodeRef;
        }

        for (auto& action : deferredPostNodeActions_)
        {
            if (action.nodeRef == previousRef)
                action.nodeRef = nodeRef;
        }
    }

    visit_.restartCurrentNode(nodeRef);
}

SemaNodeView Sema::view(AstNodeRef nodeRef)
{
    return view(nodeRef, SemaNodeViewPartE::All);
}

SemaNodeView Sema::view(AstNodeRef nodeRef, EnumFlags<SemaNodeViewPartE> part)
{
    return {*this, nodeRef, part};
}

SemaNodeView Sema::viewStored(AstNodeRef nodeRef, EnumFlags<SemaNodeViewPartE> part)
{
    return {*this, nodeRef, part, SemaNodeViewResolveE::Stored};
}

SemaNodeView Sema::curView()
{
    return curView(SemaNodeViewPartE::All);
}

SemaNodeView Sema::curView(EnumFlags<SemaNodeViewPartE> part)
{
    return view(curNodeRef(), part);
}

// A global counter avoids duplicate ranks when generic or inline analyses create
// fresh semas. Only relative order in one nested with-chain matters, and its
// subjects are created in order by one thread.
uint64_t Sema::nextAutoMemberOrder()
{
    static std::atomic<uint64_t> counter{0};
    return counter.fetch_add(1, std::memory_order_relaxed) + 1;
}

SemaScope* Sema::pushScope(SemaScopeFlags flags)
{
    SemaScope* parent = curScope_;
    scopes_.emplace_back(scopeArena_.create(flags, parent));

    SemaScope* scope = scopes_.back().get();
    scope->setSymMap(parent->symMap());
    curScope_ = scope;

    if (const SemaScope* lookupScope = frame().lookupScope())
    {
        const size_t index = lookupScope->depth() - 1;
        if (index + 1 < scopes_.size() && scopes_[index].get() == lookupScope)
            frame().setLookupScope(scope);
    }

    return scope;
}

void Sema::popScope()
{
    SWC_ASSERT(curScope_);

    if (frame().lookupScope() == curScope_)
        frame().setLookupScope(curScope_->lookupParent());

    curScope_ = curScope_->parent();
    scopes_.pop_back();
}

void Sema::pushFrame(const SemaFrame& frame)
{
    frames_.push_back(frame);
}

void Sema::pushFrame(SemaFrame&& frame)
{
    frames_.push_back(std::move(frame));
}

void Sema::addNarrowKillAllFrames(std::span<const Symbol* const> path)
{
    // Record invalidations in every enclosing frame so they survive pops.
    // Stop at defer bodies: their statements run later, at scope exit.
    for (size_t index = frames_.size(); index > 0; --index)
    {
        auto& frame = frames_[index - 1];
        frame.addNarrowKill(path);
        if (frame.deferBody())
            return;
    }
}

void Sema::addNarrowCaseFactPastBindingFrames(std::span<const Symbol* const> path, std::span<const ConstantRef> cases)
{
    for (size_t index = frames_.size(); index > 0; --index)
    {
        auto& frame = frames_[index - 1];
        frame.addNarrowCaseFact(path, cases);

        if (frame.inlineContextRootRef().isValid())
            return;
        if (!frame.bindingScoped())
            return;
    }
}

void Sema::addNarrowFactPastBindingFrames(std::span<const Symbol* const> path, SemaNarrowFactKind kind)
{
    // Binding frames scope operands, so their facts disappear too early for
    // statement-wide proofs. Update them and the first enclosing statement
    // frame, keeping the proof visible while the operand is still visited.
    for (size_t index = frames_.size(); index > 0; --index)
    {
        auto& frame = frames_[index - 1];
        frame.addNarrowFact(path, kind);

        // An inline body can resolve this path back to a caller binding; its proof must stop here.
        if (frame.inlineContextRootRef().isValid())
            return;
        if (!frame.bindingScoped())
            return;
    }
}

bool Sema::anyFrameHasNarrowFacts() const
{
    // A proof recorded in an enclosing region is still live while an inner frame is on top,
    // so the top frame alone does not answer whether anything is narrowed.
    for (const auto& frame : frames_)
        if (frame.hasNarrowFacts())
            return true;

    return false;
}

void Sema::popFrame()
{
    SWC_ASSERT(!frames_.empty());
    frames_.pop_back();
}

void Sema::armNarrowFactCapture(AstNodeRef bodyRef)
{
    SWC_ASSERT(bodyRef.isValid());

    for (auto& capture : narrowFactCaptures_)
    {
        if (capture.nodeRef == bodyRef)
        {
            capture.facts.clear();
            capture.filled = false;
            return;
        }
    }

    narrowFactCaptures_.emplace_back().nodeRef = bodyRef;
}

void Sema::captureNarrowFacts(AstNodeRef bodyRef)
{
    SWC_ASSERT(bodyRef.isValid());

    const std::span<const SemaNarrowFact> facts = frame().narrowFacts();

    for (auto& capture : narrowFactCaptures_)
    {
        if (capture.nodeRef == bodyRef)
        {
            capture.facts.assign(facts.begin(), facts.end());
            capture.filled = true;
            return;
        }
    }

    auto& capture   = narrowFactCaptures_.emplace_back();
    capture.nodeRef = bodyRef;
    capture.facts.assign(facts.begin(), facts.end());
    capture.filled = true;
}

bool Sema::takeNarrowFactCapture(AstNodeRef bodyRef, SmallVector2<SemaNarrowFact>& facts)
{
    for (auto it = narrowFactCaptures_.begin(); it != narrowFactCaptures_.end(); ++it)
    {
        if (it->nodeRef != bodyRef)
            continue;

        const bool filled = it->filled;
        if (filled)
            facts = std::move(it->facts);

        narrowFactCaptures_.erase(it);
        return filled;
    }

    return false;
}

void Sema::markImplicitCodeBlockArg(AstNodeRef parentRef, AstNodeRef childRef)
{
    SWC_UNUSED(parentRef);
    if (!childRef.isValid())
        return;

    AstNodeRef blockRef = childRef;
    if (node(blockRef).is(AstNodeId::CompilerCodeBlock))
        blockRef = node(blockRef).cast<AstCompilerCodeBlock>().nodeBodyRef;

    if (blockRef.isValid() && node(blockRef).is(AstNodeId::EmbeddedBlock))
    {
        auto& block = node(blockRef).cast<AstEmbeddedBlock>();
        block.addFlag(AstEmbeddedBlockFlagsE::ImplicitCodeBlockArg);
        block.flags().remove(AstEmbeddedBlockFlagsE::TrailingBlock);
    }
}

bool Sema::isImplicitCodeBlockArg(AstNodeRef parentRef, AstNodeRef childRef) const
{
    if (childRef.isInvalid())
        return false;

    AstNodeRef blockRef = childRef;
    if (node(blockRef).is(AstNodeId::CompilerCodeBlock))
    {
        // A trailing code literal ('call(args) #code(a, b) { ... }') is consumed as a
        // call argument: skip it in statement position only, so its visit as an
        // argument still happens normally.
        if (parentRef.isInvalid())
            return false;

        switch (node(parentRef).id())
        {
            case AstNodeId::EmbeddedBlock:
            case AstNodeId::FunctionBody:
            case AstNodeId::SwitchCaseBody:
            case AstNodeId::TopLevelBlock:
                break;
            default:
                return false;
        }

        blockRef = node(blockRef).cast<AstCompilerCodeBlock>().nodeBodyRef;
    }

    if (blockRef.isInvalid() || node(blockRef).isNot(AstNodeId::EmbeddedBlock))
        return false;

    return node(blockRef).cast<AstEmbeddedBlock>().hasFlag(AstEmbeddedBlockFlagsE::ImplicitCodeBlockArg);
}

bool Sema::isLValueStored(AstNodeRef ref) const
{
    if (ref.isInvalid())
        return false;

    const NodePayloadFlags flags = nodePayloadContext().payloadFlagsStored(node(ref));
    return (static_cast<uint16_t>(flags) & static_cast<uint16_t>(NodePayloadFlags::LValue)) != 0;
}

bool Sema::isValueStored(AstNodeRef ref) const
{
    if (ref.isInvalid())
        return false;

    const NodePayloadFlags flags = nodePayloadContext().payloadFlagsStored(node(ref));
    return (static_cast<uint16_t>(flags) & static_cast<uint16_t>(NodePayloadFlags::Value)) != 0;
}

bool Sema::isFoldedTypedConstStored(AstNodeRef ref) const
{
    if (ref.isInvalid())
        return false;

    const NodePayloadFlags flags = nodePayloadContext().payloadFlagsStored(node(ref));
    return (static_cast<uint16_t>(flags) & static_cast<uint16_t>(NodePayloadFlags::FoldedTypedConst)) != 0;
}

bool Sema::isConstAssignBindingStored(AstNodeRef ref) const
{
    if (ref.isInvalid())
        return false;

    const NodePayloadFlags flags = nodePayloadContext().payloadFlagsStored(node(ref));
    return (static_cast<uint16_t>(flags) & static_cast<uint16_t>(NodePayloadFlags::ConstAssignBinding)) != 0;
}

const SymbolVariable* Sema::constAssignSourceParameter(AstNodeRef ref) const
{
    if (const SymbolVariable* sourceParam = nodePayloadContext().getConstAssignSourceParameter(ref))
        return sourceParam;

    const AstNodeRef resolvedRef = resolvedNodeRef(ref);
    return resolvedRef != ref ? nodePayloadContext().getConstAssignSourceParameter(resolvedRef) : nullptr;
}

bool Sema::isConstAssignTargetStored(AstNodeRef ref) const
{
    if (ref.isInvalid())
        return false;

    const NodePayloadFlags flags = nodePayloadContext().payloadFlagsStored(node(ref));
    return (static_cast<uint16_t>(flags) & static_cast<uint16_t>(NodePayloadFlags::ConstAssignTarget)) != 0;
}

void Sema::pushFramePopOnPostChild(const SemaFrame& frame, AstNodeRef popAfterChildRef)
{
    pushFrame(frame);
    deferFramePopOnPostChild(popAfterChildRef);
}

void Sema::pushFramePopOnPostChild(SemaFrame&& frame, AstNodeRef popAfterChildRef)
{
    pushFrame(std::move(frame));
    deferFramePopOnPostChild(popAfterChildRef);
}

void Sema::deferFramePopOnPostChild(AstNodeRef popAfterChildRef)
{
    const size_t before = frames_.size();
    SWC_ASSERT(before > 0);

    auto& entry                    = deferredPopFrames_.emplace_back();
    entry.nodeRef                  = curNodeRef();
    entry.childRef                 = popAfterChildRef;
    entry.onPostNode               = false;
    entry.expectedFrameCountBefore = before;
    entry.expectedFrameCountAfter  = before - 1;
}

void Sema::pushFramePopOnPostNode(const SemaFrame& frame, AstNodeRef popNodeRef)
{
    pushFrame(frame);
    deferFramePopOnPostNode(popNodeRef);
}

void Sema::pushFramePopOnPostNode(SemaFrame&& frame, AstNodeRef popNodeRef)
{
    pushFrame(std::move(frame));
    deferFramePopOnPostNode(popNodeRef);
}

void Sema::deferFramePopOnPostNode(AstNodeRef popNodeRef)
{
    const size_t before = frames_.size();
    SWC_ASSERT(before > 0);

    auto& entry                    = deferredPopFrames_.emplace_back();
    entry.nodeRef                  = popNodeRef.isValid() ? popNodeRef : curNodeRef();
    entry.onPostNode               = true;
    entry.expectedFrameCountBefore = before;
    entry.expectedFrameCountAfter  = before - 1;
}

void Sema::deferPostNodeAction(AstNodeRef nodeRef, std::function<Result(Sema&, AstNodeRef)> callback)
{
    SWC_ASSERT(nodeRef.isValid());
    SWC_ASSERT(callback);

    auto& action    = deferredPostNodeActions_.emplace_back();
    action.nodeRef  = nodeRef;
    action.callback = std::move(callback);
}

void Sema::processCurrentPostNodePopsNow()
{
    processDeferredPopsPostNode(curNodeRef());
}

SemaScope* Sema::pushScopePopOnPostChild(SemaScopeFlags flags, AstNodeRef popAfterChildRef)
{
    SemaScope*   scope  = pushScope(flags);
    const size_t before = scopes_.size();
    SWC_ASSERT(before > 0);

    auto& scopeEntry                    = deferredPopScopes_.emplace_back();
    scopeEntry.nodeRef                  = curNodeRef();
    scopeEntry.childRef                 = popAfterChildRef;
    scopeEntry.onPostNode               = false;
    scopeEntry.expectedScopeCountBefore = before;
    scopeEntry.expectedScopeCountAfter  = before - 1;

    return scope;
}

SemaScope* Sema::pushScopePopOnPostNode(SemaScopeFlags flags, AstNodeRef popNodeRef)
{
    SemaScope*   scope  = pushScope(flags);
    const size_t before = scopes_.size();
    SWC_ASSERT(before > 0);

    auto& scopeEntry                    = deferredPopScopes_.emplace_back();
    scopeEntry.nodeRef                  = popNodeRef.isValid() ? popNodeRef : curNodeRef();
    scopeEntry.onPostNode               = true;
    scopeEntry.expectedScopeCountBefore = before;
    scopeEntry.expectedScopeCountAfter  = before - 1;

    return scope;
}

// The symbol a wait is charged to: the one declared by the visited root, else the start scope.
const Symbol* Sema::waiterSymbol()
{
    const SemaNodeView view = viewSymbol(visit().root());
    if (view.hasSymbol())
        return view.sym();

    return topSymMap();
}

namespace
{
    AstNodeRef fallbackWaitNodeRef(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isValid())
            return nodeRef;

        const AstNodeRef stateNodeRef = sema.ctx().state().nodeRef;
        if (stateNodeRef.isValid())
            return stateNodeRef;

        return sema.curNodeRef();
    }

    SourceCodeRef fallbackWaitCodeRef(Sema& sema, AstNodeRef nodeRef, const SourceCodeRef& codeRef = SourceCodeRef::invalid())
    {
        if (codeRef.isValid())
            return codeRef;

        const AstNodeRef waitNodeRef = fallbackWaitNodeRef(sema, nodeRef);
        if (waitNodeRef.isValid())
            return sema.node(waitNodeRef).codeRef();

        return sema.ctx().state().codeRef;
    }

    bool shouldAbortResumedWait(Sema& sema)
    {
        const TaskState& state = sema.ctx().state();
        if (!state.hasPauseReason())
            return false;

        // A waited symbol can become ignored because a compiler-if branch was resolved.
        // Let the current node run again so name lookup can discard that stale candidate
        // and bind an equivalent live homonym when one exists. Real dependency failures
        // are still reported by the wait helpers after the node is re-evaluated.
        if (state.waiterSymbol && state.waiterSymbol->isIgnored())
            return true;

        switch (state.kind)
        {
            case TaskStateKind::SemaWaitIdentifier:
            case TaskStateKind::SemaWaitCompilerDefined:
            case TaskStateKind::SemaWaitImplRegistrations:
                return waitHasErrorOnLine(sema, state.codeRef);

            default:
                return false;
        }
    }

    bool shouldAbortWait(Sema& sema, const Symbol* blockingSymbol = nullptr)
    {
        // A failed dependency has reported its own error. A candidate excluded by a compiler
        // condition has not: another job can exclude it between lookup and this wait.
        if (blockingSymbol != nullptr && blockingSymbol->isIgnored())
        {
            if (!blockingSymbol->isExcludedByCondition() || !sema.canRetryExcludedWait(blockingSymbol))
                return true;
        }

        const Symbol* currentSymbol = sema.waiterSymbol();
        return currentSymbol != nullptr && currentSymbol->isIgnored();
    }
}

Result Sema::waitIdentifier(IdentifierRef idRef, const SourceCodeRef& codeRef)
{
    return waitName(idRef, codeRef, NameScope::Unscoped);
}

// A member looked up in a type or namespace may share its name with a parameter: '.kind'
// names the receiver's field even inside 'mtd f(kind: K)'.
Result Sema::waitScopedMember(IdentifierRef idRef, const SourceCodeRef& codeRef)
{
    return waitName(idRef, codeRef, NameScope::Member);
}

Result Sema::waitName(IdentifierRef idRef, const SourceCodeRef& codeRef, NameScope scope)
{
    if (shouldAbortWait(*this))
        return Result::Error;

    // Preserve the blocked expression's location so the scheduler can resume
    // the same AST node and diagnostics identify the actual dependency.
    const AstNodeRef    waitNodeRef = fallbackWaitNodeRef(*this, curNodeRef());
    const SourceCodeRef waitCodeRef = fallbackWaitCodeRef(*this, waitNodeRef, codeRef);
    if (waitHasErrorOnLine(*this, waitCodeRef))
        return Result::Error;

#if SWC_DEV_MODE
    // Parameters must already be visible throughout the body. Catch ordering
    // failures here with the function named, before an unknown-symbol error
    // hides the cause (imported generic instance regression: compiler.frontend.004).
    const SymbolFunction* function = scope == NameScope::Unscoped ? frame().currentFunction() : nullptr;
    if (function)
    {
        for (const SymbolVariable* param : function->parameters())
        {
            if (param && param->idRef() == idRef)
            {
                const Utf8 because = std::format("parameter '{}' of '{}' is not in scope while its body is analyzed", idMgr().get(idRef).name, function->getFullScopedName(ctx()));
                swcInternalError(__FILE__, __LINE__, because.c_str());
            }
        }
    }
#else
    SWC_UNUSED(scope);
#endif

    TaskState& wait   = ctx().state();
    wait.kind         = TaskStateKind::SemaWaitIdentifier;
    wait.nodeRef      = waitNodeRef;
    wait.codeRef      = waitCodeRef;
    wait.idRef        = idRef;
    wait.waiterSymbol = waiterSymbol();

    return Result::Pause;
}

Result Sema::waitAutoScopeMember(IdentifierRef idRef, TypeRef candidateTypeRef, const SourceCodeRef& codeRef)
{
    // Auto-scoped members need the same wait as qualified accesses: other impls
    // or mixins may still publish members. An empty lookup is not yet an error.
    const Result result = waitScopedMember(idRef, codeRef);
    if (result == Result::Pause)
        ctx().state().autoScopeTypeRef = candidateTypeRef;

    return result;
}

Result Sema::waitPredefined(IdentifierManager::PredefinedName name, TypeRef& typeRef, const SourceCodeRef& codeRef)
{
    typeRef = typeMgr().runtimeType(name);
    if (typeRef.isValid())
        return Result::Continue;

    if (const Symbol* predefinedSym = SemaHelpers::findPredefinedRuntimeSymbol(*this, name))
    {
        SWC_RESULT(waitSemaCompleted(predefinedSym, codeRef));

        typeRef = typeMgr().runtimeType(name);
        if (typeRef.isValid())
            return Result::Continue;
    }

    return waitIdentifier(idMgr().predefined(name), codeRef);
}

Result Sema::waitRuntimeFunction(const IdentifierManager::RuntimeFunctionKind kind, SymbolFunction*& symbol, const SourceCodeRef& codeRef)
{
    symbol = compiler().runtimeFunctionSymbol(kind);
    if (!symbol)
    {
        const IdentifierRef idRef = idMgr().runtimeFunction(kind);
        SWC_ASSERT(idRef.isValid());

        return waitIdentifier(idRef, codeRef);
    }

    SWC_RESULT(waitDeclared(symbol, codeRef));
    SWC_RESULT(waitTyped(symbol, codeRef));

    return Result::Continue;
}

Result Sema::waitCompilerDefined(IdentifierRef idRef, const SourceCodeRef& codeRef)
{
    if (shouldAbortWait(*this))
        return Result::Error;

    const AstNodeRef waitNodeRef = fallbackWaitNodeRef(*this, curNodeRef());
    TaskState&       wait        = ctx().state();
    wait.kind                    = TaskStateKind::SemaWaitCompilerDefined;
    wait.nodeRef                 = waitNodeRef;
    wait.codeRef                 = fallbackWaitCodeRef(*this, waitNodeRef, codeRef);
    wait.idRef                   = idRef;
    wait.waiterSymbol            = waiterSymbol();

    return Result::Pause;
}

Result Sema::waitImplRegistrations(IdentifierRef idRef, const SourceCodeRef& codeRef)
{
    if (shouldAbortWait(*this))
        return Result::Error;

    const AstNodeRef waitNodeRef = fallbackWaitNodeRef(*this, curNodeRef());
    TaskState&       wait        = ctx().state();
    wait.kind                    = TaskStateKind::SemaWaitImplRegistrations;
    wait.nodeRef                 = waitNodeRef;
    wait.codeRef                 = fallbackWaitCodeRef(*this, waitNodeRef, codeRef);
    wait.idRef                   = idRef;
    wait.waiterSymbol            = waiterSymbol();

    return Result::Pause;
}

Result Sema::parkOnSymbol(TaskStateKind kind, const Symbol* blockingSymbol, AstNodeRef nodeRef, const SourceCodeRef& codeRef)
{
    if (shouldAbortWait(*this, blockingSymbol))
        return Result::Error;

    // The scheduler resumes this wait at once (see Symbol::isWaitSatisfied).
    if (blockingSymbol != nullptr && blockingSymbol->isExcludedByCondition())
        excludedWaitRetries_.push_back(blockingSymbol);

    const AstNodeRef waitNodeRef = fallbackWaitNodeRef(*this, nodeRef);
    TaskState&       wait        = ctx().state();
    wait.optionalWait            = false;
    wait.kind                    = kind;
    wait.nodeRef                 = waitNodeRef;
    wait.codeRef                 = fallbackWaitCodeRef(*this, waitNodeRef, codeRef);
    wait.symbol                  = blockingSymbol;
    wait.waiterSymbol            = waiterSymbol();

    return Result::Pause;
}

Result Sema::waitDeclared(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->isDeclared())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymDeclared, symbol, curNodeRef(), codeRef);
}

Result Sema::waitTyped(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->isTyped())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymTyped, symbol, curNodeRef(), codeRef);
}

Result Sema::waitConstraintsResolved(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->areConstraintsResolved())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymConstraintsResolved, symbol, curNodeRef(), codeRef);
}

Result Sema::waitSemaCompletedNoLazy(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->isSemaCompleted())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymSemaCompleted, symbol, curNodeRef(), codeRef);
}

Result Sema::waitSemaCompleted(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol)
        return Result::Continue;

    if (shouldAbortWait(*this, symbol))
        return Result::Error;
    if (symbol->isExcludedByCondition())
        return parkOnSymbol(TaskStateKind::SemaWaitSymSemaCompleted, symbol, curNodeRef(), codeRef);

    if (const auto* function = symbol->safeCast<SymbolFunction>())
    {
        if (function->isGenericInstance() && function->isGenericCompletionActive(ctx()))
            return Result::Continue;
    }
    else if (const auto* ownerStruct = symbol->safeCast<SymbolStruct>())
    {
        if (ownerStruct->isGenericInstance() && ownerStruct->isGenericCompletionActive(ctx()))
            return Result::Continue;
    }

    const auto* function = symbol->safeCast<SymbolFunction>();
    if (function && !function->isSemaCompleted())
    {
        const SymbolStruct* ownerStruct = function->ownerStruct();
        if (ownerStruct && ownerStruct->isGenericInstance() && !ownerStruct->isSemaCompleted())
            return waitSemaCompleted(ownerStruct, codeRef);
    }

    if (function && function->hasExtraFlag(SymbolFunctionFlagsE::LazyBody))
    {
        auto& mutableFunction = *const_cast<SymbolFunction*>(function);
        if (!function->hasExtraFlag(SymbolFunctionFlagsE::LazyBodyRunning))
        {
            const Result result = completeLazyFunction(mutableFunction);
            if (result != Result::Continue)
                return result;
        }

        if (mutableFunction.isSemaCompleted())
            return Result::Continue;
        if (mutableFunction.isIgnored())
            return Result::Error;
    }

    if (symbol->isSemaCompleted())
        return Result::Continue;

    return waitSemaCompletedNoLazy(symbol, codeRef);
}

Result Sema::waitSemaCompletedOptional(const Symbol* symbol, const SourceCodeRef& codeRef, bool& outReleased)
{
    outReleased = false;
    if (!symbol || symbol->isSemaCompleted())
    {
        optionalWaitReleased_ = false;
        return Result::Continue;
    }

    // A failed or released dependency only means the optimization is not taken.
    if (symbol->isIgnored() || optionalWaitReleased_)
    {
        optionalWaitReleased_ = false;
        outReleased           = true;
        return Result::Continue;
    }

    const Result result = waitSemaCompletedNoLazy(symbol, codeRef);
    if (result == Result::Pause)
        ctx().state().optionalWait = true;
    return result;
}

Result Sema::waitCodeGenCompleted(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->isCodeGenCompleted())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymCodeGenCompleted, symbol, curNodeRef(), codeRef);
}

Result Sema::waitCodeGenPreSolved(const Symbol* symbol, const SourceCodeRef& codeRef)
{
    if (!symbol || symbol->isCodeGenPreSolved() || symbol->isCodeGenCompleted())
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitSymCodeGenPreSolved, symbol, curNodeRef(), codeRef);
}

Result Sema::waitSemaCompleted(const TypeInfo* type, AstNodeRef nodeRef)
{
    if (!type || type->isCompleted(ctx()))
        return Result::Continue;

    return parkOnSymbol(TaskStateKind::SemaWaitTypeCompleted, type->getNotCompletedSymbol(ctx()), nodeRef, SourceCodeRef::invalid());
}

Result Sema::waitTypeInfoGeneration(std::atomic<uint64_t>& owner, uint64_t generation, AstNodeRef nodeRef)
{
    ctx().state().typeInfoOwner      = &owner;
    ctx().state().typeInfoGeneration = generation;

    return parkOnSymbol(TaskStateKind::SemaWaitTypeInfoGeneration, nullptr, nodeRef, SourceCodeRef::invalid());
}

Result Sema::makeRuntimeTypeInfo(ConstantRef& outRef, TypeRef typeRef, AstNodeRef ownerNodeRef)
{
    // If another job owns the metadata storage, yield this worker to independent
    // work. TypeGen records that owner generation and wakes us when it releases.
    return cstMgr().makeTypeInfo(*this, outRef, typeRef, ownerNodeRef, ConstantManager::TypeInfoLockMode::TryLock);
}

void Sema::setVisitors()
{
    if (declPass_)
    {
        visit_.setPreNodeVisitor([this](AstNode& node) { return preDecl(node); });
        visit_.setPreChildVisitor([this](AstNode& node, AstNodeRef& childRef) { return preDeclChild(node, childRef); });
        visit_.setPostChildVisitor([this](AstNode& node, AstNodeRef& childRef) { return postDeclChild(node, childRef); });
        visit_.setPostNodeVisitor([this](AstNode& node) { return postDecl(node); });
    }
    else
    {
        visit_.setPreNodeVisitor([this](AstNode& node) { return preNode(node); });
        visit_.setPreChildVisitor([this](AstNode& node, AstNodeRef& childRef) { return preNodeChild(node, childRef); });
        visit_.setPostChildVisitor([this](AstNode& node, AstNodeRef& childRef) { return postNodeChild(node, childRef); });
        visit_.setPostNodeVisitor([this](AstNode& node) { return postNode(node); });
    }
}

Result Sema::preDecl(AstNode& node)
{
    const AstNodeIdInfo& info = Ast::nodeIdInfos(node.id());
    return info.semaPreDecl(*this, node);
}

Result Sema::preDeclChild(AstNode& node, AstNodeRef& childRef)
{
    const AstNodeIdInfo& info = Ast::nodeIdInfos(node.id());
    return info.semaPreDeclChild(*this, node, childRef);
}

Result Sema::postDeclChild(AstNode& node, AstNodeRef& childRef)
{
    const AstNodeIdInfo& info   = Ast::nodeIdInfos(node.id());
    const Result         result = info.semaPostDeclChild(*this, node, childRef);
    if (result == Result::Continue)
        processDeferredPopsPostChild(curNodeRef(), childRef);

    return result;
}

Result Sema::postDecl(AstNode& node)
{
    const AstNodeIdInfo& info   = Ast::nodeIdInfos(node.id());
    const Result         result = info.semaPostDecl(*this, node);
    if (result == Result::Continue)
        processDeferredPopsPostNode(curNodeRef());

    return result;
}

Result Sema::preNode(AstNode& node)
{
    // An inline expansion root declares its local functions before anything else enters it, so
    // a paused signature resumes here with nothing pushed twice.
    if (node.is(AstNodeId::FunctionBody) || node.is(AstNodeId::EmbeddedBlock))
        SWC_RESULT(SemaInline::predeclareLocalFunctions(*this, curNodeRef()));

    const AstNodeIdInfo& info   = Ast::nodeIdInfos(node.id());
    const Result         result = info.semaPreNode(*this, node);
    if (result != Result::Continue)
        return result;

    const bool syntaxScope       = node.is(AstNodeId::FunctionBody) || node.is(AstNodeId::EmbeddedBlock);
    const bool compilerEval      = SemaRuntime::isCompilerEvalContextNode(*this, node);
    const bool generatedTopLevel = !compilerAstExpansions_.empty() && node.is(AstNodeId::TopLevelBlock);
    if (syntaxScope || compilerEval || generatedTopLevel)
    {
        // Most nodes inherit the current context unchanged. Copy the frame only
        // when this node introduces context, directly into its scoped destination.
        pushFramePopOnPostNode(frame());

        // `__uniq` is scoped to the nearest syntactic body/block, so cache that root
        // once at entry instead of rediscovering it through parent walks on demand.
        if (syntaxScope)
            frame().setSyntaxScopeNodeRef(curNodeRef());

        // Compiler-eval availability is part of sema's dynamic context. Push it once
        // at node entry so descendants do not have to rescan the AST parent chain.
        if (compilerEval)
            frame().addContextFlag(SemaFrameContextFlagsE::CompilerEval);

        // Nested compiler-ast expansions need to know when they already run inside
        // a generated top-level subtree, without rediscovering that ancestor on demand.
        if (generatedTopLevel)
            frame().addContextFlag(SemaFrameContextFlagsE::GeneratedTopLevel);
    }

    const SemaNodeView view = viewSymbol(curNodeRef());
    if (view.hasSymbol() && view.sym() && view.sym()->isIgnored())
        return Result::SkipChildren;

    return Result::Continue;
}

Result Sema::postNode(AstNode& node)
{
    const AstNodeRef     nodeRef = curNodeRef();
    const SemaNodeView   view    = viewSymbol(nodeRef);
    const AstNodeIdInfo& info    = Ast::nodeIdInfos(node.id());

    auto result = Result::Continue;
    if (!(view.hasSymbol() && view.sym() && view.sym()->isIgnored()))
        result = info.semaPostNode(*this, node);

    if (result == Result::Continue)
    {
        if (const auto* function = frame().currentFunction())
        {
            const Runtime::SafetyWhat guards      = runtimeSafetyGuards();
            const auto*               expansion   = frame().currentInlinePayload();
            const uint16_t            baseMask    = expansion ? expansion->runtimeSafetyMask : function->attributes().effectiveRuntimeSafetyMask(guards);
            const bool                baseEnabled = (baseMask & static_cast<uint16_t>(Runtime::SafetyWhat::ValueBorrow)) != 0;
            const bool                enabled     = frame().currentAttributes().hasRuntimeSafety(guards, Runtime::SafetyWhat::ValueBorrow);
            if (enabled != baseEnabled)
                SemaHelpers::ensureCodeGenLoweringPayload(*this, nodeRef).valueBorrowSafetyOverride = enabled;
        }

        // Capture the body's facts before its frame is popped.
        if (!narrowFactCaptures_.empty())
        {
            for (const auto& capture : narrowFactCaptures_)
            {
                if (capture.nodeRef == nodeRef && !capture.filled)
                {
                    captureNarrowFacts(nodeRef);
                    break;
                }
            }
        }

        processDeferredPopsPostNode(nodeRef);
        if (nodeRef == curNodeRef())
            SWC_RESULT(processDeferredPostNodeActions(nodeRef));
    }

    return result;
}

void Sema::errorCleanupNode(AstNodeRef nodeRef, AstNode& node)
{
    const AstNodeIdInfo& info = Ast::nodeIdInfos(node.id());
    info.semaErrorCleanup(*this, node, nodeRef);

    const SemaNodeView view = viewSymbol(nodeRef);
    if (!view.hasSymbol())
        return;

    Symbol* sym = view.sym();

    // Only declarations own their symbols. A failing use site must not
    // invalidate a referenced declaration being analyzed by another job.
    if (sym != nullptr && sym->decl() == &node && !sym->isSemaCompleted())
        sym->setIgnored(ctx());
}

void Sema::cleanupFailedVisit()
{
    if (visit().currentNodeRef().isValid())
        errorCleanupNode(visit().currentNodeRef(), ast().node(visit().currentNodeRef()));

    for (size_t up = 0;; up++)
    {
        const AstNodeRef parentRef = visit().parentNodeRef(up);
        if (parentRef.isInvalid())
            break;

        errorCleanupNode(parentRef, ast().node(parentRef));
    }

    // A failure can stop the walk before later `impl` nodes in the same subtree are visited.
    // Resolve their pending registration bookkeeping so struct completion barriers cannot stall.
    cleanupUnvisitedDeclarations(*this, visit().root(), false);
}

Result Sema::preNodeChild(AstNode& node, AstNodeRef& childRef)
{
    if (curScope_->isTopLevel() && !frame().globalCompilerIfEnabled())
    {
        // The declaration pass ran before this file-level condition was evaluated.
        // Retire its placeholders and impl barriers before other files wait on them.
        cleanupUnvisitedDeclarations(*this, childRef, true);
        return Result::SkipChildren;
    }
    if (isImplicitCodeBlockArg(curNodeRef(), childRef))
        return Result::SkipChildren;

    const AstNodeIdInfo& info = Ast::nodeIdInfos(node.id());
    SWC_RESULT(info.semaPreNodeChild(*this, node, childRef));

    if (curScope_->isTopLevel())
    {
        const AstNode&       child                 = ast().node(childRef);
        const AstNodeIdInfo& childInfo             = Ast::nodeIdInfos(child.id());
        const bool           compilerRun           = isCompilerRunFunction(*this, child);
        const bool           compilerAst           = isCompilerAstFunction(*this, child);
        const bool           deferCompilerTopLevel = !curScope_->isImpl();

        if (!compilerAstExpansions_.empty())
        {
            const bool generatedTopLevelContext = frame().hasContextFlag(SemaFrameContextFlagsE::GeneratedTopLevel);

            // Generated top-level blocks receive their own declaration pass,
            // so declaration jobs can stay deferred as in regular files.
            if ((deferCompilerTopLevel && (compilerRun || compilerAst)) || (!generatedTopLevelContext && childInfo.hasFlag(AstNodeIdFlagsE::SemaJob)))
                return Result::Continue;
        }

        if (deferCompilerTopLevel && compilerRun)
        {
            deferTopLevelItems_ = true;
            deferTopLevelItem(childRef, DeferredTopLevelItemKind::CompilerRun);
            return Result::SkipChildren;
        }

        if (deferCompilerTopLevel && compilerAst)
        {
            deferTopLevelItems_ = true;
            deferTopLevelItem(childRef, DeferredTopLevelItemKind::CompilerAst);
            return Result::SkipChildren;
        }

        if (childInfo.hasFlag(AstNodeIdFlagsE::SemaJob))
        {
            if (deferTopLevelItems_)
                deferTopLevelItem(childRef, DeferredTopLevelItemKind::SemaJob);
            else
                enqueueTopLevelSemaJob(childRef);

            return Result::SkipChildren;
        }
    }

    return Result::Continue;
}

Result Sema::postNodeChild(AstNode& node, AstNodeRef& childRef)
{
    const AstNodeIdInfo& info   = Ast::nodeIdInfos(node.id());
    const Result         result = info.semaPostNodeChild(*this, node, childRef);
    if (result == Result::Continue)
        processDeferredPopsPostChild(curNodeRef(), childRef);

    return result;
}

void Sema::processDeferredPopsPostChild(AstNodeRef nodeRef, AstNodeRef childRef)
{
    // Unwind in reverse registration order to respect nested frames and scopes.
    while (!deferredPopFrames_.empty())
    {
        const auto& last = deferredPopFrames_.back();
        if (last.onPostNode || last.nodeRef != nodeRef || last.childRef != childRef)
            break;

        SWC_ASSERT(frames_.size() == last.expectedFrameCountBefore);
        SWC_ASSERT(last.expectedFrameCountAfter + 1 == last.expectedFrameCountBefore);
        popFrame();
        SWC_ASSERT(frames_.size() == last.expectedFrameCountAfter);

        deferredPopFrames_.pop_back();
    }

    while (!deferredPopScopes_.empty())
    {
        const auto& last = deferredPopScopes_.back();
        if (last.onPostNode || last.nodeRef != nodeRef || last.childRef != childRef)
            break;

        SWC_ASSERT(scopes_.size() == last.expectedScopeCountBefore);
        SWC_ASSERT(last.expectedScopeCountAfter + 1 == last.expectedScopeCountBefore);
        popScope();
        SWC_ASSERT(scopes_.size() == last.expectedScopeCountAfter);

        deferredPopScopes_.pop_back();
    }
}

void Sema::processDeferredPopsPostNode(AstNodeRef nodeRef)
{
    while (!deferredPopFrames_.empty())
    {
        const auto& last = deferredPopFrames_.back();
        if (!last.onPostNode || last.nodeRef != nodeRef)
            break;

        SWC_ASSERT(frames_.size() == last.expectedFrameCountBefore);
        popFrame();
        SWC_ASSERT(frames_.size() == last.expectedFrameCountAfter);

        deferredPopFrames_.pop_back();
    }

    while (!deferredPopScopes_.empty())
    {
        const auto& last = deferredPopScopes_.back();
        if (!last.onPostNode || last.nodeRef != nodeRef)
            break;

        SWC_ASSERT(scopes_.size() == last.expectedScopeCountBefore);
        popScope();
        SWC_ASSERT(scopes_.size() == last.expectedScopeCountAfter);

        deferredPopScopes_.pop_back();
    }
}

Result Sema::processDeferredPostNodeActions(AstNodeRef nodeRef)
{
    while (!deferredPostNodeActions_.empty())
    {
        const auto& last = deferredPostNodeActions_.back();
        if (last.nodeRef != nodeRef)
            break;

        const Result res = last.callback(*this, nodeRef);
        if (res != Result::Continue)
            return res;

        deferredPostNodeActions_.pop_back();
    }

    return Result::Continue;
}

void Sema::deferTopLevelItem(AstNodeRef nodeRef, DeferredTopLevelItemKind kind)
{
    DeferredTopLevelItem item;
    item.nodeRef = nodeRef;
    item.kind    = kind;

    if (frames_.size() > 1)
        item.frame = std::make_shared<const SemaFrame>(frame());

    if (!deferredTopLevelItemRunning_)
    {
        deferredTopLevelItems_.push_back(item);
        return;
    }

    const auto insertIt = deferredTopLevelItems_.begin() + deferredTopLevelItemInsertIndex_;
    deferredTopLevelItems_.insert(insertIt, item);
    deferredTopLevelItemInsertIndex_++;
}

void Sema::enqueueTopLevelSemaJob(AstNodeRef nodeRef)
{
    auto* job = compiler().makeJob<SemaJob>(ctx(), *this, nodeRef);
    compiler().global().jobMgr().enqueue(*job, JobPriority::Normal, compiler().jobClientId());
}

Result Sema::runCurrentVisit()
{
    while (true)
    {
        const AstNodeRef nodeRef   = visit_.currentNodeRef();
        TaskState&       taskState = ctx().state();
        if (taskState.kind != TaskStateKind::SemaParsing || taskState.nodeRef != nodeRef)
        {
            const AstNode*      currentNode    = visit_.currentNode();
            const SourceCodeRef currentCodeRef = currentNode ? currentNode->codeRef() : node(nodeRef).codeRef();
            taskState.setSemaParsing(nodeRef, currentCodeRef);
        }

        // AstVisit owns resumable traversal; translate its states to job results.
        const AstVisitResult result = visit_.step(ctx());
        if (result == AstVisitResult::Pause)
            return Result::Pause;

        if (result == AstVisitResult::Error)
        {
            cleanupFailedVisit();
            return Result::Error;
        }

        if (result == AstVisitResult::Stop)
            return Result::Continue;
    }
}

Result Sema::processDeferredTopLevelNode(const DeferredTopLevelItem& item, uint32_t insertIndex)
{
    if (!deferredTopLevelItemRunning_)
    {
        visit_.start(ast(), item.nodeRef);
        if (item.frame)
            pushFramePopOnPostNode(*item.frame, item.nodeRef);

        deferredTopLevelItemRunning_     = true;
        deferredTopLevelItemInsertIndex_ = insertIndex;
    }

    const Result result = runCurrentVisit();
    if (result != Result::Continue)
        return result;

    deferredTopLevelItemRunning_ = false;
    return Result::Continue;
}

Result Sema::processPendingTopLevelCompilerRuns(uint32_t insertIndex)
{
    while (pendingTopLevelCompilerRunIndex_ < pendingTopLevelCompilerRuns_.size())
    {
        const DeferredTopLevelItem item = pendingTopLevelCompilerRuns_[pendingTopLevelCompilerRunIndex_];
        SWC_RESULT(processDeferredTopLevelNode(item, insertIndex));
        pendingTopLevelCompilerRunIndex_++;
    }

    pendingTopLevelCompilerRuns_.clear();
    pendingTopLevelCompilerRunIndex_ = 0;

    return Result::Continue;
}

Result Sema::processDeferredTopLevelItems()
{
    while (deferredTopLevelItemIndex_ < deferredTopLevelItems_.size())
    {
        const DeferredTopLevelItem item = deferredTopLevelItems_[deferredTopLevelItemIndex_];

        switch (item.kind)
        {
            case DeferredTopLevelItemKind::SemaJob:
            {
                // A child job starts from a copy of the current frame.
                if (item.frame)
                    pushFrame(*item.frame);

                enqueueTopLevelSemaJob(item.nodeRef);

                if (item.frame)
                    popFrame();

                deferredTopLevelItemIndex_++;
                break;
            }

            case DeferredTopLevelItemKind::CompilerRun:
            {
                pendingTopLevelCompilerRuns_.push_back(item);
                deferredTopLevelItemIndex_++;
                break;
            }

            case DeferredTopLevelItemKind::CompilerAst:
            {
                // Top-level #ast expansion must observe all earlier top-level #run output.
                // Flush queued compiler runs before expanding the AST item, but keep later
                // items in the queue so nested insertions preserve source order.
                if (!pendingTopLevelCompilerRuns_.empty())
                {
                    SWC_RESULT(processPendingTopLevelCompilerRuns(deferredTopLevelItemIndex_));
                    break;
                }

                SWC_RESULT(processDeferredTopLevelNode(item, deferredTopLevelItemIndex_ + 1));
                deferredTopLevelItemIndex_++;
                break;
            }
        }
    }

    if (!pendingTopLevelCompilerRuns_.empty())
        SWC_RESULT(processPendingTopLevelCompilerRuns(static_cast<uint32_t>(deferredTopLevelItems_.size())));

    return Result::Continue;
}

Result Sema::execResult()
{
    if (!curScope_ && scopes_.empty())
    {
        scopes_.emplace_back(scopeArena_.create(SemaScopeFlagsE::TopLevel, nullptr));
        curScope_ = scopes_.back().get();
        curScope_->setSymMap(startSymMap_);
    }

    if (shouldAbortResumedWait(*this))
    {
        cleanupFailedVisit();
        ctx().state().setNone();
        scopes_.clear();
        return Result::Error;
    }

    ctx().state().setNone();

    auto semaResult = Result::Continue;
    if (!rootVisitDone_)
    {
        semaResult = runCurrentVisit();
        if (semaResult == Result::Continue)
            rootVisitDone_ = true;
    }

    if (semaResult == Result::Continue)
        semaResult = processDeferredTopLevelItems();

    if (semaResult != Result::Pause)
        scopes_.clear();

    return semaResult;
}

JobResult Sema::exec()
{
    return Job::toJobResult(ctx(), execResult());
}

namespace
{
    bool resolveCompilerDefined(std::span<Job* const> waiting)
    {
        bool doneSomething = false;

        for (Job* job : waiting)
        {
            const TaskState& state = job->ctx().state();
            if (state.kind == TaskStateKind::SemaWaitCompilerDefined)
            {
                // An unresolved #defined lookup evaluates to false.
                auto* semaJob = job->cast<SemaJob>();
                semaJob->sema().setConstant(state.nodeRef, semaJob->sema().cstMgr().cstFalse());
                doneSomething = true;
            }
        }

        return doneSomething;
    }

    // Releases the optional waits left at quiescence. Each one gives up its optimization, so a
    // wait that no completion can satisfy (a recursion) never reaches cycle detection.
    bool releaseOptionalWaits(std::span<Job* const> waiting)
    {
        bool released = false;
        for (Job* job : waiting)
        {
            if (!job->ctx().state().optionalWait)
                continue;
            if (Sema* sema = CompilerInstance::tryGetJobSema(job))
            {
                sema->releaseOptionalWait();
                released = true;
            }
        }

        return released;
    }

    bool hasPausedLazyBodyWait(std::span<Job* const> waiting)
    {
        for (const Job* job : waiting)
        {
            const TaskState& state    = job->ctx().state();
            const auto*      function = state.symbol ? state.symbol->safeCast<SymbolFunction>() : nullptr;
            if (!function)
                continue;
            if (function->isSemaCompleted() || function->isIgnored())
                continue;
            if (!function->hasExtraFlag(SymbolFunctionFlagsE::LazyBody))
                continue;
            if (function->hasExtraFlag(SymbolFunctionFlagsE::LazyBodyRunning))
                continue;

            return true;
        }

        return false;
    }

    bool hasPausedTypeInfoGenWait(std::span<Job* const> waiting)
    {
        for (const Job* job : waiting)
        {
            if (job->ctx().state().kind == TaskStateKind::SemaWaitTypeInfoGeneration)
                return true;
        }

        return false;
    }

    struct NoScheduledBodySet
    {
    };

    template<bool functionsAreUnique>
    bool scheduleLazyBodiesImpl(TaskContext& ctx, std::span<const SymbolFunction* const> functions)
    {
        CompilerInstance&                                                                      compiler = ctx.compiler();
        JobManager&                                                                            jobMgr   = ctx.global().jobMgr();
        std::conditional_t<functionsAreUnique, NoScheduledBodySet, PointerSet<SymbolFunction>> scheduled;
        bool                                                                                   any = false;
        for (const SymbolFunction* function : functions)
        {
            if (!function || function->isSemaCompleted() || function->isIgnored())
                continue;
            if (!function->hasExtraFlag(SymbolFunctionFlagsE::LazyBody) || function->hasExtraFlag(SymbolFunctionFlagsE::LazyBodyRunning))
                continue;

            auto& mutableFunction = *const_cast<SymbolFunction*>(function);
            if constexpr (!functionsAreUnique)
                if (!scheduled.insert(&mutableFunction))
                    continue;

            auto* payloadContext = const_cast<NodePayload*>(function->declNodePayloadContext());
            if (!payloadContext)
            {
                const SourceFile* file = compiler.sourceViewFile(*function);
                if (!file)
                    continue;
                payloadContext = &compiler.file(file->ref()).nodePayloadContext();
            }

            auto* job = compiler.makeJob<SemaJob>(ctx, *payloadContext, mutableFunction);
            jobMgr.enqueue(*job, JobPriority::Normal, compiler.jobClientId());
            any = true;
        }

        return any;
    }
}

bool Sema::scheduleLazyBodies(TaskContext& ctx, std::span<const SymbolFunction* const> functions)
{
    return scheduleLazyBodiesImpl<false>(ctx, functions);
}

bool Sema::scheduleLazyBodiesUnique(TaskContext& ctx, std::span<const SymbolFunction* const> functions)
{
    return scheduleLazyBodiesImpl<true>(ctx, functions);
}

void Sema::waitDoneImpl(TaskContext& ctx, JobClientId clientId, std::vector<Job*>& waiting, std::vector<const SymbolFunction*>& callees)
{
    auto&             jobMgr   = ctx.global().jobMgr();
    CompilerInstance& compiler = ctx.compiler();
    SWC_DEV_LOOP_GUARD(loopGuard, 100000, "Sema::waitDone");

    constexpr uint32_t maxPausedLazyBodyWakes    = 1024;
    uint32_t           pausedLazyBodyWakes       = 0;
    constexpr uint32_t maxPausedTypeInfoGenWakes = 1024;
    uint32_t           pausedTypeInfoGenWakes    = 0;

    while (true)
    {
        SWC_DEV_LOOP_TICK(loopGuard);
        jobMgr.waitAll(clientId);

#if SWC_DEV_MODE
        jobMgr.noteBarrierRound();
#endif

        // Compiler messages, lazy bodies, and type-info publication can unblock
        // semantic jobs without another worker finishing. JIT calls run through a
        // serialized worker-pool lane and wake their owners as each result arrives.
        const Result compilerMessageResult = compiler.executePendingCompilerMessages(ctx);
        if (compilerMessageResult == Result::Error)
            break;

        if (compilerMessageResult == Result::Pause)
        {
            // Dispatch can enqueue type-info preparation or JIT dependencies. Drain that
            // work before testing progress: a message waiting on a semantic cycle must
            // reach cycle detection instead of waking the same sleepers forever.
            jobMgr.waitAll(clientId);
        }
        else
        {
            const Result afterSemanticResult = compiler.ensureCompilerMessagePass(Runtime::CompilerMsgKind::PassAfterSemantic);
            if (afterSemanticResult == Result::Pause)
            {
                SWC_DEV_LOOP_RESET(loopGuard);
                pausedLazyBodyWakes    = 0;
                pausedTypeInfoGenWakes = 0;
#if SWC_DEV_MODE
                jobMgr.noteBarrierCause(JobManager::BarrierCause::CompilerMessages);
#endif
                jobMgr.wakeAll(clientId);
                continue;
            }

            if (afterSemanticResult == Result::Error)
                break;
        }

        if (compiler.consumeChanged())
        {
            SWC_DEV_LOOP_RESET(loopGuard);
            pausedLazyBodyWakes    = 0;
            pausedTypeInfoGenWakes = 0;
            compiler.jitExecMgr().wakeWaiting();
#if SWC_DEV_MODE
            jobMgr.noteBarrierCause(JobManager::BarrierCause::Changed);
#endif
            jobMgr.wakeAll(clientId);
            continue;
        }

        // Nothing runs between these checks, so one snapshot of the sleepers serves all three.
        jobMgr.waitingJobs(waiting, clientId);
        if (resolveCompilerDefined(waiting))
        {
            SWC_DEV_LOOP_RESET(loopGuard);
            pausedLazyBodyWakes    = 0;
            pausedTypeInfoGenWakes = 0;
#if SWC_DEV_MODE
            jobMgr.noteBarrierCause(JobManager::BarrierCause::CompilerDefined);
#endif
            jobMgr.wakeAll(clientId);
            continue;
        }

        if (pausedLazyBodyWakes < maxPausedLazyBodyWakes && hasPausedLazyBodyWait(waiting))
        {
            pausedLazyBodyWakes++;
            SWC_DEV_LOOP_RESET(loopGuard);
#if SWC_DEV_MODE
            jobMgr.noteBarrierCause(JobManager::BarrierCause::LazyBody);
#endif
            jobMgr.wakeAll(clientId);
            continue;
        }

        // Type-info waits can reflect transient shard-lock contention rather
        // than a semantic cycle. Retry them a bounded number of times before
        // letting cycle detection judge the remaining dependencies.
        if (pausedTypeInfoGenWakes < maxPausedTypeInfoGenWakes && hasPausedTypeInfoGenWait(waiting))
        {
            pausedTypeInfoGenWakes++;
            SWC_DEV_LOOP_RESET(loopGuard);
#if SWC_DEV_MODE
            jobMgr.noteBarrierCause(JobManager::BarrierCause::TypeInfoGeneration);
#endif
            jobMgr.wakeAll(clientId);
            continue;
        }

        if (releaseOptionalWaits(waiting))
        {
            SWC_DEV_LOOP_RESET(loopGuard);
#if SWC_DEV_MODE
            jobMgr.noteBarrierCause(JobManager::BarrierCause::Changed);
#endif
            jobMgr.wakeAll(clientId);
            continue;
        }

        break;
    }

    SemaCycle sc;
    sc.check(ctx, clientId);

    compiler.jitExecMgr().completeWaitingOnIgnoredDependency();

    // Main-thread JIT waits only surface the outer "wait for JIT completion" state in JobManager.
    // If cycle resolution just invalidated one of the JIT item's hidden dependencies, give it one
    // final retry before draining the awakened sema jobs.
    if (compiler.jitExecMgr().wakeWaiting())
        compiler.jitExecMgr().executePendingMainThread();

    // Targeted JIT completion may already have moved a sleeper to Ready/Running.
    // Drain it even when the fallback wakeAll has no remaining sleepers to move.
    [[maybe_unused]] const bool wokeSleepers = jobMgr.wakeAll(clientId);
#if SWC_DEV_MODE
    if (wokeSleepers)
        jobMgr.noteBarrierCause(JobManager::BarrierCause::Final);
#endif
    jobMgr.waitAll(clientId);

    // A judged call site reads its callee's final borrow summary. A deferred callee body that
    // no consumer completed yet is analyzed first, and the wave drains again.
    callees.clear();
    ctx.compiler().appendEscapeSummaryCallees(callees);
    if (scheduleLazyBodies(ctx, callees))
    {
        waitDoneImpl(ctx, clientId, waiting, callees);
        return;
    }

    // Every sema job of this wave is done: the per-function borrow summaries are final,
    // so the call sites that snapshotted their argument borrows can be judged now.
    SemaEscape::reportDeferredChecks(ctx);
    SemaPurity::finalizeWriteSummaries(ctx);
    if (!Stats::hasError() && ctx.cmdLine().command != CommandKind::Test)
    {
        for (SourceFile* f : ctx.compiler().files())
        {
            if (!f->ast().hasSourceView())
                continue;

            const SourceView& srcView = f->ast().srcView();
            if (srcView.mustSkip())
                continue;

            f->unitTest().verifyUntouchedExpected(ctx, srcView);
        }
    }
}

void Sema::waitDone(TaskContext& ctx, JobClientId clientId)
{
    std::vector<Job*>                  waiting;
    std::vector<const SymbolFunction*> callees;
    waitDoneImpl(ctx, clientId, waiting, callees);
}

SWC_END_NAMESPACE();
