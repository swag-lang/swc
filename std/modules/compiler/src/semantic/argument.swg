#global internal
#global namespace Semantic

using Core

// Gives the arguments of a call to the parameters of a function, evaluates them, and tells whether the function takes
// them.

// Returns the parameter each argument is for in `order`, or tells why the function cannot take them.
func matchArguments(body: *Body, site: *const CallSite, function: u32, order: *Array!{u32}, problem: maybe *bool = null)->bool
    where ends order
{
    let params = body.program.paramsOf(function)
    order.clear()
    for ref place in order.emplaceAddress(cast(u32, params.count))[0 until params.count]
    {
        deref place = NoValue
    }

    let isOpen   = params.count != 0 and params[params.count - 1].isVariadic
    var isOk     = isOpen or site.arguments.count <= params.count
    var position = 0_u64
    var hasNames: bool

    // Most calls only have arguments without a name, each one for the parameter at its place.
    while not isOpen and position < site.arguments.count and position < params.count
    {
        let argument = ref site.arguments[position]
        if argument.name != 0 or argument.isTrailing
        {
            break
        }

        let param = ref params[position]
        if param.uses != 0
        {
            isOk = isOk and not lacksName(body.program, argument, param)
        }

        order[position] = cast(u32, position)
        position        += 1
    }

    let placed = position
    for i in placed until site.arguments.count
    {
        let argument = ref site.arguments[i]
        var index    = position
        if argument.name != 0
        {
            index = params.count
            for ref param, j in params where param.name == argument.name
            {
                index = j
            }

            hasNames = true
        }
        else
        {
            isOk     = isOk and (not hasNames or argument.isTrailing)
            position += 1
        }

        if argument.isTrailing and params.count != 0
        {
            // The block is for the last parameter, whatever those before it are given.
            index = params.count - 1
        }

        if isOpen and argument.name == 0 and index >= params.count - 1
        {
            // The last parameter takes them all, the first one standing for the others.
            order[params.count - 1] = Math.min(order[params.count - 1], cast(u32, i))
            continue
        }

        if index >= params.count or order[index] != NoValue
        {
            isOk = false
            continue
        }

        order[index] = cast(u32, i)
        isOk         = isOk and not lacksName(body.program, argument, ref params[index])
    }

    for i in placed until params.count
    {
        let param = ref params[i]
        isOk = isOk and (order[i] != NoValue or param.init != 0 or param.isVariadic)
    }

    if problem != null
    {
        deref problem = not isOk
    }

    return isOk
}

// Returns whether a parameter marked `Swag.Named` receives an argument without its name.
func lacksName(program: *const Program, argument: *const CallArgument, param: *const Parameter)->bool
{
    return param.uses != 0 and
           argument.name == 0 and
           not argument.isTrailing and
           nodeOfUse(program, param.uses, "Named") != 0
}

// Returns whether an argument is an array that may have no value yet.
func isUnfilled(body: *Body, argument: *const CallArgument)->bool
{
    let node  = argument.isEvaluated or argument.name != 0 ? 0_u32 : argument.node
    let local = node != 0 and body.tree().kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0_u32
    return local != 0 and
           body.locals[local - 1].isUnset and
           body.kindOf(body.locals[local - 1].value.type) == .Array
}

// Finds the arguments that a function receives as code, which are not evaluated.
func markCode(body: *Body, site: *CallSite, functions: [..] const u32)->bool
{
    let program  = body.program
    var hasTaken = false
    for index in functions
    {
        let params  = program.paramsOf(index)
        let unit    = program.function(index).unit
        var hasCode = false
        for ref param in params
        {
            hasCode = hasCode or isCodeParam(program, unit, param)
        }

        if not hasCode
        {
            continue
        }

        hasTaken = hasTaken or isCodeParam(program, unit, ref params[params.count - 1])
        var order: Array!{u32}
        discard matchArguments(body, site, index, ref order)
        for ref param, i in params where order[i] != NoValue and isCodeParam(program, unit, param)
        {
            site.arguments[order[i]].isCode = true
        }
    }

    for ref argument in site.arguments where argument.isTrailing and not hasTaken
    {
        body.report(.SemaErrBlockAfterCallNotCode, argument.node)
        markNames(body, argument.node)
        return false
    }

    return true
}

