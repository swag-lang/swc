#global internal
#global namespace Semantic

using Core

// Names what a `Swag.Warning` attribute does to a warning.
enum WarningLevel: u8
{
    Unset       // No attribute decides
    Disable     // It is not reported
    Warning     // It is reported as a warning
    Error       // It is reported as an error
}

// Holds the levels that the attributes around a declaration give, two bits for each name of
// [[Compiler.Semantic.KnownWarnings]].
alias WarningLevels = u32

// The warnings of the language. The first name stands for all of them.
private const KnownWarnings =
    [
        "all", "sema_warn_unreachable_code", "sema_warn_assert_in_test", "sema_warn_redundant_try", "sema_warn_compiler_warning", "sanity_warn_possible_use_after_free", "sema_warn_leading_dot_after_call"]

// Sets the level of the warnings that `names` holds, separated by `|`.
//
// Other names change nothing.
func setWarnings(levels: *WarningLevels, names: string, level: WarningLevel)
{
    for name in Tokenize.splitAny(names, ['|', ','])
    {
        for known, i in KnownWarnings where known == Latin1.trim(name)
        {
            let place = cast(u32, i * 2)
            deref levels = (deref levels & ~(3_u32 << place)) | (cast(u32, cast(u8, level)) << place)
        }
    }
}

// Sets the levels that the options of a build state. A name wins over `all`, whichever list holds it.
func setWarnings(levels: *WarningLevels, options: *const Swag.Build.Warnings)
{
    setWarnings(levels, options.asErrors orelse "", .Error)
    setWarnings(levels, options.asWarnings orelse "", .Warning)
    setWarnings(levels, options.disabled orelse "", .Disable)
}

// Returns the first name of a list, separated by `|`, that is no warning, or nothing.
func findUnknownWarning(names: string)->string
{
    for name in Tokenize.splitAny(names, ['|', ','])
    {
        let own = Latin1.trim(name)
        if own.count and Slice.findLinear(cast([..] const string, KnownWarnings), own) == Swag.U64.Max
        {
            return own
        }
    }

    return ""
}

// Returns the warning that a mistyped name probably means, or nothing.
func suggestWarning(name: string)->string
{
    var search = NameSearch{text: name}
    for known in KnownWarnings
    {
        search.add(known)
    }

    return search.result()
}

// Returns the level of a warning. An attribute that names it wins over one that names all of them.
func levelOf(levels: WarningLevels, id: DiagnosticId)->WarningLevel
{
    let name = id.name()
    for known, i in KnownWarnings where known == name
    {
        let own  = (levels >> cast(u32, i * 2)) & 3
        let bits = own != 0 ? own : levels & 3
        return bits == 1 ? .Disable : bits == 3 ? .Error : .Warning
    }

    return .Warning
}

// Reports a warning over the token of a node as the attributes around it ask. Returns whether it was
// reported.
func warnToken(body: *Body, id: DiagnosticId, node: NodeId, args: Argument...)->bool
{
    let token = body.tree().node(node).token
    return warnBetween(body, id, token, token, args)
}

private func warnBetween(body: *Body, id: DiagnosticId, first, last: TokenId, args: Argument...)->bool
{
    let program = body.program
    let level   = levelOf(body.warnings, id)
    let list    = program.units[body.unit].diagnostics()
    let count   = list.items.count
    if level == .Disable
    {
        return false
    }

    let tokens = ref program.units[body.unit].syntax.tokens
    let start  = tokens.items[first].start
    program.reportAt(body.unit, id, start, tokens.items[last].start + tokens.lengthOf(last) - start, args)
    if list.items.count == count
    {
        return false
    }

    if level == .Error
    {
        list.promoteLast()
        program.errors += 1
    }

    return true
}

