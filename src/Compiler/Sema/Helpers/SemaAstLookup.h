#pragma once
#include "Compiler/Parser/Ast/Ast.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace SemaAstLookup
{
    // A reference is an index local to the Ast that owns it, and nothing in the reference names
    // that Ast: the caller passes the owner along with each reference. In two large trees most
    // indices are in bounds of both, so bounds can only check a reference, never choose its tree.
    inline const Ast* ownerNodeAst(const Ast& ownerAst, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return nullptr;
        SWC_ASSERT(ownerAst.hasNode(nodeRef));
        return ownerAst.hasNode(nodeRef) ? &ownerAst : nullptr;
    }

    inline const Ast* ownerSpanAst(const Ast& ownerAst, SpanRef spanRef)
    {
        if (spanRef.isInvalid())
            return nullptr;
        SWC_ASSERT(ownerAst.hasSpan(spanRef));
        return ownerAst.hasSpan(spanRef) ? &ownerAst : nullptr;
    }
}

SWC_END_NAMESPACE();
