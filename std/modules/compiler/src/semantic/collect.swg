#global internal
#global namespace Semantic

using Core

// Adds what the sources declare to the scopes, before anything is evaluated.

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
            program.units[unit].asksStrict = program.units[unit].isStrict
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
func collectUsings(program: *Program, unit: u32, parent: SymbolId, root: NodeId, traits: Traits)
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

func collect(program: *Program, unit: u32, parent: SymbolId, node, before: NodeId, traits: Traits)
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
    let tree   = program.treeOf(symbol.unit)
    let kind   = tree.kindOf(symbol.node)
    if kind != .StructDecl
    {
        program.types.records[type].flags |= .Union
        let tag = kind == .UnionDecl ? tree.child(symbol.node, Slot.UnionDecl.Tag) : tree.child(symbol.node, Slot.AnonymousUnionDecl.Tag)
        program.types.structs[program.types.get(type).index].hasTag = tag != 0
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
func isNested(program: *Program, unit: u32, node: NodeId)->bool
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
func addFunction(program: *Program, info: FunctionInfo, mayBeShader = false)->u32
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
            ((info.isLazy or mayBeShader) and (info.kind == .Normal or info.kind == .Fields))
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
    if item.isPublic and flags & NodeFlag.FuncShort != 0 and tree.child(item.node, Slot.FunctionDecl.ReturnType) == 0
    {
        // A mixin can publish a declaration that came from its own local scope.
        program.reportToken(item.unit, .ParserErrPublicExpressionReturn, tree.child(item.node, Slot.FunctionDecl.Name))
        return
    }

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

    let mayBeShader = item.attributes.uses != 0 and namesStage(program, item.attributes.uses)
    added.index = addFunction(program, info, mayBeShader)
    let id = declareUnique(program, added)
    program.function(added.index).symbol = id
    if mayBeShader
    {
        program.waitingShaders.add(added.index)
    }
}

// Gives a name to the functions that no declaration gives the code of, once every other name is known.
func declareAnnounced(program: *Program)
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

private func collectEntry(program: *Program, item: Symbol, before: NodeId)
{
    let isLazy = program.units[item.unit].isLazy
    var kind: FunctionKind
    if program.machine.isDevice
    {
        // Nothing starts there but the functions with a shader stage attribute.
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

// Returns whether a source can state what the module needs, as its setup does.
private func canImport(program: *const Program, unit: u32)->bool
{
    let known = ref program.units[unit]
    return program.isSetup or known.isLoaded or Path.hasExtension(known.source.path, ".swgs")
}