// A call on the line after a new local can look like it uses the local.
func warnLostCall(body: *Body, previous, node: NodeId)
{
    let tree = body.tree()
    if tree.kindOf(node) != .CallExpr or tree.kindOf(previous) != .SingleVarDecl or
       body.expansion != 0 or body.isInferring or not body.subjects.isEmpty()
    {
        return
    }

    let callee = tree.child(node, Slot.CallExpr.Callee)
    let init   = insideParens(tree, tree.child(previous, Slot.SingleVarDecl.Init))
    if tree.kindOf(callee) != .AutoMemberAccessExpr or tree.childList(node, Slot.CallExpr.Arguments).count != 0 or
       tree.kindOf(init) != .CallExpr or tree.kindOf(tree.child(init, Slot.CallExpr.Callee)) != .AutoMemberAccessExpr or
       tree.child(previous, Slot.SingleVarDecl.Type) != 0 or tree.node(previous).flags & NodeFlag.VarConst
    {
        return
    }

    let self = body.findReceiver()
    if self == 0
    {
        return
    }

    let program = body.program
    let token   = tree.child(previous, Slot.SingleVarDecl.Name)
    if token == NoToken
    {
        return
    }

    let local = body.findLocal(program.nameOf(body.unit, token))
    if local == 0 or body.locals[local - 1].token != token or
       not isNextCallLine(ref program.units[body.unit], tree.node(previous).token, tree.node(callee).token)
    {
        return
    }

    let member = body.nameOf(tree.child(callee, Slot.AutoMemberAccessExpr.Name))
    if hasStandaloneMethod(body, body.locals[self - 1].value.type, member) and
       hasStandaloneMethod(body, body.locals[local - 1].value.type, member)
    {
        let name = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
        discard warnBetween(body, .SemaWarnLeadingDotAfterCall, tree.node(callee).token, tree.node(name).token,
                            {"sym", program.names.get(member)}, {"value", program.names.get(body.locals[local - 1].name)})
    }
}

// This only needs the declaration of a direct method on a non-null pointer. Both calls
// can be statements, and neither needs an argument or a choice between overloads.
private func hasStandaloneMethod(body: *Body, subject: TypeId, name: NameId)->bool
{
    let program = body.program
    let pointer = body.typeOf(subject)
    if pointer.kind != .Pointer or pointer.flags & .Maybe or body.kindOf(pointer.element) != .Struct
    {
        return false
    }

    let owner = scopeOfType(program, pointer.element)
    let found = owner == 0 ? 0_u32 : findOwned(body, owner, name)
    let symbol = ref program.symbols[found]
    if found == 0 or symbol.kind != .Function or symbol.parent != owner or symbol.next != 0 or program.find(owner, name) != found
    {
        return false
    }

    let method = program.function(symbol.index)
    if method.kind != .Normal or method.node == 0 or not method.isMethod or method.receiver != pointer.element or
       method.generic != 0 or method.hasConstraints or
       method.attributes.flags & (AttributeFlags.Macro | .Mixin | .Compiler)
    {
        return false
    }

    let tree  = program.treeOf(method.unit)
    let flags = tree.node(method.node).flags
    let list  = tree.child(method.node, Slot.FunctionDecl.Params)
    if flags & NodeFlag.FuncFallible or not (flags & NodeFlag.FuncConst) and pointer.flags & .Const or
       tree.listOf(list, 0).count != 0
    {
        return false
    }

    let result = tree.child(method.node, Slot.FunctionDecl.ReturnType)
    return method.attributes.flags & .Discardable or
           result == 0 and not (flags & NodeFlag.FuncShort) or
           result != 0 and program.tokenKind(method.unit, tree.node(result).token) == .TypeVoid or
           method.signatureState == .Done and method.returnType == Native.Void
}

// These statements occupy consecutive lines with the same indentation. A blank
// line or a comment separates them, and a multiline initializer has its own layout.
private func isNextCallLine(unit: *const SourceUnit, declaration, dot: TokenId)->bool
{
    let tokens = ref unit.syntax.tokens
    if declaration >= dot or tokens.items[dot - 1].kind != .SymRightParen or not (tokens.items[dot].flags & .EolBefore)
    {
        return false
    }

    let source  = unit.source
    let bytes   = source.start()
    let first   = tokens.items[declaration].start
    let last    = tokens.items[dot - 1].start + 1
    let next    = tokens.items[dot].start
    let content = source.slice(first, last - first)
    if Utf8.contains(content, "\r") or Utf8.contains(content, "\n")
    {
        return false
    }

    var start = first
    while start != 0 and (bytes[start - 1] == ' '_u8 or bytes[start - 1] == '\t'_u8)
    {
        start -= 1
    }

    if start != 0 and bytes[start - 1] != '\r'_u8 and bytes[start - 1] != '\n'_u8
    {
        return false
    }

    var end = last
    while end < next and (bytes[end] == ' '_u8 or bytes[end] == '\t'_u8)
    {
        end += 1
    }

    if bytes[end] == '\r'_u8
    {
        end += 1
        if bytes[end] == '\n'_u8
        {
            end += 1
        }
    }
    else if bytes[end] == '\n'_u8
    {
        end += 1
    }
    else
    {
        return false
    }

    return source.slice(start, first - start) == source.slice(end, next - end)
}

