#global internal
#global namespace Semantic

using Core

// Declares the variables of a statement, or of the header of another one.
func lowerVariables(body: *Body, node: NodeId)
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind == .VarDeclList
    {
        for child in tree.childList(node, Slot.VarDeclList.Children)
        {
            lowerVariables(body, child)
        }

        return
    }

    if kind != .SingleVarDecl and kind != .MultiVarDecl
    {
        discard body.unsupported(node, "this declaration")
        return
    }

    if tree.node(node).modifiers != 0
    {
        discard body.unsupported(node, "this storage")
    }

    let isSingle = kind == .SingleVarDecl
    let single   = [tree.slot(node, 0)]
    let tokens   = isSingle ? cast([..] const u32, single) : tree.listOf(node, 0)
    let typeNode = tree.slot(node, 1)
    let init     = tree.slot(node, 2)
    let flags    = tree.node(node).flags
    body.openNode = init != 0 ? typeNode : 0
    let type = typeNode == 0 ? Native.Invalid : resolveType(body, typeNode)
    completeType(body.program, type)
    if typeNode != 0 and type == Native.Invalid
    {
        if init != 0
        {
            discard evaluate(body, init)
        }

        declareErrors(body, tokens)
        return
    }

    if init == 0
    {
        for token in tokens
        {
            declareDefault(body, token, type, flags)
        }

        return
    }

    let name = tokens.count != 0 ? body.program.nameOf(body.unit, tokens[0]) : 0_u32
    if flags & NodeFlag.VarConst != 0
    {
        let value = evaluateConstant(body, init, type, name)
        for token in tokens
        {
            declareConstant(body, token, value)
        }

        return
    }

    // A single value built in memory is built in the variable itself.
    var place = Operand.nothing()
    if tokens.count == 1 and
       type != Native.Invalid and
       body.isAggregate(type) and
       body.typeOf(type).count != OpenCount
    {
        place = body.addStorage(type)
        body.destination = place
    }

    var value = evaluateInitial(body, init, type, name)
    body.destination = {}
    value = settle(body, value, init)
    if value.isError()
    {
        declareErrors(body, tokens)
        return
    }

    if tokens.count == 1
    {
        declareVariable(body, tokens[0], value, flags, place)
        return
    }

    value = body.detach(value)
    for token in tokens
    {
        declareVariable(body, token, value, flags & ~NodeFlag.VarLet, Operand.nothing())
    }
}

private func evaluateConstant(body: *Body, init: NodeId, type: TypeId, name: NameId)->Operand
{
    let wasConstant = body.isConstant
    body.isConstant = true
    let value = requireKnown(body, evaluateInitial(body, init, type, name), init)
    body.isConstant = wasConstant
    return value
}

// Declares names whose value is unknown because of an error, so that their uses are not reported.
private func declareErrors(body: *Body, tokens: [..] const u32)
{
    for token in tokens where token != NoToken
    {
        body.declareLocal(body.program.nameOf(body.unit, token), token, Operand.error()).isUsed = true
    }
}

private func declareConstant(body: *Body, token: TokenId, value: Operand)
{
    var held = value
    held.flags |= .Constant
    if not value.isError()
    {
        // The functions declared after it can use it too.
        discard body.program.declare({
            kind: .Constant,
            state: .Done,
            name: body.program.nameOf(body.unit, token),
            parent: blockSymbol(body),
            unit: body.unit,
            token: token,
            type: value.type,
            value: held})
    }

    let local = body.declareLocal(body.program.nameOf(body.unit, token), token, held)
    local.isUsed = true
}

private func declareDefault(body: *Body, token: TokenId, type: TypeId, flags: u8)
{
    let name       = body.program.nameOf(body.unit, token)
    let hasDefault = flags & NodeFlag.VarConst == 0 and body.kindOf(type) == .Struct
    if flags & NodeFlag.VarConst != 0 and (body.kindOf(type) == .Struct or body.kindOf(type) == .Record)
    {
        declareConstant(body, token, defaultOf(body, type, token))
        return
    }

    if flags & (NodeFlag.VarLet | NodeFlag.VarConst) != 0 and not hasDefault
    {
        let id = flags & NodeFlag.VarLet != 0
                 ? DiagnosticId.SemaErrLetMissingInit
                 : DiagnosticId.SemaErrConstMissingInit
        body.program.reportToken(body.unit, id, token, {"sym", body.program.names.get(name)})
        declareErrors(body, [token])
        return
    }

    if type == Native.Void
    {
        declareErrors(body, [token])
        return
    }

    var place = variableStorage(body, name, type)
    if place.kind == .Place
    {
        initialize(body, place)
        place.flags = .Mutable
    }
    else
    {
        let isEmpty = body.isPair(type) and not body.program.types.allowsNull(type)
        body.store(place, isEmpty ? Operand.data(type, 0) : Operand.constant(type, 0))
    }

    place.flags = place.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    if flags & NodeFlag.VarLet != 0
    {
        place.flags = .Let
    }

    let local = body.declareLocal(name, token, place)
    local.isUsed  = body.isAggregate(type)
    local.isUnset = needsValue(body, type)
    if local.isUnset and flags & NodeFlag.VarLet != 0
    {
        discard requireDefault(body, type, token)
    }
}

