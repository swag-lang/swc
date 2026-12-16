#include "pch.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Parser/Ast/AstNode.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Fold.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Points at the field that keeps a type from having an implicit default, so the user
    // sees which value 'complete initialization' is waiting for.
    void addRequiredFieldNote(Sema& sema, Diagnostic& diag, DiagnosticId diagId, TypeRef typeRef)
    {
        if (diagId != DiagnosticId::sema_err_type_requires_init)
            return;

        while (typeRef.isValid())
        {
            const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
            if (type.isArray())
            {
                typeRef = type.payloadArrayElemTypeRef();
                continue;
            }

            if (!type.isStruct())
                return;

            for (const SymbolVariable* field : type.payloadSymStruct().fields())
            {
                if (!field || !SymbolStruct::fieldRequiresExplicitInitialization(sema, *field))
                    continue;

                diag.addArgument(Diagnostic::ARG_VALUE, field->name(sema.ctx()));

                auto&             note    = diag.addElement(DiagnosticId::sema_note_required_struct_field_declared_here);
                const SourceView& srcView = sema.compiler().srcView(field->srcViewRef());
                note.setSrcView(&srcView);
                note.addSpan(srcView.tokenCodeRange(sema.ctx(), field->tokRef()), "");
                return;
            }

            return;
        }
    }

    AstNodeRef findLowestNonConstantChild(Sema& sema, AstNodeRef rootRef)
    {
        AstNodeRef lowest = AstNodeRef::invalid();
        Ast::visit(sema.ast(), rootRef, [&](AstNodeRef childRef, const AstNode&) {
            if (childRef == rootRef)
                return Ast::VisitResult::Continue;

            const SemaNodeView view{sema, childRef, SemaNodeViewPartE::Constant};
            if (view.cstRef().isInvalid())
            {
                lowest = childRef;
                return Ast::VisitResult::Continue;
            }

            return Ast::VisitResult::Skip;
        });

        return lowest;
    }

    TypeRef typeRefForLabel(Sema& sema, AstNodeRef nodeRef, TypeRef fallbackTypeRef = TypeRef::invalid())
    {
        if (nodeRef.isValid())
        {
            const SemaNodeView view{sema, nodeRef, SemaNodeViewPartE::Type};
            if (view.typeRef().isValid())
                return view.typeRef();
        }

        return fallbackTypeRef;
    }

    void addSpanWithMessageId(Sema& sema, DiagnosticElement& element, AstNodeRef nodeRef, DiagnosticId messageId, DiagnosticSeverity severity)
    {
        const SourceCodeRange codeRange = sema.node(nodeRef).codeRangeWithChildren(sema.ctx(), sema.ast());
        element.addSpan(codeRange, messageId, severity);
    }

    void addTypedOperandSpan(Sema& sema, DiagnosticElement& element, AstNodeRef nodeRef, TypeRef fallbackTypeRef = TypeRef::invalid())
    {
        const TypeRef typeRef = typeRefForLabel(sema, nodeRef, fallbackTypeRef);
        if (typeRef.isValid())
        {
            element.addArgument(Diagnostic::ARG_TYPE, typeRef);
            addSpanWithMessageId(sema, element, nodeRef, DiagnosticId::sema_note_operand_has_type, DiagnosticSeverity::Note);
            return;
        }

        addSpanWithMessageId(sema, element, nodeRef, DiagnosticId::sema_note_operand_is_here, DiagnosticSeverity::Note);
    }

    DiagnosticId foldSafetyValueLabelId(DiagnosticId diagId)
    {
        switch (diagId)
        {
            case DiagnosticId::safety_err_division_zero:
                return DiagnosticId::sema_note_zero_divisor_here;

            case DiagnosticId::safety_err_negative_shift:
                return DiagnosticId::sema_note_negative_shift_amount_here;

            case DiagnosticId::safety_err_large_shift:
                return DiagnosticId::sema_note_large_shift_amount_here;

            case DiagnosticId::safety_err_invalid_argument:
                return DiagnosticId::sema_note_invalid_argument_value_here;

            case DiagnosticId::safety_err_integer_overflow:
                return DiagnosticId::sema_note_overflowing_value_here;

            default:
                return DiagnosticId::sema_note_safety_value_here;
        }
    }

    DiagnosticId typeValueNoteLabelId(DiagnosticId diagId, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return DiagnosticId::sema_note_operand_is_here;

        switch (diagId)
        {
            case DiagnosticId::sema_err_pointer_arithmetic_value_ptr:
            case DiagnosticId::sema_err_pointer_arithmetic_void_ptr:
                return DiagnosticId::sema_note_pointer_operand_has_type;

            case DiagnosticId::sema_err_invalid_op_enum:
                return DiagnosticId::sema_note_enum_operand_has_type;

            default:
                return DiagnosticId::sema_note_operand_has_type;
        }
    }
}

