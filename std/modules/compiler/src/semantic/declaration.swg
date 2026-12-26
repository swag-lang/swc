#global internal
#global namespace Semantic

using Core, Swag

// Collects the declarations of a source in the root scope.
//
// Nothing is evaluated: declarations are resolved when they are first used, in any order.
func collectUnit(program: *Program, unit: u32, place = RootSymbol)
{
    let tree          = program.treeOf(unit)
    let root          = tree.root
    var parent        = place
    var isConditional = false

    // What the compiler declares is only written when something calls it.
    let isLazy  = program.units[unit].isLazy
    let isOther = isLazy and not program.units[unit].isOwn
    var traits  = Traits{attributes: {checks: isOther ? program.otherChecks : program.checks, warnings: isOther or isLazy ? 0 : program.warnings}, isLazy: isLazy}
    if tree.kindOf(root) != .File
    {
        return
    }

    for child in tree.childList(root, Slot.File.Globals)
    {
        if tree.kindOf(child) != .CompilerGlobal
        {
            program.report(unit, .SemaErrNotSupported, child, {"what", "this directive"})
            continue
        }

        let mode = tree.child(child, Slot.CompilerGlobal.Mode)
        if mode == cast(u32, cast(u8, GlobalMode.Private))
        {
            traits.isPrivate = true
        }
        else if mode == cast(u32, cast(u8, GlobalMode.Public)) or mode == cast(u32, cast(u8, GlobalMode.Export))
        {
            traits.isPublic = true
        }
        else if mode == cast(u32, cast(u8, GlobalMode.Namespace))
        {
            parent = openNamespaces(program, unit, parent, tree.childList(child, Slot.CompilerGlobal.Name), traits.isPrivate)
            program.units[unit].place = parent
        }
        else if mode == cast(u32, cast(u8, GlobalMode.Attributes))
        {
            let list = tree.child(child, Slot.CompilerGlobal.What)
            traits.attributes              = readAttributes(program, unit, list, .File, traits.attributes, parent)
            program.units[unit].isStrict   = cast(bool, traits.attributes.flags & .StrictSafety)
            program.units[unit].isCalm     = program.units[unit].isStrict and deniesPanics(program, unit)
            program.units[unit].neverLocks = cast(bool, traits.attributes.flags & .NeverLocks)
            program.isStrict               = program.isStrict or program.units[unit].isStrict
        }
        else if mode == cast(u32, cast(u8, GlobalMode.If))
        {
            isConditional = true
        }
    }

    if program.checksClauses and not isLazy and not program.units[unit].isOwn
    {
        program.units[unit].isStrict = true
        program.isStrict = true
    }

    // Its `using` declarations can name what only exists when the conditions are true.
    if isConditional
    {
        program.postponed.add({unit, parent, root, 0, traits})
        return
    }

    collectUsings(program, unit, parent, root, traits)
    collectAll(program, unit, parent, tree.childList(root, Slot.File.Children), 0, traits)
}

// Adds the `using` declarations at the start of a source.
private func collectUsings(program: *Program, unit: u32, parent: SymbolId, root: NodeId, traits: Traits)
{
    let tree = program.treeOf(unit)
    let mode = cast(u32, cast(u8, GlobalMode.Using))
    for child in tree.childList(root, Slot.File.Globals) where tree.child(child, Slot.CompilerGlobal.Mode) == mode
    {
        program.waitingUsings.add({unit, parent, tree.child(child, Slot.CompilerGlobal.What), traits.isPrivate})
    }

    for child in tree.childList(root, Slot.File.Usings)
    {
        program.waitingUsings.add({unit, parent, child, traits.isPrivate})
    }
}

