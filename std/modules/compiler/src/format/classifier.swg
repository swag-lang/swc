#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Gives the first and the last piece of a node.
private struct NodeSpan
{
    first = NoPiece
    last  = NoPiece
}

private impl NodeSpan
{
    #[Swag.Inline]
    mtd const isValid()->bool => .first != NoPiece
}

// Holds a node that waits for its turn.
private struct Visit
{
    node:       NodeId
    parent:     AstKind     // Kind of the direct parent
    parentBody: AstKind     // Kind of the nearest node that lists statements
}

// Reads the syntax tree once and stores in the model what the passes need to know from it.
private struct Classifier
{
    #[Swag.View]
    model:   *Model
    #[Swag.View]
    tree:    *const SyntaxTree
    spans:   Array!{NodeSpan}
    chains:  Array!{u32}     // Chain that each `else if` continues
    pending: Array!{Visit}
    nodes:   Array!{NodeId}
}

// Gives their roles to the pieces and finds the blocks, the branches and the expressions.
func classify(model: *Model, tree: *const SyntaxTree)
    where ends model.bitwiseExpressions
    where ends model.blocks
    where ends model.branchChains
    where ends model.branches
    where ends model.caseItems
    where ends model.caseValues
    where ends model.functionBodies
    where ends model.logicalExpressions
{
    if tree.root == 0
    {
        return
    }

    var classifier = Classifier{model, tree}
    classifier.computeSpans()
    classifier.visitAll()
    classifier.addRemainingBraces()
    classifier.findBlockModifiers()
}

private impl Classifier
{
    // Visits the parents before their children, and the children in source order.
    mtd visitAll()
    {
        .chains.growResize(.tree.nodes.count)
        .chains.fill(NoPiece)
        .pending.add(Visit{.tree.root, .Invalid, .Invalid})
        while .pending.count != 0
        {
            let visit = .pending.back()
            .pending.removeBack()
            let body = .visit(visit)
            .collectChildren(visit.node)
            let kind = .tree.kindOf(visit.node)
            for i in .nodes.count
            {
                .pending.add(Visit{.nodes[.nodes.count - 1 - i], kind, body})
            }
        }
    }

    // Stores the children that stand in the source.
    //
    // The parser makes a closure and a loop for a `parallel for`; only their captures and their body
    // are written.
    mtd collectChildren(node: NodeId)
    {
        .nodes.clear()
        if .tree.kindOf(node) != .ParallelForStmt
        {
            .tree.children(node, ref .nodes)
            return
        }

        let closure = .childOf(node, Slot.ParallelForStmt.Closure)
        .nodes.add(.childrenOf(closure, Slot.ClosureExpr.Captures))
        .nodes.add(.childOf(node, Slot.ParallelForStmt.Low))
        .nodes.add(.childOf(node, Slot.ParallelForStmt.High))
        .nodes.add(.parallelBody(node))
    }

    mtd const parallelBody(node: NodeId)->NodeId
    {
        let closure = .childOf(node, Slot.ParallelForStmt.Closure)
        let block   = .childOf(closure, Slot.ClosureExpr.Body)
        return .childOf(.childrenOf(block, Slot.EmbeddedBlock.Children)[0], Slot.ForStmt.Body)
    }

    // Covers the braces that no node owns, such as those of a compile-time block.
    mtd addRemainingBraces()
    {
        for ref piece, at in .model.pieces
        {
            let isOpen = piece.kind == .SymLeftCurly and piece.match != NoPiece
            if not isOpen or
               piece.has(.LiteralOpen) or
               piece.has(.GenericArgsOpen) or
               piece.block != NoPiece
            {
                continue
            }

            let i = cast(u32, at)
            .mark(i, .BlockOpen)
            .mark(piece.match, .BlockClose)
            .model.addBlock(Block{open: i, close: piece.match, head: .model.lineStartOf(i), kind: .Plain})
        }
    }

    // Makes the modifiers before a braced group part of it, so that they do not look like the end of
    // the previous declaration.
    mtd findBlockModifiers()
    {
        for ref block in .model.blocks
        {
            var first = block.open
            var i     = .model.previousCode(first)
            while i != NoPiece and (.model.pieces[i].has(.AccessModifier) or isStorageModifier(.model.pieces[i].kind))
            {
                first = i
                i     = .model.previousCode(i)
            }

            if first != block.open
            {
                block.head = first
                .mark(first, .StmtStart)
                .mark(first, .BlockModifierStart)
            }
        }
    }
}

// Computes the spans.
private impl Classifier
{
    // Children come before their parent in the tree, so one pass is enough.
    mtd computeSpans()
    {
        let count = cast(u32, .tree.nodes.count)
        .spans.growResize(count)
        for i in 1 until count
        {
            .spans[i] = .computeSpan(i)
        }
    }

    mtd computeSpan(node: NodeId)->NodeSpan
    {
        let anchor = .anchorOf(node)
        var span   = NodeSpan{anchor, anchor}
        .collectChildren(node)
        for child in .nodes where child != 0
        {
            let other = .spans[child]
            if not other.isValid()
            {
                continue
            }

            if not span.isValid()
            {
                span = other
                continue
            }

            span.first = Math.min(span.first, other.first)
            span.last  = Math.max(span.last, other.last)
        }

        if span.isValid()
        {
            span.first = .extendBackward(node, span.first, anchor)
        }

        return span
    }

