#pragma once
#include "Compiler/Parser/Ast/AstNode.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/Utf8.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

class Sema;
class Symbol;
class SymbolEnum;
class SymbolMap;
class SymbolStruct;
class TaskContext;
class TypeInfo;
class ConstantValue;

namespace Math
{
    enum class FoldStatus : uint8_t;
}

namespace SemaError
{
    enum class ReportLocation
    {
        Token,
        Children,
    };

    enum class SymbolDiagnosticOrigin
    {
        Unknown,
        CurrentModule,
        ExternalDependency,
    };

    SourceCodeRange getNodeCodeRange(Sema& sema, AstNodeRef atNodeRef, ReportLocation location);

    Utf8         formatEnumValueList(const TaskContext& ctx, const SymbolEnum& symEnum);
    Utf8         formatStructFieldList(const TaskContext& ctx, const SymbolStruct& symStruct);
    Utf8         formatStructMemberList(Sema& sema, TypeRef typeRef);
    void         addAvailableEnumValuesNote(Diagnostic& diag, const TaskContext& ctx, const SymbolEnum& symEnum);
    void         addAutoScopeMemberNotes(Diagnostic& diag, Sema& sema, const TaskContext& ctx, DiagnosticId diagId, TypeRef typeRef);
    void         addUnknownMemberArguments(Sema& sema, Diagnostic& diag, IdentifierRef idRef, const SymbolMap& owner);
    DiagnosticId unknownMemberDiagnosticId(const Sema& sema, const SymbolMap* owner);

    // Reports 'idRef' as private to another file when a lookup skipped such a declaration, and
    // returns whether it did. Otherwise the caller reports the name as unknown.
    bool reportForeignPrivate(Sema& sema, TaskContext& ctx, const SourceCodeRef& codeRef, IdentifierRef idRef, const SymbolMap* memberScope);

    SymbolDiagnosticOrigin symbolDiagnosticOrigin(const Sema& sema, const Symbol& symbol);
    bool                   isCurrentModuleSymbol(const Sema& sema, const Symbol& symbol);
    DiagnosticElement*     addCurrentModuleHelp(Sema& sema, Diagnostic& diag, const Symbol& symbol, DiagnosticId id);

    void setReportArguments(Sema& sema, Diagnostic& diag, const SourceCodeRef& codeRange);
    void setReportArguments(Sema& sema, Diagnostic& diag, const Symbol* sym);
    void setReportArguments(Sema& sema, Diagnostic& diag, const TypeInfo* type);
    void setReportArguments(Sema& sema, Diagnostic& diag, AstNodeRef nodeRef);

    void addSpan(Sema& sema, DiagnosticElement& element, AstNodeRef atNodeRef, const Utf8& message = "", DiagnosticSeverity severity = DiagnosticSeverity::Note);
    void addSpan(Sema& sema, DiagnosticElement& element, AstNodeRef atNodeRef, DiagnosticId messageId, DiagnosticSeverity severity = DiagnosticSeverity::Note);

    Diagnostic build(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef);
    Diagnostic build(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location = ReportLocation::Children);
    Diagnostic build(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location = ReportLocation::Children);

    Diagnostic report(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef);
    Result     raise(Sema& sema, DiagnosticId id, const SourceCodeRef& atCodeRef);

    Diagnostic report(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location = ReportLocation::Children);
    Result     raise(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, ReportLocation location = ReportLocation::Children);

    Diagnostic report(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location = ReportLocation::Children);
    Result     raise(Sema& sema, DiagnosticId id, const AstNode& atNode, ReportLocation location = ReportLocation::Children);

    Diagnostic report(Sema& sema, DiagnosticId id, const Symbol& atSymbol);
    Result     raise(Sema& sema, DiagnosticId id, const Symbol& atSymbol);

    Diagnostic reportCannotCast(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef);
    Result     raiseCannotCast(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef);

    Result raiseInvalidType(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef);
    Result raiseInvalidRangeType(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef);
    Result raiseInvalidRangeBounds(Sema& sema, AstNodeRef atNodeRef, ConstantRef downCstRef, ConstantRef upCstRef);
    Result raiseRequestedTypeFam(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef);
    Result raiseLiteralOverflow(Sema& sema, AstNodeRef atNodeRef, const ConstantValue& literal, TypeRef targetTypeRef);
    Result raiseExprNotConst(Sema& sema, AstNodeRef atNodeRef);

    Result raiseBinaryOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef leftTypeRef, TypeRef rightTypeRef, TypeRef pointeeTypeRef = TypeRef::invalid());
    Result raiseConditionalBranchTypes(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef trueTypeRef, TypeRef falseTypeRef);
    Result raiseUnaryOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef);
    Result raiseDerefOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef);

    Result raiseAlreadyDefined(Sema& sema, const Symbol* symbol, const Symbol* otherSymbol);

    // Ignores a symbol whose failure is about to be reported. Jobs waiting on it fail as soon as
    // it is ignored, before the diagnostic has finished building: publish that an error exists first,
    // or such a job is taken for one that failed without a diagnostic.
    void   ignoreFailedSymbol(Sema& sema, Symbol& symbol);
    Result raiseGhosting(Sema& sema, const Symbol* symbol, const Symbol* otherSymbol);
    Result raiseAmbiguousSymbol(Sema& sema, AstNodeRef atNodeRef, std::span<const Symbol*> symbols);

    Result raiseRuntimeUsesCompilerOnlySymbol(Sema& sema, AstNodeRef atNodeRef, const Symbol& symbol);
    Result raiseModifierOnlyInteger(Sema& sema, const AstNode& node, TypeRef typeRef);
    Result raiseDuplicateCaseValue(Sema& sema, DiagnosticId id, AstNodeRef atNodeRef, const Utf8& value, AstNodeRef previousRef);

    Result raiseLiteralTooBig(Sema& sema, AstNodeRef atNodeRef, const ConstantValue& literal);

    Diagnostic reportFoldSafety(Sema& sema, Math::FoldStatus status, AstNodeRef atNodeRef, ReportLocation location = ReportLocation::Token);
    Result     raiseFoldSafety(Sema& sema, Math::FoldStatus status, AstNodeRef atNodeRef, AstNodeRef nodeValueRef = AstNodeRef::invalid(), ReportLocation location = ReportLocation::Token);
    Result     raiseDivZero(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef);

    Result raisePointerArithmeticValuePointer(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef);
    Result raisePointerArithmeticVoidPointer(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef);
    Result raiseInvalidOpEnum(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef);

    Result raiseTypeNotIndexable(Sema& sema, AstNodeRef atNodeRef, TypeRef typeRef);

    Result raiseCodeTypeRestricted(Sema& sema, const SourceCodeRef& codeRef, TypeRef typeRef);
    Result raiseCodeTypeRestricted(Sema& sema, AstNodeRef atNodeRef, TypeRef typeRef);

    Result raiseTypeArgumentError(Sema& sema, DiagnosticId diagId, const SourceCodeRef& codeRef, TypeRef typeRef);
    Result raiseTypeArgumentError(Sema& sema, DiagnosticId diagId, AstNodeRef atNodeRef, TypeRef typeRef);

    Result raiseIndexOutOfRange(Sema& sema, AstNodeRef atNodeRef, int64_t index, size_t maxCount);
}

SWC_END_NAMESPACE();
