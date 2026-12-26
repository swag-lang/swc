#global internal
#global namespace Semantic

using Core, Swag

// Lays out the fields of structs and unions.

// Lays out a declared type, whose size is needed.
func completeType(program: *Program, type: TypeId)
{
    let record = deref program.types.get(type)
    switch record.kind
    {
    case .Struct: resolveStruct(program, record.index)
    case .Enum:   resolveEnum(program, record.index)
    default:      break
    }
}

private func resolveStruct(program: *Program, index: u32)
{
    let layout = deref ref program.types.structs[index]
    if layout.state == .Done or layout.state == .Failed or layout.symbol == 0
    {
        return
    }

    let symbol = deref ref program.symbols[layout.symbol]
    if layout.state == .Running
    {
        program.reportToken(symbol.unit, .SemaErrStructCircularReference, symbol.token)
        program.types.structs[index].state = .Failed
        return
    }

    program.depth += DeclarationWeight
    defer program.depth -= DeclarationWeight
    if program.depth > DepthLimit
    {
        program.types.structs[index].state = .Failed
        program.reportTooLong(symbol.unit, symbol.token)
        return
    }

    program.types.structs[index].state = .Running
    openNeed(program, layout.symbol)
    defer closeNeed(program)
    layoutStruct(program, index)
    flushPostponed(program)
}

private func layoutStruct(program: *Program, index: u32)
{
    let layout = deref ref program.types.structs[index]
    let symbol = deref ref program.symbols[layout.symbol]
    program.openStructs += 1
    defer program.openStructs -= 1
    let outer = enterDeclaration(program, layout.symbol)
    defer leaveDeclaration(program, outer)
    let tree = program.treeOf(symbol.unit)
    let list = membersOf(tree, symbol.node)
    let kind = tree.kindOf(symbol.node)
    var body = Body.forConstants(program, symbol.unit, layout.symbol)
    body.checks    = symbol.attributes.checks
    body.isNative  = cast(bool, symbol.attributes.flags & .Native)
    body.isWindows = cast(bool, symbol.attributes.flags & .Windows)

    // The types of the fields can lay out other structs, so the fields are gathered on the side.
    var fields: Array!{Field}
    var cases:  Array!{u32}
    let tagNode = kind == .UnionDecl ? tree.child(symbol.node, Slot.UnionDecl.Tag) :
                  kind == .AnonymousUnionDecl ? tree.child(symbol.node, Slot.AnonymousUnionDecl.Tag) : 0_u32
    let tag = tagNode != 0 ? resolveTag(ref body, tagNode) : Native.Invalid
    if list != 0 and (tagNode == 0 or tag != Native.Invalid)
    {
        collectFields(ref body, tree.childList(list, Slot.AggregateBody.Children), ref fields, {})
        resolveCases(ref body, ref fields, tag, ref cases)
    }

    with program.types.structs[index]
    {
        .firstField = cast(u32, program.types.fields.count)
        .fieldCount = cast(u32, fields.count)
        .align      = program.rareOf(ref symbol.attributes).align
        .pack       = program.rareOf(ref symbol.attributes).pack
        .isDynamic  = symbol.attributes.flags & .DynCast != .Zero
        .tag        = tag
        .firstCase  = cast(u32, program.types.cases.count)
        for ref field in fields
        {
            .isLending = .isLending or field.isUsing
        }
    }

    program.types.fields.add(fields.toSlice())
    program.types.cases.add(cases.toSlice())
    program.types.computeLayout(index)
    if program.types.structs[index].state == .Running
    {
        program.types.structs[index].state = .Done
    }

    if program.types.structs[index].holdsIdentity and not checkIdentities(program, symbol.unit, index)
    {
        program.types.structs[index].state = .Failed
        return
    }

    if kind != .StructDecl and tag == Native.Invalid
    {
        // One field can end with it. Nothing tells which of several to end.
        var owners: u32
        for ref field in fields where field.type != Native.Invalid and lifetimeOf(program, field.type) != .Zero
        {
            owners += 1
            if owners == 1
            {
                continue
            }

            program.reportToken(symbol.unit, .SemaErrNotSupported, field.token, {"what", "a union with several fields that have a lifetime"})
            program.types.structs[index].state = .Failed
            return
        }
    }

    program.types.structs[index].isUnset = true
    if tag != Native.Invalid
    {
        buildCaseDefaults(ref body, index)
    }
    else
    {
        buildDefault(ref body, index)
    }

    program.types.structs[index].isUnset = false
    if program.types.structs[index].state == .Done and not (program.types.get(layout.type).flags & .Generic)
    {
        addOperators(program, layout.type, layout.symbol)
    }
}

