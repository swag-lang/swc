#global internal
#global namespace Semantic

// Finds the variables and the results declared `maybe` that can never be null: their readers pay for a test of
// nothing.
//
// Only simple values are proven, by the way they are written: an address, or a name whose type excludes null.

// What is known of a variable declared `maybe` with an initial value.
struct NullContract
{
    name:   NameId      // Its name
    token:  TokenId     // Its declaration
    isKept: bool        // It can receive null, or something else can write it
}

// Returns whether the way a value is written proves that it is not null.
private func isNeverNullAs(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .ParenExpr, .InitializerExpr:
        return isNeverNullAs(body, tree.slot(node, 0))

    case .UnaryExpr:
        return body.operatorOf(node) == .KwdRef

    case .Identifier:

        // The value of this variable is a constant, whatever its type is.
        let local = body.findLocal(body.nameOf(node))
        if local != 0 and body.locals[local - 1].isConstant
        {
            return false
        }

        let errors = body.program.errors
        let facts  = saveFacts(body)
        let value  = evaluateItemQuietly(body, node)
        restoreFacts(body, ref facts)
        let type = body.program.types.plainOf(value.type)
        let kind = body.kindOf(type)
        return value.isValue() and
               not value.isKnown() and
               body.program.errors == errors and
               not body.program.types.allowsNull(value.type) and
               not body.program.types.allowsNull(type) and
               (TypeTable.isAddress(kind) or kind == .Interface or kind == .Slice or kind == .String) and
               kind != .Null

    default:
        return false
    }
}

// Follows a variable that has just been declared with its type and an initial value.
func followContract(body: *Body, token: TokenId, type: TypeId, init: NodeId)
{
    if body.expansion == 0 and
       not body.isLooking and
       not body.isDeferring and
       body.isFunction and
       body.program.types.allowsNull(type)
    {
        body.contracts.add({body.program.nameOf(body.unit, token), token, not isNeverNullAs(body, init)})
    }
}

// Follows a write to what `target` names. The value is 0 when it is not a simple one, or for the address itself.
func writeContract(body: *Body, target, value: NodeId)
{
    let tree = body.tree()
    if body.contracts.isEmpty() or tree.kindOf(target) != .Identifier
    {
        return
    }

    let local = body.findLocal(body.nameOf(target))
    let token = local == 0 ? NoToken : body.locals[local - 1].token
    for ref known, i in body.contracts where known.token == token and not known.isKept
    {
        let isKept = value == 0 or not isNeverNullAs(body, value)
        body.contracts[i].isKept = isKept
        break
    }
}

// Follows the value of a `return`.
func returnContract(body: *Body, value: NodeId)
{
    if not body.returnsNull and body.program.types.allowsNull(body.returnType)
    {
        body.returnsNull = body.isDeferring or not isNeverNullAs(body, value)
        body.returnsAny  = true
    }
}

// Keeps every `maybe` seen until now, since code that another configuration selects can need it.
func keepContracts(body: *Body)
{
    body.returnsNull = true
    for ref known in body.contracts
    {
        known.isKept = true
    }
}

// Reports what is declared `maybe` for nothing at the end of a function without errors.
func reportContracts(body: *Body, info: FunctionInfo)
    where ends body.unused
{
    let program = body.program
    if program.errors != body.hadErrors or info.bindings != 0
    {
        return
    }

    let tree    = program.treeOf(info.unit)
    let isOwned = info.kind == .Normal and
                  info.symbol != 0 and
                  tree.kindOf(info.node) == .FunctionDecl and
                  tree.node(info.node).flags & (NodeFlag.FuncImpl | NodeFlag.FuncFallible) == 0
    if isOwned and body.returnsAny and not body.returnsNull
    {
        let symbol = deref ref program.symbols[info.symbol]
        program.reportToken(symbol.unit, .SemaErrNullableReturnContract, symbol.token)
        body.unused.add(UnusedName{.SemaErrNullableReturnContract, symbol.unit, symbol.token, symbol.name})
    }

    for item in body.contracts where not item.isKept
    {
        program.reportToken(body.unit, .SemaErrNullableLocalContract, item.token, {"sym", program.names.get(item.name)})
        body.unused.add(UnusedName{.SemaErrNullableLocalContract, body.unit, item.token, item.name})
    }
}