// Reserves registers, or memory when something needs the address of the variable.
func variableStorage(body: *Body, name: NameId, type: TypeId)->Operand
{
    let inMemory = body.isAggregate(type) or body.addressed.contains(name)
    return inMemory ? body.addStorage(type) : newRegister(body, type)
}

// Declares a name that holds `value`. `place` is where the value was meant to be built.
func declareVariable(body: *Body, token: TokenId, value: Operand, flags: u8, place: Operand)
{
    if token == NoToken
    {
        return
    }

    let program = body.program
    let name    = program.nameOf(body.unit, token)
    let type    = value.type
    let isLet   = flags & NodeFlag.VarLet != 0
    if value.isError()
    {
        declareErrors(body, [token])
        return
    }

    // What never changes needs no storage when it is known.
    if isLet and value.isKnown() and not body.addressed.contains(name)
    {
        var held = value
        held.flags |= .Let
        held.local = 0
        discard body.declareLocal(name, token, held)
        return
    }

    var held: Operand
    if body.isAggregate(type)
    {
        let isBuilt = value.kind == .Place and value.flags & .Temporary
        held = isBuilt ? value : place.kind == .Place ? place : body.addStorage(type)
        if not isBuilt
        {
            body.store(held, value)
        }
    }
    else
    {
        held = variableStorage(body, name, type)
        body.store(held, value)
    }

    held.flags = isLet ? .Let : held.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    held.local = 0
    discard body.declareLocal(name, token, held)
    if body.program.types.allowsNull(type) and isPresent(body, value)
    {
        body.checked.add(addPath(body, 0, cast(u32, body.locals.count)))
    }
}

// Returns whether a value is known not to be null.
private func isPresent(body: *Body, value: Operand)->bool
{
    return cast(bool, value.flags & .Checked) or
           value.kind == .Data or
           value.kind == .Function or
           not body.program.types.allowsNull(value.type)
}

// ------------------------------------------------------------------------------------------------
// Patterns

func lowerPatternDeclaration(body: *Body, node: NodeId)
{
    let tree  = body.tree()
    let init  = tree.child(node, Slot.VarDeclDestructuring.Init)
    let flags = tree.node(node).flags
    var value = settle(body, evaluateValue(body, init), init)
    if flags & NodeFlag.VarConst != 0
    {
        value = requireKnown(body, value, init)
    }

    unpack(body, tree.child(node, Slot.VarDeclDestructuring.Pattern), value, flags)
}

// Gives each name of a pattern the field it stands for. `flags` tells how the names are declared,
// and is zero when they are existing places.
private func unpack(body: *Body, pattern: NodeId, value: Operand, flags: u8)
{
    let program  = body.program
    let tree     = body.tree()
    let children = tree.childList(pattern, Slot.AssignList.Children)
    let names    = tree.childList(pattern, Slot.AssignList.FieldNames)
    let isNamed  = tree.node(pattern).flags & NodeFlag.PatternNamed != 0
    let kind     = value.isError() ? TypeKind.Invalid : body.kindOf(value.type)
    var problem  = value.isError()
    if not problem and kind != .Struct and kind != .Record
    {
        body.report(.SemaErrDecompositionNotStruct, pattern, {"type", program.typeName(value.type)})
        problem = true
    }

    let isTuple = kind == .Record and cast(bool, body.typeOf(value.type).flags & .Tuple)
    if not problem and isTuple == isNamed
    {
        let word = isNamed ? "named" : "positional"
        body.report(.SemaErrDecompositionKind, pattern, {"type", program.typeName(value.type)}, {"value", word})
        problem = true
    }

    if problem
    {
        for child in children
        {
            assignPiece(body, child, Operand.error(), flags)
        }

        return
    }

    completeType(program, value.type)
    let layout = deref program.types.structOf(value.type)
    if not isNamed and children.count != layout.fieldCount
    {
        let isMore = children.count > layout.fieldCount
        let count  = Format.toString("%", layout.fieldCount)
        body.report(isMore ? .SemaErrDecompositionTooManyNames : .SemaErrDecompositionNotEnoughNames, pattern, {"count", count})
    }

    for child, i in children
    {
        var piece = Operand.error()
        if isNamed
        {
            let name = program.nameOf(body.unit, names[i])
            piece = fieldOf(body, value, name, child)
            if piece.kind == .Nothing
            {
                let text = program.names.get(name)
                program.reportToken(body.unit, .SemaErrDecompositionUnknownField, names[i], {"type", program.typeName(value.type)}, {"value", text})
                piece = Operand.error()
            }
        }
        else if i < layout.fieldCount
        {
            let field = deref ref program.types.fields[layout.firstField + i]
            piece = placeOfField(body, value, ref field)
        }

        // The fields of a value being replaced are all read first.
        assignPiece(body, child, flags == 0 ? body.detach(piece) : piece, flags)
    }
}

