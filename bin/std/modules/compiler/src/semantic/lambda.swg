#global internal
#global namespace Semantic

using Core

// Holds the function made from a function value.
//
// The code around can be checked several times, and always reaches the same function.
struct Lambda
{
    function: u32        // The function
    outer:    u32        // Function that holds the value, or `NoValue`
    type:     TypeId     // Its type, whose result is unknown when the body tells it
    number:   u32        // Number of the macro that holds the value
    previous: u32        // Another one made from the same node plus one, or zero
}

// Returns the body of a declared function or of a function value.
func bodyOf(program: *const Program, info: FunctionInfo)->NodeId
{
    let tree = program.treeOf(info.unit)
    return tree.child(info.node, info.isLambda ? bodySlot(tree, info.node) : cast(u32, Slot.FunctionDecl.Body))
}

// Returns the type of the result that a function states, or zero.
func resultNodeOf(program: *const Program, info: FunctionInfo)->NodeId
{
    let tree = program.treeOf(info.unit)
    return tree.child(info.node, info.isLambda ? resultSlot(tree, info.node) : cast(u32, Slot.FunctionDecl.ReturnType))
}

// Evaluates `func(x) => x + 1`, whose parameters and result can come from the expected type.
func evaluateLambda(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let flags   = tree.node(node).flags
    if tree.kindOf(node) == .ClosureExpr
    {
        return body.unsupported(node, "a closure")
    }

    let wanted   = deref body.typeOf(expected)
    let hasGoal  = wanted.kind == .Function
    let children = tree.childList(node, paramsSlot(tree, node))
    var inner    = openConstant(body)
    let isRight  = hasGoal ? checkCount(body, node, children, wanted.count) : true
    var params: Array!{Parameter}
    var isWrong  = not isRight
    for child, i in children where isRight
    {
        let isGiven = hasGoal and i < wanted.count
        let isOwn   = not isGiven or tree.child(child, Slot.LambdaParam.Type) != 0
        let param   = readParam(ref inner, child, isOwn ? statedNode(tree, children, i) : 0_u32, isGiven ? program.types.paramOf(expected, i) : Native.Invalid)
        isWrong = isWrong or param.type == Native.Invalid
        params.add(param)
    }

    // A short function whose result nothing states has the type of its value.
    let resultNode = tree.child(node, resultSlot(tree, node))
    let isShort    = tree.kindOf(tree.child(node, bodySlot(tree, node))) != .EmbeddedBlock
    let isInferred = resultNode == 0 and isShort and not (hasGoal and wanted.element != Native.Invalid)
    let result     = resultNode != 0 ? resolveType(ref inner, resultNode) : hasGoal ? wanted.element : Native.Void
    closeConstant(body, ref inner)
    completeType(program, result)
    if isWrong or result == Native.Invalid and not isInferred
    {
        return Operand.error()
    }

    let isFallible = flags & NodeFlag.FuncFallible != 0
    let known      = typeOfParams(program, params.toSlice(), Native.Invalid, isFallible, body)
    let index      = lambdaFor(body, node, params.toSlice(), isInferred ? Native.Invalid : result, isInferred, isFallible, known)
    let returned   = returnTypeOf(body, index, node)
    if returned == Native.Invalid
    {
        return Operand.error()
    }

    return {kind: .Function, type: typeOfParams(program, params.toSlice(), returned, isFallible, body), first: targetOf(program, index)}
}

// Returns whether a function value without all of its types has as many parameters as expected.
private func checkCount(body: *Body, node: NodeId, children: [..] const NodeId, count: u64)->bool
{
    let tree  = body.tree()
    var isSet = true
    for child, i in children
    {
        isSet = isSet and (statedNode(tree, children, i) != 0 or tree.child(child, Slot.LambdaParam.Default) != 0)
    }

    // The conversion tells what differs when every type is stated.
    let isRight = isSet or children.count == count
    if not isRight
    {
        discard body.rejectToken(.SemaErrLambdaParameterCount, node, {"value", Format.toString("%", children.count)}, {"count", Format.toString("%", count)})
    }

    return isRight
}

// Returns the type that a parameter states, or zero. `x, y: s32` gives one type to both.
private func statedNode(tree: *const SyntaxTree, children: [..] const NodeId, index: u64)->NodeId
{
    for i in index until children.count
    {
        let type = tree.child(children[i], Slot.LambdaParam.Type)
        if type != 0 or tree.child(children[i], Slot.LambdaParam.Default) != 0
        {
            return type
        }
    }

    return 0
}