// Resolves every collected declaration, so that each one is checked even when nothing uses it.
func resolveAll(program: *Program)
{
    flushPostponed(program)
    declareAnnounced(program)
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

// Handles the statements that waited for every name to be collected.
//
// A `using` adds names to a scope, an implementation block adds some to a type, and a condition can
// use any of them. Each of them can add more of the others.
func flushPostponed(program: *Program)
{
    // An instance that is asked for in the meantime adds its own statements to the others.
    if program.isFlushing or program.openStructs != 0 or program.postponed.isEmpty() and program.waitingUsings.isEmpty()
    {
        return
    }

    program.isFlushing = true
    var block, condition, checked = 0_u64
    var isLast = false
    while true
    {
        applyUsings(program, isLast)
        while block < program.postponed.count and not isBlock(program, program.postponed[block])
        {
            block += 1
        }

        if block < program.postponed.count
        {
            block += 1

            // The statement can postpone others, which moves the list.
            let item = program.postponed[block - 1]
            collectImpl(program, item)
            continue
        }

        while condition < program.postponed.count and not isCondition(program, program.postponed[condition])
        {
            condition += 1
        }

        if condition < program.postponed.count
        {
            condition += 1
            applyPostponed(program, condition - 1)
            continue
        }

        if not isLast and not program.waitingUsings.isEmpty()
        {
            isLast = true
            continue
        }

        // What is only checked sees every declaration.
        while checked < program.postponed.count and
              (isBlock(program, program.postponed[checked]) or isCondition(program, program.postponed[checked]))
        {
            checked += 1
        }

        if checked == program.postponed.count
        {
            break
        }

        checked += 1
        applyPostponed(program, checked - 1)
    }

    program.postponed.clear()
    program.isFlushing = false
}

private func applyPostponed(program: *Program, index: u64)
{
    let item = program.postponed[index]
    if item.state == .Waiting and isCondition(program, item)
    {
        discard applyCondition(program, index)
    }
    else if item.state == .Waiting
    {
        program.postponed[index].state = .Running
        applyStatement(program, item)
        program.postponed[index].state = .Done
    }
}

// Tells what the conditions of a type say about the copy of its values.
enum CopyVerdict
{
    Told       // Its declarations are all known
    Allows     // It can be copied, if what is still being decided holds
    Denies     // It cannot be copied, but its declarations are not all known
}

// Applies a condition, and tells whether its outcome allows the copy of the type around.
//
// The outcome can depend on the condition itself, as for a list whose elements hold lists of the same type: it
// is copyable when nothing else prevents it. What was found with such a guess, for another condition than
// the outermost one, is not kept.
private func applyCondition(program: *Program, index: u64)->CopyVerdict
{
    let item = program.postponed[index]
    if item.state == .Done
    {
        return .Told
    }

    if item.state == .Running
    {
        for place, i in program.conditions where place == item.parent
        {
            program.assumed = Math.min(program.assumed, i)
            break
        }

        return .Allows
    }

    let outer   = enterDeclaration(program, item.parent)
    let assumed = program.assumed
    let isBusy  = program.infos.isBusy
    let place   = program.conditions.count
    defer leaveDeclaration(program, outer)
    program.assumed      = Swag.U64.Max
    program.infos.isBusy = false
    program.postponed[index].state = .Running
    program.conditions.add(item.parent)
    let branch = chooseBranch(program, item)
    program.conditions.removeBack()
    program.infos.isBusy = isBusy
    if program.assumed < place
    {
        program.postponed[index].state = .Waiting
        program.assumed = Math.min(program.assumed, assumed)
        return declaresCopy(program, item.unit, branch) ? .Allows : .Denies
    }

    program.assumed = assumed
    program.postponed[index].state = .Done
    if branch != 0
    {
        collect(program, item.unit, item.parent, branch, item.before, item.traits)
    }

    return .Told
}

// Returns whether the declarations that a condition selects hold the function that copies a value.
private func declaresCopy(program: *Program, unit: u32, branch: NodeId)->bool
{
    let tree = program.treeOf(unit)
    var nodes: Array!{u32}
    nodes.add(branch)
    while not nodes.isEmpty()
    {
        let node = nodes.popBack()
        if tree.kindOf(node) == .FunctionDecl
        {
            if program.tokenText(unit, tree.child(node, Slot.FunctionDecl.Name)) == "opPostCopy"
            {
                return true
            }
        }
        else if node != 0
        {
            tree.children(node, ref nodes)
        }
    }

    return false
}

// Declares what a condition tells a struct to hold, and tells what cannot be known yet.
//
// A condition can ask whether the struct that holds this one can be copied, before its fields are all known.
func applyConditions(program: *Program, owner: SymbolId)->CopyVerdict
{
    var result = CopyVerdict.Told
    var i      = 0_u64
    while i < program.postponed.count
    {
        let item = program.postponed[i]
        if item.parent == owner and item.state != .Done and isCondition(program, item)
        {
            let told = program.openStructs != 0 ? CopyVerdict.Allows : applyCondition(program, i)
            result = told == .Told or result == .Allows ? result : told
        }

        i += 1
    }

    return result
}

private func isCondition(program: *Program, item: Postponed)->bool
{
    let kind = program.treeOf(item.unit).kindOf(item.node)
    return kind == .CompilerIf or kind == .CompilerSwitch or kind == .File
}

// Applies the statements postponed from the place `first`, which only a library adds.
//
// A condition can declare what an implementation block uses, so it goes first. What is only checked goes last.
// A condition whose outcome depends on one that is being applied waits for the statements around.
func collectBlocks(program: *Program, first: u64)
{
    var tried: Array!{u64}
    for
    {
        var chosen = Swag.U64.Max
        var rank   = 3
        for i in first until program.postponed.count
        {
            let item = program.postponed[i]
            let next = isCondition(program, item) ? 0 : isBlock(program, item) ? 1 : 2
            if next < rank and item.state == .Waiting and (next != 0 or not tried.contains(i))
            {
                chosen = i
                rank   = next
            }
        }

        if chosen == Swag.U64.Max
        {
            break
        }

        if rank == 1
        {
            let item = program.postponed[chosen]
            program.postponed[chosen].state = .Done
            collectImpl(program, item)
            continue
        }

        if rank == 0
        {
            tried.add(chosen)
        }

        applyPostponed(program, chosen)
    }

    for i in reversed(program.postponed.count)
    {
        if i < first
        {
            break
        }

        if program.postponed[i].state == .Done
        {
            program.postponed.removeAt(i)
        }
    }
}

private func isBlock(program: *Program, item: Postponed)->bool
{
    let kind = program.treeOf(item.unit).kindOf(item.node)
    return kind == .Impl or kind == .CallExpr
}

// The sources that open the same one share it. One that a single source opens is hidden when the others cannot use
// what this source declares.
private func openNamespaces(program: *Program, unit: u32, parent: SymbolId, names: [..] const u32, isPrivate: bool)->SymbolId
{
    var result = parent
    for token in names
    {
        let name = program.nameOf(unit, token)
        if program.units[unit].isOwn and result != RootSymbol and program.symbols[result].name == name
        {
            // The sources of the runtime are read inside its namespace, which they open again.
            continue
        }

        if not program.units[unit].isOwn and isCompilerName(program.names.get(name))
        {
            program.reportToken(unit, .SemaErrReservedSwagNs, token, {"tok", program.names.get(name)})
        }

        var known = program.find(result, name)
        while known != 0 and program.symbols[known].kind != .Namespace
        {
            known = program.symbols[known].next
        }

        if known != 0
        {
            let other = ref program.symbols[known]
            other.isPrivate = other.isPrivate and isPrivate and other.unit == unit
            result = known
            continue
        }

        result = declareUnique(program,
                               {kind: .Namespace, state: .Done, name: name, parent: result, unit: unit, token: token, isPrivate: isPrivate})
    }

    return result
}

// Returns whether only the compiler can open a namespace of this name, in any case.
private func isCompilerName(name: string)->bool
{
    return name.count == 4 and
           name[0] | 0x20 == 's' and
           name[1] | 0x20 == 'w' and
           name[2] | 0x20 == 'a' and
           name[3] | 0x20 == 'g'
}

// Adds a declaration whose name must be free in its scope.
func declareUnique(program: *Program, symbol: Symbol)->SymbolId
{
    var known = program.find(symbol.parent, symbol.name)
    while known != 0 and symbol.name != 0
    {
        let other     = deref ref program.symbols[known]
        let isVisible = other.unit == symbol.unit or not (other.isPrivate or symbol.isPrivate)
        if isVisible and not (other.kind == symbol.kind and (symbol.kind == .Function or symbol.kind == .Attribute))
        {
            let name = program.names.get(symbol.name)
            program.reportToken(symbol.unit, .SemaErrAlreadyDefined, symbol.token, {"tok", name})
            if other.unit == symbol.unit and other.token != NoToken
            {
                program.reportToken(other.unit, .SemaNoteOtherDefinition, other.token, {"tok", name})
            }

            break
        }

        known = other.next
    }

    return program.declare(symbol)
}

// Collects a list of declarations. `before` is the node that precedes the first one.
func collectAll(program: *Program, unit: u32, parent: SymbolId, children: [..] const u32, before: NodeId, traits: Traits)
{
    var previous = before
    for child in children
    {
        collect(program, unit, parent, child, previous, traits)
        previous = child
    }
}

private func collect(program: *Program, unit: u32, parent: SymbolId, node, before: NodeId, traits: Traits)
{
    let tree = program.treeOf(unit)
    if program.library.isMerging and tree.kindOf(node) == .Impl or program.units[unit].isOwn and tree.kindOf(node) == .EnumDecl and program.find(parent, program.nameOf(unit, tree.child(node, Slot.EnumDecl.Name))) != 0
    {
        // Every program has the types that the code of the compiler uses.
        return
    }

    var item = Symbol{parent: parent, unit: unit, node: node, isPrivate: traits.isPrivate, isPublic: traits.isPublic, attributes: traits.attributes}
    switch tree.kindOf(node)
    {
    case .Invalid:
        break

    case .TopLevelBlock:
        collectAll(program, unit, parent, tree.childList(node, Slot.TopLevelBlock.Children), before, traits)

    case .NamespaceDecl:
        let inner = openNamespaces(program, unit, parent, tree.childList(node, Slot.NamespaceDecl.Name), traits.isPrivate)
        collectAll(program, unit, inner, tree.childList(node, Slot.NamespaceDecl.Children), before, traits)

    case .AccessModifier:
        var inner = traits
        readAccess(program, unit, node, ref inner)
        collect(program, unit, parent, tree.child(node, Slot.AccessModifier.What), before, inner)

    case .AttributeList:
        let what   = tree.child(node, Slot.AttributeList.Body)
        let target = targetOf(program, unit, what)
        var inner  = traits
        inner.attributes = readAttributes(program, unit, node, target, traits.attributes, parent)
        collect(program, unit, parent, what, before, inner)

    case .StructDecl, .UnionDecl:
        item.token = tree.child(node, Slot.StructDecl.Name)
        item.name  = program.nameOf(unit, item.token)
        if program.units[unit].isOwn and program.find(parent, item.name) != 0
        {
            // Every program has a few types of the runtime before it needs their source.
            return
        }

        if tree.child(node, Slot.StructDecl.GenericParams) != 0
        {
            item.kind  = .Generic
            item.state = .Done
            item.index = addGeneric(program, item, before, traits, cast(u32, Slot.StructDecl.GenericParams), cast(u32, Slot.StructDecl.Constraints))
            let id = declareUnique(program, item)
            program.generics[item.index].symbol = id
            return
        }

        if tree.child(node, Slot.StructDecl.Constraints) != 0
        {
            program.report(unit, .SemaErrNotSupported, node, {"what", "a constraint without generic parameters"})
        }

        item.kind = .Struct
        let id = declareUnique(program, item)
        program.symbols[id].type = addStructType(program, item.name, id)
        collectBody(program, id, traits)

    case .EnumDecl:
        item.kind  = .Enum
        item.token = tree.child(node, Slot.EnumDecl.Name)
        item.name  = program.nameOf(unit, item.token)
        let id   = declareUnique(program, item)
        let type = program.types.addEnum(item.name, id)
        program.symbols[id].type = type
        program.types.enums.backPtr().isOpen  = traits.attributes.flags & .Open != .Zero
        program.types.enums.backPtr().isFlags = traits.attributes.flags & .Flags != .Zero

    case .AliasDecl:
        item.kind  = .Alias
        item.token = tree.child(node, Slot.AliasDecl.Name)
        item.name  = program.nameOf(unit, item.token)
        discard declareUnique(program, item)

    case .FunctionDecl:
        collectFunction(program, item, before, traits)

    case .AttrDecl:
        item.kind  = .Attribute
        item.state = .Done
        item.token = tree.child(node, Slot.AttrDecl.Name)
        item.name  = program.nameOf(unit, item.token)
        item.index = addFunction(program, {
            kind: .Attribute,
            isLazy: true,
            container: parent,
            unit: unit,
            node: node,
            before: before,
            attributes: item.attributes})
        let id = declareUnique(program, item)
        program.function(item.index).symbol = id

    case .SingleVarDecl:
        collectVariable(program, item, tree.child(node, Slot.SingleVarDecl.Name))

    case .MultiVarDecl:
        for token in tree.childList(node, Slot.MultiVarDecl.Names)
        {
            collectVariable(program, item, token)
        }

    case .VarDeclList:
        collectAll(program, unit, parent, tree.childList(node, Slot.VarDeclList.Children), before, traits)

    case .CompilerFunc, .CompilerShortFunc:
        collectEntry(program, item, before)

    case .Impl, .CompilerIf, .CompilerSwitch, .CompilerDiagnostic, .CallExpr:
        program.postponed.add({unit, parent, node, before, traits})

    case .UsingDecl:
        program.waitingUsings.add({unit, parent, node, traits.isPrivate})

    case .InterfaceDecl:
        collectInterface(program, item, before, traits)

    case .CompilerImport where program.isSetup:
        addImport(program, unit, node)

    case .CompilerCallOne where program.tokenKind(unit, tree.node(node).token) == .CompilerForeignLib:

        addLinkedLibrary(program, unit, node)

    case .CompilerImport where canImport(program, unit):

        // The driver has read the imports of a script, as those of a `module.swg`.
        break

    case .CompilerCallOne where program.tokenKind(unit, tree.node(node).token) == .CompilerLoad and canImport(program, unit):

        // It has read what they load too.
        break

    case .CompilerImport:
        program.reportToken(unit, .SemaErrModuleSetupOnlyDirective, tree.node(node).token, {"tok", "#import"})

    case .CompilerCallOne where program.tokenKind(unit, tree.node(node).token) == .CompilerLoad:
        program.reportToken(unit, .SemaErrModuleSetupOnlyDirective, tree.node(node).token, {"tok", "#load"})

    default:
        program.report(unit, .SemaErrNotSupported, node, {"what", "this declaration"})
    }
}

// Keeps the name of a library or of an archive that the code of other languages needs.
private func addLinkedLibrary(program: *Program, unit: u32, node: NodeId)
{
    let tree     = program.treeOf(unit)
    let argument = tree.child(node, Slot.CompilerCallOne.Argument)
    if tree.kindOf(argument) != .StringLiteral
    {
        return
    }

    let quoted = program.tokenText(unit, tree.node(argument).token)
    let name   = quoted[1 until quoted.count - 1]
    for ref it in program.linked where it.toString() == name
    {
        return
    }

    program.linked.add(String.from(name))
}

// Changes who sees the declarations inside `public`, `internal` or `private`.
private func readAccess(program: *Program, unit: u32, node: NodeId, traits: *Traits)
{
    let kind = program.tokenKind(unit, program.treeOf(unit).node(node).token)
    if kind != .KwdReadOnly
    {
        traits.isPrivate = kind == .KwdPrivate
        traits.isPublic  = kind == .KwdPublic
    }
}

// Adds the type of the struct or of the union that a symbol declares.
func addStructType(program: *Program, name: NameId, id: SymbolId)->TypeId
    where ends program.types.records
    where ends program.types.structs
{
    let type   = program.types.addStruct(name, id)
    let symbol = ref program.symbols[id]
    if program.treeOf(symbol.unit).kindOf(symbol.node) != .StructDecl
    {
        program.types.records[type].flags |= .Union
    }

    return type
}

// Returns the block that holds the members of a struct or of a union, or zero.
func membersOf(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    switch tree.kindOf(node)
    {
    case .UnionDecl: return tree.child(node, Slot.UnionDecl.Body)
    case .AnonymousUnionDecl: return tree.child(node, Slot.AnonymousUnionDecl.Body)
    default:         return tree.child(node, Slot.StructDecl.Body)
    }
}

// Collects what a struct declares besides its fields.
func collectBody(program: *Program, id: SymbolId, traits: Traits)
{
    let symbol  = deref ref program.symbols[id]
    let tree    = program.treeOf(symbol.unit)
    let content = membersOf(tree, symbol.node)
    if content != 0
    {
        let inner = Traits{traits.isPublic, traits.isPrivate, {flags: traits.attributes.flags & (AttributeFlags.StrictFloat | .Native), checks: traits.attributes.checks, warnings: traits.attributes.warnings}, traits.isLazy}
        collectMembers(program, symbol.unit, id, tree.childList(content, Slot.AggregateBody.Children), symbol.node, inner)
    }
}

private func collectMembers(program: *Program, unit: u32, parent: SymbolId, children: [..] const u32, before: NodeId, traits: Traits)
{
    let tree = program.treeOf(unit)
    for child in children
    {
        switch tree.kindOf(child)
        {
        case .StructDecl, .UnionDecl, .EnumDecl, .AliasDecl,
             .InterfaceDecl, .AttrDecl, .CompilerDiagnostic:
            collect(program, unit, parent, child, before, traits)

        case .SingleVarDecl, .MultiVarDecl:
            if tree.node(child).flags & NodeFlag.VarConst != 0
            {
                collect(program, unit, parent, child, before, traits)
            }

        case .VarDeclList, .TopLevelBlock, .AggregateBody:
            collectMembers(program, unit, parent, tree.listOf(child, 0), before, traits)

        case .AccessModifier:
            var inner = traits
            readAccess(program, unit, child, ref inner)
            collectMembers(program, unit, parent, [tree.child(child, Slot.AccessModifier.What)], before, inner)

        case .AttributeList:
            let what   = tree.child(child, Slot.AttributeList.Body)
            let target = targetOf(program, unit, what)
            if target == .Struct or target == .Enum or target == .Alias or target == .Constant
            {
                collect(program, unit, parent, child, before, traits)
            }

        default:
            break
        }
    }
}

// Returns whether a member of a struct is a declaration rather than a field.
private func isNested(program: *Program, unit: u32, node: NodeId)->bool
{
    let tree = program.treeOf(unit)
    if tree.kindOf(node) == .CompilerDiagnostic or
       tree.kindOf(node) == .InterfaceDecl or
       tree.kindOf(node) == .AttrDecl
    {
        return true
    }

    let isField = tree.kindOf(node) == .AttributeList or
                  tree.kindOf(node) == .StructDecl or
                  tree.kindOf(node) == .UnionDecl or
                  tree.kindOf(node) == .EnumDecl or
                  tree.kindOf(node) == .AliasDecl or
                  tree.kindOf(node) == .SingleVarDecl or
                  tree.kindOf(node) == .MultiVarDecl
    let target = isField ? targetOf(program, unit, node) : AttributeTarget.Other
    return target == .Struct or target == .Enum or target == .Alias or target == .Constant
}

// Returns what a list of attributes is written in front of.
private func targetOf(program: *Program, unit: u32, node: NodeId)->AttributeTarget
{
    let tree = program.treeOf(unit)
    switch tree.kindOf(node)
    {
    case .AttributeList:
        return targetOf(program, unit, tree.child(node, Slot.AttributeList.Body))

    case .AccessModifier:
        return targetOf(program, unit, tree.child(node, Slot.AccessModifier.What))

    case .StructDecl, .UnionDecl:
        return .Struct

    case .EnumDecl:
        return .Enum

    case .AliasDecl:
        return .Alias

    case .FunctionDecl, .CompilerFunc, .CompilerShortFunc:
        return .Function

    case .SingleVarDecl, .MultiVarDecl:
        return tree.node(node).flags & NodeFlag.VarConst != 0 ? .Constant : .Global

    case .VarDeclList:
        let list = tree.childList(node, Slot.VarDeclList.Children)
        return list.count == 0 ? .Global : targetOf(program, unit, list[0])

    case .TopLevelBlock, .CompilerIf, .CompilerSwitch, .Impl, .NamespaceDecl:
        return .List

    default:
        return .Other
    }
}

private func collectVariable(program: *Program, item: Symbol, token: TokenId)
{
    let node  = program.treeOf(item.unit).node(item.node)
    var added = item
    added.kind  = node.flags & NodeFlag.VarConst != 0 ? .Constant : .Global
    added.token = token
    added.name  = program.nameOf(item.unit, token)
    discard declareUnique(program, added)
}

// Adds a function record without a name, and reserves its place in the module.
func addFunction(program: *Program, info: FunctionInfo)->u32
{
    var added = info
    if info.kind == .Host
    {
        added.target = cast(u32, program.module.hosts.count)
        program.module.hosts.add(IrHostFunction{})
    }
    else if info.kind == .Foreign or
            info.kind == .Device or
            info.kind == .Prototype or
            info.kind == .Attribute or
            info.kind == .Group or
            (info.isLazy and (info.kind == .Normal or info.kind == .Fields))
    {
        // Its first call gives it one, or its calls give one to each list of argument types.
        added.target = NoValue
    }
    else
    {
        added.target = cast(u32, program.module.functions.count)
        program.module.functions.add(IrFunction{})
        program.owners.add(cast(u32, program.functions.count))
    }

    let index = cast(u32, program.functions.count)
    if added.hasConstraints
    {
        program.constrained.add(index)
        program.constrainedIn.add(added.container)
    }

    program.functions.add(added)
    return index
}

private func collectFunction(program: *Program, item: Symbol, before: NodeId, traits: Traits)
{
    let tree  = program.treeOf(item.unit)
    let flags = tree.node(item.node).flags

    // These run by themselves or give a meaning to an operator.
    let name      = program.tokenText(item.unit, tree.slot(item.node, 0))
    let place     = program.symbols[item.parent].kind
    let isSpecial = isSpecialName(name)
    if isSpecial and (place == .Namespace or place == .Block)
    {
        program.reportToken(item.unit, .SemaErrSpecOpOutsideImpl, tree.slot(item.node, 0), {"tok", name})
        return
    }

    if isSpecial and (place == .Interface or place == .Implementation or place == .Enum)
    {
        let id: DiagnosticId = place == .Implementation ? .SemaErrSpecOpInImplFor : .SemaErrSpecOpOutsideImpl
        program.reportToken(item.unit, id, tree.slot(item.node, 0), {"tok", name})
        return
    }

    if flags & NodeFlag.FuncImpl != 0 and place != .Implementation
    {
        program.reportToken(item.unit, .SemaErrMethodImplOutsideInterface, tree.slot(item.node, 0) - 1)
        return
    }

    if isSpecial and not isLifetimeName(name) and not isReserved(name)
    {
        program.reportToken(item.unit, .SemaErrSpecOpUnknown, tree.slot(item.node, 0), {"tok", name})
        program.reportToken(item.unit, .SemaNoteSpecOpReserved, tree.slot(item.node, 0))
        return
    }

    // A method declared in a function belongs to the type around it.
    var holder = item.parent
    while flags & NodeFlag.FuncMethod and
          program.symbols[holder].kind == .Block and
          program.symbols[holder].parent != 0
    {
        holder = program.symbols[holder].parent
    }

    let owner    = ref program.symbols[holder]
    let isShape  = owner.kind == .Interface
    let isInType = owner.kind == .Struct or owner.kind == .Enum or isShape or owner.kind == .Implementation
    let hasBody  = tree.child(item.node, Slot.FunctionDecl.Body) != 0
    let foreign  = program.rareOf(ref item.attributes).foreign
    let isOurs   = foreign != 0 and program.origins[foreign - 1].convention == .Swag
    var info     = FunctionInfo{
        kind: hasBody or isOurs ? .Normal : isShape ? .Prototype : foreign != 0 ? .Foreign : .Host,
        isMethod: flags & NodeFlag.FuncMethod != 0,
        isFallible: flags & NodeFlag.FuncFallible != 0,
        isLazy: traits.isLazy,
        hasConstraints: hasConditions(tree, item.node, cast(u32, Slot.FunctionDecl.Constraints)),
        container: item.parent,
        unit: item.unit,
        node: item.node,
        before: before,
        receiver: isInType ? owner.type : receiverAround(program, item.parent),
        attributes: item.attributes}

    let isGroup = item.attributes.uses != 0 and hasAttribute(program, ref item.attributes, "EndsGroup")
    if info.isMethod and info.receiver == Native.Invalid
    {
        program.report(item.unit, .SemaErrMethodOutsideImpl, item.node)
        return
    }

    if isSpecial and program.rareOf(ref item.attributes).danger != 0
    {
        program.reportToken(item.unit, .SemaErrNeedsTrustPlace, tree.child(item.node, Slot.FunctionDecl.Name), {"tok", name})
        return
    }

    if foreign != 0
    {
        if hasBody
        {
            program.reportToken(item.unit, .SemaErrForeignCannotHaveBody, tree.child(item.node, Slot.FunctionDecl.Name))
            return
        }

        if program.origins[foreign - 1].library == 0
        {
            program.reportToken(item.unit, .SemaErrForeignNeedsModule, tree.child(item.node, Slot.FunctionDecl.Name))
            return
        }

        if info.isFallible and not isOurs or tree.child(item.node, Slot.FunctionDecl.GenericParams) != 0
        {
            program.report(item.unit, .SemaErrNotSupported, item.node, {"what", info.isFallible and not isOurs ? "a foreign function that can fail" : "a generic foreign function"})
            return
        }
    }
    else if not hasBody and item.unit != 0 and item.unit == program.library.deviceUnit
    {
        info.kind = .Device
    }
    else if not hasBody and not isShape and not isGroup and not program.units[item.unit].isHost
    {
        // It only announces a function that another declaration gives, or an operation of the compiler.
        if program.units[item.unit].isOwn or program.units[item.unit].isLazy
        {
            return
        }

        info.kind = .Prototype
    }

    info.kind = isGroup ? .Group : info.kind
    var added = item
    added.kind  = isGroup ? .Group : .Function
    added.state = .Done
    added.token = tree.child(item.node, Slot.FunctionDecl.Name)
    added.name  = program.nameOf(item.unit, added.token)
    if item.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
    {
        // Its code only exists where it is called.
        info.isLazy = true
        addMixin(program, added.name, cast(u32, program.functions.count))
    }

    if tree.child(item.node, Slot.FunctionDecl.GenericParams) != 0
    {
        // Only its instances have code.
        info.isLazy  = true
        info.generic = addGeneric(program, added, before, traits, cast(u32, Slot.FunctionDecl.GenericParams), cast(u32, Slot.FunctionDecl.Constraints)) + 1
        program.generics[info.generic - 1].receiver = info.receiver
    }

    if info.kind == .Prototype and not isShape
    {
        program.announced.add(AnnouncedFunction{added, info})
        return
    }

    let isShader = item.attributes.uses != 0 and hasAttribute(program, ref item.attributes, "Shader")
    info.isLazy = info.isLazy or isShader
    added.index = addFunction(program, info)
    let id = declareUnique(program, added)
    program.function(added.index).symbol = id
    if isShader
    {
        program.shaders.add(added.index)
    }
}

// Gives a name to the functions that no declaration gives the code of, once every other name is known.
private func declareAnnounced(program: *Program)
{
    let count = program.symbols.count
    for ref item in program.announced
    {
        let known = program.find(item.symbol.parent, item.symbol.name)
        if known == 0 or known >= count
        {
            var added = item.symbol
            added.index = addFunction(program, item.info)
            program.function(added.index).symbol = program.declare(added)
        }
    }

    program.announced.clear()
}

// Returns the type that the function around a block is for, which those declared inside are for too.
private func receiverAround(program: *Program, parent: SymbolId)->TypeId
{
    let owner = ref program.symbols[parent]
    return owner.kind == .Block and owner.value.count < program.functions.count
           ? program.function(cast(u32, owner.value.count)).receiver
           : Native.Invalid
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

private func collectEntry(program: *Program, item: Symbol, before: NodeId)
{
    let isLazy = program.units[item.unit].isLazy
    var kind: FunctionKind
    if program.machine.isDevice
    {
        // Nothing starts there but the functions with `Swag.Shader`.
        return
    }

    switch program.tokenKind(item.unit, program.treeOf(item.unit).node(item.node).token)
    {
    case .CompilerFuncTest where not program.hasTests:
        return

    // Those of a module that is only needed ran with the module itself.
    case .CompilerFuncTest, .CompilerFuncMain where isLazy:
        return

    case .CompilerFuncTest:
        kind = .Test

    case .CompilerFuncMain:
        kind = .Main

    case .CompilerRun:
        kind = .Run

    case .CompilerFuncInit:
        kind = .Init

    case .CompilerFuncPreMain:
        kind = .PreMain

    case .CompilerFuncDrop:
        kind = .Drop

    default:
        program.report(item.unit, .SemaErrNotSupported, item.node, {"what", "this compiler function"})
        return
    }

    discard addFunction(program, {
        kind: kind,
        signatureState: .Done,
        container: item.parent,
        unit: item.unit,
        node: item.node,
        before: before,
        returnType: Native.Void,
        attributes: item.attributes})
}

// Adds the content of an implementation block to the scope of its type.
private func collectImpl(program: *Program, item: Postponed)
{
    let tree = program.treeOf(item.unit)
    if tree.kindOf(item.node) == .CallExpr
    {
        collectMixin(program, item)
        return
    }

    let last = tree.child(item.node, Slot.Impl.For)
    let name = last != 0 ? last : tree.child(item.node, Slot.Impl.Name)

    var body  = Body.forConstants(program, item.unit, item.parent)
    let found = evaluate(ref body, name)
    if found.kind == .Generic
    {
        addGenericImpl(program, found.first, item)
        return
    }

    if found.kind == .Scope
    {
        // An implementation of what is no interface says so first.
        let goal    = last == 0 ? Operand{} : evaluate(ref body, tree.child(item.node, Slot.Impl.Name))
        let isShape = goal.kind == .Type and program.types.kindOf(goal.type) == .Interface
        if last == 0 or isShape
        {
            program.report(item.unit, .SemaErrImplNotStruct, name, {"sym", program.names.get(program.symbols[found.first].name)}, {"a-sym-fam", "a namespace"})
            return
        }
    }

    if last != 0 and not isInterfaceNamed(ref body, tree.child(item.node, Slot.Impl.Name))
    {
        return
    }

    let type = resolveType(ref body, name)
    let kind = program.types.kindOf(type)
    if type == Native.Invalid
    {
        return
    }

    if kind != .Struct and (kind != .Enum or last != 0)
    {
        let family = kind == .Enum ? "an enum" : "not a struct or an enum"
        program.report(item.unit, .SemaErrImplNotStruct, name, {"sym", program.typeName(type)}, {"a-sym-fam", family})
        return
    }

    let owner = kind == .Struct ? program.types.structOf(type).symbol : program.types.enumOf(type).symbol
    if program.symbols[owner].unit == 0 and program.units[item.unit].isOwn and item.unit != 0
    {
        // Every program has its own form of the types that the code of the compiler uses.
        return
    }

    addImplementation(program, owner, item.unit)
    let place = last != 0 ? addInterfaceImpl(program, owner, item) : owner
    if place == 0
    {
        return
    }

    collectAll(program, item.unit, place, tree.childList(item.node, Slot.Impl.Children), item.before, item.traits)
}

// Declares what a mixin called among declarations holds, as if it was written there.
private func collectMixin(program: *Program, item: Postponed)
{
    let tree  = program.treeOf(item.unit)
    var body  = Body.forConstants(program, item.unit, item.parent)
    let found = evaluate(ref body, tree.child(item.node, Slot.CallExpr.Callee))
    if found.isError()
    {
        return
    }

    let index = found.kind == .Functions ? program.symbols[found.first].index : 0_u32
    if found.kind != .Functions or
       not (program.function(index).attributes.flags & .Mixin) or
       program.function(index).generic != 0
    {
        discard body.unsupported(item.node, "this declaration")
        return
    }

    resolveSignature(program, index)
    let info   = deref program.function(index)
    let list   = tree.childList(item.node, Slot.CallExpr.Arguments)
    let source = program.treeOf(info.unit)
    var names: Array!{NameId}
    if list.count != info.paramCount
    {
        discard body.unsupported(item.node, "the default arguments of a mixin that declares")
        return
    }

    // What the mixin checks sees the arguments.
    var place = item.parent
    if list.count != 0
    {
        place = program.declare({kind: .Block, state: .Done, parent: item.parent, unit: info.unit, type: program.symbols[item.parent].type})
    }

    for node, i in list
    {
        let param = deref ref program.params[info.firstParam + i]
        if tree.kindOf(node) == .NamedArgument or program.types.kindOf(param.type) == .Code
        {
            discard body.unsupported(node, "this argument of a mixin that declares")
            return
        }

        var value = requireKnown(ref body, evaluateInitial(ref body, node, param.type, param.name), node)
        if value.isError()
        {
            return
        }

        value.flags |= .Constant
        names.add(param.name)
        discard program.declare({
            kind: .Constant,
            state: .Done,
            name: param.name,
            parent: place,
            unit: info.unit,
            token: param.token,
            type: value.type,
            value: value})
    }

    var previous = item.before
    for child in source.listOf(bodyOf(program, info), 0)
    {
        let isCheck = source.kindOf(child) == .CompilerDiagnostic
        if not isCheck and namesOne(program, info.unit, child, ref names)
        {
            discard body.unsupported(item.node, "a mixin that declares with its arguments")
            return
        }

        collect(program, info.unit, isCheck ? place : item.parent, child, previous, item.traits)
        previous = child
    }
}

// Tells whether some code uses one of these names.
private func namesOne(program: *Program, unit: u32, node: NodeId, names: *const Array!{NameId})->bool
{
    let tree = program.treeOf(unit)
    if names.isEmpty() or node == 0
    {
        return false
    }

    if tree.kindOf(node) == .Identifier
    {
        return names.contains(program.nameOf(unit, tree.node(node).token))
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where namesOne(program, unit, child, names)
    {
        return true
    }

    return false
}

// Applies a top-level `#static if` or `#assert`.
private func applyStatement(program: *Program, item: Postponed)
{
    let tree = program.treeOf(item.unit)
    var body = Body.forConstants(program, item.unit, item.parent)
    body.checks   = item.traits.attributes.checks
    body.warnings = item.traits.attributes.warnings
    if tree.kindOf(item.node) == .CompilerDiagnostic
    {
        checkCompilerDiagnostic(ref body, item.node)
    }
    else
    {
        collect(program, item.unit, item.parent, item.node, item.before, item.traits)
    }
}

// Returns what a top-level `#static if` or `#static switch` selects, or zero.
private func chooseBranch(program: *Program, item: Postponed)->NodeId
{
    let tree = program.treeOf(item.unit)
    var body = Body.forConstants(program, item.unit, item.parent)
    body.checks   = item.traits.attributes.checks
    body.warnings = item.traits.attributes.warnings
    if tree.kindOf(item.node) == .File
    {
        applyFile(ref body, item)
        return 0
    }

    program.choosing += 1
    defer program.choosing -= 1

    var branch = item.node
    while tree.kindOf(branch) == .CompilerIf or tree.kindOf(branch) == .CompilerSwitch
    {
        if tree.kindOf(branch) == .CompilerSwitch
        {
            branch = chooseSection(ref body, branch)
            continue
        }

        let chosen = evaluateStaticCondition(ref body, tree.child(branch, Slot.CompilerIf.Condition))
        branch = tree.child(branch, chosen ? Slot.CompilerIf.Then : Slot.CompilerIf.Else)
    }

    return branch
}

// Evaluates a condition that decides what is declared.
private func evaluateDeclarationCondition(body: *Body, condition: NodeId)->bool
{
    body.program.choosing += 1
    defer body.program.choosing -= 1
    return evaluateStaticCondition(body, condition)
}

// Collects the declarations of a source that starts with conditions, when they are all true.
private func applyFile(body: *Body, item: Postponed)
{
    let tree = body.tree()
    let mode = cast(u32, cast(u8, GlobalMode.If))
    for child in tree.childList(item.node, Slot.File.Globals)
    {
        if tree.child(child, Slot.CompilerGlobal.Mode) == mode and
           not evaluateDeclarationCondition(body, tree.child(child, Slot.CompilerGlobal.What))
        {
            let unit = ref body.program.units[item.unit]
            unit.isSkipped = true
            if unit.messages == null
            {
                // Who reads the syntax after this program is told too. Several programs only read the one that they share.
                unit.syntax.tokens.skipped = true
            }

            return
        }
    }

    collectUsings(body.program, item.unit, item.parent, item.node, item.traits)
    let children = tree.childList(item.node, Slot.File.Children)
    collectAll(body.program, item.unit, item.parent, children, 0, item.traits)
}

// Tells where a condition declares a name.
private struct ConditionalName
{
    unit:  u32
    token: TokenId     // `NoToken` when no condition declares it
}

// Returns whether `#defined` can ask about `node` while a condition of a declaration is evaluated, and reports why
// it cannot.
//
// The outcome of the conditions of a module would depend on the order of its sources when one of them asks about a
// name that another one declares.
func checkDefinedSubject(body: *Body, node: NodeId)->bool
{
    let program = body.program
    let tree    = body.tree()
    var names: Array!{NameId}
    var item    = node
    while tree.kindOf(item) == .MemberAccessExpr
    {
        names.add(body.nameOf(tree.child(item, Slot.MemberAccessExpr.Name)))
        item = tree.child(item, Slot.MemberAccessExpr.Left)
    }

    let module = program.units[body.unit].module
    if tree.kindOf(item) == .Identifier
    {
        let name = body.nameOf(item)
        if body.findLocal(name) != 0
        {
            return true
        }

        // What another module declares exists before the conditions of this one, and so do its members.
        let found = findName(body, name).symbol
        if found != 0 and program.units[program.symbols[found].unit].module != module
        {
            return true
        }

        names.add(name)
    }

    for name in names
    {
        let known = findConditional(program, module, name)
        if known.token != NoToken
        {
            let text = program.names.get(name)
            body.report(.SemaErrDefinedByCondition, node, {"tok", text})
            program.reportToken(known.unit, .SemaNoteDeclaredByCondition, known.token, {"tok", text})
            return false
        }
    }

    return true
}

// Looks for a declaration of a name under a condition, in the sources of a module.
private func findConditional(program: *Program, module: u32, name: NameId)->ConditionalName
{
    let mode = cast(u32, cast(u8, GlobalMode.If))
    for i in cast(u32, program.units.count) where program.units[i].module == module and not program.units[i].isOwn
    {
        let tree = program.treeOf(i)
        if tree.kindOf(tree.root) != .File
        {
            continue
        }

        var isConditional = false
        for child in tree.childList(tree.root, Slot.File.Globals) where tree.kindOf(child) == .CompilerGlobal
        {
            isConditional = isConditional or tree.child(child, Slot.CompilerGlobal.Mode) == mode
        }

        for child in tree.childList(tree.root, Slot.File.Children)
        {
            let token = findDeclared(program, i, child, name, isConditional)
            if token != NoToken
            {
                return {i, token}
            }
        }
    }

    return {0, NoToken}
}

// Returns the token of a declaration of `name` that a condition selects, in `node` or in what it holds, or `NoToken`.
//
// What the body of a function declares is not seen from outside.
private func findDeclared(program: *Program, unit: u32, node: NodeId, name: NameId, isConditional: bool)->TokenId
{
    if node == 0
    {
        return NoToken
    }

    let tree    = program.treeOf(unit)
    let kind    = tree.kindOf(node)
    var tokens: Array!{TokenId}
    var parts:  Array!{u32}
    var isUnder = isConditional
    switch kind
    {
    case .CompilerIf:
        parts.add(tree.child(node, Slot.CompilerIf.Then))
        parts.add(tree.child(node, Slot.CompilerIf.Else))
        isUnder = true

    case .CompilerSwitch:
        tree.children(node, ref parts)
        isUnder = true

    case .FunctionDecl:
        tokens.add(tree.slot(node, 0))

    case .AliasDecl:
        tokens.add(tree.child(node, Slot.AliasDecl.Name))

    case .AttrDecl:
        tokens.add(tree.child(node, Slot.AttrDecl.Name))

    case .SingleVarDecl:
        tokens.add(tree.child(node, Slot.SingleVarDecl.Name))

    case .MultiVarDecl:
        for token in tree.childList(node, Slot.MultiVarDecl.Names)
        {
            tokens.add(token)
        }

    case .EnumValue:
        tokens.add(tree.node(node).token)

    case .StructDecl, .UnionDecl:
        tokens.add(tree.child(node, Slot.StructDecl.Name))
        parts.add(membersOf(tree, node))

    case .EnumDecl:
        tokens.add(tree.child(node, Slot.EnumDecl.Name))
        parts.add(tree.child(node, Slot.EnumDecl.Body))

    case .InterfaceDecl:
        tokens.add(tree.child(node, Slot.InterfaceDecl.Name))
        parts.add(tree.child(node, Slot.InterfaceDecl.Body))

    case .NamespaceDecl:
        for token in tree.childList(node, Slot.NamespaceDecl.Name)
        {
            tokens.add(token)
        }

        for child in tree.childList(node, Slot.NamespaceDecl.Children)
        {
            parts.add(child)
        }

    case .CompilerFunc, .CompilerShortFunc:
        return NoToken

    default:
        tree.children(node, ref parts)
    }

    if isUnder
    {
        for token in tokens where program.nameOf(unit, token) == name
        {
            return token
        }
    }

    for part in parts
    {
        let token = findDeclared(program, unit, part, name, isUnder)
        if token != NoToken
        {
            return token
        }
    }

    return NoToken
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

// Reports a declaration reached through too many others.
private func rejectChain(program: *Program, id: SymbolId)
{
    let symbol = ref program.symbols[id]
    symbol.state = .Failed
    symbol.type  = Native.Invalid
    symbol.value = Operand.error()
    program.reportTooLong(symbol.unit, symbol.token)
}

private func reportCycle(program: *Program, id: SymbolId)
{
    let symbol = ref program.symbols[id]
    symbol.state = .Failed
    symbol.type  = Native.Invalid
    symbol.value = Operand.error()
    if not reportNeeds(program, id)
    {
        program.reportToken(symbol.unit, .SemaErrCyclicDependency, symbol.token, {"sym", program.names.get(symbol.name)})
    }
}

// Returns whether a declaration can be `late`: its type needs a null address to tell that it has no value.
private func acceptsLate(body: *Body, type: TypeId, typeNode, init: NodeId)->bool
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

// Size of the structs whose default value waits until something needs it.
//
// Each struct around a large one would have another copy of its default value.
const LateDefaultSize = 4096_u64

// Writes the default value of a struct in the module data, unless it is made of zeros.
private func buildDefault(body: *Body, index: u32)
{
    let program = body.program
    let layout  = deref ref program.types.structs[index]
    let last    = layout.firstField + layout.fieldCount
    var isZero  = not layout.isDynamic
    for i in layout.firstField until last
    {
        let field = deref ref program.types.fields[i]
        isZero = isZero and field.init == 0 and not holdsDefaults(body, field.type)
    }

    if isZero
    {
        return
    }

    let record = deref program.types.get(layout.type)
    if record.size >= LateDefaultSize and not layout.isDynamic and not (record.flags & .Union)
    {
        buildParts(body, index)
        return
    }

    let offset = program.addData(record.size, record.align)
    program.types.structs[index].defaultValue = offset < NoValue ? cast(u32, offset) : NoValue
    for i in layout.firstField until last
    {
        let field = deref ref program.types.fields[i]
        if field.type == Native.Invalid
        {
            continue
        }

        if field.init == 0
        {
            writeDefault(body, field.type, offset + field.offset, NoToken)
            continue
        }

        body.locate(field.init)
        let value = requireKnown(body, evaluateInitial(body, field.init, field.type, field.name), field.init)
        body.locate(field.init)
        if value.isError()
        {
            continue
        }

        if record.flags & .Union and not program.replaceAddresses(offset + field.offset, body.sizeOf(field.type), holdsAddress(program, value))
        {
            discard body.unsupported(field.init, "a constant that replaces a part of an address by another address")
            continue
        }

        body.storeData(offset + field.offset, value)
    }

    if layout.isDynamic
    {
        writeIdentities(program, offset, layout.type)
    }
}

// Writes the values that the fields of a struct are given in the module data, for [[defaultOf]] to put together.
private func buildParts(body: *Body, index: u32)
{
    let program = body.program
    let layout  = deref ref program.types.structs[index]
    var isZero  = true
    var size    = 0_u64
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = deref ref program.types.fields[i]
        if field.type == Native.Invalid
        {
            continue
        }

        let record = deref program.types.get(field.type)
        if field.init == 0
        {
            if holdsDefaults(body, field.type)
            {
                isZero = false
                size   += defaultCost(program, field.type)
            }

            continue
        }

        body.locate(field.init)
        let value = requireKnown(body, evaluateInitial(body, field.init, field.type, field.name), field.init)
        body.locate(field.init)
        if value.isError()
        {
            continue
        }

        let offset = program.addData(record.size, record.align)
        body.storeData(offset, value)
        if not program.isZeroData(offset, record.size)
        {
            isZero = false
            size   += record.size + StoreCost
            program.types.fields[i].start = cast(u32, offset)
        }
    }

    program.types.structs[index].waits    = not isZero
    program.types.structs[index].partSize = cast(u32, Math.min(size, cast(u64, NoValue)))
}

// Returns the default value of a type as a constant.
func defaultOf(body: *Body, type: TypeId, token: TokenId)->Operand
{
    completeType(body.program, type)
    if not requireDefault(body, type, token)
    {
        return Operand.error()
    }

    let record = deref body.typeOf(type)
    let offset = body.program.addData(record.size, record.align)
    writeDefault(body, type, offset, NoToken)
    return body.loadData(type, offset)
}

// Returns where the module data holds the default value of a struct, or `NoValue` when it is all zeros.
//
// Nothing declares an unnamed struct, so its default value is made when one is first needed. That of a large struct
// waits too.
func defaultOf(body: *Body, type: TypeId)->u32
{
    let program = body.program
    let layout  = deref program.types.structOf(type)
    if layout.defaultValue != NoValue or not layout.waits and program.types.kindOf(type) != .Record
    {
        return layout.defaultValue
    }

    var isZero = not layout.waits
    for i in layout.fieldCount where isZero
    {
        let field = ref program.types.fields[layout.firstField + i]
        isZero = isZero and field.start == NoValue and not holdsDefaults(body, field.type)
    }

    if isZero
    {
        return NoValue
    }

    let record = deref program.types.get(type)
    let offset = program.addData(record.size, record.align)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.start != NoValue
        {
            program.copyData(offset + field.offset, field.start, program.types.sizeOf(field.type))
            continue
        }

        writeDefault(body, field.type, offset + field.offset, NoToken)
    }

    let result = offset < NoValue ? cast(u32, offset) : NoValue
    program.types.structs[program.types.structIndex(type)].defaultValue = result
    return result
}

// Writes the default value of a type in zeroed module data.
//
// `token` is the declaration to report when the type has none, or `NoToken` to accept zeros.
func writeDefault(body: *Body, type: TypeId, offset: u64, token: TokenId)
{
    let program = body.program
    let record  = deref program.types.get(type)
    if token != NoToken and not requireDefault(body, type, token)
    {
        return
    }

    if record.kind == .Struct or record.kind == .Record
    {
        let source = defaultOf(body, type)
        if source != NoValue
        {
            program.copyData(offset, source, record.size)
        }

        return
    }

    if record.kind == .Array
    {
        let kind = program.types.kindOf(record.element)
        if kind == .Struct or kind == .Record or kind == .Array
        {
            let size = program.types.sizeOf(record.element)
            for i in record.count
            {
                writeDefault(body, record.element, offset + i * size, NoToken)
            }
        }
    }
}

// Reports a variable that needs an initial value because zero is not valid for its type.
func requireDefault(body: *Body, type: TypeId, token: TokenId)->bool
{
    if not needsValue(body, type)
    {
        return true
    }

    body.program.reportToken(body.unit, .SemaErrTypeRequiresInit, token, {"type", body.program.typeName(type)})
    noteRequired(body, type)
    return false
}

// Returns whether a source can state what the module needs, as its setup does.
private func canImport(program: *const Program, unit: u32)->bool
{
    let known = ref program.units[unit]
    return program.isSetup or known.isLoaded or Path.hasExtension(known.source.path, ".swgs")
}

private func resolveEnum(program: *Program, index: u32)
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
        isFlags = isFlags or item.known == 0 and adoptUse(program, use - 1) and program.names.get(program.attributeUses[use - 1].known) == "EnumFlags"
        use     = item.previous
    }

    program.types.enums[index].isFlags = isFlags
    let layout     = deref ref program.types.enums[index]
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