// Evaluates the arguments that have a type of their own, and returns whether they are all right.
func evaluateArguments(body: *Body, site: *CallSite)->bool
{
    var isRight   = true
    var isWaiting = false
    var facts     = saveFacts(body)
    for ref argument in site.arguments where argument.node != 0
    {
        if argument.isEvaluated
        {
            isRight   = isRight and not argument.value.isError()
            isWaiting = isWaiting or argument.isLookedAt
            continue
        }

        if argument.isCode or isCodeNode(body.tree(), argument.node)
        {
            continue
        }

        if namesKnown(body, site, argument.node)
        {
            continue
        }

        switch body.tree().kindOf(insideParens(body.tree(), argument.node))
        {
        case .AutoMemberAccessExpr where not isAroundMember(body, argument.node):
            break

        case .StructLiteral, .ArrayLiteral:

            // It is written once its type is chosen, and what follows it must wait.
            if not body.isConstant and not argument.isTried and runsCode(body, argument.node)
            {
                isWaiting        = true
                argument.isTried = true
                discard lookQuietly(body, argument.node, true)
            }

            isWaiting = isWaiting or argument.isTried

        case .ClosureExpr:
            let captures = body.tree().childList(insideParens(body.tree(), argument.node), Slot.ClosureExpr.Captures)
            isWaiting = isWaiting or not body.isConstant and captures.count != 0

        case .FunctionExpr:
            break

        case .BinaryExpr where joinsMembers(body, argument.node):
            break

        case .StructInitializerList where isCase(body.tree(), insideParens(body.tree(), argument.node)):
            break

        case .ConditionalExpr where choosesMembers(body, argument.node):
            isWaiting = isWaiting or not body.isConstant and runsCode(body, argument.node)

        case .SuffixLiteral, .UnaryExpr where ownSuffixOf(body, argument.node) != 0:
            break

        case .ConditionalExpr where isLooseChoice(body, insideParens(body.tree(), argument.node)):

            // What it is given to decides the type of the literals.
            argument.value = evaluateItemQuietly(body, argument.node)
            isRight        = isRight and not argument.value.isError()
            isWaiting      = isWaiting or not body.isConstant and runsCode(body, argument.node)

        case where isWaiting and not body.isConstant and changes(body, argument.node):
            argument.value       = lookAtArgument(body, argument.node)
            argument.isEvaluated = true
            argument.isLookedAt  = true
            isRight              = isRight and not argument.value.isError()

        default:
            argument.value       = body.detach(evaluateGivenItem(body, argument.node))
            argument.isEvaluated = true
            isRight              = isRight and not argument.value.isError()
            if argument.value.kind == .Place and
               body.kindOf(argument.value.type) == .Struct and
               guardsBorrows(body)
            {
                // The call holds it while the next ones are computed.
                isWaiting = true
            }

            if not isWaiting
            {
                facts = saveFacts(body)
            }
        }
    }

    if isWaiting
    {
        // What the ones that wait prove is only known once they are written.
        restoreFacts(body, ref facts)
    }

    return isRight
}

// Returns the value of an argument whose code is written later, after the one of an argument before it.
private func lookAtArgument(body: *Body, node: NodeId)->Operand
{
    let mark       = body.builder.mark()
    let ends       = body.defers.count
    let wasLooking = body.isLooking
    body.isLooking = true
    let value = evaluateGivenItem(body, node)
    body.isLooking = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    return value
}

// Returns the value of an argument when its turn comes.
func takeArgument(body: *Body, argument: *CallArgument, type: TypeId)->Operand
{
    if argument.isEvaluated and not argument.isLookedAt
    {
        return argument.value
    }

    let result = argument.isLookedAt ? evaluateGivenItem(body, argument.node) : evaluateArgument(body, argument.node, type)
    if argument.isLookedAt
    {
        argument.value      = result
        argument.isLookedAt = false
    }

    return result
}

// Returns whether the value of an expression can depend on when it is computed.
private func changes(body: *Body, node: NodeId)->bool
{
    switch body.tree().kindOf(insideParens(body.tree(), node))
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral, .SuffixLiteral,
         .CharacterLiteral, .StringLiteral, .BoolLiteral, .NullLiteral:
        return false

    default: return true
    }
}

