#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/SymbolMap.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Main/TaskContext.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    const AttributeList EMPTY_ATTRIBUTES;

#if SWC_DEV_MODE
    Utf8 formatLazyFunctionMarkedSemaComplete(const TaskContext& ctx, const SymbolFunction& function)
    {
        Utf8 detail = "lazy-function-marked-sema-complete:\n";
        detail += std::format("  function={} full={} declNodeRef={} lazyRunning={} genericRoot={} genericInstance={} semaCompleted={}\n",
                              static_cast<const void*>(&function),
                              function.getFullScopedName(ctx).c_str(),
                              function.declNodeRef().isValid() ? function.declNodeRef().get() : 0,
                              function.hasExtraFlag(SymbolFunctionFlagsE::LazyBodyRunning),
                              function.isGenericRoot(),
                              function.isGenericInstance(),
                              function.isSemaCompleted());

        const SymbolStruct* owner = function.ownerStruct();
        if (owner)
        {
            detail += std::format("  owner={} full={} typeRef={} genericRoot={} genericInstance={} root={}\n",
                                  static_cast<const void*>(owner),
                                  owner->getFullScopedName(ctx).c_str(),
                                  owner->typeRef().isValid() ? owner->typeRef().get() : 0,
                                  owner->isGenericRoot(),
                                  owner->isGenericInstance(),
                                  static_cast<const void*>(owner->genericRootSym()));
        }

        return detail;
    }
#endif
}

namespace SymbolInternal
{
    namespace
    {
        bool sameGenericEvalBindings(std::span<const GenericEvalBindingKey> lhs, std::span<const SemaClone::ParamBinding> rhs)
        {
            if (lhs.size() != rhs.size())
                return false;

            for (size_t i = 0; i < lhs.size(); ++i)
            {
                if (lhs[i].idRef != rhs[i].idRef ||
                    lhs[i].exprRef != rhs[i].exprRef ||
                    lhs[i].typeRef != rhs[i].typeRef ||
                    lhs[i].cstRef != rhs[i].cstRef)
                    return false;
            }

            return true;
        }
    }

    namespace
    {
        void copyGenericEvalBindings(std::vector<GenericEvalBindingKey>& out, std::span<const SemaClone::ParamBinding> bindings)
        {
            out.clear();
            out.reserve(bindings.size());

            for (const auto& binding : bindings)
                out.push_back({.idRef = binding.idRef, .exprRef = binding.exprRef, .typeRef = binding.typeRef, .cstRef = binding.cstRef});
        }
    }

    template<typename T>
    T* findGenericEvalEntry(std::span<T> entries, const NodePayload* payloadContext, const Ast& ownerAst, const AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings)
    {
        for (T& entry : entries)
        {
            if (entry.payloadContext != payloadContext)
                continue;
            if (entry.ownerAst != &ownerAst)
                continue;
            if (entry.sourceRef != sourceRef)
                continue;
            if (!sameGenericEvalBindings(entry.bindings, bindings))
                continue;

            return &entry;
        }

        return nullptr;
    }

    AstNodeRef findGenericEvalNode(std::span<const GenericEvalEntry> entries, const NodePayload* payloadContext, const Ast& ownerAst, const AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings)
    {
        const GenericEvalEntry* entry = findGenericEvalEntry(entries, payloadContext, ownerAst, sourceRef, bindings);
        return entry ? entry->evalRef : AstNodeRef::invalid();
    }

    void cacheGenericEvalNode(std::vector<GenericEvalEntry>& entries, const NodePayload* payloadContext, const Ast& ownerAst, const AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings, const AstNodeRef evalRef)
    {
        if (GenericEvalEntry* entry = findGenericEvalEntry(std::span{entries}, payloadContext, ownerAst, sourceRef, bindings))
        {
            entry->evalRef = evalRef;
            return;
        }

        auto& newEntry = entries.emplace_back();

        newEntry.payloadContext = payloadContext;
        newEntry.ownerAst       = &ownerAst;
        newEntry.sourceRef      = sourceRef;
        newEntry.evalRef        = evalRef;
        copyGenericEvalBindings(newEntry.bindings, bindings);
    }
}