// Reports the statement `next`, which follows `last` in a block and never runs.
func warnUnreachable(body: *Body, last, next: NodeId)
{
    if not stopsFlow(body, last)
    {
        return
    }

    // A variable is shown with its keyword and its value.
    let tree = body.tree()
    var first, finish = 0_u32
    body.program.extentOf(body.unit, next, ref first, ref finish)
    if tree.kindOf(next) == .SingleVarDecl or tree.kindOf(next) == .MultiVarDecl
    {
        let word = first != 0 ? body.program.tokenKind(body.unit, first - 1) : TokenKind.Invalid
        first -= word == .KwdLet or word == .KwdVar or word == .KwdConst ? 1 : 0
        for i in 1_u32 to 2 where tree.slot(next, i) != 0
        {
            var start, stop = 0_u32
            body.program.extentOf(body.unit, tree.slot(next, i), ref start, ref stop)
            finish = Math.max(finish, stop)
        }
    }

    if warnBetween(body, .SemaWarnUnreachableCode, first, finish)
    {
        body.report(.SemaNoteFlowStopsHere, last)
    }
}

// Notes how the code can leave a block whose end must not be reached, from the outer statement to the inner one.
func noteFallthrough(body: *Body, block: NodeId)
{
    var node    = lastStatement(body, block)
    var isNoted = false
    for
    {
        let exit = findExit(body, node)
        if exit.node == 0
        {
            break
        }

        if exit.note == .SemaNoteSwitchMissContinues
        {
            body.program.reportToken(body.unit, exit.note, body.tree().node(exit.node).token)
        }
        else
        {
            body.report(exit.note, exit.node)
        }

        isNoted = true
        if exit.next == 0
        {
            return
        }

        node = lastStatement(body, exit.next)
    }

    if not isNoted
    {
        body.report(.SemaNoteFunctionContinues, node)
    }
}

// Tells how the code goes past a statement.
private struct FlowExit
{
    note: DiagnosticId     // What to say
    node: NodeId           // Where, or zero when the statement just ends
    next: NodeId           // Statement whose end is reached then, or zero
}