namespace
{
    Result raiseSymbolConflict(Sema& sema, DiagnosticId diagId, const Symbol* symbol, const Symbol* otherSymbol)
    {
        TaskContext& ctx = sema.ctx();

#if SWC_DEV_MODE
        // Symbols from one declaration indicate duplicate registration, not a source
        // conflict. Name the owner to expose duplicate visits of imported generic bodies.
        if (symbol && otherSymbol && symbol->decl() && symbol->decl() == otherSymbol->decl())
        {
            const SymbolFunction* function = sema.frame().currentFunction();
            const Utf8            because  = std::format("declaration '{}' of '{}' is registered twice", symbol->name(ctx), function ? function->getFullScopedName(ctx) : Utf8("<no function>"));
            swcInternalError(__FILE__, __LINE__, because.c_str());
        }
#endif

        auto diag = SemaError::report(sema, diagId, symbol->codeRef());
        diag.addNote(DiagnosticId::sema_note_other_definition);
        diag.last().addSpan(otherSymbol->codeRange(ctx));

        diag.report(ctx);
        return Result::Error;
    }
}

void SemaError::ignoreFailedSymbol(Sema& sema, Symbol& symbol)
{
    if (!sema.ctx().silentDiagnostic())
        sema.compiler().recordErrorDiagnostic();
    symbol.setIgnored(sema.ctx());
}

Result SemaError::raiseAlreadyDefined(Sema& sema, const Symbol* symbol, const Symbol* otherSymbol)
{
    return raiseSymbolConflict(sema, DiagnosticId::sema_err_already_defined, symbol, otherSymbol);
}

Result SemaError::raiseGhosting(Sema& sema, const Symbol* symbol, const Symbol* otherSymbol)
{
    return raiseSymbolConflict(sema, DiagnosticId::sema_err_ghosting, symbol, otherSymbol);
}

Diagnostic SemaError::reportCannotCast(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_cannot_cast, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, srcTypeRef);
    diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE, targetTypeRef);
    return diag;
}