// Returns whether a value of `type` holds a struct whose size is being computed.
private func holdsItself(body: *Body, type: TypeId)->bool
{
    let types = ref body.program.types
    let inner = innerOf(types, type)
    return types.kindOf(inner) == .Struct and types.structOf(inner).state == .Running
}

// Returns the type of the elements of an array of any number of dimensions.
private func innerOf(types: *const TypeTable, type: TypeId)->TypeId
{
    var result = type
    while types.kindOf(result) == .Array
    {
        result = types.get(result).element
    }

    return result
}

// Returns the place of a field plus one, or zero when no name is given.
private func sharedField(body: *Body, fields: *const Array!{Field}, node: NodeId, name: NameId)->u32
{
    if name == 0
    {
        return 0
    }

    for ref known, i in deref fields where known.name == name
    {
        return cast(u32, i + 1)
    }

    discard rejectUnknown(body, node, name)
    return 0
}

// Returns whether `using` can lend the names of a field: those of a struct, or of the one a pointer leads to.
func lendsFields(program: *Program, type: TypeId)->bool
{
    let record = program.types.get(program.types.plainOf(type))
    let isLink = record.kind == .Pointer or record.kind == .BlockPointer
    let kind   = isLink ? program.types.kindOf(program.types.plainOf(record.element)) : record.kind
    return kind == .Struct or kind == .Record
}

