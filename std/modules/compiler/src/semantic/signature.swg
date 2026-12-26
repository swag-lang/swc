#global internal
#global namespace Semantic

using Core, Swag

// Resolves the parameters and the return type of a function, and compares those of overloads.

// Returns whether the type of a parameter of a generic function is an alias of `T...`.
private func namesVariadic(body: *Body, node: NodeId)->bool
{
    let program = body.program
    let tree    = body.tree()
    let name    = tree.kindOf(node) == .NamedType ? tree.slot(node, 0) : node
    if tree.kindOf(name) != .Identifier
    {
        return false
    }

    let symbol = findSymbol(body, body.nameOf(name))
    if symbol == 0 or program.symbols[symbol].kind != .Alias
    {
        return false
    }

    let tried = beginAttempt(program)
    let type  = resolveType(body, node)
    endAttempt(program, tried)
    return program.types.kindOf(type) == .Variadic
}

// Resolves the parameters and the return type of a function.
func resolveSignature(program: *Program, index: u32)
{
    let info = deref program.function(index)
    if info.signatureState != .Waiting
    {
        return
    }

    program.function(index).signatureState = .Running
    openNeed(program, info.symbol)
    defer closeNeed(program)
    let outer = enterDeclaration(program, info.container)
    defer leaveDeclaration(program, outer)
    if info.bindings != 0
    {
        // Arguments that do not suit the signature only rule out this function.
        program.quiet = outer.quiet
    }

    let expansion = program.expansion
    defer program.expansion = expansion
    program.expansion = expansionAround(program, info)
    let hadErrors = program.errors
    let tree      = program.treeOf(info.unit)
    let isPlain   = info.kind != .Attribute
    let flags     = isPlain ? tree.node(info.node).flags : 0
    var body      = Body.forConstants(program, info.unit, info.container)
    body.receiver  = info.receiver
    body.isPattern = info.generic != 0
    body.takesCode = info.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
    body.isNative  = cast(bool, info.attributes.flags & .Native)
    body.isWindows = cast(bool, info.attributes.flags & .Windows)
    var params: Array!{Parameter}
    if info.isMethod
    {
        let type = receiverType(program, info.receiver, flags & NodeFlag.FuncConst != 0)
        let name = program.types.kindOf(info.receiver) == .Interface ? 0_u32 : ReceiverName
        params.add(Parameter{name: name, token: NoToken, type: type, isMe: true})
    }

    let list = isPlain ? tree.child(info.node, Slot.FunctionDecl.Params) : tree.child(info.node, Slot.AttrDecl.Params)
    if list != 0
    {
        let items = tree.listOf(list, 0)
        params.grow(params.count + items.count)
        collectParams(ref body, items, ref params)
        for ref param, i in params where param.isVariadic and
                                         i + 1 != params.count and
                                         (isPlain or not (program.types.get(param.type).flags & .Open))
        {
            let name = program.names.get(param.name)
            program.reportToken(info.unit, .SemaErrVariadicNotLast, param.token, {"sym", name}, {"value", program.names.get(params[i + 1].name)})
            break
        }
    }

    let resultNode = isPlain ? tree.child(info.node, Slot.FunctionDecl.ReturnType) : 0_u32
    let isInferred = resultNode == 0 and flags & NodeFlag.FuncShort != 0
    var result     = Native.Void
    if resultNode != 0 and not body.isPattern
    {
        result = resolveType(ref body, resultNode)
        completeType(program, result)
        if info.attributes.flags & .NoReturn and result != Native.Void and result != Native.Invalid
        {
            program.report(info.unit, .SemaErrNoreturnReturnType, resultNode, {"type", program.typeName(result)})
        }
    }

    let first = cast(u32, program.params.count)
    program.params.add(params.toSlice())
    let resolved = program.function(index)
    resolved.firstParam     = first
    resolved.paramCount     = cast(u32, params.count)
    resolved.returnType     = isInferred ? Native.Invalid : result
    resolved.isInferred     = isInferred
    resolved.signatureState = info.bindings != 0 and program.errors != hadErrors ? .Failed : .Done

    if info.kind == .Group
    {
        readGroup(ref body, index)
    }
    else if isPlain and tree.child(info.node, Slot.FunctionDecl.Constraints) != 0 and not body.isPattern
    {
        readClauses(ref body, index)
    }

    if isPlain and program.units[info.unit].neverLocks and not body.isPattern
    {
        addNeverLocks(program, index)
    }

    if info.kind == .Host
    {
        describeHost(program, index)
    }
    else if info.kind == .Attribute
    {
        checkAttributeParams(program, index)
    }

    if info.generic == 0 and info.bindings == 0 and not info.hasConstraints
    {
        reportSameSignature(program, index)
    }

    checkLifetimeFunction(program, index)
    checkImplMethod(program, index)
    checkSpecialFunction(program, index)
    checkForeignVectors(program, index)
}