// Returns whether computing an expression can change something, or prove something.
private func runsCode(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    switch tree.kindOf(node)
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral,
         .SuffixLiteral, .CharacterLiteral, .StringLiteral, .BoolLiteral,
         .NullLiteral, .Identifier, .AutoMemberAccessExpr, .FunctionExpr:
        return false

    case .ParenExpr, .MemberAccessExpr, .ArrayLiteral, .StructLiteral, .NamedArgument,
         .ConditionalExpr, .BinaryExpr, .RelationalExpr, .LogicalExpr, .CastExpr:
        var children: Array!{NodeId}
        tree.children(node, ref children)
        for child in children where runsCode(body, child)
        {
            return true
        }

        return false

    case .UnaryExpr: return body.operatorOf(node) != .SymMinus or runsCode(body, tree.slot(node, 0))
    default:         return true
    }
}

// Returns whether an argument is a `.Name`, or some that are joined, of the enum of an argument before it.
//
// The parameter gives it its type, whatever has that name around the call.
private func namesKnown(body: *Body, site: *CallSite, node: NodeId)->bool
{
    let tree = body.tree()
    var item = insideParens(tree, node)
    while tree.kindOf(item) == .BinaryExpr
    {
        if not namesKnown(body, site, tree.child(item, Slot.BinaryExpr.Right))
        {
            return false
        }

        item = insideParens(tree, tree.child(item, Slot.BinaryExpr.Left))
    }

    if tree.kindOf(item) != .AutoMemberAccessExpr
    {
        return false
    }

    let types = ref body.program.types
    let name  = body.nameOf(tree.child(item, Slot.AutoMemberAccessExpr.Name))
    for ref argument in site.arguments where argument.isEvaluated and argument.value.isValue()
    {
        let isLink = types.kindOf(argument.value.type) == .Pointer
        let type   = types.plainOf(isLink ? types.get(argument.value.type).element : argument.value.type)
        if types.kindOf(type) == .Enum and enumValue(body.program, type, name).kind != .Nothing
        {
            return true
        }
    }

    return false
}

// Returns whether an expression chooses between names whose enum is not told.
private func choosesMembers(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    let item = insideParens(tree, node)
    if tree.kindOf(item) != .ConditionalExpr
    {
        return joinsMembers(body, item)
    }

    return choosesMembers(body, tree.child(item, Slot.ConditionalExpr.Then)) and
           choosesMembers(body, tree.child(item, Slot.ConditionalExpr.Else))
}

// Returns whether an expression only joins the values of an enum that is not named, as `.Read | .Write`.
func joinsMembers(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    var item = insideParens(tree, node)
    while tree.kindOf(item) == .BinaryExpr
    {
        // The left side of a chain is the deep one.
        if not joinsMembers(body, tree.child(item, Slot.BinaryExpr.Right))
        {
            return false
        }

        item = insideParens(tree, tree.child(item, Slot.BinaryExpr.Left))
    }

    return tree.kindOf(item) == .AutoMemberAccessExpr and not isAroundMember(body, item)
}