private func readParam(body: *Body, node, typeNode: NodeId, given: TypeId)->Parameter
{
    let tree  = body.tree()
    let token = tree.node(node).token
    var param = Parameter{token: token, init: tree.child(node, Slot.LambdaParam.Default)}
    param.name     = tree.node(node).flags & NodeFlag.LambdaParamNamed != 0 ? parameterName(body, token) : 0
    param.typeNode = typeNode
    if param.typeNode != 0
    {
        param.type = resolveType(body, param.typeNode)
    }
    else if given != Native.Invalid
    {
        param.type = given
    }
    else if param.init != 0
    {
        param.type = settle(body, valueOfType(body, evaluate(body, param.init)), param.init).type
    }
    else
    {
        discard body.rejectToken(.SemaErrLambdaParameterTypeNotInferred, node)
    }

    completeType(body.program, param.type)
    param.isVariadic = body.kindOf(param.type) == .Variadic
    return param
}

private func typeOfParams(program: *Program, params: [..] const Parameter, result: TypeId, isFallible: bool, body: *const Body)->TypeId
{
    var types:    Array!{TypeId}
    var names:    Array!{NameId}
    var defaults: Array!{u32}
    var hasNames, hasDefaults: bool
    for ref param in params
    {
        types.add(param.type)
        names.add(param.name)
        defaults.add(param.init)
        hasNames    = hasNames or param.name != 0
        hasDefaults = hasDefaults or param.init != 0
    }

    defaults.add(body.unit)
    defaults.add(body.parent)
    return program.types.functionOf(types.toSlice(),
                                    result,
                                    isFallible ? .Fail : .Zero,
                                    hasNames ? names.toSlice() : [],
                                    hasDefaults ? defaults.toSlice() : [])
}

// Returns the function of a function value, which is added the first time.
private func lambdaFor(body: *Body, node: NodeId, params: [..] const Parameter, result: TypeId, isInferred, isFallible: bool, type: TypeId)->u32
{
    let program = body.program
    let key     = (cast(u64, body.unit) << 32) | node
    let place   = program.lambdaPlaces.tryFind(key)
    var next    = place != null ? place.value : 0_u32
    let last    = next
    while next != 0
    {
        let known = program.lambdas[next - 1]
        let info  = program.function(known.function)
        if known.outer == body.function and
           known.number == program.expansion and
           known.type == type and
           (isInferred ? info.isInferred : info.returnType == result)
        {
            return known.function
        }

        next = known.previous
    }

    let container = body.function == NoValue ? body.parent : blockSymbol(body)
    let symbol    = cast(u32, program.symbols.count)
    let function  = addFunction(program, {
        kind: .Normal,
        signatureState: .Done,
        isInferred: isInferred,
        isFallible: isFallible,
        isLazy: true,
        isLambda: true,
        symbol: symbol,
        container: container,
        unit: body.unit,
        node: node,
        before: firstNode(body.tree(), node) - 1,
        receiver: body.receiver,
        firstParam: cast(u32, program.params.count),
        paramCount: cast(u32, params.count),
        returnType: result,
        attributes: {checks: body.checks, warnings: body.warnings}})
    program.params.add(params)
    program.symbols.add(Symbol{
        kind: .Function,
        state: .Done,
        name: program.names.intern("func"),
        token: body.tree().node(node).token,
        unit: body.unit,
        node: node,
        parent: container,
        index: function})
    captureNames(body, node, container)
    program.lambdas.add(Lambda{function, body.function, type, program.expansion, last})
    if let place = program.lambdaPlaces.tryFind(key)
    {
        place.value = cast(u32, program.lambdas.count)
    }
    else
    {
        program.lambdaPlaces.add(key, cast(u32, program.lambdas.count))
    }

    return function
}

// Returns what the parentheses around an expression hold.
func insideParens(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var result = node
    while tree.kindOf(result) == .ParenExpr
    {
        result = tree.slot(result, 0)
    }

    return result
}

// Returns the first node of an expression, whose nodes all follow each other.
private func firstNode(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var result = node
    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where child != 0
    {
        result = Math.min(result, firstNode(tree, child))
    }

    return result
}

private func paramsSlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.Params) : cast(u32, Slot.FunctionExpr.Params)
}

private func resultSlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.ReturnType) : cast(u32, Slot.FunctionExpr.ReturnType)
}

private func bodySlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.Body) : cast(u32, Slot.FunctionExpr.Body)
}

// ------------------------------------------------------------------------------------------------
// Overloads

