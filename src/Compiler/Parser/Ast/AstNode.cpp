#include "pch.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

AstNodeRef AstSwitchCaseStmt::conditionBindingRef(const Ast& ast) const
{
    if (!spanExprRef.isValid())
        return AstNodeRef::invalid();

    const AstNodeRef first = ast.nthNode(spanExprRef, 0);
    const AstNode&   node  = ast.node(first);
    if (node.is(AstNodeId::SingleVarDecl) || node.is(AstNodeId::MultiVarDecl) || node.is(AstNodeId::VarDeclList))
        return first;

    return AstNodeRef::invalid();
}

namespace
{
    struct SourceRangeLineOffset
    {
        uint32_t line   = 0;
        uint32_t offset = 0;
        uint32_t len    = 0;
        bool     valid  = false;
    };

    SourceRangeLineOffset tokenLineOffset(const SourceView& view, const Token& token)
    {
        SourceRangeLineOffset result;
        const uint32_t        offset = view.tokenByteStart(token);
        const uint32_t        len    = token.id == TokenId::EndOfFile ? 0 : token.byteLength;
        const size_t          size   = view.stringView().size();
        if (offset > size || len > size - offset)
            return result;

        result.offset = offset;
        result.len    = len;
        result.valid  = true;

        const auto& lines = view.lines();
        if (lines.empty())
            return result;

        const auto it = std::ranges::upper_bound(lines, offset);
        if (it == lines.begin())
            result.line = 1 + view.lineOffset();
        else
            result.line = static_cast<uint32_t>(std::distance(lines.begin(), it)) + view.lineOffset();

        return result;
    }

    SourceCodeRange sourceRange(const TaskContext& ctx, const SourceView& view, const SourceRangeLineOffset& location)
    {
        SourceCodeRange result;
        if (location.valid)
            result.fromOffset(ctx, view, location.offset, location.len);
        return result;
    }

    void walkBoundaryOnSameLine(const Ast& ast, const SourceView& view, const AstNode& root, SourceViewRef baseViewRef, uint32_t baseLine, bool walkLeft, SourceRangeLineOffset& boundaryLoc)
    {
        SmallVector<AstNodeRef> children;
        const AstNode*          current = &root;

        while (true)
        {
            children.clear();
            Ast::nodeIdInfos(current->id()).collectChildren(children, ast, *current);
            if (children.empty())
                break;

            const AstNodeRef childRef = walkLeft ? children.front() : children.back();
            if (childRef.isInvalid())
                break;
            if (!ast.hasNode(childRef))
                break;

            const AstNode& child = ast.node(childRef);
            if (child.srcViewRef() != baseViewRef)
                break;
            if (child.tokRef().isInvalid())
                break;
            if (child.tokRef().get() >= view.tokens().size())
                break;

            const SourceRangeLineOffset childLoc = tokenLineOffset(view, view.token(child.tokRef()));
            if (childLoc.line != baseLine)
                break;

            current = &child;
            if (walkLeft)
            {
                if (childLoc.offset < boundaryLoc.offset)
                    boundaryLoc = childLoc;
            }
            else if (childLoc.offset > boundaryLoc.offset)
            {
                boundaryLoc = childLoc;
            }
        }
    }
}

void AstNode::collectChildren(SmallVector<AstNodeRef>& out, const Ast& ast, SpanRef spanRef)
{
    if (!ast.hasSpan(spanRef))
        return;

    ast.appendNodes(out, spanRef);
}

void AstNode::collectChildren(SmallVector<AstNodeRef>& out, std::initializer_list<AstNodeRef> nodes)
{
    for (const AstNodeRef n : nodes)
    {
        if (n.isValid())
            out.push_back(n);
    }
}