func acceptsArguments(body: *Body, site: *const CallSite, function: u32)->bool
{
    let owner = signalOwner(body, site, function)
    var order = body.program.takeList()
    defer body.program.giveList(#move order)
    discard matchArguments(body, site, function, ref order)
    let params = body.program.paramsOf(function)
    for i in params.count
    {
        if order[i] == NoValue or isForwarded(site, order[i], params[i])
        {
            continue
        }

        let last = params[i].isVariadic ? cast(u32, site.arguments.count - 1) : order[i]
        for j in order[i] to last
        {
            let base = params[i].isVariadic ? body.typeOf(params[i].type).element : params[i].type
            let type = signalType(body, base, owner, site.arguments[j].value)
            if params[i].isMove and lendsAddress(body, site.arguments[j].value, type)
            {
                return false
            }

            if owner != Native.Invalid and
               not site.arguments[j].isEvaluated and
               isLambda(body, site.arguments[j].node) and
               fitsSignal(body, site.arguments[j].node, base, owner)
            {
                continue
            }

            if not acceptsArgument(body, site, function, j, type, params[i].isVariadic and body.typeOf(params[i].type).flags & .Open != .Zero)
            {
                return false
            }
        }
    }

    return true
}

// Returns whether the arguments that a function received are the ones that another one takes, unchanged.
func isForwarded(site: *const CallSite, first: u32, param: Parameter)->bool
{
    return param.isVariadic and
           first != NoValue and
           first + 1 == site.arguments.count and
           site.arguments[first].isEvaluated and
           site.arguments[first].value.type == param.type
}

private func acceptsArgument(body: *Body, site: *const CallSite, function, index: u32, type: TypeId, isOpen: bool)->bool
{
    let argument = ref site.arguments[index]
    if argument.value.kind == .Code
    {
        return body.kindOf(type) == .Code
    }

    if body.kindOf(type) == .Code or isCodeNode(body.tree(), argument.node)
    {
        return body.kindOf(type) == .Code and not argument.isEvaluated
    }

    if argument.isCode and not argument.isEvaluated
    {
        return true
    }

    if not argument.isEvaluated
    {
        if body.kindOf(type) == .Slice and
           not (body.typeOf(type).flags & .Const) and
           body.tree().kindOf(insideParens(body.tree(), argument.node)) == .ArrayLiteral
        {
            // Nothing can write in the literal.
            return false
        }

        if not fitsLanes(body, argument.node, type)
        {
            return false
        }

        if argument.isLiteral and (body.kindOf(type) == .Slice or body.kindOf(type) == .Array)
        {
            let element = body.typeOf(type).element
            return accepts(body.program, argument.element, element, {role: .Argument, isTrial: true}) and
                   (not argument.least.isValue() or accepts(body.program, argument.least, element, {role: .Argument, isTrial: true}))
        }

        // The shape of a literal rules out most types.
        return isLambda(body, argument.node)
               ? fitsLambda(body, argument.node, type)
               : switchContextual(body, insideParens(body.tree(), argument.node), type)
    }

    if index == 0 and site.hasReceiver
    {
        return acceptsReceiver(body, argument.value, type, isOperator(body.program, function))
    }

    return accepts(body.program, argument.value, type, {role: .Argument, isTrial: not site.fillsLanes, isOpen: isOpen})
}

// Returns whether `.Name` names something in an enum or in a struct.
private func hasShortName(body: *Body, node: NodeId, type: TypeId)->bool
{
    let program = body.program
    let name    = body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name))
    completeType(program, type)
    if body.kindOf(type) == .Enum and enumValue(program, type, name).kind != .Nothing
    {
        return true
    }

    let symbol = body.kindOf(type) == .Enum ? program.types.enumOf(type).symbol : program.types.structOf(type).symbol
    return symbol != 0 and (findVisible(program, body.unit, symbol, name) != 0 or findLent(program, body.unit, symbol, name).symbol != 0)
}

private func switchContextual(body: *Body, node: NodeId, type: TypeId)->bool
{
    let kind = body.kindOf(type)
    if kind == .Struct and isTagged(body.program, type)
    {
        return fitsCase(body, node, type)
    }

    switch body.tree().kindOf(node)
    {
    case .AutoMemberAccessExpr: return (kind == .Enum or kind == .Struct) and hasShortName(body, node, type)
    case .BinaryExpr:           return kind == .Enum
    case .ConditionalExpr:      return fitsChoice(body, node, type)
    case .StructLiteral:        return fitsStruct(body, node, type)
    case .ArrayLiteral:         return (kind == .Array or kind == .Slice) and fitsElement(body, node, body.typeOf(type).element)
    default: return kind == .Function
    }
}

// Returns whether an array literal given for a vector has as many elements as it has lanes: a function that takes two lanes and
// one that takes three are told apart so.
private func fitsLanes(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree    = body.tree()
    let literal = insideParens(tree, node)
    if tree.kindOf(literal) != .ArrayLiteral or not isVector(body.program, type)
    {
        return true
    }

    return tree.childList(literal, Slot.ArrayLiteral.Children).count == body.typeOf(type).count
}

// Returns whether the first element of an array literal can be given to a type.
private func fitsElement(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree     = body.tree()
    let children = tree.childList(node, Slot.ArrayLiteral.Children)
    if children.count == 0 or type == Native.Invalid
    {
        return true
    }

    switch tree.kindOf(insideParens(tree, children[0]))
    {
    case .IntegerLiteral, .StringLiteral, .FloatLiteral, .BoolLiteral, .CharacterLiteral: return accepts(body.program, evaluateItemQuietly(body, children[0]), type, {role: .Argument, isTrial: true})
    default: return true
    }
}

// Returns whether both arms of `?:` can be given to a type.
private func fitsChoice(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    for slot in [Slot.ConditionalExpr.Then, Slot.ConditionalExpr.Else]
    {
        let arm    = insideParens(tree, tree.child(node, slot))
        let isKept = tree.kindOf(arm) == .ConditionalExpr or joinsMembers(body, arm)
        let isTold = isKept
                     ? switchContextual(body, arm, type)
                     : accepts(body.program, evaluateItemQuietly(body, arm), type, {role: .Argument, isTrial: true})
        if not isTold
        {
            return false
        }
    }

    return true
}
