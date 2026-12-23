#include "pch.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Parser/Ast/AstNode.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaFrame.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr size_t K_FORMAT_LIST_LIMIT = 8;

    // Returns false when the limit is reached (caller should break).
    bool appendQuotedListItem(Utf8& out, bool& first, size_t& count, std::string_view name)
    {
        if (count == K_FORMAT_LIST_LIMIT)
        {
            out += ", ...";
            return false;
        }

        if (!first)
            out += ", ";

        first = false;
        out += '\'';
        out += name;
        out += '\'';
        ++count;

        return true;
    }

    void addAvailableValuesNote(Diagnostic& diag, const DiagnosticId noteId, const Utf8& values)
    {
        if (values.empty())
            return;

        diag.addNote(noteId);
        diag.last().addArgument(Diagnostic::ARG_VALUES, values);
    }

    // Tells whether 'id' is an error that will be shown: overload and spec-op probing can
    // intentionally silence diagnostics, and those speculative failures must not count.
    bool isVisibleError(const Sema& sema, const DiagnosticId id)
    {
        return Diagnostic::diagIdSeverity(id) == DiagnosticSeverity::Error && !sema.ctx().silentDiagnostic();
    }

    void ignoreCurrentFunctionOnError(Sema& sema, const DiagnosticId id)
    {
        if (!isVisibleError(sema, id))
            return;

        if (auto* currentFn = sema.currentFunction())
        {
            // Dependent jobs can fail as soon as the function is ignored, before this
            // diagnostic has finished building. Publish its existence before waking them.
            sema.compiler().recordErrorDiagnostic();
            currentFn->setIgnored(sema.ctx());
        }
    }

    bool hasSeenGenericContext(std::span<const Symbol*> seen, const Symbol* symbol)
    {
        for (const Symbol* it : seen)
        {
            if (it == symbol)
                return true;
        }

        return false;
    }

    void addGenericContextNote(Sema& sema, Diagnostic& diag, const Symbol& root, std::string_view family, const Utf8& bindings)
    {
        if (bindings.empty())
            return;

        diag.addNote(DiagnosticId::sema_note_generic_context);
        diag.last().addArgument(Diagnostic::ARG_GENERIC_SYM_FAM, family);
        diag.last().addArgument(Diagnostic::ARG_GENERIC_SYM, root.name(sema.ctx()));
        diag.last().addArgument(Diagnostic::ARG_GENERIC_VALUES, bindings);
        diag.last().addSpan(root.codeRange(sema.ctx()));
    }

    void addGenericContextNotesFromSymbolMap(Sema& sema, Diagnostic& diag, const SymbolMap* symMap, SmallVector<const Symbol*>& seen);

    void addGenericOriginContext(Sema& sema, Diagnostic& diag, const GenericInstanceOrigin* origin, SmallVector<const Symbol*>& seen)
    {
        if (!origin)
            return;

        if (origin->codeRange.srcView)
        {
            diag.addNote(DiagnosticId::sema_note_generic_requested_here);
            diag.last().addSpan(origin->codeRange);
        }

        addGenericContextNotesFromSymbolMap(sema, diag, origin->caller, seen);
    }

    void addFunctionGenericContext(Sema& sema, Diagnostic& diag, const SymbolFunction& function, SmallVector<const Symbol*>& seen)
    {
        // The single body of an erased function reads like a plain function's: it has no
        // specialization to name, and it is built by its own declaration.
        if (function.isErasedGenericInstance())
            return;

        SmallVector<SemaGeneric::GenericParamDesc> params;
        SmallVector<GenericInstanceKey>            args;
        if (!SemaGeneric::Internal::loadFunctionInstanceGenericArgs(sema, function, params, args))
            return;

        const SymbolFunction* root = function.genericRootSym();
        SWC_ASSERT(root != nullptr);
        if (hasSeenGenericContext(seen.span(), &function))
            return;

        seen.push_back(&function);
        const Utf8 bindings = SemaGeneric::Internal::formatGenericInstanceBindings(sema, params.span(), args.span());
        addGenericContextNote(sema, diag, *root, "function", bindings);
        addGenericOriginContext(sema, diag, function.genericInstanceOrigin(), seen);
    }

    void addStructGenericContext(Sema& sema, Diagnostic& diag, const SymbolStruct& st, SmallVector<const Symbol*>& seen)
    {
        SmallVector<SemaGeneric::GenericParamDesc> params;
        SmallVector<GenericInstanceKey>            args;
        if (!SemaGeneric::Internal::loadStructInstanceGenericArgs(sema, st, params, args))
            return;

        const SymbolStruct* root = st.genericRootSym();
        SWC_ASSERT(root != nullptr);
        if (hasSeenGenericContext(seen.span(), &st))
            return;

        seen.push_back(&st);
        const Utf8 bindings = SemaGeneric::Internal::formatGenericInstanceBindings(sema, params.span(), args.span());
        addGenericContextNote(sema, diag, *root, "struct", bindings);
        addGenericOriginContext(sema, diag, st.genericInstanceOrigin(), seen);
    }

    void addGenericContextNotesFromSymbolMap(Sema& sema, Diagnostic& diag, const SymbolMap* symMap, SmallVector<const Symbol*>& seen)
    {
        for (const SymbolMap* current = symMap; current; current = current->ownerSymMap())
        {
            if (current->isFunction())
                addFunctionGenericContext(sema, diag, current->cast<SymbolFunction>(), seen);
            else if (current->isStruct())
                addStructGenericContext(sema, diag, current->cast<SymbolStruct>(), seen);
            else if (current->isImpl())
            {
                const auto& impl = current->cast<SymbolImpl>();
                if (impl.isForStruct())
                {
                    if (const SymbolStruct* st = impl.symStruct())
                        addStructGenericContext(sema, diag, *st, seen);
                }
            }
        }
    }

    void addGenericContextNotes(Sema& sema, Diagnostic& diag, const DiagnosticId id)
    {
        if (!isVisibleError(sema, id))
            return;

        SmallVector<const Symbol*> seen;
        if (const SymbolFunction* currentFn = sema.currentFunction())
            addGenericContextNotesFromSymbolMap(sema, diag, currentFn, seen);
        else
            addGenericContextNotesFromSymbolMap(sema, diag, sema.curScopePtr() ? sema.curSymMap() : sema.topSymMap(), seen);
    }

    void addExpansionContextNotes(Sema& sema, Diagnostic& diag, const DiagnosticId id)
    {
        if (!isVisibleError(sema, id))
            return;

        constexpr uint32_t expansionLimit = 4;
        uint32_t           expansionCount = 0;

        std::unordered_set<const SemaInlinePayload*> seenPayloads;

        const auto addPayloadChain = [&](const SemaInlinePayload* payload) {
            while (payload && expansionCount < expansionLimit)
            {
                // A visited payload has already contributed its parent chain.
                if (!seenPayloads.insert(payload).second)
                    break;

                const SymbolFunction* function = payload->sourceFunction;
                if (function && payload->callRef.isValid())
                {
                    const bool isMacro = function->attributes().hasRtFlag(RtAttributeFlagsE::Macro);
                    const bool isMixin = function->attributes().hasRtFlag(RtAttributeFlagsE::Mixin);
                    if (isMacro || isMixin)
                    {
                        diag.addNote(DiagnosticId::sema_note_expansion_invoked_here);
                        diag.last().addArgument(Diagnostic::ARG_WHAT, isMacro ? "macro" : "mixin");
                        diag.last().addArgument(Diagnostic::ARG_SYM, function->name(sema.ctx()));
                        SemaError::addSpan(sema, diag.last(), payload->callRef);
                        ++expansionCount;
                    }
                }

                payload = payload->parentInlinePayload;
            }
        };

        addPayloadChain(SemaHelpers::effectiveInlinePayload(sema));
        addPayloadChain(sema.frame().currentInlinePayload());

        for (uint32_t i = 0; expansionCount < expansionLimit; i++)
        {
            const AstNodeRef nodeRef = i ? sema.visit().parentNodeRef(i - 1) : sema.curNodeRef();
            if (nodeRef.isInvalid())
                break;

            addPayloadChain(sema.inlinePayload(nodeRef));
        }
    }

    Diagnostic buildDiagnostic(DiagnosticId id, FileRef fileRef, const SourceCodeRange& codeRange)
    {
        Diagnostic diag = Diagnostic::get(id, fileRef);
        diag.last().addSpan(codeRange);
        return diag;
    }

    // A warning obeys the '#[Swag.Warning]' attributes in scope where it is raised. Only sema
    // knows them, so the decision is stamped here and read back by Diagnostic::report.
    void applySourceWarningLevels(const Sema& sema, Diagnostic& diag, DiagnosticId id)
    {
        if (Diagnostic::diagIdSeverity(id) != DiagnosticSeverity::Warning)
            return;

        const WarningPolicy& policy = sema.frame().currentAttributes().warnings;
        diag.setSourceWarningLevels(policy.blanketLevel(), policy.levelOf(id));
    }
}

