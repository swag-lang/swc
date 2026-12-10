#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result constantFold(Sema& sema, ConstantRef& result, TokenId op, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        const ConstantRef leftCstRef  = nodeLeftView.cstRef();
        const ConstantRef rightCstRef = nodeRightView.cstRef();

        const ConstantRef cstFalseRef = sema.cstMgr().cstFalse();
        const ConstantRef cstTrueRef  = sema.cstMgr().cstTrue();

        switch (op)
        {
            case TokenId::KwdAnd:
                if (leftCstRef == cstFalseRef)
                    result = cstFalseRef;
                else if (rightCstRef == cstFalseRef)
                    result = cstFalseRef;
                else
                    result = cstTrueRef;

                return Result::Continue;

            case TokenId::KwdOr:
                if (leftCstRef == cstTrueRef)
                    result = cstTrueRef;
                else if (rightCstRef == cstTrueRef)
                    result = cstTrueRef;
                else
                    result = cstFalseRef;

                return Result::Continue;

            default:
                SWC_UNREACHABLE();
        }
    }

    Result check(Sema& sema, AstNodeRef nodeRef, const AstLogicalExpr& node, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        if (!nodeLeftView.type()->isConvertibleToBoolAliasAware(sema.ctx()))
            return SemaError::raiseBinaryOperandType(sema, nodeRef, node.nodeLeftRef, nodeLeftView.typeRef(), nodeRightView.typeRef());
        if (!nodeRightView.type()->isConvertibleToBoolAliasAware(sema.ctx()))
            return SemaError::raiseBinaryOperandType(sema, nodeRef, node.nodeRightRef, nodeLeftView.typeRef(), nodeRightView.typeRef());

        return Result::Continue;
    }
}

Result AstLogicalExpr::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    // Short-circuit narrowing: in `a and b`, `b` only evaluates when `a` is true; in
    // `a or b`, only when `a` is false. Apply the matching facts while visiting `b`.
    if (childRef == nodeLeftRef)
    {
        SemaHelpers::NarrowGuards guards;
        SemaHelpers::collectNarrowGuards(sema, nodeLeftRef, guards);

        const TokenId op    = sema.token(codeRef()).id;
        const auto&   facts = op == TokenId::KwdAnd ? guards.whenTrue : guards.whenFalse;

        SemaFrame frame = sema.frame();
        frame.clearBindingScoped();
        SemaHelpers::addNarrowFacts(frame, {facts.data(), facts.size()});
        sema.pushFramePopOnPostChild(std::move(frame), nodeRightRef);
    }

    return Result::Continue;
}

Result AstLogicalExpr::semaPostNode(Sema& sema)
{
    const AstNodeRef nodeRef       = sema.curNodeRef();
    SemaNodeView     nodeLeftView  = sema.viewNodeTypeConstant(nodeLeftRef);
    SemaNodeView     nodeRightView = sema.viewNodeTypeConstant(nodeRightRef);

    SWC_RESULT(SemaHelpers::readReferenceValue(sema, nodeLeftView));
    SWC_RESULT(SemaHelpers::readReferenceValue(sema, nodeRightView));
    SWC_RESULT(SemaCheck::prepareBoolExprValue(sema, nodeLeftView));
    SWC_RESULT(SemaCheck::prepareBoolExprValue(sema, nodeRightView));
    sema.setIsValue(*this);

    const Token& tok = sema.token(codeRef());
    SWC_RESULT(check(sema, nodeRef, *this, nodeLeftView, nodeRightView));

    SWC_RESULT(Cast::cast(sema, nodeLeftView, sema.typeMgr().typeBool(), CastKind::BoolExpr));
    SWC_RESULT(Cast::cast(sema, nodeRightView, sema.typeMgr().typeBool(), CastKind::BoolExpr));
    sema.setType(sema.curNodeRef(), sema.typeMgr().typeBool());

    // A constant left operand that decides the result short-circuits: `false and b` and `true or b`
    // never evaluate `b`, so the whole expression is constant whatever `b` is.
    const ConstantRef cstLeftRef   = nodeLeftView.cstRef();
    const bool        shortCircuit = cstLeftRef.isValid() && cstLeftRef == (tok.id == TokenId::KwdAnd ? sema.cstMgr().cstFalse() : sema.cstMgr().cstTrue());
    if (shortCircuit)
    {
        sema.setConstant(sema.curNodeRef(), cstLeftRef);
    }
    else if (cstLeftRef.isValid() && nodeRightView.cstRef().isValid())
    {
        ConstantRef result;
        SWC_RESULT(constantFold(sema, result, tok.id, nodeLeftView, nodeRightView));

        sema.setConstant(sema.curNodeRef(), result);
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();