private func receiverType(program: *Program, type: TypeId, isConst: bool)->TypeId
{
    if program.types.kindOf(type) == .Interface
    {
        return program.types.pointerTo(Native.Void)
    }

    // An enum is passed as a value, which nothing can change.
    if program.types.kindOf(type) == .Enum
    {
        return type
    }

    return program.types.pointerTo(type, isConst ? .Const : .Zero)
}

private func collectParams(body: *Body, children: [..] const u32, params: *Array!{Parameter})
{
    let program     = body.program
    let tree        = body.tree()
    var hasDefault  = not params.isEmpty() and params.back().init != 0
    var withDefault = hasDefault ? params.back().name : 0_u32     // The last parameter with a default value
    for child in children
    {
        var param = Parameter{token: tree.node(child).token}
        let kind  = tree.kindOf(child)
        switch kind
        {
        case .FunctionParamMe:
            if body.receiver == Native.Invalid or body.program.types.kindOf(body.receiver) == .Interface
            {
                body.report(.SemaErrTokOutsideImpl, child, {"tok", "me"})
                continue
            }

            param.name    = ReceiverName
            param.isMe    = true
            param.isConst = tree.node(child).flags & NodeFlag.MeConst != 0
            param.type    = receiverType(program, body.receiver, param.isConst)
            params.add(param)

        case .SingleVarDecl, .MultiVarDecl:
            var typeNode = tree.slot(child, 1)
            if tree.node(child).modifiers & NodeModifier.StoreLate != 0
            {
                body.report(.SemaErrLateNotField, typeNode != 0 ? typeNode : child)
            }

            if tree.kindOf(typeNode) == .MoveRefType
            {
                param.isMove = true
                typeNode     = tree.slot(typeNode, 0)
            }

            param.isForward = isForwarded(body, typeNode)
            param.init      = tree.slot(child, 2)
            param.typeNode  = typeNode

            // A default value only sees what is around the function.
            let linked   = body.isPattern ? 0_u32 : namesParam(body, param.init, params)
            let isLinked = linked != 0
            if isLinked
            {
                body.report(.SemaErrExprNotConst, param.init)
                body.report(.SemaNoteNotConstant, linked, {"sym", body.program.names.get(body.nameOf(linked))}, {"a-sym-fam", "a parameter"})
            }

            if body.isPattern
            {
                // The type depends on the arguments.
            }
            else if typeNode != 0
            {
                param.type = resolveStorage(body, typeNode)
            }
            else if isCallerLocation(program, body.unit, param.init)
            {
                param.type = locationType(program)
            }
            else if param.init != 0 and not isLinked
            {
                param.type = settle(body, valueOfType(body, evaluate(body, param.init)), param.init).type
            }

            param.type = isLinked ? Native.Invalid : param.type
            completeType(program, param.type)
            param.isVariadic = body.isVariadicType(typeNode) or
                               program.types.kindOf(param.type) == .Variadic or
                               body.isPattern and
                               namesVariadic(body, typeNode)
            let nameToken = kind == .SingleVarDecl ? tree.slot(child, 0) : tree.listOf(child, 0)[0]
            if param.init != 0
            {
                hasDefault  = true
                withDefault = program.nameOf(body.unit, nameToken)
            }
            else if hasDefault and not param.isVariadic and not isCodeParam(program, body.unit, ref param)
            {
                body.report(.SemaErrParameterDefaultValueNotLast, child, {"sym", program.names.get(program.nameOf(body.unit, nameToken))}, {"value", program.names.get(withDefault)})
            }

            if kind == .SingleVarDecl
            {
                param.token = tree.slot(child, 0)
                param.name  = parameterName(body, param.token)
                params.add(param)
                continue
            }

            for token in tree.listOf(child, 0)
            {
                param.token = token
                param.name  = parameterName(body, token)
                params.add(param)
            }

        case .AttributeList:
            let from = params.count
            let base = Attributes{checks: body.checks, warnings: body.warnings}
            let read = readAttributes(program, body.unit, child, .Parameter, base, body.parent)

            // The groups of names that follow are read with the first one, but the attribute is only for it.
            let what   = tree.child(child, Slot.AttributeList.Body)
            let groups = tree.kindOf(what) == .VarDeclList ? tree.listOf(what, 0) : [what]
            collectParams(body, groups[0 to 0], params)
            for i in from until params.count
            {
                params[i].uses = read.uses
            }

            collectParams(body, groups[1 until groups.count], params)

        case .VarDeclList:
            collectParams(body, tree.listOf(child, 0), params)
            hasDefault  = params.back().init != 0
            withDefault = params.back().name

        default:
            discard body.unsupported(child, "this parameter")
        }
    }
}

