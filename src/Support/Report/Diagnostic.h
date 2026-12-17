#pragma once
#include "Compiler/SourceFile.h"
#include "Support/Core/Utf8.h"
#include "Support/Report/DiagnosticElement.h"
#include "Support/Report/WarningPolicy.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;
enum class DiagnosticId;
enum class TokenId : uint16_t;

// A replacement of one physical byte range of one on-disk source file. It is only offered for text
// the compiler read as the file's own bytes, never for generated, expanded or imported source.
struct DiagnosticEdit
{
    const SourceView* srcView = nullptr;
    uint32_t          offset  = 0;
    uint32_t          len     = 0;
    Utf8              text;
};

class Diagnostic
{
public:
    using Argument  = DiagnosticArgument;
    using Arguments = DiagnosticArguments;

    constexpr static std::string_view ARG_PATH                 = "{path}";
    constexpr static std::string_view ARG_ARG                  = "{arg}";
    constexpr static std::string_view ARG_COMMAND              = "{command}";
    constexpr static std::string_view ARG_VALUE                = "{value}";
    constexpr static std::string_view ARG_VALUES               = "{values}";
    constexpr static std::string_view ARG_LONG                 = "{long}";
    constexpr static std::string_view ARG_SHORT                = "{short}";
    constexpr static std::string_view ARG_BEFORE               = "{before}";
    constexpr static std::string_view ARG_BECAUSE              = "{because}";
    constexpr static std::string_view ARG_TOK                  = "{tok}";
    constexpr static std::string_view ARG_PARAM                = "{param}";
    constexpr static std::string_view ARG_TOK_FAM              = "{tok-fam}";
    constexpr static std::string_view ARG_A_TOK_FAM            = "{a-tok-fam}";
    constexpr static std::string_view ARG_EXPECT_TOK           = "{expect-tok}";
    constexpr static std::string_view ARG_EXPECT_TOK_FAM       = "{expect-tok-fam}";
    constexpr static std::string_view ARG_EXPECT_A_TOK_FAM     = "{expect-a-tok-fam}";
    constexpr static std::string_view ARG_PREV_TOK             = "{prev-tok}";
    constexpr static std::string_view ARG_PREV_TOK_FAM         = "{prev-tok-fam}";
    constexpr static std::string_view ARG_PREV_A_TOK_FAM       = "{prev-a-tok-fam}";
    constexpr static std::string_view ARG_NEXT_TOK             = "{next-tok}";
    constexpr static std::string_view ARG_NEXT_TOK_FAM         = "{next-tok-fam}";
    constexpr static std::string_view ARG_NEXT_A_TOK_FAM       = "{next-a-tok-fam}";
    constexpr static std::string_view ARG_TYPE                 = "{type}";
    constexpr static std::string_view ARG_TYPE_FAM             = "{type-fam}";
    constexpr static std::string_view ARG_A_TYPE_FAM           = "{a-type-fam}";
    constexpr static std::string_view ARG_REQUESTED_TYPE       = "{requested-type}";
    constexpr static std::string_view ARG_REQUESTED_TYPE_FAM   = "{requested-type-fam}";
    constexpr static std::string_view ARG_A_REQUESTED_TYPE_FAM = "{a-requested-type-fam}";
    constexpr static std::string_view ARG_OPT_TYPE             = "{opt-type}";
    constexpr static std::string_view ARG_FIELD_TYPE           = "{field-type}";
    constexpr static std::string_view ARG_LEFT                 = "{left}";
    constexpr static std::string_view ARG_RIGHT                = "{right}";
    constexpr static std::string_view ARG_INDEX                = "{index}";
    constexpr static std::string_view ARG_COUNT                = "{count}";
    constexpr static std::string_view ARG_WHAT                 = "{what}";
    constexpr static std::string_view ARG_SYM                  = "{sym}";
    constexpr static std::string_view ARG_SYM_FAM              = "{sym-fam}";
    constexpr static std::string_view ARG_A_SYM_FAM            = "{a-sym-fam}";
    constexpr static std::string_view ARG_GENERIC_SYM          = "{generic-sym}";
    constexpr static std::string_view ARG_GENERIC_SYM_FAM      = "{generic-sym-fam}";
    constexpr static std::string_view ARG_GENERIC_VALUES       = "{generic-values}";
    constexpr static std::string_view ARG_DECL_SYM             = "{decl-sym}";
    constexpr static std::string_view ARG_RETURN_FN            = "{return-fn}";
    constexpr static std::string_view ARG_RECEIVER_FN          = "{receiver-fn}";
    constexpr static std::string_view ARG_INIT_SYM             = "{init-sym}";
    constexpr static std::string_view ARG_SPEC_OP              = "{spec-op}";
    constexpr static std::string_view ARG_SPEC_OP_SIGNATURE    = "{spec-op-signature}";
    constexpr static std::string_view ARG_TARGET               = "{target}";
    constexpr static std::string_view ARG_TOOL                 = "{tool}";