SourceCodeRange SemaError::getNodeCodeRange(Sema& sema, AstNodeRef atNodeRef, ReportLocation location)
{
    const TaskContext& ctx  = sema.ctx();
    const AstNode&     node = sema.node(atNodeRef);

    switch (location)
    {
        case ReportLocation::Token:
            return node.codeRange(ctx);

        case ReportLocation::Children:
            return node.codeRangeWithChildren(ctx, sema.ast());
    }

    SWC_UNREACHABLE();
}

namespace
{
    SemaError::SymbolDiagnosticOrigin symbolDiagnosticOrigin(const Sema& sema, const Symbol& symbol)
    {
        if (!symbol.decl() || symbol.srcViewRef().isInvalid())
            return SemaError::SymbolDiagnosticOrigin::Unknown;

        const SourceFile* sourceFile = sema.ownerSourceFile(symbol.srcViewRef());
        if (!sourceFile)
            return SemaError::SymbolDiagnosticOrigin::Unknown;

        if (sourceFile->hasFlag(FileFlagsE::ImportedApi) || sourceFile->hasFlag(FileFlagsE::Runtime))
            return SemaError::SymbolDiagnosticOrigin::ExternalDependency;
        if (sourceFile->hasFlag(FileFlagsE::Module) || sourceFile->hasFlag(FileFlagsE::ModuleSrc) || sourceFile->hasFlag(FileFlagsE::CustomSrc))
            return SemaError::SymbolDiagnosticOrigin::CurrentModule;

        return SemaError::SymbolDiagnosticOrigin::Unknown;
    }
}

