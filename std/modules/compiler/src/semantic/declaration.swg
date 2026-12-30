#global internal
#global namespace Semantic

using Core

// Resolves every collected declaration, so that each one is checked even when nothing uses it.
func resolveAll(program: *Program)
{
    flushPostponed(program)
    declareAnnounced(program)
    resolveShaders(program)
    var i, j = 0_u64

    // A declaration can ask for an instance of a generic one, which adds others.
    while i < program.symbols.count or j < program.functions.count
    {
        if i < program.symbols.count
        {
            // What an instance holds is only checked when something uses it.
            if instanceOf(program, cast(u32, i)) == 0 and not program.units[program.symbols[i].unit].isLazy
            {
                resolveSymbol(program, cast(u32, i))
                completeType(program, program.symbols[i].type)
            }

            i += 1
            continue
        }

        if instanceOf(program, program.functions[j].container) == 0 and not program.units[program.functions[j].unit].isLazy
        {
            resolveSignature(program, cast(u32, j))
            checkErased(program, cast(u32, j))
            let info = deref ref program.functions[j]
            if info.generic == 0 and info.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
            {
                // It has no code of its own, which would check them.
                checkDefaults(program, info)
            }
        }

        j += 1
    }
}

// Returns the place of a function in the module, which it now needs.
func targetOf(program: *Program, index: u32)->u32
    where ends program.module.functions
    where ends program.needed
    where ends program.owners
{
    let info = program.function(index)
    if info.shared != 0
    {
        return targetOf(program, info.shared - 1)
    }

    if info.target == NoValue
    {
        info.target = cast(u32, program.module.functions.count)
        program.module.functions.add(IrFunction{})
        program.owners.add(index)
        program.needed.add(index)
    }

    return info.target
}

// Resolves the type or the value of a declaration.
func resolveSymbol(program: *Program, id: SymbolId)
{
    let symbol = ref program.symbols[id]
    if symbol.state == .Done or symbol.state == .Failed
    {
        return
    }

    if symbol.state == .Running
    {
        reportCycle(program, id)
        return
    }

    let unit = symbol.unit
    let node = symbol.node
    program.depth += DeclarationWeight
    defer program.depth -= DeclarationWeight
    if program.depth > DepthLimit
    {
        rejectChain(program, id)
        return
    }

    let parent = symbol.parent
    let kind   = symbol.kind
    symbol.state = .Running
    openNeed(program, id)
    defer closeNeed(program)
    let outer = enterDeclaration(program, parent)
    defer leaveDeclaration(program, outer)
    switch kind
    {
    case .Struct, .Enum:

        // The type is known by its name; its size is only computed when something needs it, since a
        // struct can hold pointers to itself.
        break

    case .Interface:
        discard interfaceBase(program, program.symbols[id].type)

    case .Implementation:
        checkImplementation(program, id)

    case .Alias:
        var body   = Body.forConstants(program, unit, parent)
        let target = program.treeOf(unit).child(node, Slot.AliasDecl.Target)
        let given  = genericList(program.treeOf(unit), target)
        let named  = aliasedSymbol(ref body, given == 0 ? target : program.treeOf(unit).child(given, Slot.GenericArgListExpr.What))
        if named.first != 0 and (given == 0 or program.symbols[named.first].kind == .Function)
        {
            if program.symbols[id].attributes.flags & .Strict != .Zero
            {
                program.report(unit, .SemaErrNotType, target)
            }

            // Generic arguments stay in the alias, after those of the one it names.
            program.symbols[id].value = {first: named.first, bits: given == 0 ? named.bits : id, count: named.bits}
            program.symbols[id].state = .Done
            return
        }

        body.isNative  = cast(bool, program.symbols[id].attributes.flags & .Native)
        body.isWindows = cast(bool, program.symbols[id].attributes.flags & .Windows)
        var meaning = resolveType(ref body, target)
        if program.symbols[id].attributes.flags & .Strict != .Zero and meaning != Native.Invalid
        {
            completeType(program, meaning)
            meaning = program.types.strictOf(meaning, id, program.symbols[id].name)
        }

        program.symbols[id].type = meaning

    case .Constant, .Global:
        resolveVariable(program, id)

    default:
        break
    }

    // The table can have grown since `symbol` was read.
    with program.symbols[id]
    {
        if .state == .Running
        {
            .state = .type == Native.Invalid and kind != .Namespace and kind != .None ? .Failed : .Done
        }
    }
}

// Returns the list of generic arguments that the target of an alias is, or zero.
func genericList(tree: *const SyntaxTree, target: NodeId)->NodeId
{
    let node = tree.kindOf(target) == .NamedType ? tree.slot(target, 0) : target
    return tree.kindOf(node) == .GenericArgListExpr ? node : 0
}

// Returns the declaration an alias names, or zero when it names a type, with the alias that gives it generic arguments.
private func aliasedSymbol(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    var name    = node
    if tree.kindOf(name) == .NamedType
    {
        name = tree.slot(name, 0)
    }

    var found: SymbolId
    if tree.kindOf(name) == .Identifier
    {
        found = findSymbol(body, body.nameOf(name))
    }
    else if tree.kindOf(name) == .MemberAccessExpr
    {
        // Only a namespace has members that are not types.
        let owner = aliasedSymbol(body, tree.child(name, Slot.MemberAccessExpr.Left)).first
        if owner == 0 or program.symbols[owner].kind != .Namespace
        {
            return {}
        }

        let member = body.nameOf(tree.child(name, Slot.MemberAccessExpr.Name))
        found = findVisible(program, body.unit, owner, member)
        if found == 0 and loadMissing(program, owner, program.names.get(member))
        {
            found = findVisible(program, body.unit, owner, member)
        }
    }

    switch program.symbols[found].kind
    {
    case .Function, .Constant, .Global, .Namespace, .Generic:
        return {first: found}

    case .Alias:
        resolveSymbol(program, found)
        return program.symbols[found].value

    default:
        return {}
    }
}