    // Returns the first piece of a node whose first token has no node.
    mtd const extendBackward(node: NodeId, first, anchor: u32)->u32
    {
        let kind = .tree.kindOf(node)
        if kind != .Identifier
        {
            // `Swag.name` has the name for anchor.
            let dot  = .previousIf(anchor, .SymDot)
            let swag = dot != NoPiece ? .model.previousCode(dot) : NoPiece
            if swag != NoPiece and
               .model.isText(swag, "Swag") and
               IntrinsicKind.fromName(.model.textOf(anchor)) != .None
            {
                return Math.min(first, swag)
            }
        }

        switch kind
        {
        case .FunctionDecl:
            let previous = .model.previousCode(first)
            return .isKind(previous, .KwdFunc) or .isKind(previous, .KwdMtd) ? previous : first

        case .AccessModifier:
            var start    = first
            var previous = .model.previousCode(start)
            while previous != NoPiece and isStorageModifier(.model.pieces[previous].kind)
            {
                start    = previous
                previous = .model.previousCode(previous)
            }

            return start

        case .AttrDecl:
            let previous = .previousIf(first, .KwdAttr)
            return previous != NoPiece ? previous : first

        case .VarDeclDestructuring:
            let open     = .patternBefore(.introducerOf(anchor, .SymEqual))
            let previous = .model.previousCode(open)
            let isStart  = .isKind(previous, .KwdLet) or .isKind(previous, .KwdVar) or .isKind(previous, .KwdConst)
            return isStart ? previous : first

        case .FunctionExpr, .ClosureExpr:
            var i = first
            for _ in 64 where i != NoPiece
            {
                if .isKind(i, .KwdFunc)
                {
                    return i
                }

                i = .model.previousCode(i)
            }

            return first

        case .AssignStmt:
            let open  = .isDestructuring(node) ? .spanAt(node, Slot.AssignStmt.Left).first : NoPiece
            let start = .previousIf(open, .KwdDestructure)
            return start != NoPiece ? start : first

        default:
            return first
        }
    }

    #[Swag.Inline]
    mtd const spanOf(node: NodeId)->NodeSpan => node != 0 ? .spans[node] : NodeSpan{}

    // Returns the span of the child in a slot.
    #[Swag.Inline]
    mtd const spanAt!{T}(node: NodeId, slot: T)->NodeSpan => .spanOf(.childOf(node, slot))

    // Returns the child, or the token, in a slot named by an enum of [[Compiler.Slot]].
    #[Swag.Inline]
    mtd const childOf!{T}(node: NodeId, slot: T)->u32 => .tree.slot(node, cast(u32, slot))

    // Returns the children in a slot.
    #[Swag.Inline]
    mtd const childrenOf!{T}(node: NodeId, slot: T)->[..] const u32
        where result from .tree => .tree.listOf(node, cast(u32, slot))

    // Returns the piece of the token of a node.
    mtd const anchorOf(node: NodeId)->u32
    {
        let token = .tree.nodes[node].token
        return token != NoToken ? .model.tokenToPiece[token] : NoPiece
    }

    // Returns whether a node is `destructure {a, b} = value`.
    mtd const isDestructuring(node: NodeId)->bool
    {
        if node == 0 or .tree.kindOf(node) != .AssignStmt
        {
            return false
        }

        return .isPattern(.childOf(node, Slot.AssignStmt.Left))
    }

    mtd const isPattern(node: NodeId)->bool
    {
        let left = .tree.node(node)
        return left.kind == .AssignList and (left.flags & NodeFlag.PatternDestructuring) != 0
    }
}

// Finds pieces around others.
private impl Classifier
{
    #[Swag.Inline]
    mtd const isKind(piece: u32, kind: TokenKind)->bool => piece != NoPiece and .model.pieces[piece].kind == kind

    mtd const nextIf(piece: u32, kind: TokenKind)->u32
    {
        let next = .model.nextCode(piece)
        return .isKind(next, kind) ? next : NoPiece
    }

    mtd const previousIf(piece: u32, kind: TokenKind)->u32
    {
        let previous = .model.previousCode(piece)
        return .isKind(previous, kind) ? previous : NoPiece
    }

    // Returns the token after an operand that ends at `last`.
    //
    // A span can end before the closing brackets of the operand, or before the `fail` of a function
    // type.
    mtd const afterOperand(last: u32)->u32
    {
        var i = .model.nextCode(last)
        while i != NoPiece
        {
            let piece = ref .model.pieces[i]
            if piece.kind == .SymLeftParen and piece.match != NoPiece
            {
                i = .model.nextCode(piece.match)
                continue
            }

            if not isCloser(piece.kind) and piece.kind != .KwdFail
            {
                break
            }

            i = .model.nextCode(i)
        }

        return i
    }

    mtd const afterOperandIf(last: u32, kind: TokenKind)->u32
    {
        let next = .afterOperand(last)
        return .isKind(next, kind) ? next : NoPiece
    }

