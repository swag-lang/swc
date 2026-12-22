#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    void materializeLogicalOperand(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef)
    {
        const TypeInfo& operandType = codeGen.typeMgr().get(operandTypeRef);

        if (operandType.isBool() && operandPayload.isValue())
        {
            outReg = operandPayload.reg;
            return;
        }

        const MicroOpBits operandBits = CodeGenTypeHelpers::compareBits(operandType, codeGen.ctx());
        outReg                        = CodeGenCompareHelpers::materializeConditionOperand(codeGen, operandPayload, operandTypeRef, operandType, operandBits);

        if (operandType.isBool())
            return;

        const MicroReg boolReg = codeGen.nextVirtualIntRegister();
        CodeGenCompareHelpers::emitTruthyBool(codeGen, boolReg, outReg, operandType, operandBits);
        outReg = boolReg;
    }

    // 'a and b and c' parses as '(a and b) and c'. Each link that is the left operand of a
    // link with the same operator belongs to one chain: every link leaves through the same
    // exit, with the same result register. Giving each link its own exit instead makes a
    // false 'a' reach the test of 'c' through a join, and what 'a' established (a count
    // tested before an index, say) is lost to everything after that join.
    bool isLeftLinkOfSameChain(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        const AstNodeRef parentRef = codeGen.visit().parentNodeRef();
        if (parentRef.isInvalid() || codeGen.node(parentRef).isNot(AstNodeId::LogicalExpr))
            return false;

        const auto& parent = codeGen.node(parentRef).cast<AstLogicalExpr>();
        if (parent.nodeLeftRef != nodeRef && codeGen.resolvedNodeRef(parent.nodeLeftRef) != nodeRef)
            return false;

        return codeGen.token(parent.codeRef()).id == codeGen.token(codeGen.node(nodeRef).codeRef()).id;
    }

    // The unplaced exit of the chain link that is the left operand of 'node', if any.
    LogicalExprCodeGenPayload* pendingLeftLink(CodeGen& codeGen, const AstLogicalExpr& node)
    {
        for (const AstNodeRef leftRef : {node.nodeLeftRef, codeGen.resolvedNodeRef(node.nodeLeftRef)})
        {
            if (leftRef.isInvalid() || codeGen.node(leftRef).isNot(AstNodeId::LogicalExpr))
                continue;

            auto* link = codeGen.safeNodePayload<LogicalExprCodeGenPayload>(leftRef);
            if (link && link->rightDone && link->doneLabel != MicroLabelRef::invalid())
                return link;
        }

        return nullptr;
    }

    Result emitLogicalRightOperandAndDone(CodeGen& codeGen, AstNodeRef nodeRef, AstNodeRef nodeRightRef)
    {
        LogicalExprCodeGenPayload* state = codeGen.safeNodePayload<LogicalExprCodeGenPayload>(nodeRef);
        if (state == nullptr || state->doneLabel == MicroLabelRef::invalid())
            return Result::Continue;
        if (state->rightDone)
            return Result::Continue;

        const CodeGenNodePayload& rightPayload = codeGen.payload(nodeRightRef);
        const TypeRef             rightType    = CodeGenExprView::payloadTypeRef(codeGen, rightPayload, nodeRightRef);

        MicroReg rightReg;
        materializeLogicalOperand(rightReg, codeGen, rightPayload, rightType);

        // Reuse the lhs result register so both control-flow paths converge on a single payload.
        const CodeGenNodePayload& resultPayload = codeGen.payload(nodeRef);
        if (resultPayload.reg != rightReg)
            codeGen.builder().emitLoadRegReg(resultPayload.reg, rightReg, MicroOpBits::B8);

        // The join is also reached without the rhs: its temporaries end before it.
        SWC_RESULT(codeGen.flushTemporaryDrops(nodeRef));

        state->rightDone = true;
        if (isLeftLinkOfSameChain(codeGen, nodeRef))
            return Result::Continue;

        codeGen.builder().placeLabel(state->doneLabel);
        state->doneLabel = MicroLabelRef::invalid();
        return Result::Continue;
    }
}

Result AstLogicalExpr::codeGenPostNodeChild(CodeGen& codeGen, const AstNodeRef& childRef) const
{
    const AstNodeRef resolvedLeftRef  = codeGen.resolvedNodeRef(nodeLeftRef);
    const AstNodeRef resolvedChildRef = codeGen.resolvedNodeRef(childRef);
    const auto*      logicalState     = codeGen.safeNodePayload<LogicalExprCodeGenPayload>(codeGen.curNodeRef());

    // Rewrites can change the lhs reference; the first callback is still the lhs.
    if ((resolvedLeftRef.isValid() && resolvedChildRef == resolvedLeftRef) || logicalState == nullptr)
    {
        const CodeGenNodePayload& leftPayload = codeGen.payload(nodeLeftRef);
        const TypeRef             leftType    = CodeGenExprView::payloadTypeRef(codeGen, leftPayload, nodeLeftRef);

        MicroReg leftReg;
        materializeLogicalOperand(leftReg, codeGen, leftPayload, leftType);

        LogicalExprCodeGenPayload& state   = codeGen.ensureNodePayload<LogicalExprCodeGenPayload>(codeGen.curNodeRef());
        MicroBuilder&              builder = codeGen.builder();

        // A chain link on the left already owns a result register and an exit: keep both.
        LogicalExprCodeGenPayload* const leftLink = leftReg == leftPayload.reg ? pendingLeftLink(codeGen, *this) : nullptr;

        // The rhs overwrites the result register. Copy a bool held in a parameter/local
        // register so short-circuit evaluation cannot clobber that variable.
        if (leftReg == leftPayload.reg && !leftLink)
        {
            const MicroReg resultReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(resultReg, leftReg, MicroOpBits::B8);
            leftReg = resultReg;
        }

        auto& resultPayload   = codeGen.ensureNodePayload<CodeGenNodePayload>(codeGen.curNodeRef());
        resultPayload.reg     = leftReg;
        resultPayload.typeRef = codeGen.curViewType().typeRef();
        resultPayload.setIsValue();
        // A body emitted more than once (a 'defer', say) comes back here with the state of
        // its previous emission.
        state.rightDone = false;
        if (leftLink)
        {
            state.doneLabel     = leftLink->doneLabel;
            leftLink->doneLabel = MicroLabelRef::invalid();
        }
        else
        {
            state.doneLabel = builder.createLabel();
        }

        SWC_RESULT(codeGen.flushTemporaryDrops(codeGen.curNodeRef()));

        // Keep the lhs result and evaluate the rhs only when required.
        builder.emitCmpRegImm(resultPayload.reg, ApInt(0, 64), MicroOpBits::B8);
        const Token& tok = codeGen.token(codeRef());
        if (tok.id == TokenId::KwdAnd)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, state.doneLabel);
        else if (tok.id == TokenId::KwdOr)
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, state.doneLabel);
        else
            SWC_UNREACHABLE();

        return Result::Continue;
    }

    const AstNodeRef resolvedRightRef = codeGen.resolvedNodeRef(nodeRightRef);
    if (resolvedRightRef.isValid() && resolvedChildRef == resolvedRightRef)
        return emitLogicalRightOperandAndDone(codeGen, codeGen.curNodeRef(), nodeRightRef);

    return Result::Continue;
}

Result AstLogicalExpr::codeGenPostNode(CodeGen& codeGen)
{
    const auto& node = codeGen.node(codeGen.curNodeRef()).cast<AstLogicalExpr>();
    return emitLogicalRightOperandAndDone(codeGen, codeGen.curNodeRef(), node.nodeRightRef);
}

SWC_END_NAMESPACE();