private func assignPiece(body: *Body, node: NodeId, piece: Operand, flags: u8)
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .AssignIgnore:
        break

    case .AssignList:
        unpack(body, node, piece, flags)

    default:
        if flags == 0
        {
            assign(body, node, piece, node)
            return
        }

        // A field of a constant stays one; any other is copied.
        var value = piece
        value.flags &= ~OperandFlags.Temporary
        let token = tree.node(node).token
        if flags & NodeFlag.VarConst != 0
        {
            declareConstant(body, token, value)
            return
        }

        declareVariable(body, token, value, flags, Operand.nothing())
    }
}

// ------------------------------------------------------------------------------------------------
// Assignments

func lowerAssignment(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let left      = tree.child(node, Slot.AssignStmt.Left)
    let right     = tree.child(node, Slot.AssignStmt.Right)
    let operator  = body.operatorOf(node)
    let modifiers = tree.node(node).modifiers
    let isPlain   = operator == .SymEqual
    if isPlain and modifiers != 0
    {
        discard body.unsupported(node, "this modifier")
    }

    if tree.kindOf(left) == .AssignList
    {
        if not isPlain
        {
            discard body.unsupported(node, "this assignment")
            return
        }

        if tree.node(left).flags & NodeFlag.PatternDestructuring != 0
        {
            // A tuple of variables is read before any of them is written.
            var value = settle(body, evaluateValue(body, right), right)
            if value.kind == .Place and value.flags & .Temporary == .Zero
            {
                let copy = body.addStorage(value.type)
                body.store(copy, value)
                value = copy
            }

            unpack(body, left, value, 0)
            return
        }

        // A literal takes its type from the first place it is written in.
        let first = tree.childList(left, Slot.AssignList.Children)[0]
        var hint  = Native.Invalid
        if tree.kindOf(first) != .AssignIgnore
        {
            let mark = body.builder.mark()
            let peer = evaluateTarget(body, first)
            body.builder.rewind(mark)
            hint = peer.isValue() ? peer.type : hint
        }

        let value = body.detach(evaluateValue(body, right, hint))
        for child in tree.childList(left, Slot.AssignList.Children) where tree.kindOf(child) != .AssignIgnore
        {
            assign(body, child, value, right)
        }

        return
    }

    let target = targetOf(body, left, isPlain)
    if target.isError()
    {
        discard evaluateValue(body, right)
        return
    }

    if isPlain
    {
        let value = evaluateValue(body, right, target.type)
        body.locate(node)
        write(body, target, value, right)
        proveTarget(body, left, target, value)
        return
    }

    let value = evaluateValue(body, right, target.type)
    body.locate(node)
    lowerCompound(body, plainOperator(operator), modifiers, target, value, node, left, right)
}

private func plainOperator(operator: TokenKind)->TokenKind
{
    switch operator
    {
    case .SymPlusEqual:       return .SymPlus
    case .SymMinusEqual:      return .SymMinus
    case .SymAsteriskEqual:   return .SymAsterisk
    case .SymSlashEqual:      return .SymSlash
    case .SymPercentEqual:    return .SymPercent
    case .SymAmpersandEqual:  return .SymAmpersand
    case .SymPipeEqual:       return .SymPipe
    case .SymCircumflexEqual: return .SymCircumflex
    case .SymLowerLowerEqual: return .SymLowerLower
    default: return .SymGreaterGreater
    }
}