    // Returns the token of a given kind that introduces an operand, past its opening brackets.
    mtd const introducerOf(first: u32, kind: TokenKind)->u32
    {
        var i = .model.previousCode(first)
        while .isKind(i, .SymLeftParen) or .isKind(i, .SymLeftBracket) or .isKind(i, .SymLeftCurly)
        {
            i = .model.previousCode(i)
        }

        return .isKind(i, kind) ? i : NoPiece
    }

    // Returns the brace that opens the pattern assigned by `assign`.
    mtd const patternBefore(assign: u32)->u32
    {
        let close = .isKind(assign, .SymEqual) ? .model.previousCode(assign) : NoPiece
        return .isKind(close, .SymRightCurly) ? .model.pieces[close].match : NoPiece
    }

    // Returns the brace that opens a body: its first piece, or the one before.
    mtd const openOfBody(span: NodeSpan)->u32
    {
        if not span.isValid()
        {
            return NoPiece
        }

        return .isKind(span.first, .SymLeftCurly) ? span.first : .previousIf(span.first, .SymLeftCurly)
    }

    // Same, but none when the body is an assigned pattern, which starts with a brace too.
    mtd const openOfStatement(node: NodeId, span: NodeSpan)->u32 => .isDestructuring(node) ? NoPiece : .openOfBody(span)

    // Returns the brace that opens the body of a declaration, past the rest of its header.
    mtd const openOfHeader(first: u32)->u32
    {
        var i = first
        for _ in 256
        {
            i = .model.next(i)
            if i == NoPiece
            {
                return NoPiece
            }

            let piece = ref .model.pieces[i]
            switch piece.kind
            {
            case .SymLeftCurly:
                return i

            case .SymLeftParen, .SymLeftBracket, .SymAttrStart:
                if piece.match != NoPiece
                {
                    i = piece.match
                }

            case .SymRightCurly, .SymRightParen, .SymRightBracket, .SymSemiColon:
                return NoPiece

            default:
                break
            }
        }

        return NoPiece
    }

    // Returns the brace that opens the cases of a `switch`.
    mtd const openOfSwitch(value: NodeId, cases: [..] const u32, head: u32)->u32
    {
        var first = NoPiece
        for child in cases
        {
            first = Math.min(first, .spanOf(child).first)
        }

        let open = .previousIf(first, .SymLeftCurly)
        if open != NoPiece
        {
            return open
        }

        let span = .spanOf(value)
        return .openOfHeader(span.isValid() ? span.last : head)
    }

    // Returns the last piece of an operand, with the brackets that close inside it.
    mtd const withClosers(span: NodeSpan)->u32
    {
        var last = span.last
        for
        {
            let next = .model.nextCode(last)
            if next == NoPiece
            {
                return last
            }

            let close = ref .model.pieces[next]
            if not isCloser(close.kind) or close.match == NoPiece or close.match < span.first
            {
                return last
            }

            last = next
        }
    }
}

// Gives roles.
private impl Classifier
{
    #[Swag.Inline]
    mtd mark(piece: u32, role: Roles)
    {
        if piece != NoPiece
        {
            .model.pieces[piece].roles |= role
        }
    }

    // Marks a bracket and the one that closes it.
    mtd markPair(open: u32, openRole, closeRole: Roles)
    {
        if open != NoPiece and .model.pieces[open].match != NoPiece
        {
            .mark(open, openRole)
            .mark(.model.pieces[open].match, closeRole)
        }
    }

    mtd addBlock(open: u32, kind: BlockKind, head: u32, exprLevel = false)
    {
        if not .isKind(open, .SymLeftCurly) or .model.pieces[open].match == NoPiece
        {
            return
        }

        // A construct adds its body before its children are visited, so the first one is right.
        .markPair(open, .BlockOpen, .BlockClose)
        .model.addBlock(Block{
            open: open,
            close: .model.pieces[open].match,
            head: head == NoPiece ? open : head,
            kind: kind,
            exprLevel: exprLevel})
    }

    mtd markGenericParams(token: u32)
    {
        if token != NoToken
        {
            .markGenericList(.nextIf(.model.tokenToPiece[token], .SymBang))
        }
    }

    mtd markGenericList(bang: u32) { .markPair(.nextIf(bang, .SymLeftCurly), .GenericArgsOpen, .GenericArgsClose) }

    // Marks the comma of `(value,)`.
    mtd markTupleComma(open: u32)
    {
        let close = .model.pieces[open].match
        if not .isKind(open, .SymLeftParen) or close == NoPiece
        {
            return
        }

        var comma = NoPiece
        var i     = .model.nextCode(open)
        while i != NoPiece and i < close
        {
            let piece = ref .model.pieces[i]
            if piece.kind == .SymComma
            {
                if comma != NoPiece
                {
                    return
                }

                comma = i
            }
            else if piece.match != NoPiece and piece.match > i
            {
                i = piece.match
            }

            i = .model.nextCode(i)
        }

        if comma != NoPiece and .model.nextCode(comma) == close
        {
            .mark(comma, .RequiredTupleComma)
        }
    }