// Makes a declaration one that has an error, and returns it.
private func failSymbol(program: *Program, id: SymbolId)->*Symbol
{
    let symbol = program.symbols.opIndexPtr(id)
    symbol.state = .Failed
    symbol.type  = Native.Invalid
    symbol.value = Operand.error()
    return symbol
}

// Reports a declaration reached through too many others.
private func rejectChain(program: *Program, id: SymbolId)
{
    let symbol = failSymbol(program, id)
    program.reportTooLong(symbol.unit, symbol.token)
}

func reportCycle(program: *Program, id: SymbolId)
{
    let symbol = failSymbol(program, id)
    if not reportNeeds(program, id)
    {
        program.reportToken(symbol.unit, .SemaErrCyclicDependency, symbol.token, {"sym", program.names.get(symbol.name)})
    }
}

// Returns whether a declaration can be `late`: its type needs a null address to tell that it has no value.
func acceptsLate(body: *Body, type: TypeId, typeNode, init: NodeId)->bool
{
    if init != 0
    {
        body.report(.SemaErrLateWithInitializer, init)
        return false
    }

    if type == Native.Invalid
    {
        return false
    }

    let record = body.typeOf(type)
    if record.flags & .Maybe or not TypeTable.acceptsMaybe(record.kind)
    {
        body.report(.SemaErrLateBadType, typeNode, {"type", body.program.typeName(type)})
        return false
    }

    return true
}

private func resolveVariable(program: *Program, id: SymbolId)
{
    let symbol   = deref ref program.symbols[id]
    let tree     = program.treeOf(symbol.unit)
    let typeNode = tree.child(symbol.node, Slot.SingleVarDecl.Type)
    let init     = tree.child(symbol.node, Slot.SingleVarDecl.Init)
    let isConst  = symbol.kind == .Constant
    let name     = program.names.get(symbol.name)
    var body     = Body.forConstants(program, symbol.unit, symbol.parent)
    body.checks   = symbol.attributes.checks
    body.openNode = init != 0 ? typeNode : 0
    var type  = typeNode == 0 ? Native.Invalid : resolveStorage(ref body, typeNode)
    var value = Operand.error()
    if init == 0
    {
        let kind = program.types.kindOf(type)
        if isConst and (kind == .Struct or kind == .Record)
        {
            value = defaultOf(ref body, type, symbol.token)
        }
        else if isConst and
                type != Native.Invalid and
                (tree.kindOf(symbol.node) != .MultiVarDecl or tree.listOf(symbol.node, 0)[0] == symbol.token)
        {
            // Names declared together are missing the same value.
            program.reportToken(symbol.unit, .SemaErrConstMissingInit, symbol.token, {"sym", name})
        }
    }
    else if typeNode == 0 or type != Native.Invalid
    {
        body.locate(init)
        value = settle(ref body, evaluateInitial(ref body, init, type, symbol.name), init)
        value = requireKnown(ref body, value, init)
        body.locate(init)
        if type == Native.Invalid or isOpenArray(program, type)
        {
            type = value.type
        }
    }

    if isConst
    {
        value                     = wholeConstant(ref body, value, init != 0 ? init : symbol.node)
        value.flags               |= .Constant
        program.symbols[id].value = value
        program.symbols[id].type  = value.isError() ? Native.Invalid : type
        return
    }

    completeType(program, type)
    let record = deref program.types.get(type)
    if record.align > 4096 and not program.isFile
    {
        // The memory of a program that runs inside the compiler starts at a page.
        program.reportToken(symbol.unit, .SemaErrNotSupported, symbol.token, {"what", "a global variable aligned on more than 4096 bytes outside an executable"})
        return
    }

    let offset = program.addData(record.size, record.align, isVariable: true)
    program.variables.add(offset, id)
    let isLate = tree.node(symbol.node).modifiers & NodeModifier.StoreLate != 0 and acceptsLate(ref body, type, typeNode, init)
    if isLate
    {
        program.symbols[id].type  = type
        program.symbols[id].value = {kind: .Place, flags: .Mutable | .Late, type: program.types.withFlags(type, .Maybe), bits: offset}
        return
    }

    if not value.isError()
    {
        body.storeData(offset, value)
    }
    else if init == 0
    {
        writeDefault(ref body, type, offset, symbol.token)
    }

    let place = init != 0 ? init : symbol.node
    discard requireWholeAddresses(ref body, type, offset, record.size, place) and requireKnownDefaults(ref body, type, offset, record.size, place)
    let storage = tree.node(symbol.node).modifiers
    let isGroup = storage & NodeModifier.StoreGroup != 0
    if isGroup and init != 0
    {
        program.reportToken(symbol.unit, .SemaErrGroupSharedInit, symbol.token)
    }

    // Outside a device, each thread runs its own workgroup.
    let isShared = storage & (NodeModifier.StoreTls | NodeModifier.StoreGroup) == 0
    let key      = isShared ? 0_u64 : isGroup and program.machine.isDevice ? reserveWorkgroup(program, id, type) : reserveThreadLocal(program, symbol, type)
    program.symbols[id].type  = type
    program.symbols[id].value = {kind: .Place, flags: .Mutable, type: type, bits: offset, count: key}
    if isShared
    {
        noteGlobal(program, symbol.unit, symbol.token, type, offset)
    }
}