bool SemaError::isCurrentModuleSymbol(const Sema& sema, const Symbol& symbol)
{
    return symbolDiagnosticOrigin(sema, symbol) == SymbolDiagnosticOrigin::CurrentModule;
}

DiagnosticElement* SemaError::addCurrentModuleHelp(Sema& sema, Diagnostic& diag, const Symbol& symbol, DiagnosticId id)
{
    if (!isCurrentModuleSymbol(sema, symbol))
        return nullptr;

    DiagnosticElement& element = diag.addElement(id);
    element.addSpan(symbol.codeRange(sema.ctx()));

    return &element;
}

void SemaError::setReportArguments(Sema& sema, Diagnostic& diag, const SourceCodeRef& codeRange)
{
    SourceCodeRange tokenCodeRange;
    if (!sema.compiler().tryTokenCodeRange(sema.ctx(), tokenCodeRange, codeRange))
        return;

    const TaskContext& ctx     = sema.ctx();
    const SourceView&  srcView = sema.srcView(codeRange.srcViewRef);
    const Token&       token   = srcView.token(codeRange.tokRef);
    const Utf8&        tokStr  = Diagnostic::tokenErrorString(ctx, codeRange);

    diag.addArgument(Diagnostic::ARG_TOK, tokStr);
    diag.addArgument(Diagnostic::ARG_TOK_FAM, Token::toFamily(token.id));
    diag.addArgument(Diagnostic::ARG_A_TOK_FAM, Utf8Helper::addArticleAAn(Token::toFamily(token.id)));
}

void SemaError::setReportArguments(Sema& sema, Diagnostic& diag, const Symbol* sym)
{
    if (!sym)
        return;

    diag.addArgument(Diagnostic::ARG_SYM, sym->name(sema.ctx()));
    diag.addArgument(Diagnostic::ARG_SYM_FAM, sym->toFamily());
    diag.addArgument(Diagnostic::ARG_A_SYM_FAM, Utf8Helper::addArticleAAn(sym->toFamily()));
}

void SemaError::setReportArguments(Sema& sema, Diagnostic& diag, const TypeInfo* type)
{
    if (!type)
        return;

    diag.addArgument(Diagnostic::ARG_TYPE, type->toName(sema.ctx()));
    diag.addArgument(Diagnostic::ARG_SYM_FAM, type->toFamily(sema.ctx()));
    diag.addArgument(Diagnostic::ARG_A_SYM_FAM, Utf8Helper::addArticleAAn(type->toFamily(sema.ctx())));
}