    mtd markPattern(open: u32, isStatement: bool)
    {
        if not .isKind(open, .SymLeftCurly) and not .isKind(open, .SymLeftParen)
        {
            return
        }

        .markPair(open, .LiteralOpen, isStatement ? Roles.LiteralClose | Roles.DestructuringClose : Roles.LiteralClose)
        .markTupleComma(open)
    }

    mtd markStatements(node: NodeId)
    {
        .nodes.clear()
        .tree.children(node, ref .nodes)
        for child in .nodes
        {
            .mark(.spans[child].first, .StmtStart)
        }
    }

    mtd markInit(init: NodeSpan, role: Roles)
    {
        if init.isValid()
        {
            .mark(.isKind(init.first, .SymEqual) ? init.first : .introducerOf(init.first, .SymEqual), role)
        }
    }

    mtd markReturnType(span: NodeSpan)
    {
        if span.isValid()
        {
            .mark(.introducerOf(span.first, .SymMinusGreater), .Arrow)
        }
    }

    // Marks the first operator after an operand and returns it.
    mtd markOperator(left: NodeSpan, role: Roles)->u32
    {
        let operator = left.isValid() ? .afterOperand(left.last) : NoPiece
        .mark(operator, role)
        return operator
    }

    mtd markBody(node: NodeId, head: u32)
    {
        let span = .spanOf(node)
        let open = .openOfStatement(node, span)
        if open != NoPiece
        {
            .addBlock(open, .Control, head)
            return
        }

        .mark(span.first, .StmtStart)
    }

    // Returns whether an `else` branch is the `if` of an `else if`.
    mtd const isElseIf(span: NodeSpan)->bool => .isKind(span.first, .KwdIf) and .previousIf(span.first, .KwdElse) != NoPiece

    // Same as `markBody` for what follows an `else` or a `catch`.
    mtd markElseBody(node: NodeId, head: u32)
    {
        let span = .spanOf(node)
        if span.isValid() and not .isElseIf(span)
        {
            .mark(.previousIf(span.first, .KwdElse), .ElseKeyword)
            .markBody(node, head)
        }
    }
}