SourceCodeRange Symbol::codeRange(TaskContext& ctx) const noexcept
{
    const SourceView& srcView = ctx.compiler().srcView(srcViewRef());
    const Token&      tok     = srcView.token(tokRef_);
    return tok.codeRange(ctx, srcView);
}

Utf8 Symbol::toFamily() const
{
    switch (kind_)
    {
        case SymbolKind::Module: return "module";
        case SymbolKind::Namespace: return "namespace";
        case SymbolKind::Variable: return "variable";
        case SymbolKind::Constant: return "constant";
        case SymbolKind::Enum: return "enum";
        case SymbolKind::EnumValue: return "enum value";
        case SymbolKind::Struct: return "struct";
        case SymbolKind::Interface: return "interface";
        case SymbolKind::Alias: return "alias";
        case SymbolKind::Function: return "function";
        case SymbolKind::Impl: return "implementation";
        default: return "symbol";
    }
}

bool Symbol::isAttribute() const noexcept
{
    if (!isFunction())
        return false;

    return cast<SymbolFunction>().isAttribute();
}

bool Symbol::isLetVariable() const noexcept
{
    if (!isVariable())
        return false;

    return cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::Let);
}

bool Symbol::isFunctionLocalVariable() const noexcept
{
    if (!isVariable())
        return false;

    return cast<SymbolVariable>().isFunctionLocalVariable();
}

bool Symbol::isWaitSatisfied(TaskStateKind kind) const noexcept
{
    EnumFlags<SymbolFlagsE> readyFlags;
    switch (kind)
    {
        case TaskStateKind::SemaWaitSymDeclared:
            readyFlags = SymbolFlagsE::Declared;
            break;
        case TaskStateKind::SemaWaitSymTyped:
            readyFlags = SymbolFlagsE::Typed;
            break;
        case TaskStateKind::SemaWaitSymConstraintsResolved:
            readyFlags = SymbolFlagsE::ConstraintsResolved;
            break;
        case TaskStateKind::SemaWaitSymSemaCompleted:
            readyFlags = SymbolFlagsE::SemaCompleted;
            break;
        case TaskStateKind::SemaWaitSymCodeGenPreSolved:
            readyFlags = SymbolFlagsE::CodeGenPreSolved | SymbolFlagsE::CodeGenCompleted;
            break;
        case TaskStateKind::SemaWaitSymCodeGenCompleted:
            readyFlags = SymbolFlagsE::CodeGenCompleted;
            break;
        default:
            if (const auto* function = safeCast<SymbolFunction>())
                return function->isJitWaitSatisfied(kind);

            return false;
    }

    // A symbol excluded by a compiler condition never becomes ready: its waiter must
    // resume and resolve its name again without it.
    readyFlags.add(SymbolFlagsE::ExcludedByCondition);

    // Called after the scheduler publishes its waiter. This no-op RMW shares the
    // publication flag's modification order: either it acquires the ready payload,
    // or the producer's acq_rel flag update acquires our waiter registration before
    // testing the scheduler's filter. Two ordinary acquire loads can both miss.
    const auto flags = flags_.flags.fetch_or(0, std::memory_order_acq_rel);
    return (flags & readyFlags.get()) != 0;
}

void Symbol::setTyped(TaskContext& ctx)
{
    if (flags_.has(SymbolFlagsE::Typed))
        return;

    flags_.add(SymbolFlagsE::Typed);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymTyped});
}

void Symbol::setConstraintsResolved(TaskContext& ctx)
{
    if (areConstraintsResolved())
        return;

    flags_.add(SymbolFlagsE::ConstraintsResolved);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymConstraintsResolved});
}