void SemaError::setReportArguments(Sema& sema, Diagnostic& diag, AstNodeRef nodeRef)
{
    const SemaNodeView view = sema.viewNodeTypeSymbol(nodeRef);
    setReportArguments(sema, diag, view.node()->codeRef());
    setReportArguments(sema, diag, view.sym());
    setReportArguments(sema, diag, view.type());
}

void SemaError::addSpan(Sema& sema, DiagnosticElement& element, AstNodeRef atNodeRef, const Utf8& message, DiagnosticSeverity severity)
{
    const SourceCodeRange codeRange = sema.node(atNodeRef).codeRangeWithChildren(sema.ctx(), sema.ast());
    element.addSpan(codeRange, message, severity);
}

void SemaError::addSpan(Sema& sema, DiagnosticElement& element, AstNodeRef atNodeRef, DiagnosticId messageId, DiagnosticSeverity severity)
{
    const SourceCodeRange codeRange = sema.node(atNodeRef).codeRangeWithChildren(sema.ctx(), sema.ast());
    element.addSpan(codeRange, messageId, severity);
}

Diagnostic SemaError::build(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef)
{
    SourceCodeRange codeRange;
    Diagnostic      diag;
    if (sema.compiler().tryTokenCodeRange(sema.ctx(), codeRange, atCodeRef))
        diag = buildDiagnostic(id, codeRange.srcView->fileRef(), codeRange);
    else
        diag = Diagnostic::get(id, FileRef::invalid());

    setReportArguments(sema, diag, atCodeRef);
    applySourceWarningLevels(sema, diag, id);

    return diag;
}

Diagnostic SemaError::report(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef)
{
    ignoreCurrentFunctionOnError(sema, id);

    Diagnostic diag = build(sema, id, atCodeRef);
    addGenericContextNotes(sema, diag, id);
    addExpansionContextNotes(sema, diag, id);

    return diag;
}