// Visits the nodes.
private impl Classifier
{
    // Reads one node and returns the kind of the body its children are in.
    mtd visit(visit: Visit)->AstKind
    {
        let node = visit.node
        let kind = .tree.kindOf(node)
        let span = .spans[node]
        switch kind
        {
        case .File, .AggregateBody, .EnumBody, .InterfaceBody, .SwitchCaseBody:
            .markStatements(node)
            return kind

        case .TopLevelBlock, .EmbeddedBlock:
            .markStatements(node)
            .addBlock(span.first, .Plain, span.first)
            return kind

        case .NamespaceDecl, .Impl:
            .markStatements(node)
            .mark(span.first, .TypeDeclStart)
            .addBlock(.openOfHeader(span.first), kind == .Impl ? BlockKind.Impl : BlockKind.Namespace, span.first)
            return kind

        case .SwitchStmt:
            .mark(span.first, .ControlKeyword)
            .markStatements(node)
            .addBlock(.openOfSwitch(.childOf(node, Slot.SwitchStmt.Value), .childrenOf(node, Slot.SwitchStmt.Cases), span.first), .Switch, span.first)
            return kind

        case .CompilerSwitch:
            .mark(span.first, .ControlKeyword)
            .addBlock(.openOfSwitch(.childOf(node, Slot.CompilerSwitch.Value), .childrenOf(node, Slot.CompilerSwitch.Cases), span.first), .Switch, span.first)
            return kind

        case .ConstraintBlock:
            .mark(span.first, .WhereKeyword)
            .markStatements(node)
            .addBlock(.openOfHeader(span.first), .Control, span.first, exprLevel: true)
            return kind

        case .ConstraintExpr, .ClauseDecl:
            .mark(span.first, .WhereKeyword)

        case .FunctionDecl:
            .visitFunction(node, span)

        case .FunctionExpr:
            let body = .childOf(node, Slot.FunctionExpr.Body)
            .addBlock(.openOfBody(.spanOf(body)), .Function, span.first, exprLevel: true)
            .addFunctionBody(span, body, .childOf(node, Slot.FunctionExpr.ReturnType), closure: true)
            .mark(.nextIf(span.first, .SymLeftParen), .DeclOpenParen)
            .markReturnType(.spanAt(node, Slot.FunctionExpr.ReturnType))

        case .ClosureExpr:
            let body = .childOf(node, Slot.ClosureExpr.Body)
            .addBlock(.openOfBody(.spanOf(body)), .Function, span.first, exprLevel: true)
            .addFunctionBody(span, body, .childOf(node, Slot.ClosureExpr.ReturnType), closure: true)
            .visitCaptures(node, span)

        case .LambdaType:
            .markReturnType(.spanAt(node, Slot.LambdaType.ReturnType))

        case .StructDecl:
            .visitAggregate(span, .childOf(node, Slot.StructDecl.Name), .spanAt(node, Slot.StructDecl.Body), .Struct)

        case .UnionDecl:
            .visitAggregate(span, .childOf(node, Slot.UnionDecl.Name), .spanAt(node, Slot.UnionDecl.Body), .Struct)

        case .InterfaceDecl:
            .visitAggregate(span, .childOf(node, Slot.InterfaceDecl.Name), .spanAt(node, Slot.InterfaceDecl.Body), .Interface)

        case .AnonymousStructDecl:
            .addBlock(.openOfAggregate(span, .spanAt(node, Slot.AnonymousStructDecl.Body)), .Struct, span.first, exprLevel: true)

        case .AnonymousUnionDecl:
            .addBlock(.openOfAggregate(span, .spanAt(node, Slot.AnonymousUnionDecl.Body)), .Struct, span.first, exprLevel: true)

        case .EnumDecl:
            .mark(span.first, .TypeDeclStart)
            let type = .spanAt(node, Slot.EnumDecl.Type)
            if type.isValid()
            {
                .mark(.introducerOf(type.first, .SymColon), .BaseClauseColon)
            }

            .addBlock(.openOfAggregate(span, .spanAt(node, Slot.EnumDecl.Body)), .Enum, span.first)

        case .EnumValue:
            .mark(span.first, .EnumValueStart)
            .markInit(.spanAt(node, Slot.EnumValue.Init), .EnumAssign)

        case .SingleVarDecl:
            .visitVariable(node, span, .spanAt(node, Slot.SingleVarDecl.Type), .spanAt(node, Slot.SingleVarDecl.Init), visit.parentBody)

        case .MultiVarDecl:
            .visitVariable(node, span, .spanAt(node, Slot.MultiVarDecl.Type), .spanAt(node, Slot.MultiVarDecl.Init), visit.parentBody)

        case .VarDeclDestructuring:
            .visitVariable(node, span, {}, .spanAt(node, Slot.VarDeclDestructuring.Init), visit.parentBody)
            .markPattern(.model.nextCode(span.first), isStatement: true)

        case .AliasDecl:
            .visitAlias(node, span)

        case .IfStmt:
            .visitIf(node, span, .childOf(node, Slot.IfStmt.Then), .childOf(node, Slot.IfStmt.Else), isChain: true)

        case .IfVarDecl:
            .visitIf(node, span, .childOf(node, Slot.IfVarDecl.Then), .childOf(node, Slot.IfVarDecl.Else), isChain: true)

        case .CompilerIf:
            .visitIf(node, span, .childOf(node, Slot.CompilerIf.Then), .childOf(node, Slot.CompilerIf.Else), isChain: false)

        case .SwitchCaseStmt:
            .visitCase(span.first, .childOf(node, Slot.SwitchCaseStmt.Values), .childOf(node, Slot.SwitchCaseStmt.Where))

        case .CompilerSwitchCase:
            .visitCase(span.first, .childOf(node, Slot.CompilerSwitchCase.Values), 0)

        case .TaggedUnionCase:
            .visitTaggedCase(span)

        case .WhileStmt:
            .visitLoop(span, .childOf(node, Slot.WhileStmt.Body))

        case .WhileVarDecl:
            .visitLoop(span, .childOf(node, Slot.WhileVarDecl.Body))

        case .ForeachStmt:
            .visitLoop(span, .childOf(node, Slot.ForeachStmt.Body))

        case .ForStmt:
            .visitLoop(span, .childOf(node, Slot.ForStmt.Body))

        case .ForCStyleStmt:
            .visitLoop(span, .childOf(node, Slot.ForCStyleStmt.Body))

        case .ParallelForStmt:
            .mark(.nextIf(span.first, .KwdFor), .ControlKeyword)
            .visitLoop(span, .parallelBody(node))

        case .InfiniteLoopStmt:
            .visitLoop(span, .childOf(node, Slot.InfiniteLoopStmt.Body))

        case .WithStmt:
            .visitLoop(span, .childOf(node, Slot.WithStmt.Body))

        case .DeferStmt:
            .visitLoop(span, .childOf(node, Slot.DeferStmt.Body))

        case .ReturnStmt, .BreakStmt, .ScopedBreakStmt, .ContinueStmt,
             .FallThroughStmt, .UnreachableStmt, .FailExpr, .DiscardExpr:
            .mark(span.first, .ControlKeyword)

        case .ErrorManagementExpr:

            // The token is a keyword before the value, or a `!` after it.
            let policy = .anchorOf(node)
            if policy != NoPiece and .model.pieces[policy].kind.isKeyword()
            {
                .mark(policy, .ControlKeyword)
            }

            let handler = .childOf(node, Slot.ErrorManagementExpr.Handler)
            if .tree.kindOf(handler) == .EmbeddedBlock
            {
                .markElseBody(handler, span.first)
            }

        case .ErrorManagementStmt:
            .mark(span.first, .ControlKeyword)
            .markElseBody(.childOf(node, Slot.ErrorManagementStmt.Handler), span.first)

        case .UsingDecl:
            .mark(span.first, .UsingStart)

        case .AssignList:
            if .isPattern(node)
            {
                .markPattern(span.first, isStatement: false)
            }

        case .AssignStmt:
            .visitAssign(node, span)

        case .BinaryExpr, .RelationalExpr, .LogicalExpr:
            .visitBinary(node, span, visit.parent)

        case .MembershipExpr:
            let operator = .markOperator(.spanAt(node, Slot.MembershipExpr.Value), .BinaryOp)
            if .isKind(operator, .KwdNot)
            {
                .mark(.nextIf(operator, .KwdIn), .BinaryOp)
            }

        case .NullCoalescingExpr:
            discard .markOperator(.spanAt(node, Slot.NullCoalescingExpr.Left), .BinaryOp)

        case .UnaryExpr:
            if .spanAt(node, Slot.UnaryExpr.Value).first != span.first
            {
                .mark(span.first, .UnaryOp)
            }

        case .ConditionalExpr:
            let condition = .spanAt(node, Slot.ConditionalExpr.Condition)
            let value     = .spanAt(node, Slot.ConditionalExpr.Then)
            .mark(.afterOperandIf(condition.last, .SymQuestion), .TernaryOp)
            .mark(.afterOperandIf(value.last, .SymColon), .TernaryOp)

        case .CastExpr:
            .visitCast(span)

        case .CallExpr:
            let callee = .spanAt(node, Slot.CallExpr.Callee)
            .mark(.nextIf(callee.isValid() ? callee.last : span.first, .SymLeftParen), .CallOpenParen)

        case .IntrinsicCallExpr:
            let callee = .spanAt(node, Slot.IntrinsicCallExpr.Callee)
            .mark(.nextIf(callee.isValid() ? callee.last : span.first, .SymLeftParen), .CallOpenParen)

        case .IntrinsicCall:
            .mark(.nextIf(span.first, .SymLeftParen), .CallOpenParen)

        case .GenericArgListExpr:
            .markGenericList(.anchorOf(node))

        case .StructInitializerList:
            let what = .spanAt(node, Slot.StructInitializerList.What)
            .markPair(.afterOperandIf(what.last, .SymLeftCurly), .LiteralOpen, .LiteralClose)

        case .TupleType, .ArrayLiteral, .StructLiteral:
            if .isKind(span.first, .SymLeftCurly) or
               .isKind(span.first, .SymLeftBracket) or
               .isKind(span.first, .SymLeftParen)
            {
                .markPair(span.first, .LiteralOpen, .LiteralClose)
                .markTupleComma(span.first)
            }

        case .NamedArgument:
            .mark(.nextIf(span.first, .SymColon), .NamedArgumentColon)

        case .AttributeList:

            // The attributes of a parameter stay before it.
            if visit.parent != .FunctionParamList
            {
                .visitAttributes(span)
                .mark(.spanAt(node, Slot.AttributeList.Body).first, .StmtStart)
            }

        case .AccessModifier:
            let modifier = .anchorOf(node)
            .mark(modifier, .AccessModifier)
            if (.tree.nodes[node].flags & NodeFlag.AccessReadOnly) != 0 and not .isKind(modifier, .KwdReadOnly)
            {
                .mark(.nextIf(modifier, .KwdReadOnly), .AccessModifier)
            }

        case .ScopeStmt:
            .mark(.spanAt(node, Slot.ScopeStmt.Body).first, .StmtStart)

        default:
            break
        }

        return visit.parentBody
    }