void Symbol::setSemaCompleted(TaskContext& ctx)
{
    if (flags_.has(SymbolFlagsE::SemaCompleted))
        return;

#if SWC_DEV_MODE
    if (const auto* function = safeCast<SymbolFunction>())
    {
        if (function->hasExtraFlag(SymbolFunctionFlagsE::LazyBody))
        {
            const Utf8 detail = formatLazyFunctionMarkedSemaComplete(ctx, *function);
            swcAssertDetail("!isFunction() || !cast<SymbolFunction>().hasExtraFlag(SymbolFunctionFlagsE::LazyBody)", __FILE__, __LINE__, detail.view());
        }
    }
#endif

    // A function whose analysis found nothing to call is a leaf candidate its optimized callers
    // wait for (see CodeGenJob::waitLeafCalleesLowered). The set is read here, before code
    // generation adds the helpers it calls, so the candidates are the same on every build.
    const auto* function = safeCast<SymbolFunction>();
    if (function && !function->hasCallDependencies())
        flags_.add(SymbolFlagsE::SemaLeaf);

    flags_.add(SymbolFlagsE::SemaCompleted);
    ctx.compiler().noteSymbolSemaCompleted();
    ctx.compiler().onSymbolSemaCompleted(ctx, *this);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymSemaCompleted});
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitTypeCompleted});
}

void Symbol::setCodeGenCompleted(TaskContext& ctx)
{
    if (flags_.has(SymbolFlagsE::CodeGenCompleted))
        return;

    flags_.add(SymbolFlagsE::CodeGenCompleted);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymCodeGenCompleted});
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymCodeGenPreSolved});
}

void Symbol::setCodeGenPreSolved(TaskContext& ctx)
{
    if (flags_.has(SymbolFlagsE::CodeGenPreSolved))
        return;

    flags_.add(SymbolFlagsE::CodeGenPreSolved);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymCodeGenPreSolved});
}

void Symbol::setDeclared(TaskContext& ctx)
{
    if (flags_.has(SymbolFlagsE::Declared))
        return;

    flags_.add(SymbolFlagsE::Declared);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymDeclared});
}

void Symbol::setIgnored(TaskContext& ctx) noexcept
{
    if (flags_.has(SymbolFlagsE::Ignored))
        return;

    flags_.add(SymbolFlagsE::Ignored);
    if (auto* const function = safeCast<SymbolFunction>())
        function->noteOwnCallGraphChanged();

    SymbolFunction::noteCallGraphChanged();
    ctx.compiler().notifyAlive();
}

void Symbol::setExcludedByCondition(TaskContext& ctx) noexcept
{
    // Unlike a declaration that failed sema, an excluded declaration must not
    // shadow another candidate or suppress a missing-symbol diagnostic.
    flags_.add(SymbolFlagsE::Ignored | SymbolFlagsE::ExcludedByCondition);
    ctx.compiler().notifyAlive();
}

const AttributeList& Symbol::attributes() const
{
    const AttributeList* published = attributes_.load(std::memory_order_acquire);
    if (published)
        return *published;

    return EMPTY_ATTRIBUTES;
}

void Symbol::setAttributes(TaskContext& ctx, const AttributeList& attrs)
{
    if (attrs.empty())
    {
        const AttributeList* current = isFunction() ? attributes_.load(std::memory_order_acquire) : nullptr;
        attributes_.store(nullptr, std::memory_order_release);

        if (current && current->hasMacroOrMixin())
        {
            safeCast<SymbolFunction>()->noteOwnCallGraphChanged();
            SymbolFunction::noteCallGraphChanged();
        }

        return;
    }

    const AttributeList* current = attributes_.load(std::memory_order_acquire);
    if (current && (current == &attrs || *current == attrs))
        return;

    const bool changesJitOrder = isFunction() && (current && current->hasMacroOrMixin()) != attrs.hasMacroOrMixin();

    // Signature preparation and later contextual walks may publish different attributes.
    // Arena ownership keeps every earlier snapshot alive for concurrent readers, and the
    // snapshots are immutable, so symbols with equal attributes share one.
    attributes_.store(ctx.compiler().internAttributes(attrs), std::memory_order_release);

    if (changesJitOrder)
    {
        // Macro and mixin functions are omitted from JIT dependency walks.
        safeCast<SymbolFunction>()->noteOwnCallGraphChanged();
        SymbolFunction::noteCallGraphChanged();
    }
}

void Symbol::registerCompilerIf(Sema& sema)
{
    if (SemaCompilerIf* compilerIf = sema.frame().currentCompilerIf())
        compilerIf->addSymbolToChain(this);
}

void Symbol::registerAttributes(Sema& sema)
{
    setAttributes(sema.ctx(), sema.frame().currentAttributes());
}