Result SemaError::raiseCannotCast(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef)
{
    const auto diag = reportCannotCast(sema, atNodeRef, srcTypeRef, targetTypeRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseInvalidType(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef)
{
    TaskContext& ctx  = sema.ctx();
    auto         diag = report(sema, DiagnosticId::sema_err_invalid_type, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, srcTypeRef);
    diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE, targetTypeRef);
    diag.report(ctx);
    return Result::Error;
}

Result SemaError::raiseInvalidRangeType(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef)
{
    TaskContext& ctx  = sema.ctx();
    auto         diag = report(sema, DiagnosticId::sema_err_invalid_range_type, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, srcTypeRef);
    diag.report(ctx);
    return Result::Error;
}

Result SemaError::raiseInvalidRangeBounds(Sema& sema, AstNodeRef atNodeRef, ConstantRef downCstRef, ConstantRef upCstRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_range_invalid_bounds, atNodeRef);
    diag.addArgument(Diagnostic::ARG_LEFT, downCstRef);
    diag.addArgument(Diagnostic::ARG_RIGHT, upCstRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseRequestedTypeFam(Sema& sema, AstNodeRef atNodeRef, TypeRef srcTypeRef, TypeRef targetTypeRef)
{
    TaskContext& ctx  = sema.ctx();
    auto         diag = report(sema, DiagnosticId::sema_err_expected_type_fam, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, srcTypeRef);

    const TypeInfo& ty = sema.typeMgr().get(targetTypeRef);
    diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE_FAM, ty.toFamily(ctx));
    diag.addArgument(Diagnostic::ARG_A_REQUESTED_TYPE_FAM, Utf8Helper::addArticleAAn(ty.toFamily(ctx)));

    diag.report(ctx);
    return Result::Error;
}

Result SemaError::raiseLiteralOverflow(Sema& sema, AstNodeRef atNodeRef, const ConstantValue& literal, TypeRef targetTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_literal_overflow, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, targetTypeRef);
    diag.addArgument(Diagnostic::ARG_VALUE, literal.toString(sema.ctx()));
    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseExprNotConst(Sema& sema, AstNodeRef atNodeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_expr_not_const, atNodeRef, ReportLocation::Children);

    const AstNodeRef lowest = findLowestNonConstantChild(sema, atNodeRef);
    if (lowest.isValid())
    {
        diag.addNote(DiagnosticId::sema_note_not_constant);
        const SemaNodeView lowestView{sema, lowest, SemaNodeViewPartE::Symbol};
        if (lowestView.hasSymbol())
        {
            diag.last().addArgument(Diagnostic::ARG_SYM, lowestView.sym()->name(sema.ctx()));
            diag.last().addArgument(Diagnostic::ARG_A_SYM_FAM, Utf8Helper::addArticleAAn(lowestView.sym()->toFamily()));
        }

        addSpan(sema, diag.last(), lowest);
    }

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseBinaryOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef leftTypeRef, TypeRef rightTypeRef, TypeRef pointeeTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_binary_operand_type, atNodeRef, ReportLocation::Token);
    diag.addArgument(Diagnostic::ARG_LEFT, leftTypeRef);
    diag.addArgument(Diagnostic::ARG_RIGHT, rightTypeRef);
    addTypedOperandSpan(sema, diag.last(), nodeValueRef);
    if (pointeeTypeRef.isValid())
    {
        diag.addElement(DiagnosticId::sema_help_dereference_pointer_operand);
        diag.addArgument(Diagnostic::ARG_TYPE, pointeeTypeRef);
    }

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseConditionalBranchTypes(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef trueTypeRef, TypeRef falseTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_conditional_branch_types, atNodeRef, ReportLocation::Token);
    diag.addArgument(Diagnostic::ARG_LEFT, trueTypeRef);
    diag.addArgument(Diagnostic::ARG_RIGHT, falseTypeRef);
    addTypedOperandSpan(sema, diag.last(), nodeValueRef);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseUnaryOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_unary_operand_type, atNodeRef, ReportLocation::Token);
    diag.addArgument(Diagnostic::ARG_TYPE, targetTypeRef);
    addTypedOperandSpan(sema, diag.last(), nodeValueRef, targetTypeRef);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseDerefOperandType(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_deref_operand_type, atNodeRef, ReportLocation::Token);
    diag.addArgument(Diagnostic::ARG_TYPE, targetTypeRef);
    addTypedOperandSpan(sema, diag.last(), nodeValueRef, targetTypeRef);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseAmbiguousSymbol(Sema& sema, AstNodeRef atNodeRef, std::span<const Symbol*> symbols)
{
    TaskContext&  ctx         = sema.ctx();
    auto          diag        = report(sema, DiagnosticId::sema_err_ambiguous_symbol, atNodeRef, ReportLocation::Children);
    const Symbol* firstSymbol = symbols.front();
    Utf8          what        = firstSymbol->toFamily() + " name";
    diag.addArgument(Diagnostic::ARG_SYM, firstSymbol->name(ctx));

    for (const auto* other : symbols)
    {
        if (other->kind() != firstSymbol->kind())
            what = "name";
        diag.addNote(DiagnosticId::sema_note_could_be);
        diag.last().addArgument(Diagnostic::ARG_SYM, other->name(ctx));
        diag.last().addArgument(Diagnostic::ARG_A_SYM_FAM, Utf8Helper::addArticleAAn(other->toFamily()));
        diag.last().addSpan(other->codeRange(ctx));
    }

    diag.addArgument(Diagnostic::ARG_WHAT, what);
    diag.report(ctx);
    return Result::Error;
}

Result SemaError::raiseLiteralTooBig(Sema& sema, AstNodeRef atNodeRef, const ConstantValue& literal)
{
    auto diag = report(sema, DiagnosticId::sema_err_literal_too_big, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_VALUE, literal.toString(sema.ctx()));
    diag.report(sema.ctx());
    return Result::Error;
}

