#include "pch.h"
#include "Compiler/Parser/Parser/Parser.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

AstNodeRef Parser::parseAttributeValue()
{
    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::Attribute>(ref());
    const PushContextFlags ctx(this, ParserContextFlagsE::InAttribute);
    const AstNodeRef       nodeIdentRef = parseQualifiedIdentifier();
    if (is(TokenId::SymLeftParen))
    {
        nodePtr->nodeCallRef = parseFunctionArguments(nodeIdentRef);
        return nodeRef;
    }

    markCallCalleeNode(nodeIdentRef);

    auto [callRef, callPtr] = ast_->makeNode<AstNodeId::CallExpr>(ref());
    callPtr->nodeExprRef    = nodeIdentRef;
    if (hasContextFlag(ParserContextFlagsE::InAttribute))
        callPtr->addFlag(AstCallExprFlagsE::AttributeContext);
    callPtr->spanChildrenRef = SpanRef::invalid();
    nodePtr->nodeCallRef     = callRef;
    return nodeRef;
}

template AstNodeRef Parser::parseAttributeList<AstNodeId::AggregateBody>();
template AstNodeRef Parser::parseAttributeList<AstNodeId::InterfaceBody>();
template AstNodeRef Parser::parseAttributeList<AstNodeId::EnumBody>();
template AstNodeRef Parser::parseAttributeList<AstNodeId::TopLevelBlock>();
template AstNodeRef Parser::parseAttributeList<AstNodeId::EmbeddedBlock>();

template<AstNodeId ID>
AstNodeRef Parser::parseAttributeList()
{
    const AstNodeRef nodeRef = parseCompound<AstNodeId::AttributeList>(TokenId::SymAttrStart);
    if (nodeRef.isInvalid())
        return AstNodeRef::invalid();

    AstAttributeList* nodePtr = ast_->node<AstNodeId::AttributeList>(nodeRef);
    if (is(TokenId::SymLeftCurly) && !(ID == AstNodeId::EmbeddedBlock && isDestructuringAssignmentAhead()))
        nodePtr->nodeBodyRef = parseCompound<ID>(TokenId::SymLeftCurly);
    else
        nodePtr->nodeBodyRef = parseCompoundValue(ID);
    return nodeRef;
}

SWC_END_NAMESPACE();