    mtd visitFunction(node: NodeId, span: NodeSpan)
    {
        .mark(span.first, .FuncDeclStart)
        .markGenericParams(.childOf(node, Slot.FunctionDecl.Name))
        let params = .spanAt(node, Slot.FunctionDecl.Params)
        if params.isValid()
        {
            let open = .isKind(params.first, .SymLeftParen) ? params.first : .previousIf(params.first, .SymLeftParen)
            .mark(open, .DeclOpenParen)
        }

        .markReturnType(.spanAt(node, Slot.FunctionDecl.ReturnType))
        let bodyNode = .childOf(node, Slot.FunctionDecl.Body)
        let body     = .spanOf(bodyNode)
        let open     = .openOfBody(body)
        if open != NoPiece
        {
            .addBlock(open, .Function, span.first)
        }
        else if body.isValid()
        {
            .mark(.arrowOf(body), .FatArrow)
        }

        .addFunctionBody(span, bodyNode, .childOf(node, Slot.FunctionDecl.ReturnType), closure: false)
    }

    // Returns the `=>` of an expression body.
    mtd const arrowOf(body: NodeSpan)->u32
    {
        return .isKind(body.first, .SymEqualGreater) ? body.first : .introducerOf(body.first, .SymEqualGreater)
    }

    mtd addFunctionBody(span: NodeSpan, bodyNode, returnType: NodeId, closure: bool)
    {
        let bodySpan = .spanOf(bodyNode)
        if not span.isValid() or not bodySpan.isValid()
        {
            return
        }

        var body = FunctionBody{head: span.first, hasReturnType: .spanOf(returnType).isValid(), closure: closure}
        let open = .openOfBody(bodySpan)
        if open != NoPiece and .model.blockOfOpen(open) != null
        {
            body.open = open
            body.last = .model.pieces[open].match
        }
        else
        {
            body.arrow = .arrowOf(bodySpan)
            if body.arrow == NoPiece
            {
                return
            }

            body.last = .withClosers(bodySpan)
        }

        .model.functionBodies.add(body)
    }