Diagnostic SemaError::reportFoldSafety(Sema& sema, Math::FoldStatus status, AstNodeRef atNodeRef, ReportLocation location)
{
    const DiagnosticId diagId = Math::foldStatusDiagnosticId(status);
    SWC_ASSERT(diagId != DiagnosticId::None);
    return report(sema, diagId, atNodeRef, location);
}

Result SemaError::raiseFoldSafety(Sema& sema, Math::FoldStatus status, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, ReportLocation location)
{
    const DiagnosticId diagId = Math::foldStatusDiagnosticId(status);
    if (diagId == DiagnosticId::None)
        return Result::Continue;

    const auto diag = report(sema, diagId, atNodeRef, location);
    if (nodeValueRef.isValid())
        addSpanWithMessageId(sema, diag.last(), nodeValueRef, foldSafetyValueLabelId(diagId), DiagnosticSeverity::Note);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseDivZero(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef)
{
    return raiseFoldSafety(sema, Math::FoldStatus::DivisionByZero, atNodeRef, nodeValueRef, ReportLocation::Token);
}

namespace
{
    Result raiseTypeWithValueNote(Sema& sema, DiagnosticId diagId, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
    {
        auto diag = SemaError::report(sema, diagId, atNodeRef, SemaError::ReportLocation::Token);
        diag.addArgument(Diagnostic::ARG_TYPE, targetTypeRef);
        addSpanWithMessageId(sema, diag.last(), nodeValueRef, typeValueNoteLabelId(diagId, targetTypeRef), DiagnosticSeverity::Note);

        diag.report(sema.ctx());
        return Result::Error;
    }
}

Result SemaError::raisePointerArithmeticValuePointer(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
{
    return raiseTypeWithValueNote(sema, DiagnosticId::sema_err_pointer_arithmetic_value_ptr, atNodeRef, nodeValueRef, targetTypeRef);
}

Result SemaError::raisePointerArithmeticVoidPointer(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
{
    return raiseTypeWithValueNote(sema, DiagnosticId::sema_err_pointer_arithmetic_void_ptr, atNodeRef, nodeValueRef, targetTypeRef);
}

Result SemaError::raiseInvalidOpEnum(Sema& sema, AstNodeRef atNodeRef, AstNodeRef nodeValueRef, TypeRef targetTypeRef)
{
    return raiseTypeWithValueNote(sema, DiagnosticId::sema_err_invalid_op_enum, atNodeRef, nodeValueRef, targetTypeRef);
}

Result SemaError::raiseTypeNotIndexable(Sema& sema, AstNodeRef atNodeRef, TypeRef typeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_type_not_indexable, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseTypeArgumentError(Sema& sema, DiagnosticId diagId, const SourceCodeRef& codeRef, TypeRef typeRef)
{
    auto diag = report(sema, diagId, codeRef);
    diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
    addRequiredFieldNote(sema, diag, diagId, typeRef);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseTypeArgumentError(Sema& sema, DiagnosticId diagId, AstNodeRef atNodeRef, TypeRef typeRef)
{
    auto diag = report(sema, diagId, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
    addRequiredFieldNote(sema, diag, diagId, typeRef);

    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseCodeTypeRestricted(Sema& sema, const SourceCodeRef& codeRef, TypeRef typeRef)
{
    return raiseTypeArgumentError(sema, DiagnosticId::sema_err_code_type_restricted, codeRef, typeRef);
}

Result SemaError::raiseCodeTypeRestricted(Sema& sema, AstNodeRef atNodeRef, TypeRef typeRef)
{
    auto diag = report(sema, DiagnosticId::sema_err_code_type_restricted, atNodeRef);
    diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
    diag.report(sema.ctx());
    return Result::Error;
}

Result SemaError::raiseIndexOutOfRange(Sema& sema, AstNodeRef atNodeRef, int64_t index, size_t maxCount)
{
    auto diag = report(sema, DiagnosticId::sema_err_index_out_of_range, atNodeRef, ReportLocation::Children);
    diag.addArgument(Diagnostic::ARG_VALUE, index);
    diag.addArgument(Diagnostic::ARG_COUNT, maxCount);
    diag.report(sema.ctx());
    return Result::Error;
}

SWC_END_NAMESPACE();
