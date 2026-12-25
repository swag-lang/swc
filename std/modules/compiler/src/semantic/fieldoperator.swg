#global internal
#global namespace Semantic

using Core

// Reads `Swag.Operators(opEquals, opCompare)`.
func readOperators(program: *Program, unit: u32, list: [..] const u32, result: *Attributes)->bool
{
    let tree = program.treeOf(unit)
    for node in list
    {
        let kind = tree.kindOf(node)
        if kind != .Identifier and kind != .StringLiteral
        {
            return false
        }

        let name = program.tokenText(unit, tree.node(node).token)
        switch name
        {
        case "opEquals", "\"opEquals\"":   result.flags |= .Equals
        case "opCompare", "\"opCompare\"": result.flags |= .Compare
        default: program.report(unit, .SemaErrOperatorAttributeInvalidOperator, node, {"value", name})
        }
    }

    return true
}

// Adds the operators that `Swag.Operators` asks for on a struct whose fields are known.
func addOperators(program: *Program, type: TypeId, id: SymbolId)
{
    let flags = program.symbols[id].attributes.flags
    if flags & .Compare
    {
        addOperator(program, type, id, "opCompare", .Compare)
    }

    if flags & .Equals
    {
        addOperator(program, type, id, "opEquals", .Equals)
    }
}

private func addOperator(program: *Program, type: TypeId, id: SymbolId, text: string, flag: AttributeFlags)
{
    let owner = deref ref program.symbols[id]
    let name  = program.names.intern(text)
    let title = String.from(program.names.get(owner.name))
    let known = program.find(id, name)
    if known != 0
    {
        program.report(owner.unit, .SemaErrOperatorGenerationDuplicate, nodeOfName(program, owner, text), {"spec-op", text}, {"decl-sym", title})
        program.reportToken(program.symbols[known].unit, .SemaNoteOtherDefinition, program.symbols[known].token, {"tok", text})
        return
    }

    let layout = deref program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if isCompared(program, field) and not isSupported(program, field.type, name, flag)
        {
            program.reportToken(owner.unit, .SemaErrOperatorGenerationFieldUnsupported, field.token, {"spec-op", text}, {"decl-sym", title}, {"sym", program.names.get(field.name)})
            helpMissing(program, field.type, text)
            return
        }
    }

    let index = addFunction(program, {
        kind: .Fields,
        signatureState: .Done,
        isMethod: true,
        isLazy: program.units[owner.unit].isLazy,
        container: id,
        unit: owner.unit,
        node: owner.node,
        receiver: type,
        firstParam: cast(u32, program.params.count),
        paramCount: 2,
        returnType: flag == .Equals ? Native.Bool : Native.S32,
        attributes: {checks: owner.attributes.checks}})
    program.params.add(Parameter{name: ReceiverName, token: NoToken, type: program.types.pointerTo(type, .Const), isMe: true})
    program.params.add(Parameter{name: program.names.intern("other"), token: NoToken, type: type})
    let symbol = program.declare({
        kind: .Function,
        state: .Done,
        parent: id,
        name: name,
        unit: owner.unit,
        node: owner.node,
        token: owner.token,
        index: index,
        isPublic: owner.isPublic})
    program.function(index).symbol = symbol
    reportSameSignature(program, index)
}

// Returns where `Swag.Operators` names an operator of a struct.
private func nodeOfName(program: *const Program, owner: Symbol, name: string)->NodeId
{
    let tree = program.treeOf(owner.unit)
    let item = nodeOfUse(program, owner.attributes.uses, "Operators")
    let call = item != 0 ? tree.child(item, Slot.Attribute.Call) : 0_u32
    if call != 0 and tree.kindOf(call) == .CallExpr
    {
        for node in tree.childList(call, Slot.CallExpr.Arguments) where program.tokenText(owner.unit, tree.node(node).token) == name
        {
            return node
        }
    }

    return owner.node
}

// Returns whether the operators of a struct look at a field.
func isCompared(program: *const Program, field: Field)->bool => nodeOfUse(program, field.uses, "OperatorIgnore") == 0

// Returns whether two values of the type of a field can be compared.
private func isSupported(program: *Program, type: TypeId, name: NameId, flag: AttributeFlags)->bool
{
    let kind = program.types.storageKind(type)
    if kind == .Struct
    {
        let symbol = program.types.structOf(type).symbol
        return symbol != 0 and (program.find(symbol, name) != 0 or program.symbols[symbol].attributes.flags & flag != .Zero)
    }

    let isNumber = TypeTable.isInteger(kind) or TypeTable.isFloat(kind) or kind == .Rune
    let isPlain  = isNumber or TypeTable.isAddress(kind)
    return kind == .Invalid or isPlain or flag == .Equals and (kind == .Bool or TypeTable.isPair(kind))
}

// Writes the operator of a struct that compares its fields in their order.
func lowerFields(program: *Program, index: u32)
{
    let info  = deref program.function(index)
    let outer = enterDeclaration(program, info.container)
    defer leaveDeclaration(program, outer)
    let isEquality = info.returnType == Native.Bool
    var body       = Body{
        program: program,
        unit: info.unit,
        function: index,
        parent: info.container,
        receiver: info.receiver,
        returnType: info.returnType,
        checks: info.attributes.checks,
        resultAddress: NoValue,
        errorAddress: NoValue}
    let name = program.fullName(info.symbol)
    body.builder.start(name.toString(), isEquality ? .I8 : .I32)
    let left   = Operand.place(info.receiver, body.builder.newValue(.I64))
    let right  = Operand.place(info.receiver, body.builder.newValue(.I64))
    let layout = deref program.types.structOf(info.receiver)
    body.builder.target.paramCount = 2
    body.locate(info.node)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if not isCompared(program, field)
        {
            continue
        }

        let a      = placeOfField(ref body, left, ref field)
        let b      = placeOfField(ref body, right, ref field)
        let result = compareValues(ref body, isEquality ? .SymEqualEqual : .SymLessEqualGreater, a, b, info.node, info.node, info.node)
        if result.isError()
        {
            program.function(index).bodyState = .Failed
            return
        }

        let order = body.scalar(result)
        let next  = body.builder.addBlock()
        let stop  = body.builder.addBlock()
        let isEnd = isEquality ? order : body.builder.compare(.Eq, .I32, order, body.builder.constant(.I32, 0))
        body.builder.branch(isEnd, next, stop)
        body.builder.begin(stop)
        body.builder.leave(order)
        body.builder.begin(next)
    }

    body.builder.leave(isEquality ? body.builder.constant(.I8, 1) : body.builder.constant(.I32, 0))
    body.builder.finish()
    deref ref program.module.functions[info.target] = #move body.builder.target
    program.function(index).bodyState = .Done
}