private func findExit(body: *Body, node: NodeId)->FlowExit
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    switch kind
    {
    case .ScopeStmt:
        let name = body.program.nameOf(body.unit, tree.child(node, Slot.ScopeStmt.Name))
        return {.SemaNoteFunctionContinues, findBreak(body, tree.child(node, Slot.ScopeStmt.Body), name), 0}

    case .IfStmt:
        let other = tree.child(node, Slot.IfStmt.Else)
        let first = tree.child(node, Slot.IfStmt.Condition)
        return continues(body, other) ? {.SemaNoteConditionFalseContinues, first, other} : {.SemaNoteConditionTrueContinues, first, tree.child(node, Slot.IfStmt.Then)}

    case .IfVarDecl:
        let other = tree.child(node, Slot.IfVarDecl.Else)
        let first = tree.child(node, Slot.IfVarDecl.Var)
        return continues(body, other) ? {.SemaNoteBindingMissContinues, first, other} : {.SemaNoteBindingMatchContinues, first, tree.child(node, Slot.IfVarDecl.Then)}

    case .SwitchStmt:
        let open = findOpenCase(body, node)
        if open != 0
        {
            return {.SemaNoteSwitchCaseContinues, open, tree.child(open, Slot.SwitchCaseStmt.Body)}
        }

        // A `default` can go on in the tests that follow it, which can all fail.
        let resumed = isCompleteSwitch(body, node) ? lastFallThrough(body, node) : 0_u32
        return resumed != 0 ? {.SemaNoteFunctionContinues, resumed, 0} : {.SemaNoteSwitchMissContinues, node, 0}

    case .WhileStmt where not isTrueLiteral(body, tree.child(node, Slot.WhileStmt.Condition)):
        return {.SemaNoteConditionFalseContinues, tree.child(node, Slot.WhileStmt.Condition), 0}

    case .WhileVarDecl:
        return {.SemaNoteBindingMissContinues, tree.child(node, Slot.WhileVarDecl.Var), 0}

    case .ForCStyleStmt where tree.child(node, Slot.ForCStyleStmt.Condition) != 0:
        return {.SemaNoteConditionFalseContinues, tree.child(node, Slot.ForCStyleStmt.Condition), 0}

    case .WhileStmt:
        return {.SemaNoteLoopBreakContinues, findBreak(body, tree.child(node, Slot.WhileStmt.Body), 0), 0}

    case .InfiniteLoopStmt:
        return {.SemaNoteLoopBreakContinues, findBreak(body, tree.child(node, Slot.InfiniteLoopStmt.Body), 0), 0}

    case .ForCStyleStmt:
        return {.SemaNoteLoopBreakContinues, findBreak(body, tree.child(node, Slot.ForCStyleStmt.Body), 0), 0}

    case .ForStmt:
        return {.SemaNoteLoopFinishesContinues, tree.child(node, Slot.ForStmt.What), 0}

    case .ForeachStmt:
        return {.SemaNoteLoopFinishesContinues, tree.child(node, Slot.ForeachStmt.What), 0}

    default:
        return {}
    }
}

// Returns the last statement of nested blocks, or the block when it is empty.
private func lastStatement(body: *Body, block: NodeId)->NodeId
{
    let tree = body.tree()
    var node = block
    for
    {
        switch tree.kindOf(node)
        {
        case .EmbeddedBlock, .SwitchCaseBody:
            let statements = tree.listOf(node, 0)
            if statements.count == 0
            {
                return node
            }

            node = statements[statements.count - 1]

        case .AttributeList:
            node = tree.child(node, Slot.AttributeList.Body)

        case .ScopeStmt where tree.child(node, Slot.ScopeStmt.Name) == NoToken:
            node = tree.child(node, Slot.ScopeStmt.Body)

        default:
            return node
        }
    }
}

// Returns the first case of a `switch` that the code after it can follow, or zero.
private func findOpenCase(body: *Body, node: NodeId)->NodeId
{
    let tree = body.tree()
    for child in tree.childList(node, Slot.SwitchStmt.Cases)
    {
        let inner = tree.child(child, Slot.SwitchCaseStmt.Body)
        if findBreak(body, inner, 0) != 0 or continues(body, inner)
        {
            return child
        }
    }

    return 0
}

// Returns whether the code can go past a statement, as far as its form tells.
private func continues(body: *Body, block: NodeId)->bool
{
    if block == 0
    {
        return true
    }

    let tree = body.tree()
    let node = lastStatement(body, block)
    switch tree.kindOf(node)
    {
    case .ReturnStmt, .UnreachableStmt, .FailExpr, .ContinueStmt,
         .BreakStmt, .ScopedBreakStmt, .FallThroughStmt:
        return false

    case .IntrinsicCall, .IntrinsicCallExpr:
        return stopsFlow(body, node) == false

    case .CallExpr:
        return not callsNoReturn(body, tree.child(node, Slot.CallExpr.Callee))

    case .IfStmt:
        return continues(body, tree.child(node, Slot.IfStmt.Then)) or continues(body, tree.child(node, Slot.IfStmt.Else))

    case .IfVarDecl:
        return continues(body, tree.child(node, Slot.IfVarDecl.Then)) or continues(body, tree.child(node, Slot.IfVarDecl.Else))

    case .SwitchStmt:
        return findOpenCase(body, node) != 0 or
               not isCompleteSwitch(body, node) and
               not body.wholeSwitches.contains(node)

    case .ScopeStmt, .InfiniteLoopStmt, .WhileStmt, .WhileVarDecl, .ForCStyleStmt:
        return findExit(body, node).node != 0

    default:
        return true
    }
}