// Applies `target operator= value`, computed in the type of the target.
private func lowerCompound(body: *Body, operator: TokenKind, modifiers: u16, target, value: Operand, node, left, right: NodeId)
{
    let isShift   = operator == .SymLowerLower or operator == .SymGreaterGreater
    let isAddress = TypeTable.isAddress(body.kindOf(target.type))
    var other     = value
    if not isShift and
       not isAddress and
       TypeTable.isNumeric(body.kindOf(target.type)) and
       value.isValue()
    {
        other = convert(body, value, target.type, right)
    }

    var current = target
    current.flags &= ~OperandFlags.Variable
    let result = applyBinary(body, operator, modifiers, current, other, node, left, right)
    if not result.isError()
    {
        write(body, target, convert(body, result, target.type, node), node)
    }
}

// Stores a value in the place an expression names.
private func assign(body: *Body, node: NodeId, value: Operand, valueNode: NodeId)
{
    let target = targetOf(body, node)
    if not target.isError()
    {
        write(body, target, value, valueNode)
        proveTarget(body, node, target, value)
    }
}

// Remembers what a plain assignment tells about the place it writes.
private func proveTarget(body: *Body, node: NodeId, target, value: Operand)
{
    forgetPath(body, target.path)
    let tree   = body.tree()
    let isName = tree.kindOf(node) == .Identifier
    let root   = isName ? node : tree.kindOf(node) == .MemberAccessExpr ? tree.slot(node, 0) : 0_u32
    let local  = root != 0 and tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0_u32
    if local != 0 and body.locals[local - 1].isUnset
    {
        markAssigned(body, pathOf(body, node))
    }

    if not value.isError() and isPresent(body, value) and body.program.types.allowsNull(target.type)
    {
        addFact(body, node)
    }
}

private func write(body: *Body, target, value: Operand, valueNode: NodeId)
{
    let result = convert(body, value, target.type, valueNode)
    let isSame = result.kind == .Place and
                 target.kind == .Place and
                 result.first == target.first and
                 result.bits == target.bits
    if not isSame
    {
        body.store(target, result)
    }
}

// Evaluates what an assignment writes, which can be a variable that has no value yet or its field.
private func evaluateTarget(body: *Body, node: NodeId)->Operand
{
    let tree  = body.tree()
    let isDot = tree.kindOf(node) == .MemberAccessExpr and tree.node(node).flags & NodeFlag.MemberOptional == 0
    let root  = isDot ? tree.slot(node, 0) : node
    let local = tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0_u32
    if local == 0 or not body.locals[local - 1].isUnset
    {
        return evaluate(body, node)
    }

    let value = useLocal(body, local)
    return isDot ? memberOf(body, value, tree.slot(node, 1), node) : value
}

// Returns the place an expression names, or reports that nothing can be assigned to it.
private func targetOf(body: *Body, node: NodeId, isPlain = true)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let target  = isPlain ? evaluateTarget(body, node) : evaluate(body, node)
    if target.isError()
    {
        return target
    }

    if not target.isValue()
    {
        return rejectNonValue(body, target, node)
    }

    if target.flags & .Mutable
    {
        if target.flags & .Temporary
        {
            return body.reject(.SemaErrAssignToTemporary, node)
        }

        return target
    }

    // The declaration at the start of the expression tells why.
    var root = node
    while tree.kindOf(root) == .MemberAccessExpr or
          tree.kindOf(root) == .IndexExpr or
          tree.kindOf(root) == .IndexListExpr or
          tree.kindOf(root) == .ParenExpr
    {
        root = tree.slot(root, 0)
    }

    let id    = tree.kindOf(root) == .Identifier ? body.nameOf(root) : 0_u32
    let name  = program.names.get(id)
    let local = id != 0 ? body.findLocal(id) : 0_u32
    var token = local != 0 ? body.locals[local - 1].token : NoToken
    if target.flags & .Let
    {
        body.report(.SemaErrAssignToLet, node, {"sym", name})
        if token != NoToken
        {
            program.reportToken(body.unit, .SemaNoteLetVariableDeclaredHere, token, {"sym", name})
        }

        return Operand.error()
    }

    if target.flags & .Constant
    {
        body.report(.SemaErrAssignToConst, node, {"sym", name})
        let symbol = local == 0 and id != 0 ? findSymbol(body, id) : 0_u32
        token = symbol != 0 and program.symbols[symbol].unit == body.unit
                ? program.symbols[symbol].token
                : token
        if token != NoToken
        {
            program.reportToken(body.unit, .SemaNoteConstantDeclaredHere, token, {"sym", name})
        }

        return Operand.error()
    }

    if target.flags & .Parameter
    {
        return body.reject(.SemaErrAssignToConst, node, {"value", name})
    }

    if target.flags & .Temporary
    {
        return body.reject(.SemaErrAssignToTemporary, node)
    }

    return target.kind == .Place
           ? body.reject(.SemaErrAssignToConst, node)
           : body.reject(.SemaErrAssignNotLvalue, node)
}