    // Marks the commas of a capture list and the parenthesis after it.
    mtd visitCaptures(node: NodeId, span: NodeSpan)
    {
        var captures: NodeSpan
        for child in .childrenOf(node, Slot.ClosureExpr.Captures)
        {
            let other = .spanOf(child)
            if other.isValid()
            {
                captures.first = Math.min(captures.first, other.first)
                captures.last  = captures.last == NoPiece ? other.last : Math.max(captures.last, other.last)
            }
        }

        var close = NoPiece
        if captures.isValid()
        {
            let open = .previousIf(captures.first, .SymPipe)
            close = .nextIf(.withClosers(captures), .SymPipe)
            if open != NoPiece and close != NoPiece
            {
                .markCommas(open, close, .model.pieces[open].depth, .ClosureCaptureComma)
            }
        }
        else
        {
            let open = .model.nextCode(span.first)
            if .isKind(open, .SymPipePipe)
            {
                close = open
            }
            else if .isKind(open, .SymPipe)
            {
                close = .nextIf(open, .SymPipe)
            }
        }

        .mark(.nextIf(close, .SymLeftParen), .DeclOpenParen)
    }

    // Marks the commas at `depth` between two pieces.
    mtd markCommas(open, close, depth: u32, role: Roles)
    {
        for i in open + 1 until close
        {
            let piece = ref .model.pieces[i]
            if piece.kind == .SymComma and piece.depth == depth
            {
                piece.roles |= role
            }
        }
    }

    mtd const openOfAggregate(span, body: NodeSpan)->u32
    {
        let open = .openOfBody(body)
        return open != NoPiece ? open : .openOfHeader(span.first)
    }

    mtd visitAggregate(span: NodeSpan, name: u32, body: NodeSpan, kind: BlockKind)
    {
        .markGenericParams(name)
        .mark(span.first, .TypeDeclStart)
        .addBlock(.openOfAggregate(span, body), kind, span.first)
    }

    mtd visitVariable(node: NodeId, span, type, init: NodeSpan, parentBody: AstKind)
    {
        let isField = parentBody == .AggregateBody
        let isConst = (.tree.nodes[node].flags & NodeFlag.VarConst) != 0
        var start   = span.first

        // A field starts at its `using`, which has no node.
        let previous = isField ? .previousIf(span.first, .KwdUsing) : NoPiece
        if previous != NoPiece
        {
            start = previous
            .model.pieces[span.first].roles &= ~Roles.StmtStart
            .mark(previous, .StmtStart)
        }

        .mark(start, isField ? Roles.FieldDeclStart : isConst ? Roles.ConstDeclStart : Roles.VarDeclStart)
        if type.isValid() and span.isValid()
        {
            // The span of a type starts after its qualifiers.
            let depth = .model.pieces[span.first].depth
            var i     = .model.previousCode(type.first)
            while i != NoPiece and i >= span.first
            {
                if .isKind(i, .SymColon) and .model.pieces[i].depth == depth
                {
                    .mark(i, .DeclColon)
                    break
                }

                i = .model.previousCode(i)
            }
        }

        .markInit(init, .InitAssign)
    }

    mtd visitAlias(node: NodeId, span: NodeSpan)
    {
        var start = span.first
        if span.isValid()
        {
            for i in span.first to span.last where .isKind(i, .KwdAlias)
            {
                start = i
                break
            }
        }

        .mark(start, .AliasDeclStart)
        .markInit(.spanAt(node, Slot.AliasDecl.Target), .InitAssign)
    }

    mtd visitIf(node: NodeId, span: NodeSpan, body, otherwise: NodeId, isChain: bool)
    {
        .mark(span.first, .ControlKeyword)
        let previous = .isKind(span.first, .KwdIf) ? .previousIf(span.first, .KwdElse) : NoPiece
        .mark(previous, .ElseKeyword)
        .markBody(body, span.first)
        .markElseBody(otherwise, span.first)
        if isChain and span.isValid()
        {
            .addBranches(node, previous != NoPiece ? previous : span.first, body, otherwise)
        }
    }

    mtd addBranches(node: NodeId, keyword: u32, body, otherwise: NodeId)
    {
        var chain = .chains[node]
        if chain == NoPiece
        {
            chain = cast(u32, .model.branchChains.count)
            .model.branchChains.add(BranchChain{statement: keyword})
        }

        .addBranch(chain, keyword, body)
        let other = .spanOf(otherwise)
        if not other.isValid()
        {
            return
        }

        if .isElseIf(other)
        {
            .chains[otherwise] = chain
            return
        }

        .addBranch(chain, .previousIf(other.first, .KwdElse), otherwise)
    }

    mtd addBranch(chain, keyword: u32, body: NodeId)
    {
        var branch = Branch{keyword: keyword}
        let open   = .openOfStatement(body, .spanOf(body))
        if open != NoPiece and .model.blockOfOpen(open) != null
        {
            branch.open = open
            branch.last = .model.pieces[open].match
        }

        let index = cast(u32, .model.branches.count)
        let owner = ref .model.branchChains[chain]
        if owner.count == 0
        {
            owner.firstBranch = index
        }
        else
        {
            .model.branches[owner.lastBranch].next = index
        }

        owner.lastBranch = index
        owner.count      += 1
        .model.branches.add(branch)
    }