    Diagnostic() = default;
    explicit Diagnostic(FileRef file);
    Diagnostic(const Diagnostic&) = default;

    const std::vector<std::shared_ptr<DiagnosticElement>>& elements() const { return elements_; }
    FileRef                                                fileOwner() const { return fileOwner_; }
    const std::vector<Argument>&                           arguments() const { return arguments_; }
    void                                                   setSilent(bool silent) { silent_ = silent; }
    bool                                                   silent() const { return silent_; }

    // What the '#[Swag.Warning]' attributes in scope where this diagnostic was built say
    // about it. Sema resolves the lexical scope; lowering preserves that decision for
    // later diagnostics. report() combines it with the command and module policies.
    void setSourceWarningLevels(const std::optional<WarningLevel>& blanketLevel, const std::optional<WarningLevel>& level);

    DiagnosticElement& addElement(DiagnosticId id);
    void               addNote(DiagnosticId id);
    void               addDidYouMeanNote(const std::optional<Utf8>& suggestion);

    // Offers 'text' in place of the primary span, provided that span still reads exactly 'expected'
    // in an on-disk source file; anything else leaves the diagnostic without an applicable edit.
    void                               addReplaceEdit(std::string_view expected, const Utf8& text);
    void                               addRemoveEdit(std::string_view expected);
    const std::vector<DiagnosticEdit>& edits() const { return edits_; }
    DiagnosticElement&                 last() const { return *(elements_.back().get()); }
    void                               addArgument(std::string_view name, std::string_view arg);
    void                               removeArgument(std::string_view name);

    static Diagnostic                        get(DiagnosticId id, FileRef file = FileRef::invalid());
    static std::string_view                  diagIdMessage(DiagnosticId id);
    static std::span<const std::string_view> diagIdMessages(DiagnosticId id);
    static std::string_view                  diagIdName(DiagnosticId id);
    static DiagnosticSeverity                diagIdSeverity(DiagnosticId id);

    static Utf8 tokenErrorString(const TaskContext& ctx, const SourceCodeRef& codeRef);

    template<typename T>
    void addArgument(std::string_view name, T&& arg)
    {
        for (Argument& a : arguments_)
        {
            if (a.name == name)
            {
                a.val = std::forward<T>(arg);
                return;
            }
        }

        arguments_.emplace_back(name, std::forward<T>(arg));
    }

    void report(TaskContext& ctx) const;

private:
    void addEdit(std::string_view expected, const Utf8& text, bool swallowBlanks);

    // Settles a warning against the policy layers and rewrites this diagnostic to match.
    // Returns false when the warning is disabled and must not be reported or counted.
    bool applyWarningPolicy(const TaskContext& ctx);

    std::vector<std::shared_ptr<DiagnosticElement>> elements_;
    std::vector<Argument>                           arguments_;
    std::vector<DiagnosticEdit>                     edits_;
    std::optional<WarningLevel>                     sourceBlanketWarningLevel_;
    std::optional<WarningLevel>                     sourceWarningLevel_;
    FileRef                                         fileOwner_ = FileRef::invalid();
    bool                                            silent_    = false;
};

SWC_END_NAMESPACE();