Result SemaError::raise(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef)
{
    const auto diag = report(sema, id, atCodeRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Diagnostic SemaError::build(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location)
{
    const FileRef fileRef = sema.srcView(sema.node(atNodeRef).srcViewRef()).fileRef();
    Diagnostic    diag    = buildDiagnostic(id, fileRef, getNodeCodeRange(sema, atNodeRef, location));
    setReportArguments(sema, diag, atNodeRef);
    applySourceWarningLevels(sema, diag, id);

    return diag;
}

Diagnostic SemaError::report(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location)
{
    ignoreCurrentFunctionOnError(sema, id);

    Diagnostic diag = build(sema, id, atNodeRef, location);
    addGenericContextNotes(sema, diag, id);
    addExpansionContextNotes(sema, diag, id);

    return diag;
}

Result SemaError::raise(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location)
{
    const auto diag = report(sema, id, atNodeRef, location);
    diag.report(sema.ctx());
    return Result::Error;
}

Diagnostic SemaError::build(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location)
{
    return build(sema, id, atNode.nodeRef(sema.ast()), location);
}

Diagnostic SemaError::report(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location)
{
    return report(sema, id, atNode.nodeRef(sema.ast()), location);
}

Result SemaError::raise(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location)
{
    const auto diag = report(sema, id, atNode, location);
    diag.report(sema.ctx());
    return Result::Error;
}

Diagnostic SemaError::report(Sema& sema, DiagnosticId id, const Symbol& atSymbol)
{
    auto diag = report(sema, id, atSymbol.codeRef());
    setReportArguments(sema, diag, &atSymbol);
    return diag;
}

Result SemaError::raise(Sema& sema, DiagnosticId id, const Symbol& atSymbol)
{
    const auto diag = report(sema, id, atSymbol);
    diag.report(sema.ctx());
    return Result::Error;
}

// Points at the declaration of a symbol the diagnostic involves. A symbol without a place in the
// sources gets no note, since there would be nothing to point at.
void SemaError::addSymbolNote(TaskContext& ctx, Diagnostic& diag, DiagnosticId id, const Symbol& symbol)
{
    const SourceCodeRange codeRange = symbol.codeRange(ctx);
    if (!codeRange.srcView)
        return;

    diag.addNote(id);
    diag.last().addArgument(Diagnostic::ARG_SYM, symbol.name(ctx));
    diag.last().addSpan(codeRange);
}

Result SemaError::raiseRuntimeUsesCompilerOnlySymbol(Sema& sema, AstNodeRef atNodeRef, const Symbol& symbol)
{
    auto diag = report(sema, DiagnosticId::sema_err_runtime_uses_compiler_only_symbol, atNodeRef);
    setReportArguments(sema, diag, &symbol);

    if (const SymbolFunction* currentFn = sema.currentFunction())
        diag.addArgument(Diagnostic::ARG_WHAT, currentFn->getFullScopedName(sema.ctx()));

    diag.addNote(DiagnosticId::sema_note_compiler_only_symbol);
    diag.last().addArgument(Diagnostic::ARG_SYM_FAM, symbol.toFamily());
    diag.last().addSpan(symbol.codeRange(sema.ctx()));

    diag.report(sema.ctx());
    return Result::Error;
}

// A case value a switch already has, with a note on the case that holds it first.
Result SemaError::raiseDuplicateCaseValue(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, const Utf8& value, AstNodeRef previousRef)
{
    auto diag = report(sema, id, atNodeRef);
    diag.addArgument(Diagnostic::ARG_VALUE, value);
    diag.addNote(DiagnosticId::sema_note_previous_case_value);
    diag.last().addSpan(sema.node(previousRef).codeRangeWithChildren(sema.ctx(), sema.ast()));

    diag.report(sema.ctx());
    return Result::Error;
}

// A '#wrap' or '#promote' modifier on a target that is not an integer.
Result SemaError::raiseModifierOnlyInteger(Sema& sema, const AstNode& node, TypeRef typeRef)
{
    const SourceView& srcView = sema.compiler().srcView(node.srcViewRef());
    const TokenRef    mdfRef  = srcView.findRightFrom(node.tokRef(), {TokenId::ModifierWrap, TokenId::ModifierPromote});

    auto diag = report(sema, DiagnosticId::sema_err_modifier_only_integer, SourceCodeRef{node.srcViewRef(), mdfRef});
    diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Utf8 SemaError::formatEnumValueList(const TaskContext& ctx, const SymbolEnum& symEnum)
{
    std::vector<const Symbol*> symbols;
    symEnum.getAllSymbols(symbols);

    Utf8   result;
    bool   first = true;
    size_t count = 0;

    for (const Symbol* symbol : symbols)
    {
        const auto* enumValue = symbol ? symbol->safeCast<SymbolEnumValue>() : nullptr;
        if (!enumValue)
            continue;
        if (!appendQuotedListItem(result, first, count, enumValue->name(ctx)))
            break;
    }

    return result;
}

void SemaError::addAvailableEnumValuesNote(Diagnostic& diag, const TaskContext& ctx, const SymbolEnum& symEnum)
{
    const Utf8 availableValues = formatEnumValueList(ctx, symEnum);
    addAvailableValuesNote(diag, DiagnosticId::sema_note_available_enum_values, availableValues);
}

void SemaError::addAutoScopeMemberNotes(Diagnostic& diag, Sema& sema, const TaskContext& ctx, const DiagnosticId diagId, const TypeRef typeRef)
{
    if (diagId == DiagnosticId::sema_err_auto_scope_missing_struct_member)
    {
        const Utf8 availableFields = formatStructMemberList(sema, typeRef);
        addAvailableValuesNote(diag, DiagnosticId::sema_note_available_struct_fields, availableFields);
    }
    else if (diagId == DiagnosticId::sema_err_auto_scope_missing_enum_value)
    {
        const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
        addAvailableEnumValuesNote(diag, ctx, typeInfo.payloadSymEnum());
    }
}

Utf8 SemaError::formatStructFieldList(const TaskContext& ctx, const SymbolStruct& symStruct)
{
    Utf8   result;
    bool   first = true;
    size_t count = 0;

    for (const SymbolVariable* field : symStruct.fields())
    {
        if (!field)
            continue;
        if (!appendQuotedListItem(result, first, count, field->name(ctx)))
            break;
    }

    return result;
}

namespace
{
    std::string_view memberOwnerKind(const SymbolMap& owner)
    {
        if (owner.isStruct())
            return "struct";
        if (owner.isEnum())
            return "enum";
        if (owner.isInterface())
            return "interface";
        if (owner.isNamespace())
            return "namespace";

        return {};
    }

    void appendMemberNames(std::vector<Utf8>& out, const Sema& sema, const SymbolMap& scope)
    {
        std::vector<const Symbol*> symbols;
        scope.getAllSymbols(symbols);

        for (const Symbol* symbol : symbols)
        {
            const std::string_view name = symbol->name(sema.ctx());
            if (!name.empty() && !name.starts_with("__"))
                out.emplace_back(name);
        }
    }
}

// A member lookup that finds nothing names the scope it searched, and the closest name that scope
// offers: "struct 'Point' has no member 'z'" says what "unknown symbol 'z'" leaves out.
void SemaError::addUnknownMemberArguments(Sema& sema, Diagnostic& diag, IdentifierRef idRef, const SymbolMap& owner)
{
    const std::string_view ownerKind = memberOwnerKind(owner);
    if (ownerKind.empty())
        return;

    diag.addArgument(Diagnostic::ARG_WHAT, ownerKind);
    diag.addArgument(Diagnostic::ARG_TYPE, owner.name(sema.ctx()));

    std::vector<Utf8> names;
    appendMemberNames(names, sema, owner);

    SymbolImplList impls;
    if (owner.isStruct())
        impls = owner.cast<SymbolStruct>().impls();
    else if (owner.isEnum())
        impls = owner.cast<SymbolEnum>().impls();

    for (const SymbolImpl* impl : impls)
        appendMemberNames(names, sema, *impl);

    const std::string_view name = sema.idMgr().get(idRef).name;
    if (const std::optional<Utf8> suggestion = Utf8Helper::bestMatch(name, names))
    {
        diag.addArgument(Diagnostic::ARG_VALUE, *suggestion);
        if (const std::optional<Utf8> unique = Utf8Helper::uniqueBestMatch(name, names))
            diag.addReplaceEdit(name, *unique);
    }
}

// An imported struct publishes only its public methods: the others never reach the module API the
// importer reads, so a name missing there may exist and simply not be public. Runtime types are
// read from source, so their non-public members are known and keep the plain report.
DiagnosticId SemaError::unknownMemberDiagnosticId(const Sema& sema, const SymbolMap* owner)
{
    if (!owner || !owner->isStruct() || owner->srcViewRef().isInvalid())
        return DiagnosticId::sema_err_unknown_symbol;

    const SourceFile* sourceFile = sema.ownerSourceFile(owner->srcViewRef());
    if (sourceFile && sourceFile->hasFlag(FileFlagsE::ImportedApi))
        return DiagnosticId::sema_err_unknown_public_member;

    return DiagnosticId::sema_err_unknown_symbol;
}

bool SemaError::reportForeignPrivate(Sema& sema, TaskContext& ctx, const SourceCodeRef& codeRef, IdentifierRef idRef, const SymbolMap* memberScope)
{
    const Symbol* hidden = Match::findForeignPrivate(sema, codeRef, idRef, memberScope);
    if (!hidden || !hidden->srcViewRef().isValid())
        return false;

    const SourceFile* declFile = sema.compiler().owningSourceFile(sema.compiler().srcView(hidden->srcViewRef()));
    if (!declFile)
        return false;

    auto diag = report(sema, DiagnosticId::sema_err_symbol_private, codeRef);
    diag.addArgument(Diagnostic::ARG_SYM, idRef);
    diag.addArgument(Diagnostic::ARG_VALUE, Utf8{declFile->path().filename().string()});

    const SourceCodeRef declRef = hidden->codeRef();
    if (declRef.isValid())
    {
        diag.addNote(DiagnosticId::sema_note_private_symbol_declared_here);
        diag.last().addArgument(Diagnostic::ARG_SYM, idRef);
        const SourceView& srcView = sema.compiler().srcView(declRef.srcViewRef);
        diag.last().addSpan(srcView.tokenCodeRange(sema.ctx(), declRef.tokRef));
    }

    diag.report(ctx);
    return true;
}

Utf8 SemaError::formatStructMemberList(Sema& sema, TypeRef typeRef)
{
    if (!typeRef.isValid())
        return {};

    const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
    if (typeInfo.isStruct())
        return formatStructFieldList(sema.ctx(), typeInfo.payloadSymStruct());
    if (!typeInfo.isAggregateStruct())
        return {};

    Utf8   result;
    bool   first = true;
    size_t count = 0;

    for (const IdentifierRef idRef : typeInfo.payloadAggregate().names)
    {
        if (!idRef.isValid())
            continue;
        if (!appendQuotedListItem(result, first, count, sema.idMgr().get(idRef).name))
            break;
    }

    return result;
}

SWC_END_NAMESPACE();