// Returns the first name in a value that is one of the parameters before it, or zero.
private func namesParam(body: *Body, node: NodeId, params: *const Array!{Parameter})->NodeId
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if node == 0 or kind == .FunctionExpr or kind == .ClosureExpr or params.isEmpty()
    {
        return 0
    }

    if kind == .Identifier
    {
        let name = body.nameOf(node)
        for ref param in params where param.name == name
        {
            return node
        }

        return 0
    }

    if kind == .MemberAccessExpr
    {
        return namesParam(body, tree.child(node, Slot.MemberAccessExpr.Left), params)
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children
    {
        let found = namesParam(body, child, params)
        if found != 0
        {
            return found
        }
    }

    return 0
}

func parameterName(body: *Body, token: TokenId)->NameId
{
    let isUnnamed = body.program.tokenKind(body.unit, token) == .KwdUnnamed
    return isUnnamed ? 0 : body.program.nameOf(body.unit, token)
}

// Returns whether a function is only announced, which can be done again.
private func isAnnounced(program: *Program, index: u32)->bool
{
    let info = program.function(index)
    return info.kind == .Prototype and program.symbols[program.symbols[info.symbol].parent].kind != .Interface
}

// Reports two overloads that take the same types.
func reportSameSignature(program: *Program, index: u32)
    where ends program.signatures
{
    let info = deref program.function(index)
    if info.symbol == 0
    {
        return
    }

    let symbol = deref ref program.symbols[info.symbol]
    let params = program.paramsOf(index)
    var key    = (cast(u64, symbol.parent) << 32) | symbol.name
    for ref param in params
    {
        if param.type == Native.Invalid
        {
            return
        }

        key = (key ^ (cast(u64, param.type) << 1 | (param.isMove ? 1_u64 : 0))) * #wrap 0x0000_0100_0000_01B3
    }

    // The first one of those that were declared is told.
    var found = NoValue
    var next  = program.linkSignature(info.symbol, key)
    while next != 0
    {
        let entry = deref ref program.signatures[next - 1]
        next = entry.next
        if entry.symbol < found and isSameSignature(program, entry.symbol, info.symbol)
        {
            found = entry.symbol
        }
    }

    if found == NoValue
    {
        return
    }

    let known = deref ref program.symbols[found]
    program.reportToken(symbol.unit, .SemaErrAlreadyDefined, symbol.token, {"tok", program.names.get(symbol.name)})
    if known.unit == symbol.unit
    {
        program.reportToken(known.unit, .SemaNoteOtherDefinition, known.token, {"tok", program.names.get(symbol.name)})
    }
}

// Returns whether two functions that are declared cannot be told apart.
private func isSameSignature(program: *Program, first, second: SymbolId)->bool
{
    let known  = deref ref program.symbols[first]
    let symbol = deref ref program.symbols[second]
    if known.parent != symbol.parent or
       known.name != symbol.name or
       known.index == symbol.index or
       isAnnounced(program, symbol.index) and
       isAnnounced(program, known.index) or
       known.unit != symbol.unit and
       (known.isPrivate or symbol.isPrivate)
    {
        return false
    }

    let left  = program.paramsOf(symbol.index)
    let right = program.paramsOf(known.index)
    if left.count != right.count
    {
        return false
    }

    for i in left.count
    {
        if left[i].type != right[i].type or left[i].isMove != right[i].isMove
        {
            return false
        }
    }

    // Conversions differ by what they give.
    return program.names.get(symbol.name) != "opCast" or
           program.function(symbol.index).receiver == Native.Invalid or
           program.function(known.index).returnType == program.function(symbol.index).returnType
}

// Gives the module the machine signature of a function of the host.
private func describeHost(program: *Program, index: u32)
{
    let info = deref program.function(index)
    var host: IrHostFunction
    var body = Body.forConstants(program, info.unit, info.container)
    host.name       = program.fullName(info.symbol)
    host.returnType = returnsInMemory(program, info.returnType) ? IrType.Void : info.returnType == Native.Void ? IrType.Void : body.irType(info.returnType)
    if returnsInMemory(program, info.returnType)
    {
        host.params.add(IrType.I64)
    }

    for ref param in program.paramsOf(index)
    {
        if body.isPair(param.type)
        {
            host.params.add(IrType.I64)
            host.params.add(IrType.I64)
        }
        else
        {
            host.params.add(body.isAggregate(param.type) ? IrType.I64 : body.irType(param.type))
        }
    }

    deref ref program.module.hosts[info.target] = #move host
}

// Returns whether a function was made by giving values to the parameters of a generic one.
func isInstance(program: *Program, function: u32)->bool
{
    let number = program.function(function).bindings
    return number != 0 and program.instances[number - 1].function == function
}

// Returns whether a function writes its result at an address given by the caller.
func returnsInMemory(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.storageKind(type)
    return TypeTable.isAggregate(kind) or TypeTable.isPair(kind)
}