private func isTrueLiteral(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    return tree.kindOf(node) == .BoolLiteral and body.program.tokenText(body.unit, tree.node(node).token) == "true"
}

// Returns whether a callee is the name of a function that never comes back.
private func callsNoReturn(body: *Body, callee: NodeId)->bool
{
    let tree = body.tree()
    if tree.kindOf(callee) != .Identifier
    {
        return false
    }

    let symbol = findSymbol(body, body.program.nameOf(body.unit, tree.node(callee).token))
    return symbol != 0 and
           body.program.symbols[symbol].kind == .Function and
           body.program.function(body.program.symbols[symbol].index).attributes.flags & .NoReturn != .Zero
}

// Returns the last `fallthrough` of the sections of a `switch`, or zero.
private func lastFallThrough(body: *Body, node: NodeId)->NodeId
{
    let tree  = body.tree()
    var found = 0_u32
    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children
    {
        let kind = tree.kindOf(child)
        if kind == .FallThroughStmt
        {
            found = child
        }
        else if kind != .SwitchStmt
        {
            let inner = lastFallThrough(body, child)
            found = inner != 0 ? inner : found
        }
    }

    return found
}

// Returns the first `break` that leaves the loop around `node`, or the scope `name`, or zero.
private func findBreak(body: *Body, node: NodeId, name: NameId)->NodeId
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .BreakStmt:       return name == 0 ? node : 0
    case .ScopedBreakStmt: return name != 0 and body.program.nameOf(body.unit, tree.child(node, Slot.ScopedBreakStmt.Name)) == name ? node : 0

    // Theirs do not leave this one.
    case .InfiniteLoopStmt, .WhileStmt, .WhileVarDecl, .ForStmt, .ForCStyleStmt, .ForeachStmt, .SwitchStmt where name == 0: return 0
    default: break
    }

    var children = body.program.takeList()
    defer body.program.giveList(#move children)
    tree.children(node, ref children)
    for child in children
    {
        let found = findBreak(body, child, name)
        if found != 0
        {
            return found
        }
    }

    return 0
}

// Returns whether a statement after which nothing runs also looks so, whatever its conditions hold.
private func stopsFlow(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .BreakStmt, .ScopedBreakStmt, .ContinueStmt,
         .ReturnStmt, .UnreachableStmt, .FailExpr, .CallExpr:
        return true

    // The other ones come back.
    case .IntrinsicCall, .IntrinsicCallExpr: return IntrinsicKind.fromName(body.program.tokenText(body.unit, tree.node(node).token)) == .Panic
    case .IfStmt:        return tree.child(node, Slot.IfStmt.Else) != 0
    case .IfVarDecl:     return tree.child(node, Slot.IfVarDecl.Else) != 0
    case .AttributeList: return stopsFlow(body, tree.child(node, Slot.AttributeList.Body))
    case .ScopeStmt:     return tree.child(node, Slot.ScopeStmt.Name) == NoToken
    case .EmbeddedBlock: return true
    case .SwitchStmt:    return isCompleteSwitch(body, node)
    default:             return false
    }
}

// Reports `Swag.assert` written in a `#test`, whose checks must always run.
func warnAssertInTest(body: *Body, node: NodeId)
{
    if body.function != NoValue and body.program.function(body.function).kind == .Test
    {
        discard warnToken(body, .SemaWarnAssertInTest, node)
    }
}

// Reports a `try` in a function where every failure already goes to the caller.
func warnRedundantTry(body: *Body, node: NodeId)
{
    let program = body.program
    if body.propagates and body.errors.count == body.errorStart and not body.isInferring
    {
        let symbol = program.function(body.function).symbol
        discard warnToken(body, .SemaWarnRedundantTry, node, {"sym", program.simpleName(symbol)})
    }
}

// Returns whether a `switch` has a section for every value.
private func isCompleteSwitch(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    if tree.node(node).modifiers & NodeModifier.Complete != 0
    {
        return true
    }

    for child in tree.childList(node, Slot.SwitchStmt.Cases) where body.operatorOf(child) == .KwdDefault
    {
        return true
    }

    return false
}
