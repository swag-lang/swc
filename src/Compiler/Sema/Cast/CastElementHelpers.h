#pragma once
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Core/Sema.h"

SWC_BEGIN_NAMESPACE();

namespace CastElementHelpers
{
    // The value of a literal field, under its name and its initializer.
    inline AstNodeRef fieldValueNodeRef(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid() && sema.ast().hasNode(nodeRef))
        {
            const AstNode& node = sema.node(nodeRef);
            if (const auto* named = node.safeCast<AstNamedArgument>())
                nodeRef = named->nodeArgRef;
            else if (const auto* init = node.safeCast<AstInitializerExpr>())
                nodeRef = init->nodeExprRef;
            else
                return nodeRef;
        }

        return AstNodeRef::invalid();
    }

    // Named arguments inherit their value before field conversion. A later
    // runtime cast can leave a stale constant on the wrapper, causing codegen
    // to skip the converted child. Refresh from the substituted value.
    inline void refreshNamedArgumentPayload(Sema& sema, AstNodeRef fieldNodeRef)
    {
        if (fieldNodeRef.isInvalid() || !sema.ast().hasNode(fieldNodeRef))
            return;

        AstNode& fieldNode = sema.node(fieldNodeRef);
        if (fieldNode.isNot(AstNodeId::NamedArgument))
            return;

        const AstNodeRef resolvedArgRef = sema.resolvedNodeRef(fieldNode.cast<AstNamedArgument>().nodeArgRef);
        sema.inheritPayload(fieldNode, resolvedArgRef);
        sema.copyResolvedCallArguments(fieldNodeRef, resolvedArgRef);
    }

    inline Result allowed(Sema& sema, CastRequest& parentRequest, CastRequest& elemRequest, TypeRef srcElemType, TypeRef dstElemType)
    {
        const Result res = Cast::castAllowed(sema, elemRequest, srcElemType, dstElemType);
        if (res != Result::Continue)
            parentRequest.failure = elemRequest.failure;

        return res;
    }

    inline Result foldConstant(Sema& sema, CastRequest& parentRequest, CastRequest& elemRequest, TypeRef srcElemType, TypeRef dstElemType, ConstantRef valueRef, ConstantRef& outRef)
    {
        elemRequest.setConstantFoldingSrc(valueRef);

        const Result res = allowed(sema, parentRequest, elemRequest, srcElemType, dstElemType);
        if (res != Result::Continue)
            return res;

        outRef = elemRequest.constantFoldingResult();
        if (srcElemType != dstElemType)
        {
            SWC_RESULT(Cast::castConstant(sema, outRef, elemRequest, valueRef, dstElemType));
            return Result::Continue;
        }

        if (outRef.isInvalid())
            outRef = valueRef;

        return Result::Continue;
    }
}

SWC_END_NAMESPACE();