    mtd visitLoop(span: NodeSpan, body: NodeId)
    {
        .mark(span.first, .ControlKeyword)
        .markBody(body, span.first)
    }

    mtd visitCase(label, list: u32, condition: NodeId)
        where ends .model.caseItems
        where ends .model.caseValues
    {
        .mark(label, .CaseLabel)
        .mark(label, .ControlKeyword)
        let firstItem = cast(u32, .model.caseItems.count)
        var separator = label
        var lastValue = 0_u32
        var header    = NodeSpan{label, label}
        let count     = .tree.list(list).count
        for i in count
        {
            let value = .tree.list(list)[i]
            header = .spanOf(value)
            if not header.isValid()
            {
                break
            }

            // A span can leave out the brackets around the value.
            .model.caseItems.add(.model.nextCode(separator))
            separator = .afterOperand(header.last)
            lastValue = .model.previousCode(separator)
        }

        if condition != 0
        {
            header = .spanOf(condition)
        }

        let items = cast(u32, .model.caseItems.count) - firstItem
        let colon = header.isValid() ? .afterOperandIf(header.last, .SymColon) : NoPiece
        .mark(colon, .CaseColon)
        if colon != NoPiece and items > 1 and items == count
        {
            .model.caseValues.add(CaseValues{label, colon, lastValue, firstItem, items})
        }
        else
        {
            .model.caseItems.resize(firstItem)
        }
    }

    mtd visitTaggedCase(span: NodeSpan)
    {
        .mark(span.first, .StmtStart)
        let depth = .model.pieces[span.first].depth
        for i in span.first + 1 until span.last + 1
        {
            if .isKind(i, .SymColon) and .model.pieces[i].depth == depth
            {
                .mark(i, .TaggedCaseColon)
                return
            }
        }
    }

    mtd visitAssign(node: NodeId, span: NodeSpan)
    {
        .mark(span.first, .AssignStart)
        let left = .spanAt(node, Slot.AssignStmt.Left)
        if .isDestructuring(node)
        {
            .markPattern(left.first, isStatement: true)
        }

        let operator = left.isValid() ? .afterOperand(left.last) : NoPiece
        if operator != NoPiece and isAssignOperator(.model.pieces[operator].kind)
        {
            .mark(operator, .AssignOp)
        }
    }

    mtd visitBinary(node: NodeId, span: NodeSpan, parent: AstKind)
    {
        let left = .spanOf(.tree.slot(node, 0))
        if not left.isValid()
        {
            return
        }

        let operator = .markOperator(left, .BinaryOp)
        let kind     = .tree.kindOf(node)
        if kind == .LogicalExpr
        {
            .mark(operator, .LogicalOp)
            if parent != .LogicalExpr
            {
                .model.logicalExpressions.add(Expression{span.first, span.last, operator})
            }
        }
        else if kind == .BinaryExpr and
                (.isKind(operator, .SymPipe) or
                 .isKind(operator, .SymAmpersand) or
                 .isKind(operator, .SymCircumflex))
        {
            .model.bitwiseExpressions.add(Expression{span.first, span.last, operator})
        }
    }

    mtd visitCast(span: NodeSpan)
    {
        let keyword = .isKind(span.first, .KwdAssume) ? .model.nextCode(span.first) : span.first

        // Modifiers can stand before the parenthesis.
        var open  = .nextIf(keyword, .SymLeftParen)
        var after = .model.nextCode(keyword)
        while open == NoPiece and after != NoPiece and after <= span.last
        {
            open  = .nextIf(after, .SymLeftParen)
            after = .model.nextCode(after)
        }

        if open != NoPiece and .model.pieces[open].match != NoPiece
        {
            .mark(open, .CallOpenParen)
        }
    }

    mtd visitAttributes(span: NodeSpan)
    {
        if .isKind(span.first, .SymAttrStart) and .model.pieces[span.first].match != NoPiece
        {
            let open = ref .model.pieces[span.first]
            .markPair(span.first, .AttrOpen, .AttrClose)
            .markCommas(span.first, open.match, open.depth + 1, .AttrComma)
        }
    }
}

// Returns whether a token closes a bracket.
#[Swag.Inline]
func isCloser(kind: TokenKind)->bool => kind == .SymRightParen or kind == .SymRightBracket or kind == .SymRightCurly

// Returns whether a token gives a variable its storage.
#[Swag.Inline]
func isStorageModifier(kind: TokenKind)->bool => kind == .KwdLate or kind == .KwdTls or kind == .KwdGroupShared or kind == .KwdGlobal

// Returns whether a token assigns its left operand.
private func isAssignOperator(kind: TokenKind)->bool
{
    switch kind
    {
    case .SymEqual, .SymPlusEqual, .SymMinusEqual,
         .SymAsteriskEqual, .SymSlashEqual, .SymPercentEqual:
        return true

    case .SymAmpersandEqual, .SymPipeEqual, .SymCircumflexEqual,
         .SymLowerLowerEqual, .SymGreaterGreaterEqual:
        return true

    default: return false
    }
}
