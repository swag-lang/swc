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

    let storage = tree.node(node).modifiers
    if storage & NodeModifier.StoreLate != 0
    {
        body.report(.SemaErrLateNotField, tree.slot(node, 1) != 0 ? tree.slot(node, 1) : node)
        let isOne = kind == .SingleVarDecl
        let one   = [tree.slot(node, 0)]
        declareErrors(body, isOne ? cast([..] const u32, one) : tree.listOf(node, 0))
        return
    }
    else if storage & (NodeModifier.StoreTls | NodeModifier.StoreGroup) != 0
    {
        rejectThreadLocal(body, node)
    }
    else if storage & ~NodeModifier.StoreGlobal != 0
    {
        discard body.unsupported(node, "this storage")
    }

    let isSingle = kind == .SingleVarDecl
    let single   = [tree.slot(node, 0)]
    if isSingle and single[0] != NoToken
    {
        let name = body.program.nameOf(body.unit, single[0])
        body.returnedName = isReturned(body, name, node) ? name : 0_u32
    }

    defer body.returnedName = 0
    let tokens   = isSingle ? cast([..] const u32, single) : tree.listOf(node, 0)
    let typeNode = tree.slot(node, 1)
    let init     = tree.slot(node, 2)
    let flags    = tree.node(node).flags
    if storage == NodeModifier.StoreGlobal and flags & NodeFlag.VarConst == 0
    {
        declareShared(body, tokens, typeNode, init, flags)
        return
    }

    let outer = body.locals.count
    defer for i in outer until body.locals.count
    {
        body.locals[i].isTyped = typeNode != 0
    }

    body.openNode = init != 0 ? typeNode : 0
    let type = typeNode == 0 ? Native.Invalid : resolveStorage(body, typeNode)
    completeType(body.program, type)
    if typeNode != 0 and type == Native.Invalid
    {
        if init != 0
        {
            discard evaluateQuietly(body, init)
        }

        declareErrors(body, tokens)
        return
    }

    if init == 0
    {
        for token in tokens
        {
            declareDefault(body, token, type, typeNode, flags)
        }

        return
    }

    let name = tokens.count != 0 ? body.program.nameOf(body.unit, tokens[0]) : 0_u32
    markVariable(body, tokens, init)
    if flags & NodeFlag.VarConst != 0
    {
        let given = wholeConstant(body, evaluateConstant(body, init, type, name), init)
        let value = given.type == Native.FloatLiteral ? settle(body, given, init) : given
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
       not isOpenArray(body.program, type)
    {
        place = variableStorage(body, name, type)
        body.destination = place
    }
    else if tokens.count == 1 and type == Native.Invalid and name == body.returnedName
    {
        body.destination = resultPlace(body, name, body.returnType)
    }

    // A failure leaves before the variable exists.
    body.destination.flags |= body.destination.kind == .Place ? .Loose : .Zero

    var value = evaluateInitial(body, init, type, name)
    body.destination = {}
    value = settle(body, value, init)
    if value.isError()
    {
        declareErrors(body, tokens)
        return
    }

    for token in tokens where typeNode != 0
    {
        followContract(body, token, type, init)
    }

    if tokens.count == 1
    {
        declareVariable(body, tokens[0], value, flags, place, init)
        return
    }

    // Each variable gets a copy.
    value       = body.detach(settleMove(body, value, init))
    value.flags &= ~(OperandFlags.Owned | .Temporary)
    for token in tokens
    {
        declareVariable(body, token, value, flags & ~NodeFlag.VarLet, Operand.nothing(), init)
    }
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

// Declares the names of a `global` in a function, which keep their value from one call to the next.
//
// Each copy of the code that a generic or a macro makes has its own.
private func declareShared(body: *Body, tokens: [..] const u32, typeNode, init: NodeId, flags: u8)
{
    let program = body.program
    body.openNode = init != 0 ? typeNode : 0
    var type  = typeNode != 0 ? resolveType(body, typeNode) : Native.Invalid
    var value = Operand.nothing()
    completeType(program, type)
    if init != 0 and (typeNode == 0 or type != Native.Invalid)
    {
        let name = tokens.count != 0 ? program.nameOf(body.unit, tokens[0]) : 0_u32
        value = settle(body, evaluateConstant(body, init, type, name), init)
        type  = type == Native.Invalid and not value.isError() or isOpenArray(program, type) ? value.type : type
    }

    if type == Native.Invalid or value.isError()
    {
        declareErrors(body, tokens)
        return
    }

    let record = deref program.types.get(type)
    for token in tokens
    {
        // The same statement can be written several times for one variable.
        let key    = sharedKey(body, token)
        let known  = key != 0 ? program.sharedPlaces.tryFind(key) : null
        let offset = known != null ? known.value : program.addData(record.size, record.align, isVariable: true)
        if known != null
        {
            // It has its value.
        }
        else if init != 0
        {
            body.storeData(offset, value)
        }
        else
        {
            writeDefault(body, type, offset, token)
        }

        let origin = init != 0 ? init : typeNode
        discard requireWholeAddresses(body, type, offset, record.size, origin) and requireKnownDefaults(body, type, offset, record.size, origin)

        // The functions declared after it can use it too.
        let name   = program.nameOf(body.unit, token)
        let place  = Operand.place(type, 0, offset, flags & NodeFlag.VarLet != 0 ? .Let : .Mutable)
        let shared = program.declare({
            kind: .Global,
            state: .Done,
            name: name,
            parent: blockSymbol(body),
            unit: body.unit,
            token: token,
            type: type,
            value: place})

        var held = place
        held.first = body.builder.compute(.GlobalAddress, .I64, imm: offset)
        held.bits  = 0
        let local = body.declareLocal(name, token, held)
        local.isUsed = true
        local.shared = shared
        if known == null
        {
            noteGlobal(program, body.unit, token, type, offset, body.function)
            if key != 0
            {
                program.sharedPlaces.add(key, offset)
            }
        }
    }
}

// Returns a number for a `global` of a function, whose statement can be written several times: in each form of an inline
// function, and wherever a `defer` runs. Returns zero for one that is declared again each time.
private func sharedKey(body: *const Body, token: TokenId)->u64
{
    let program = body.program
    if body.function == NoValue or
       body.expansion != 0 or
       body.unit != program.functions[body.function].unit
    {
        // Each copy of a macro has its own.
        return 0
    }

    for ref form in program.unchecked where form.written == body.function
    {
        return cast(u64, form.function + 1) << 32 | token
    }

    return cast(u64, body.function + 1) << 32 | token
}

private func declareDefault(body: *Body, token: TokenId, type: TypeId, typeNode: NodeId, flags: u8)
{
    let name       = body.program.nameOf(body.unit, token)
    let hasDefault = flags & NodeFlag.VarConst == 0 and body.kindOf(type) == .Struct
    if flags & NodeFlag.VarConst != 0 and (body.kindOf(type) == .Struct or body.kindOf(type) == .Record)
    {
        declareConstant(body, token, wholeConstant(body, defaultOf(body, type, token), typeNode))
        return
    }

    if flags & (NodeFlag.VarLet | NodeFlag.VarConst) != 0 and not hasDefault
    {
        // A name that is already taken is the only problem to report.
        let hadErrors = body.program.errors
        declareErrors(body, [token])
        if body.program.errors != hadErrors
        {
            return
        }

        let id = flags & NodeFlag.VarLet != 0
                 ? DiagnosticId.SemaErrLetMissingInit
                 : DiagnosticId.SemaErrConstMissingInit
        body.program.reportToken(body.unit, id, token, {"sym", body.program.names.get(name)})
        return
    }

    if type == Native.Void
    {
        declareErrors(body, [token])
        return
    }

    if flags & NodeFlag.VarLet != 0 and not needsValue(body, type)
    {
        var value = defaultOf(body, type, token)
        value.flags = .Let
        body.declareLocal(name, token, value).isUsed = true
        return
    }

    completeType(body.program, type)
    var place = variableStorage(body, name, type)
    if place.kind == .Place
    {
        initialize(body, place)
        place.flags = .Mutable
    }
    else
    {
        let held    = body.kindOf(type) == .Enum ? body.typeOf(type).element : type
        let isEmpty = body.isPair(type) and not body.program.types.allowsNull(held)
        let first   = firstDefault(body, type)
        body.store(place, first.kind != .Nothing ? first : isEmpty ? Operand.data(type, 0) : Operand.constant(type, 0))
    }

    place.flags = place.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    if flags & NodeFlag.VarLet != 0
    {
        place.flags = .Let
    }

    let local = body.declareLocal(name, token, place)
    local.isUsed    = body.isAggregate(type)
    local.isUnset   = needsValue(body, type)
    local.isFresh   = true
    local.jumpCount = cast(u32, body.jumps.count)
    if local.isUnset and flags & NodeFlag.VarLet != 0
    {
        discard requireDefault(body, type, token)
    }

    ownLocal(body)
}

// Returns the place of the result for the variable that every `return` gives, which nothing then
// moves.
//
// A small value that owns nothing is better in registers, then written once.
private func resultPlace(body: *Body, name: NameId, type: TypeId)->Operand
{
    const MaxRegisterSize = 64
    let isResult = name == body.returnedName and
                   name != 0 and
                   type == body.returnType and
                   body.resultAddress != NoValue and
                   (lifetimeOf(body.program, type) != .Zero or body.sizeOf(type) > MaxRegisterSize)
    return isResult ? Operand.place(type, body.resultAddress, flags: .Temporary) : Operand.nothing()
}

// Reserves registers, or memory when something needs the address of the variable.
func variableStorage(body: *Body, name: NameId, type: TypeId)->Operand
{
    let result = resultPlace(body, name, type)
    if result.kind == .Place
    {
        return result
    }

    let inMemory = body.isAggregate(type) or body.addressed.contains(name)
    return inMemory ? body.addStorage(type) : newRegister(body, type)
}

// Declares a name that holds `value`. `place` is where the value was meant to be built.
private func declareVariable(body: *Body, token: TokenId, value: Operand, flags: u8, place: Operand, node: NodeId = 0)
{
    if token != NoToken
    {
        declareNamed(body, body.unit, body.program.nameOf(body.unit, token), token, value, flags, place, node)
    }
}

// Declares the variable `name`, which the source `unit` writes.
func declareNamed(body: *Body, unit: u32, name: NameId, token: TokenId, value: Operand, flags: u8, place: Operand, node: NodeId = 0)
{
    let program = body.program
    let type    = value.type
    let isLet   = flags & NodeFlag.VarLet != 0
    if value.isError()
    {
        body.declareLocalOf(unit, name, token, value).isUsed = true
        return
    }

    // What never changes needs no storage when it is known.
    let lifetime = lifetimeOf(program, type)
    var known: Operand
    if isLet and value.isKnown() and not (lifetime & .Drop)
    {
        var held = value
        held.flags = held.flags & ~OperandFlags.Constant | .Let
        held.local = 0
        known      = held
    }

    // Its elements can still be written through a slice.
    if known.isKnown() and
       not body.addressed.contains(name) and
       not (body.lendsLets and holdsArray(program, type))
    {
        var held = known
        discard body.declareLocalOf(unit, name, token, held)
        if value.flags & .Checked and program.types.allowsNull(type)
        {
            body.checked.add(addPath(body, 0, cast(u32, body.locals.count)))
        }

        return
    }

    var held: Operand
    if body.isAggregate(type)
    {
        let isOwned  = value.flags & .Owned or lifetime == .Zero
        let isResult = name == body.returnedName and place.kind != .Place
        let isBuilt  = value.kind == .Place and
                       value.flags & (.Temporary | .Let) == .Temporary and
                       isOwned and
                       not isResult

        // Written later, a copy of named lanes changes nothing else once a variable holds it.
        held = isBuilt ? Operand.place(type, value.first, value.bits, value.flags) : place.kind == .Place ? place : variableStorage(body, name, type)
        if not isBuilt or value.flags & .Owned
        {
            discard give(body, held, value, node)
        }
    }
    else
    {
        held = variableStorage(body, name, type)
        body.store(held, value)
        if isLet and held.kind == .Value and value.kind == .Value
        {
            body.builder.keepOrigin(value.first, held.first)
        }

        if held.kind == .Value and
           value.kind == .Value and
           TypeTable.isAddress(body.kindOf(type)) and
           token != NoToken
        {
            let position = positionOf(program, body.unit, node)
            body.builder.marks.views.add(ViewMark{held.first, position, name})
        }
    }

    held.flags = isLet ? .Let : held.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    held.local = 0
    let source = isLet and body.kindOf(type) == .Slice and node != 0 and body.tree().kindOf(node) == .Identifier
                 ? body.findLocal(body.nameOf(node))
                 : 0
    let isOfConstant = source != 0 and body.locals[source - 1].known.isKnown()
    let local        = body.declareLocalOf(unit, name, token, held)
    local.known      = known
    local.isConstant = isOfConstant
    if isLet and body.referred.isKnown() and value.kind == .Value and value.first == body.referredFrom
    {
        local.known = Operand.data(type, body.referred.bits)
    }

    body.referred = {}
    ownLocal(body)
    if body.program.types.allowsNull(type) and isPresent(body, value)
    {
        body.checked.add(addPath(body, 0, cast(u32, body.locals.count)))
    }
}

// Returns whether a value of type `type` has an array in it.
private func holdsArray(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.kindOf(type)
    if kind != .Struct and kind != .Record
    {
        return kind == .Array
    }

    let layout = program.types.structOf(type)
    for i in layout.fieldCount
    {
        if holdsArray(program, program.types.fields[layout.firstField + i].type)
        {
            return true
        }
    }

    return false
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
    let known = flags & NodeFlag.VarConst != 0
                ? evaluateConstant(body, init, Native.Invalid, 0)
                : evaluateValue(body, init)
    let value = settle(body, known, init)

    unpack(body, tree.child(node, Slot.VarDeclDestructuring.Pattern), value, flags, init)
}

// Gives each name of a pattern the field it stands for. `flags` tells how the names are declared,
// and is zero when they are existing places.
private func unpack(body: *Body, pattern: NodeId, given: Operand, flags: u8, source = 0_u32)
{
    let program = body.program
    let tree    = body.tree()

    // A loop shows the tuples of an array where they are.
    let shown    = body.typeOf(given.type).kind == .Pointer ? body.typeOf(given.type).element : 0_u32
    let value    = shown != 0 and body.typeOf(shown).flags & .Tuple != .Zero ? followPointer(body, given, pattern) : given
    let children = tree.childList(pattern, Slot.AssignList.Children)
    let names    = tree.childList(pattern, Slot.AssignList.FieldNames)
    let isNamed  = tree.node(pattern).flags & NodeFlag.PatternNamed != 0
    let kind     = value.isError() ? TypeKind.Invalid : body.kindOf(value.type)
    var problem  = value.isError()
    if not problem and kind != .Struct and kind != .Record
    {
        let literal = plainLiteral(tree, source)
        body.report(.SemaErrDecompositionNotStruct, pattern, {"type", literal.count != 0 ? String.from(literal) : program.typeName(value.type)})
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
    let layout  = deref program.types.structOf(value.type)
    let isSplit = splitOwned(body, value)
    if not isNamed and children.count != layout.fieldCount
    {
        let isMore = children.count > layout.fieldCount
        let count  = Format.toString("%", layout.fieldCount)
        body.report(isMore ? .SemaErrDecompositionTooManyNames : .SemaErrDecompositionNotEnoughNames,
                    isMore ? children[layout.fieldCount] : pattern,
                    {"count", count})
    }

    for child, i in children
    {
        var piece = Operand.error()
        if isNamed
        {
            let name = program.nameOf(body.unit, names[i])
            for j in i where program.nameOf(body.unit, names[j]) == name
            {
                program.reportToken(body.unit, .SemaErrDecompositionDuplicateField, names[i], {"value", program.names.get(name)})
                break
            }

            piece = readLate(body, fieldOf(body, value, name, child), child)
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
            piece = readLate(body, placeOfField(body, value, ref field), child)
        }

        if isSplit and lifetimeOf(program, piece.type) != .Zero
        {
            piece.flags |= .Owned
        }

        // The fields of a value being replaced are all read first. One with a lifetime is copied once, straight
        // to its new place.
        let isRead = flags == 0 and (isSplit or lifetimeOf(program, piece.type) == .Zero)
        assignPiece(body, child, isRead ? body.detach(piece) : piece, flags)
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

        declareVariable(body, token, value, flags, Operand.nothing(), node)
    }
}

// ------------------------------------------------------------------------------------------------
// Assignments

// Returns whether no target of a pattern is a part of the local variable `local`, whatever they are.
private func isApart(body: *Body, pattern: NodeId, local: u32)->bool
{
    let tree = body.tree()
    if local == 0 or not body.locals[local - 1].isOwner
    {
        return false
    }

    for child in tree.childList(pattern, Slot.AssignList.Children)
    {
        let kind = tree.kindOf(child)
        if kind == .AssignList and not isApart(body, child, local)
        {
            return false
        }

        if kind == .AssignIgnore or kind == .AssignList
        {
            continue
        }

        let path = pathOf(body, child)
        let root = path == 0 ? 0_u32 : rootOf(body, path)
        if root == 0 or root == local or not body.locals[root - 1].isOwner
        {
            return false
        }
    }

    return true
}

func lowerAssignment(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let left      = tree.child(node, Slot.AssignStmt.Left)
    let right     = tree.child(node, Slot.AssignStmt.Right)
    let operator  = body.operatorOf(node)
    let modifiers = tree.node(node).modifiers
    let isPlain   = operator == .SymEqual
    let isDropped = modifiers & (NodeModifier.NoDrop | NodeModifier.Relocate) == 0
    writeContract(body, left, isPlain ? right : 0)
    if tree.kindOf(left) == .AssignList
    {
        for child in tree.childList(left, Slot.AssignList.Children)
        {
            writeContract(body, child, 0)
        }

        if isPlain and tree.node(left).flags & NodeFlag.PatternDestructuring != 0
        {
            // A tuple of variables is read before any of them is written. One with a lifetime is copied once.
            var value = settle(body, evaluateWith(body, right, Native.Invalid, modifiers), right)
            if value.kind == .Place and
               value.flags & .Temporary == .Zero and
               (lifetimeOf(body.program, value.type) == .Zero or not isApart(body, left, value.local))
            {
                value = ownCopy(body, value, right)
            }

            unpack(body, left, value, 0)
            return
        }

        // Every place is known before the value, which is computed once.
        let children = tree.childList(left, Slot.AssignList.Children)
        var targets: Array!{Operand}
        for child in children
        {
            let isIgnored = tree.kindOf(child) == .AssignIgnore
            targets.add(isIgnored ? Operand.nothing() : openSlot(body, targetOf(body, child, isPlain), child))
        }

        // A literal takes its type from the first place it is written in.
        let hint  = targets[0].isValue() ? targets[0].type : Native.Invalid
        let given = isPlain ? evaluateWith(body, right, hint, modifiers) : evaluateValue(body, right, hint)
        var value = body.detach(settleMove(body, given, right))
        body.locate(node)
        if isPlain and
           value.isValue() and
           hint != Native.Invalid and
           value.type != hint and
           body.kindOf(hint) == .Struct
        {
            // One conversion serves every place of the same type, unless it cannot be copied.
            var isSame = lifetimeOf(body.program, hint) & .Unique == .Zero
            for ref target in targets
            {
                isSame = isSame and (not target.isValue() or target.type == hint)
            }

            value = isSame ? body.detach(convert(body, value, hint, right, {isGiven: true})) : value
        }

        value.flags &= ~(OperandFlags.Owned | .Temporary)

        for child, i in children where targets[i].isValue()
        {
            let target = targets[i]
            markOverwrite(body, target, child)
            if isPlain
            {
                write(body, target, value, child, right)
                proveTarget(body, child, target, value, child)
            }
            else
            {
                lowerCompound(body, plainOperator(operator), modifiers, target, value, node, child, right)
            }
        }

        return
    }

    var target = Operand.nothing()
    let isPart = tree.kindOf(left) == .IndexListExpr or
                 tree.kindOf(left) == .IndexExpr and
                 tree.kindOf(tree.slot(left, 1)) != .RangeExpr
    if isPart
    {
        let value = evaluateIndexed(body, left)
        if value.isError()
        {
            discard evaluateQuietly(body, right)
            return
        }

        if value.flags & .Temporary and body.kindOf(value.type) == .Struct
        {
            discard rejectTemporary(body, left)
            discard evaluateQuietly(body, right)
            return
        }

        if isHeldByLet(value) and body.kindOf(value.type) == .Struct
        {
            discard checkTarget(body, value, tree.slot(left, 0))
            discard evaluateQuietly(body, right)
            return
        }

        // A function that sets an element receives the value, and decides what it does with the previous one.
        if (modifiers == 0 or isPlain and modifiers & ~(NodeModifier.Move | NodeModifier.Relocate | NodeModifier.NoDrop) == 0) and
           assignSpecial(body, value, node, isPlain ? .Invalid : plainOperator(operator))
        {
            return
        }

        target = checkTarget(body, indexOf(body, value, left, true), left)
    }
    else
    {
        if isPlain and modifiers == 0 and joinExtreme(body, left, right)
        {
            return
        }

        body.isJoining = isJoined(body, left, isPlain ? .Invalid : plainOperator(operator))
        let named = targetOf(body, left, isPlain)
        body.isJoining = false
        target         = openSlot(body, named, left, tree.kindOf(right) == .NullLiteral)
    }

    if target.isError()
    {
        discard evaluateQuietly(body, right)
        return
    }

    markOverwrite(body, target, node)
    if isPlain
    {
        let made = isDropped ? setLiteral(body, target, right) : Operand.nothing()
        if made.kind != .Nothing
        {
            markCase(body, target)
            return
        }

        let previous = openEnum(body, target.type)
        let value    = evaluateWith(body, right, target.type, modifiers)
        body.bareEnum = previous
        body.locate(node)
        write(body, target, value, left, right, isDropped)

        // The address of the first element of a slice tells nothing, since there may be none.
        let isBuffer = value.kind == .Value and
                       tree.kindOf(right) == .MemberAccessExpr and
                       body.program.names.get(body.nameOf(tree.child(right, Slot.MemberAccessExpr.Name))) == "buffer"
        proveTarget(body, left, target, isBuffer ? Operand{kind: .Value, type: target.type} : value, right)
        return
    }

    let kind   = tree.kindOf(insideParens(tree, right))
    let isOpen = kind == .FunctionExpr or kind == .ClosureExpr or kind == .ArrayLiteral
    if isOpen and
       modifiers == 0 and
       setSpecial(body, target, Operand.nothing(), plainOperator(operator), node, right)
    {
        return
    }

    let value = evaluateValue(body, right, target.type)
    body.locate(node)
    lowerCompound(body, plainOperator(operator), modifiers, target, value, node, left, right)
}

// The parser represents Swag.min and Swag.max as intrinsics. No user-defined call,
// reordered arguments or nested read of the running value may observe a partial result.
func extremeArgument(body: *Body, right: NodeId, name: NameId, op: ReductionOp)->NodeId
{
    let tree      = body.tree()
    let intrinsic = op == .Min ? IntrinsicKind.Min : IntrinsicKind.Max
    if tree.kindOf(right) != .IntrinsicCallExpr or
       tree.child(right, Slot.IntrinsicCallExpr.Intrinsic) != cast(u32, intrinsic)
    {
        return 0
    }

    let arguments = tree.childList(right, Slot.IntrinsicCallExpr.Arguments)
    if arguments.count != 2 or
       tree.kindOf(arguments[0]) != .Identifier or
       body.nameOf(arguments[0]) != name
    {
        return 0
    }

    return arguments[1]
}

private func joinExtreme(body: *Body, left, right: NodeId)->bool
{
    if body.tree().kindOf(left) != .Identifier or body.tree().kindOf(right) != .IntrinsicCallExpr
    {
        return false
    }

    let name  = body.nameOf(left)
    let index = body.findLocal(name)
    if index == 0
    {
        return false
    }

    let op = body.locals[index - 1].reduction
    if op != .Min and op != .Max
    {
        return false
    }

    let argument = extremeArgument(body, right, name, op)
    if argument == 0
    {
        return false
    }

    body.isJoining = true
    let target = targetOf(body, left, true)
    body.isJoining = false
    let value = convert(body, evaluateValue(body, argument, Native.U32), Native.U32, argument)
    if not target.isError() and not value.isError()
    {
        let current   = body.scalar(target)
        let candidate = body.scalar(value)
        let better    = op == .Min ? body.builder.compare(.LtU, .I32, candidate, current)
                        : body.builder.compare(.LtU, .I32, current, candidate)
        body.store(target, Operand.value(Native.U32, body.builder.compute(.Select, .I32, candidate, current, better)))
    }

    return true
}

// Returns whether an assignment joins a value to a variable captured with `reduce`, with its operator.
private func isJoined(body: *Body, left: NodeId, operator: TokenKind)->bool
{
    let tree  = body.tree()
    let index = tree.kindOf(left) == .Identifier ? body.findLocal(body.nameOf(left)) : 0_u32
    let sign  = reductionSign(operator)
    return index != 0 and sign != .Invalid and body.locals[index - 1].reduction == sign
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
    // The address of a struct stands for the struct, since nothing else can be added to it.
    let owner = body.typeOf(target.type)
    if owner.kind == .Pointer and
       not (owner.flags & .Maybe) and
       body.program.types.storageKind(owner.element) == .Struct and
       modifiers == 0 and
       value.isValue()
    {
        let place = followPointer(body, target, left)
        if hasSpecial(body, place, "opAssign") and setSpecial(body, checkTarget(body, place, left), value, operator, node, right)
        {
            return
        }
    }

    let isShift   = operator == .SymLowerLower or operator == .SymGreaterGreater
    let isAddress = TypeTable.isAddress(body.kindOf(target.type))
    var other     = value
    if not isShift and
       not isAddress and
       TypeTable.isNumeric(body.kindOf(target.type)) and
       value.isValue()
    {
        other = convert(body, value, target.type, right)
        if other.isError()
        {
            body.report(.SemaNoteAssignmentTargetHere, left)
        }
    }

    if value.isValue() and modifiers == 0 and setSpecial(body, target, value, operator, node, right)
    {
        return
    }

    if value.isValue() and body.program.types.storageKind(target.type) == .Struct
    {
        discard rejectOperands(body, target, value, node, left, right)
        return
    }

    var current = target
    current.flags &= ~OperandFlags.Variable
    let result = applyBinary(body, operator, modifiers, current, other, node, left, right)
    let error  = body.program.lastPlace.id
    if result.isError() and (error == .SemaErrLiteralOverflow or error == .SemaErrSignedUnsigned)
    {
        body.report(.SemaNoteAssignmentTargetHere, left)
    }

    if not result.isError()
    {
        let final = convert(body, result, target.type, node, {isComputed: true})
        if final.isError()
        {
            body.report(.SemaNoteAssignmentTargetHere, left)
        }

        write(body, target, final, left, node)
        forgetFields(body, target.path)
    }
}

// Stores a value in the place an expression names.
private func assign(body: *Body, node: NodeId, value: Operand, valueNode: NodeId)
{
    let target = openSlot(body, targetOf(body, node), node)
    if not target.isError()
    {
        markOverwrite(body, target, node)
        write(body, target, value, node, valueNode)
        proveTarget(body, node, target, value, valueNode)
    }
}

// Remembers what a plain assignment tells about the place it writes.
private func proveTarget(body: *Body, node: NodeId, target, value: Operand, valueNode: NodeId)
{
    let tree = body.tree()
    if tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .KwdDeref
    {
        // The pointer keeps its value.
        forgetFields(body, target.path)
        return
    }

    forgetPath(body, target.path)
    if body.program.types.kindOf(target.type) == .Struct
    {
        proveWritten(body, node, target, value, valueNode)
    }

    // A variable, or one of its fields.
    let path   = pathOf(body, node)
    let parent = path == 0 ? 0_u32 : body.paths[path - 1].parent
    let isNear = path != 0 and (parent == 0 or body.paths[parent - 1].parent == 0)
    if isNear and body.locals[rootOf(body, path) - 1].isUnset
    {
        markAssigned(body, path)
    }

    // Only the type of the value counts: a place does not take over what is proven about another one.
    let isKnown = value.kind == .Data or value.kind == .Function or not (value.flags & .Unproven) and not body.program.types.allowsNull(value.type)
    if (value.isError() or isKnown) and
       (target.flags & .Late or body.program.types.allowsNull(target.type))
    {
        addFact(body, node)
    }
}

func write(body: *Body, target, value: Operand, node, valueNode: NodeId, isDropped = true)
{
    // What `#move` names replaces the target as it is.
    let isTaken = value.flags & .Moved and value.type == target.type
    if isDropped and
       value.isValue() and
       not isTaken and
       setSpecial(body, target, value, .Invalid, node, valueNode)
    {
        return
    }

    let result = convert(body, value, target.type, valueNode)
    if target.kind == .Place and
       not result.isError() and
       lifetimeOf(body.program, target.type) != .Zero
    {
        assignOwned(body, target, result, node, valueNode, isDropped)
        markCase(body, target)
        return
    }

    let isSame = result.kind == .Place and
                 target.kind == .Place and
                 result.first == target.first and
                 result.bits == target.bits
    if not isSame
    {
        body.store(keepIdentity(body, target), result)
        if isLaneCopy(body.program, target)
        {
            writeBackLanes(body, target)
        }

        leaveMoved(body, target, result, valueNode)
        markCase(body, target)
    }
}

// Evaluates what an assignment writes, which can be a variable that has no value yet or its field.
func evaluateTarget(body: *Body, node: NodeId)->Operand
{
    let tree  = body.tree()
    let isDot = tree.kindOf(node) == .MemberAccessExpr and tree.node(node).flags & NodeFlag.MemberOptional == 0
    let root  = isDot ? tree.slot(node, 0) : node
    let local = tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0_u32
    if local == 0 or not body.locals[local - 1].isUnset
    {
        return evaluateSlot(body, node)
    }

    let value = useLocal(body, local)
    return isDot ? memberOf(body, value, tree.slot(node, 1), node) : value
}

// Returns the place an expression names, or reports that nothing can be assigned to it.
private func targetOf(body: *Body, node: NodeId, isPlain = true)->Operand
{
    return checkTarget(body, isPlain ? evaluateTarget(body, node) : evaluatePlace(body, node), node)
}

private func rejectCapture(body: *Body, index: u32, node: NodeId)->Operand
{
    let local = body.locals[index - 1]
    let name  = body.program.names.get(local.name)
    body.report(.SemaErrAssignToCapture, node, {"sym", name})
    body.program.reportToken(local.source, .SemaNoteCaptureDeclaredHere, local.token, {"sym", name})
    return Operand.error()
}

// Returns the expression at the start of the fields and the elements that `node` reaches.
private func startOf(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var result = node
    while tree.kindOf(result) == .MemberAccessExpr or
          tree.kindOf(result) == .IndexExpr or
          tree.kindOf(result) == .IndexListExpr or
          tree.kindOf(result) == .ParenExpr
    {
        result = tree.slot(result, 0)
    }

    return result
}

// Returns the variable that an expression reaches something from, without reading what it holds, or zero.
private func rootLocal(body: *Body, node: NodeId)->u32
{
    let tree = body.tree()
    let root = startOf(tree, node)

    // A leading dot stands for what `with` opened.
    if tree.kindOf(root) == .AutoMemberAccessExpr
    {
        let path = pathOf(body, root)
        return path == 0 ? 0 : rootOf(body, path)
    }

    return tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0
}

// Returns the capture without `var` that holds what an expression names, or zero.
//
// What a captured pointer or slice leads to is not held by the closure.
func readOnlyCapture(body: *Body, value: Operand, node: NodeId)->u32
{
    if not (value.flags & (OperandFlags.Let | .Parameter))
    {
        return 0
    }

    let local = rootLocal(body, node)
    return local != 0 and body.locals[local - 1].isFixed ? local : 0
}

// Returns the struct received by value that an expression reaches something from, or zero.
//
// Its fields and what they show belong to the caller, unless the code names the place itself with `deref`.
private func lentStruct(body: *Body, node: NodeId)->u32
{
    let tree = body.tree()
    var root = node
    while tree.kindOf(root) == .MemberAccessExpr or
          tree.kindOf(root) == .IndexExpr or
          tree.kindOf(root) == .IndexListExpr
    {
        // The address of the elements names the place too.
        if tree.kindOf(root) == .MemberAccessExpr and body.program.names.get(body.nameOf(tree.slot(root, 1))) == "buffer"
        {
            return 0
        }

        root = tree.slot(root, 0)
    }

    // A leading dot stands for what `with` opened, which can be inside of the parameter.
    let path  = tree.kindOf(root) == .AutoMemberAccessExpr ? pathOf(body, root) : 0_u32
    let named = root != node and tree.kindOf(root) == .Identifier
    let local = path != 0 ? rootOf(body, path) : named ? body.findLocal(body.nameOf(root)) : 0_u32
    if local == 0 or not (body.locals[local - 1].value.flags & .Parameter)
    {
        return 0
    }

    // No code calls a shader: what its parameters show belongs to the device.
    if body.function != NoValue and hasShaderStage(body.program, body.program.function(body.function).attributes.uses)
    {
        return 0
    }

    // A function has its own copy of an array, but a macro only has the one of its caller.
    let kind    = body.kindOf(body.locals[local - 1].value.type)
    let isArray = kind == .Array and
                  body.locals[local - 1].isExpanded and
                  tree.kindOf(node) == .IndexExpr and
                  tree.slot(node, 0) == root
    return kind == .Struct or kind == .Record or isArray ? local : 0_u32
}

// Checks that a value can be written, and tells why it cannot.
func checkTarget(body: *Body, target: Operand, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    if target.isError()
    {
        return target
    }

    if not target.isValue()
    {
        return rejectNonValue(body, target, node)
    }

    let fixed = tree.kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0_u32
    if fixed != 0 and body.locals[fixed - 1].isFixed
    {
        return rejectCapture(body, fixed, node)
    }

    let lent = lentStruct(body, node)
    if lent != 0
    {
        return body.reject(.SemaErrAssignToConst, node, {"value", program.names.get(body.locals[lent - 1].name)})
    }

    if target.flags & .Mutable
    {
        if isLaneCopy(program, target)
        {
            var copy = target
            copy.flags &= ~OperandFlags.Temporary
            return repeatsLane(program, target)
                   ? body.reject(.SemaErrSimdLaneRepeated, node, {"value", program.names.get(body.nameOf(tree.slot(insideParens(tree, node), 1)))})
                   : copy
        }

        if target.flags & .Temporary
        {
            return rejectTemporary(body, node)
        }

        return target
    }

    if target.flags & .Guarded and tree.kindOf(node) == .MemberAccessExpr
    {
        // A name after a dot is a field here, and not a value of an enum.
        let part  = tree.slot(node, 0)
        let owner = settle(body, tree.kindOf(part) == .AutoMemberAccessExpr ? evaluate(body, part) : evaluateQuietly(body, part), node)
        let type  = owner.isValue() ? followPointer(body, owner, node).type : target.type
        let name  = body.nameOf(tree.slot(node, 1))
        let index = program.types.kindOf(type) == .Struct ? findField(ref program.types, deref program.types.structOf(type), name) : NoValue
        if index != NoValue
        {
            reportKept(body, .SemaErrFieldReadonly, node, type, deref ref program.types.fields[index])
            return Operand.error()
        }

        return body.reject(.SemaErrFieldReadonly, node, {"sym", program.names.get(name)}, {"type", program.typeName(type)})
    }

    let held = readOnlyCapture(body, target, node)
    if held != 0
    {
        return rejectCapture(body, held, node)
    }

    // The declaration at the start of the expression tells why.
    let root = startOf(tree, node)

    let id    = tree.kindOf(root) == .Identifier ? body.nameOf(root) : 0_u32
    let name  = program.names.get(id)
    let local = id != 0 ? body.findLocal(id) : 0_u32
    var token = local != 0 ? body.locals[local - 1].token : NoToken
    let unit  = local != 0 ? body.locals[local - 1].source : body.unit
    if target.flags & .Let and not (target.flags & .Temporary)
    {
        body.report(.SemaErrAssignToLet, node, {"sym", name})
        if token != NoToken
        {
            program.reportToken(unit, .SemaNoteLetVariableDeclaredHere, token, {"sym", name})
        }

        return Operand.error()
    }

    if local != 0 and body.locals[local - 1].isCapture and not (target.flags & .Let)
    {
        return rejectCapture(body, local, node)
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
            program.reportToken(unit, .SemaNoteConstantDeclaredHere, token, {"sym", name})
        }

        return Operand.error()
    }

    if target.flags & .Parameter
    {
        return body.reject(.SemaErrAssignToConst, node, {"value", name})
    }

    if target.flags & .Temporary
    {
        return rejectTemporary(body, node)
    }

    return target.kind == .Place or isConstElement(body, node)
           ? body.reject(.SemaErrAssignToConst, node)
           : body.reject(.SemaErrAssignNotLvalue, node)
}

// Returns whether an expression names an element of what a constant slice or pointer refers to.
private func isConstElement(body: *Body, node: NodeId)->bool
{
    let tree  = body.tree()
    let inner = insideParens(tree, node)
    return tree.kindOf(inner) == .IndexExpr and
           body.typeOf(lookQuietly(body, tree.slot(inner, 0)).type).flags & .Const != .Zero
}
