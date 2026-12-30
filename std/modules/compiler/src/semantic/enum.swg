#global internal
#global namespace Semantic

using Core

// Resolves the members of an enum.

func resolveEnum(program: *Program, index: u32)
{
    let first = deref ref program.types.enums[index]
    if first.state == .Done or first.state == .Failed
    {
        return
    }

    let symbol = deref ref program.symbols[first.symbol]
    if first.state == .Running
    {
        reportCycle(program, first.symbol)
        program.types.enums[index].state = .Failed
        return
    }

    program.types.enums[index].state = .Running
    openNeed(program, first.symbol)
    defer closeNeed(program)
    let outer = enterDeclaration(program, symbol.parent)
    defer leaveDeclaration(program, outer)
    var use     = symbol.attributes.uses
    var isFlags = first.isFlags
    while use != 0
    {
        let item = program.attributeUses[use - 1]
        if item.known == 0 and adoptUse(program, use - 1)
        {
            isFlags = isFlags or program.names.get(program.attributeUses[use - 1].known) == "EnumFlags"
        }
        use     = item.previous
    }

    program.types.enums[index].isFlags = isFlags
    let layout = deref ref program.types.enums[index]
    if let extensible = findUse(program, symbol.attributes.uses, "Extensible") where layout.isFlags or layout.isOpen
    {
        program.report(extensible.unit, .SemaErrExtensibleEnumNeedsClosedValues, extensible.item)
    }

    let tree       = program.treeOf(symbol.unit)
    let typeNode   = tree.child(symbol.node, Slot.EnumDecl.Type)
    var body       = Body.forConstants(program, symbol.unit, symbol.parent)
    var underlying = layout.isFlags ? Native.U32 : Native.S32
    var isRefused  = false
    if typeNode != 0
    {
        underlying = resolveType(ref body, typeNode)
        let kind = program.types.kindOf(underlying)
        if layout.isFlags and (not TypeTable.isInteger(kind) or TypeTable.isSigned(kind))
        {
            program.report(symbol.unit, .SemaErrInvalidEnumFlagsType, typeNode, {"type", program.typeName(underlying)})
            underlying = Native.U32
        }
        else if not TypeTable.isInteger(kind) and
                not TypeTable.isFloat(kind) and
                kind != .Bool and
                kind != .Rune and
                kind != .String and
                kind != .Array and
                kind != .Slice
        {
            program.report(symbol.unit, .SemaErrInvalidEnumType, typeNode, {"type", program.typeName(underlying)})
            isRefused  = true
            underlying = Native.S32
        }
        else if kind == .Array and program.types.get(underlying).strict != 0
        {
            // The values are constants, which the alias does not say.
            underlying = program.types.withFlags(program.types.plainOf(underlying), .Const)
        }
    }

    let record = deref program.types.get(underlying)
    with program.types.records[layout.type]
    {
        .element = underlying
        .size    = record.size
        .align   = record.align
    }

    program.types.enums[index].underlying = underlying
    body.owner = layout.type

    // A value can use the previous ones, so they are published as they are found.
    let children = tree.childList(tree.child(symbol.node, Slot.EnumDecl.Body), Slot.EnumBody.Children)
    var distinct: HashTable!{u64, bool}     // The values so far, when no two can be the same
    var next     = Operand.constant(underlying, layout.isFlags ? 1 : 0)
    var mixed    = 0_u64     // Last value of a flag enum when it holds several flags, which no value can follow
    if children.count == 0 and not isRefused
    {
        program.reportToken(symbol.unit, .SemaErrEmptyEnum, symbol.token)
    }

    program.types.enums[index].firstMember = cast(u32, program.types.members.count)
    var waiting: Array!{NodeId}

    func open(waiting: *Array!{NodeId}, list: [..] const u32)
    {
        for item in reversed(list)
        {
            waiting.add(item)
        }
    }

    open(ref waiting, children)
    while waiting.count != 0
    {
        let child = waiting.popBack()
        switch tree.kindOf(child)
        {
        case .CompilerDiagnostic:
            checkCompilerDiagnostic(ref body, child)
            continue

        case .CompilerIf:
            let isMet  = evaluateDeclarationCondition(ref body, tree.child(child, Slot.CompilerIf.Condition))
            let branch = tree.child(child, isMet ? Slot.CompilerIf.Then : Slot.CompilerIf.Else)
            if branch != 0
            {
                waiting.add(branch)
            }

            continue

        case .CompilerSwitch:
            program.choosing += 1
            let branch = chooseSection(ref body, child)
            program.choosing -= 1
            if branch != 0
            {
                waiting.add(branch)
            }

            continue

        case .TopLevelBlock, .AggregateBody, .EnumBody:
            open(ref waiting, tree.listOf(child, 0))
            continue

        default:
            break
        }

        var item  = child
        var given = Attributes{checks: body.checks, warnings: body.warnings}
        while tree.kindOf(item) == .AttributeList
        {
            given = readAttributes(program, symbol.unit, item, .EnumValue, given, symbol.parent)
            item  = tree.child(item, Slot.AttributeList.Body)
        }

        if tree.kindOf(item) != .EnumValue
        {
            discard body.unsupported(item, "this enum member")
            continue
        }

        let init = tree.child(item, Slot.EnumValue.Init)
        if init != 0
        {
            var value = evaluate(ref body, init, underlying)
            if value.type == layout.type and value.isValue()
            {
                // The members read by their names, and what joins them, have the type of the enum.
                value.type = underlying
            }

            if value.isValue() and
               body.typeOf(value.type).strict != 0 and
               body.kindOf(value.type) == .Array
            {
                value.type = program.types.withFlags(program.types.plainOf(value.type), .Const)
            }

            next = requireKnown(ref body, convert(ref body, value, underlying, init, {role: .Initial}), init)
        }

        else if mixed != 0
        {
            // One flag cannot follow several of them.
            let text = Format.toString("%", mixed)
            program.reportToken(symbol.unit, .SemaErrFlagEnumPower2, tree.node(item).token, {"value", text})
            next = Operand.error()
        }
        else if not isRefused and not TypeTable.isInteger(program.types.kindOf(underlying))
        {
            program.report(symbol.unit,
                           .SemaErrMissingEnumValue,
                           item,
                           {"tok", program.names.get(body.nameOf(item))},
                           {"type", program.typeName(underlying)})
        }

        var member = EnumMember{
            token: tree.node(item).token,
            bits: next.bits,
            count: next.count,
            uses: given.uses,
            isData: next.kind == .Data}
        member.name = body.nameOf(item)
        program.types.gatherMembers(index)

        let isDistinct = symbol.attributes.flags & .Distinct != .Zero
        let isRepeated = program.types.findMember(index, member.name) != NoValue or isDistinct and distinct.contains(member.bits)
        if isDistinct
        {
            discard distinct.findOrAdd(member.bits)
        }

        let start = isRepeated ? program.types.enums[index].firstMember : cast(u32, program.types.members.count)
        for i in start until cast(u32, program.types.members.count)
        {
            if isDistinct and program.types.members[i].bits == member.bits
            {
                discard body.unsupported(item, "an enum value equal to another one with 'Swag.NoDuplicate'")
            }

            if program.types.members[i].name == member.name
            {
                program.reportToken(symbol.unit, .SemaErrAlreadyDefined, member.token, {"tok", program.names.get(member.name)})
                break
            }
        }

        program.types.addMember(index, member)
        mixed = layout.isFlags and not next.isError() and next.bits & (next.bits - #wrap 1) != 0 ? next.bits : 0
        next  = nextEnumValue(ref body, next, layout.isFlags, underlying)
    }

    if program.types.enums[index].state == .Running
    {
        program.types.enums[index].state = .Done
    }
}

// Returns the value of an enum member that states none, from the one before it.
private func nextEnumValue(body: *Body, value: Operand, isFlags: bool, type: TypeId)->Operand
{
    let kind = body.kindOf(type)
    if value.isError() or not TypeTable.isInteger(kind)
    {
        return Operand.constant(type, 0)
    }

    if isFlags
    {
        return Operand.constant(type, value.bits == 0 ? 1 : canonicalBits(kind, value.bits << #wrap 1))
    }

    return Operand.constant(type, canonicalBits(kind, value.bits + #wrap 1))
}