private func collectFields(body: *Body, children: [..] const u32, fields: *Array!{Field}, model: Field)
{
    func addField(body: *Body, fields: *Array!{Field}, field: Field)
    {
        for ref known in deref fields where known.name == field.name and field.name != 0
        {
            let name = body.program.names.get(field.name)
            body.program.reportToken(body.unit, .SemaErrAlreadyDefined, field.token, {"tok", name})
            body.program.reportToken(body.unit, .SemaNoteOtherDefinition, known.token, {"tok", name})
            return
        }

        fields.add(field)
    }

    let program = body.program
    let tree    = body.tree()
    for child in children
    {
        let kind = tree.kindOf(child)
        if isNested(program, body.unit, child)
        {
            continue
        }

        switch kind
        {
        case .SingleVarDecl, .MultiVarDecl:
            let flags    = tree.node(child).flags
            var field    = model
            let isSingle = kind == .SingleVarDecl
            let typeNode = tree.slot(child, 1)
            field.isUsing = flags & NodeFlag.VarUsing != 0
            field.init    = tree.slot(child, 2)
            body.openNode = field.init != 0 ? typeNode : 0
            field.type    = typeNode != 0 ? resolveStorage(body, typeNode) : Native.Invalid
            field.isLate  = tree.node(child).modifiers & NodeModifier.StoreLate != 0
            if tree.node(child).modifiers & (NodeModifier.StoreTls | NodeModifier.StoreGroup) != 0
            {
                rejectThreadLocal(body, child)
            }

            if isOpenArray(program, field.type)
            {
                field.type = requireKnown(body, evaluateInitial(body, field.init, field.type, 0), field.init).type
            }
            else if typeNode == 0 and field.init != 0
            {
                field.type = requireKnown(body, settle(body, evaluate(body, field.init), field.init), field.init).type
            }

            if holdsItself(body, field.type)
            {
                let token = isSingle ? tree.slot(child, 0) : tree.listOf(child, 0)[0]
                let name  = program.tokenText(body.unit, token)
                let outer = deref ref program.symbols[body.parent]
                let held  = program.types.structOf(innerOf(ref program.types, field.type)).symbol
                if held != body.parent and outer.token != NoToken
                {
                    // It holds the type through others.
                    if not reportNeeds(program, held)
                    {
                        program.reportToken(outer.unit, .SemaErrCyclicDependency, outer.token, {"sym", program.names.get(outer.name)})
                    }

                    field.type = Native.Invalid
                    continue
                }

                body.report(.SemaErrStructCircularReference, typeNode, {"value", name}, {"sym", program.typeName(field.type)})
                field.type = Native.Invalid
            }

            completeType(program, field.type)
            if field.isUsing and field.type != Native.Invalid and not lendsFields(program, field.type)
            {
                let token = isSingle ? tree.slot(child, 0) : tree.listOf(child, 0)[0]
                program.reportToken(body.unit, .SemaErrUsingMemberType, token, {"type", program.typeName(field.type)})
                field.isUsing = false
            }

            field.isLate = field.isLate and acceptsLate(body, field.type, typeNode, field.init)
            if isSingle
            {
                field.token = tree.slot(child, 0)
                field.name  = body.program.nameOf(body.unit, field.token)
                addField(body, fields, field)
            }
            else
            {
                for token in tree.listOf(child, 0)
                {
                    field.token = token
                    field.name  = body.program.nameOf(body.unit, token)
                    addField(body, fields, field)
                }
            }

        case .TaggedUnionCase:
            let member = tree.child(child, Slot.TaggedUnionCase.Member)
            if tree.kindOf(member) != .SingleVarDecl
            {
                body.report(.SemaErrTaggedCaseOneMember, member != 0 ? member : child)
                continue
            }

            var next = model
            next.labels = child
            collectFields(body, [member], fields, next)

        case .VarDeclList:
            collectFields(body, tree.listOf(child, 0), fields, model)

        case .CompilerIf:
            let chosen = evaluateDeclarationCondition(body, tree.child(child, Slot.CompilerIf.Condition))
            let branch = tree.child(child, chosen ? Slot.CompilerIf.Then : Slot.CompilerIf.Else)
            if branch != 0
            {
                collectFields(body, [branch], fields, model)
            }

        case .CompilerSwitch:
            body.program.choosing += 1
            let branch = chooseSection(body, child)
            body.program.choosing -= 1
            if branch != 0
            {
                collectFields(body, [branch], fields, model)
            }

        case .CompilerDiagnostic:
            checkCompilerDiagnostic(body, child)

        case .TopLevelBlock, .AggregateBody:
            collectFields(body, tree.listOf(child, 0), fields, model)

        case .AccessModifier:
            let inner  = tree.child(child, Slot.AccessModifier.What)
            let list   = [inner]
            let access = body.operatorOf(child)
            let hides  = access == .KwdPrivate or access == .KwdReadOnly and model.isPrivate
            let locks  = access == .KwdReadOnly or
                         tree.node(child).flags & NodeFlag.AccessReadOnly != 0 or
                         model.isReadOnly
            if hides and locks
            {
                body.report(.SemaErrReadonlyOnPrivate, child)
            }

            var next = model
            next.isPrivate  = hides
            next.isPublic   = access == .KwdPublic or access == .KwdReadOnly and model.isPublic
            next.isReadOnly = locks
            collectFields(body, list, fields, next)

        case .AttributeList:
            var next = model
            let what = tree.child(child, Slot.AttributeList.Body)
            let base = Attributes{checks: body.checks, warnings: body.warnings, uses: model.uses}
            let read = readAttributes(program, body.unit, child, .Field, base, body.parent)
            let rare = program.rareOf(ref read)
            next.align  = rare.align != 0 ? rare.align : model.align
            next.uses   = read.uses
            next.shares = sharedField(body, fields, child, rare.shares)
            collectFields(body, [what], fields, next)

        default:
            discard body.unsupported(child, "this struct member")
        }
    }
}