// Returns whether a function value can have a type, from what it states only.
func fitsLambda(body: *Body, outer: NodeId, type: TypeId)->bool
{
    let tree     = body.tree()
    let node     = insideParens(tree, outer)
    let record   = deref body.typeOf(type)
    let children = tree.childList(node, paramsSlot(tree, node))
    if record.kind != .Function or children.count != record.count
    {
        return false
    }

    let isFallible = tree.node(node).flags & NodeFlag.FuncFallible != 0
    if isFallible and not (record.flags & .Fail) or tree.kindOf(node) == .ClosureExpr
    {
        return false
    }

    for child, i in children
    {
        let stated = statedType(body, tree.child(child, Slot.LambdaParam.Type))
        if stated != Native.Invalid and stated != body.program.types.paramOf(type, i)
        {
            return false
        }
    }

    let result = statedType(body, tree.child(node, resultSlot(tree, node)))
    return result == Native.Invalid or result == record.element
}

// Returns whether a function value states that it can fail as a type does. Any other expression does not matter.
func isExactLambda(body: *Body, outer: NodeId, type: TypeId)->bool
{
    let node = insideParens(body.tree(), outer)
    let kind = body.tree().kindOf(node)
    if kind != .FunctionExpr and kind != .ClosureExpr
    {
        return false
    }

    let isFallible = body.tree().node(node).flags & NodeFlag.FuncFallible != 0
    return isFallible == cast(bool, body.typeOf(type).flags & .Fail)
}

// Returns whether an expression is a function value.
func isLambda(body: *Body, node: NodeId)->bool
{
    let kind = node == 0 ? AstKind.Invalid : body.tree().kindOf(insideParens(body.tree(), node))
    return kind == .FunctionExpr or kind == .ClosureExpr
}

// Returns the types that a function value states for its parameters, then for its result, or `Invalid`.
func statedTypes(body: *Body, outer: NodeId)->Array!{TypeId}
{
    let tree     = body.tree()
    let node     = insideParens(tree, outer)
    let children = tree.childList(node, paramsSlot(tree, node))
    var result: Array!{TypeId}
    for i in children.count
    {
        result.add(statedType(body, statedNode(tree, children, i)))
    }

    result.add(statedType(body, tree.child(node, resultSlot(tree, node))))
    return result
}

// Returns the type that a node names, or `Invalid`, without any message.
private func statedType(body: *Body, node: NodeId)->TypeId
{
    if node == 0
    {
        return Native.Invalid
    }

    let tried  = beginAttempt(body.program)
    let result = resolveType(body, node)
    endAttempt(body.program, tried)
    return result
}

// ------------------------------------------------------------------------------------------------
// Calls

// Returns the function that states what a function value expects, for the call of `node`.
func describeCallee(body: *Body, target: Operand, node: NodeId)->u32
{
    let program = body.program
    let types   = ref program.types
    let record  = deref types.get(target.type)
    let tree    = body.tree()
    var named   = node
    while tree.kindOf(named) == .MemberAccessExpr
    {
        named = tree.child(named, Slot.MemberAccessExpr.Name)
    }

    // The messages name the variable that holds the value.
    let isName = tree.kindOf(named) == .Identifier
    let local  = isName and named == node ? body.findLocal(body.nameOf(named)) : 0_u32
    var info   = FunctionInfo{
        kind: .Prototype,
        signatureState: .Done,
        isFallible: record.flags & .Fail != .Zero,
        symbol: cast(u32, program.symbols.count),
        container: body.parent,
        unit: body.unit,
        node: node,
        firstParam: cast(u32, program.params.count),
        paramCount: cast(u32, record.count),
        returnType: record.element,
        target: NoValue}
    program.symbols.add(Symbol{
        kind: .Function,
        state: .Done,
        name: isName ? body.nameOf(named) : program.names.intern("func"),
        token: local != 0 ? body.locals[local - 1].token : tree.node(named).token,
        unit: body.unit,
        node: node,
        parent: body.parent})
    let names    = record.index + record.count
    let defaults = names + (record.flags & .Named ? record.count : 0)
    if record.flags & .Default
    {
        info.unit      = types.lists[defaults + record.count]
        info.container = types.lists[defaults + record.count + 1]
    }

    for i in record.count
    {
        let type = types.paramOf(target.type, i)
        program.params.add(Parameter{
            name: record.flags & .Named ? types.lists[names + i] : 0,
            token: NoToken,
            type: type,
            init: record.flags & .Default ? types.lists[defaults + i] : 0,
            isVariadic: types.kindOf(type) == .Variadic})
    }

    return addFunction(program, info)
}