bool Symbol::isType() const
{
    if (isEnum() || isStruct() || isInterface())
        return true;

    if (isAlias())
    {
        const auto& symAlias = cast<SymbolAlias>();
        if (symAlias.aliasedSymbol())
            return symAlias.aliasedSymbol()->isType();

        return symAlias.typeRef().isValid();
    }

    return false;
}

bool Symbol::inSwagNamespace(const TaskContext& ctx) const noexcept
{
    const SymbolMap* map = ownerSymMap();
    if (!map)
        return false;

    return map->isNamespace() && map->idRef() == ctx.idMgr().predefined(IdentifierManager::PredefinedName::Swag);
}

bool Symbol::deepCompare(const Symbol* other) const noexcept
{
    if (this == other)
        return true;

    if (kind_ != other->kind_)
        return false;

    if (isFunction())
        return cast<SymbolFunction>().deepCompare(other->cast<SymbolFunction>());

    return true;
}

std::string_view Symbol::name(const TaskContext& ctx) const
{
    if (idRef_.isInvalid())
        return "";

    const Identifier& id = ctx.idMgr().get(idRef_);
    return id.name;
}

namespace
{
    // Each '*' consumes the smallest run that lets the rest of the name match.
    bool matchesNamePattern(std::string_view pattern, std::string_view name)
    {
        size_t patternIndex = 0;
        size_t nameIndex    = 0;
        size_t star         = std::string_view::npos;
        size_t starEnd      = 0;
        while (nameIndex < name.size())
        {
            if (patternIndex < pattern.size() && pattern[patternIndex] == '*')
            {
                star    = patternIndex++;
                starEnd = nameIndex;
            }
            else if (patternIndex < pattern.size() && pattern[patternIndex] == name[nameIndex])
            {
                ++patternIndex;
                ++nameIndex;
            }
            else if (star != std::string_view::npos)
            {
                patternIndex = star + 1;
                nameIndex    = ++starEnd;
            }
            else
                return false;
        }
        return std::ranges::all_of(pattern.substr(patternIndex), [](char c) { return c == '*'; });
    }
}

bool Symbol::matchesScopedNamePattern(const std::string_view pattern, const std::string_view name)
{
    if (matchesNamePattern(pattern, name))
        return true;
    for (size_t dot = name.find('.'); dot != std::string_view::npos; dot = name.find('.', dot + 1))
        if (matchesNamePattern(pattern, name.substr(dot + 1)))
            return true;
    return false;
}

Utf8 Symbol::getFullScopedName(const TaskContext& ctx) const
{
    Utf8 result;
    appendFullScopedName(ctx, result);
    return result;
}

uint32_t Symbol::scopedNameHash(const TaskContext& ctx) const
{
    const uint32_t cached = scopedNameHash_.load(std::memory_order_relaxed);
    if (cached != 0)
        return cached;

    const Utf8 fullName = getFullScopedName(ctx);
    uint32_t   h        = Math::hash(fullName.view());
    if (h == 0)
        h = 1;

    scopedNameHash_.store(h, std::memory_order_relaxed);
    return h;
}

void Symbol::appendFullScopedName(const TaskContext& ctx, Utf8& out) const
{
    // Collect inner scopes first, then emit the name in reverse order.
    SmallVector8<const Symbol*> scopeChain;
    scopeChain.push_back(this);
    size_t length = name(ctx).size() + 1;

    const SymbolMap* map = ownerSymMap_;
    while (map)
    {
        scopeChain.push_back(map);
        length += map->name(ctx).size() + 1;
        map = map->ownerSymMap();
    }

    // A scoped name rarely fits the inline buffer, and growing it part by part reallocates it
    // as often; one reservation covers every part and separator.
    out.reserve(out.size() + length);

    for (const auto& it : std::ranges::reverse_view(scopeChain))
    {
        if (!out.empty())
            out.append(".");

        out.append(it->name(ctx));
    }
}

const TypeInfo& Symbol::typeInfo(const TaskContext& ctx) const
{
    SWC_ASSERT(typeRef_.isValid());
    return ctx.typeMgr().get(typeRef_);
}

SWC_END_NAMESPACE();
