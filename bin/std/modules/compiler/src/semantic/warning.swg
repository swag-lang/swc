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
        "all", "sema_warn_unreachable_code", "sema_warn_assert_in_test", "sema_warn_redundant_try", "sema_warn_compiler_warning"]

// Sets the level of the warnings that `names` holds, separated by `|`.
//
// The names of the other warnings of `swc` change nothing.
func setWarnings(levels: *WarningLevels, names: string, level: WarningLevel)
{
    for name in Tokenize.split(names, '|'_u8)
    {
        for known, i in KnownWarnings where known == Latin1.trim(name)
        {
            let place = cast(u32, i * 2)
            deref levels = (deref levels & ~(3_u32 << place)) | (cast(u32, cast(u8, level)) << place)
        }
    }
}

// Returns the level of a warning. An attribute that names it wins over one that names all of them.
private func levelOf(levels: WarningLevels, id: DiagnosticId)->WarningLevel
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
    let list    = ref program.units[body.unit].syntax.diagnostics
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

// Returns whether a statement after which nothing runs also looks so, whatever its conditions hold.
private func stopsFlow(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .BreakStmt, .ScopedBreakStmt, .ContinueStmt,
         .ReturnStmt, .UnreachableStmt, .FailExpr, .CallExpr:
        return true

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
        discard warnToken(body, .SemaWarnRedundantTry, node, {"sym", program.names.get(program.symbols[symbol].name)})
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