void AstNode::collectChildrenFromAst(SmallVector<AstNodeRef>& out, const Ast& ast) const
{
    size_t kept = out.size();
    Ast::nodeIdInfos(id_).collectChildren(out, ast, *this);
    for (size_t i = kept; i < out.size(); ++i)
    {
        if (out[i].isValid())
            out[kept++] = out[i];
    }

    out.resize(kept);
}

SourceCodeRange AstNode::codeRange(const TaskContext& ctx) const
{
    const SourceView& view  = srcView(ctx);
    const Token&      token = view.token(codeRef_.tokRef);
    return token.codeRange(ctx, view);
}

SourceCodeRange AstNode::codeRangeWithChildren(const TaskContext& ctx, const Ast& ast) const
{
    return codeRangeWithChildren(ctx, ast, ctx.compiler().srcView(codeRef_.srcViewRef));
}

SourceCodeRange AstNode::codeRangeWithChildren(const TaskContext& ctx, const Ast& ast, const SourceView& view) const
{
    SourceCodeRange codeRange{};

    const SourceViewRef baseViewRef = codeRef_.srcViewRef;
    SWC_ASSERT(view.ref() == baseViewRef);
    if (view.ref() != baseViewRef)
        return codeRange;
    if (codeRef_.tokRef.isInvalid() || view.tokens().empty())
        return codeRange;
    if (codeRef_.tokRef.get() >= view.tokens().size())
        return codeRange;

    const Token&                baseTok  = view.token(codeRef_.tokRef);
    const SourceRangeLineOffset baseLoc  = tokenLineOffset(view, baseTok);
    const uint32_t              baseLine = baseLoc.line;

    SourceRangeLineOffset startLoc = baseLoc;
    walkBoundaryOnSameLine(ast, view, *this, baseViewRef, baseLine, true, startLoc);

    SourceRangeLineOffset endLoc = baseLoc;
    walkBoundaryOnSameLine(ast, view, *this, baseViewRef, baseLine, false, endLoc);

    const uint32_t startOff = startLoc.offset;
    const uint32_t endByte  = endLoc.offset + endLoc.len;
    const uint32_t spanLen  = endByte > startOff ? (endByte - startOff) : 1u;

    if (startLoc.valid)
    {
        const size_t sourceSize = view.stringView().size();
        if (startOff > sourceSize || spanLen > sourceSize - startOff)
            return codeRange;

        codeRange     = sourceRange(ctx, view, startLoc);
        codeRange.len = spanLen;
    }
    else
    {
        codeRange.fromOffset(ctx, view, startOff, spanLen);
    }

    return codeRange;
}

const SourceView& AstNode::srcView(const TaskContext& ctx) const
{
    return ctx.compiler().srcView(srcViewRef());
}

const Ast* AstNode::sourceAst(const TaskContext& ctx) const
{
    const SourceView& sourceView = srcView(ctx);
    const SourceFile* sourceFile = ctx.compiler().ownerSourceFile(sourceView);
    if (!sourceFile)
        return nullptr;

    if (!sourceFile->ast().hasSourceView())
        return nullptr;

    return &sourceFile->ast();
}

TokenRef AstNode::tokRefEnd(const Ast& ast) const
{
    const AstNodeIdInfo& info = Ast::nodeIdInfos(id_);

    SmallVector<AstNodeRef> children;
    info.collectChildren(children, ast, *this);

    // Postfix tokens follow their children (for example, a nullable type's '?').
    // Include both the node token and its descendants when slicing declarations.
    TokenRef endRef = codeRef_.tokRef;

    for (const AstNodeRef childRef : children)
    {
        if (!childRef.isValid())
            continue;

        const TokenRef childEndRef = ast.node(childRef).tokRefEnd(ast);
        if (childEndRef.isValid() && (!endRef.isValid() || childEndRef.get() > endRef.get()))
            endRef = childEndRef;
    }

    return endRef;
}

AstNodeRef AstNode::nodeRef(const Ast& ast) const
{
    return ast.findNodeRef(this);
}

SWC_END_NAMESPACE();
