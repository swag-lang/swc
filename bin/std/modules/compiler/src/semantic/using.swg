#global internal
#global namespace Semantic

using Core

// Tells what a name refers to.
struct Found
{
    symbol: SymbolId     // Declaration, or zero
    other:  SymbolId     // Functions of the same name that another scope lends, or zero
    owner:  TypeId       // Enum that has a value of this name, or `Invalid`
    name:   NameId       // Name
    isMany: bool         // Several scopes lend the name for different things
}

// Finds what a name refers to in the scopes around the code.
//
// A scope is searched before those that lend it their names, and both before the scope around.
func findName(body: *Body, name: NameId)->Found
{
    let program = body.program
    var result  = Found{name: name}
    var parent  = body.parent
    while parent != 0
    {
        let symbol = ref program.symbols[parent]
        let own    = findVisible(program, body.unit, parent, name)
        if symbol.usings != 0
        {
            let lent = findLent(program, body.unit, parent, name)
            if own == 0 and (lent.symbol != 0 or lent.owner != Native.Invalid)
            {
                return lent
            }

            let isShared = own != 0 and
                           program.symbols[own].kind == .Function and
                           lent.symbol != 0 and
                           program.symbols[lent.symbol].kind == .Function
            result.other = isShared ? lent.symbol : 0_u32
        }

        if own != 0
        {
            result.symbol = own
            return result
        }

        parent = program.symbols[parent].parent
    }

    return result
}

// Returns the functions of a name that come after those starting at `known`, in the same scope or
// in one around it, or zero.
//
// Several scopes can give the same ones, which only count the first time.
func findNextFunctions(body: *Body, name: NameId, known: SymbolId)->SymbolId
{
    let program  = body.program
    var parent   = body.parent
    var isPassed = false
    var met: Array!{SymbolId}
    while parent != 0
    {
        let own  = findVisible(program, body.unit, parent, name)
        let lent = findLent(program, body.unit, parent, name)
        for item in [own, lent.symbol, lent.other] where item != 0
        {
            if program.symbols[item].kind != .Function
            {
                return 0
            }

            if met.contains(item)
            {
                continue
            }

            if isPassed
            {
                return item
            }

            met.add(item)
            isPassed = item == known
        }

        parent = program.symbols[parent].parent
    }

    return 0
}

// Returns whether the compiler provides what a name of the runtime tells. A program only reaches it by its full name.
func isProvided(program: *Program, name: NameId)->bool
{
    program.provided.growResize(name + 1)
    let known = ref program.provided[name]
    if deref known == .Unknown
    {
        let text = program.names.get(name)
        deref known = text == "print" or IntrinsicKind.fromName(text) != .None ? .Yes : .No
    }

    return deref known == .Yes
}

// Returns the functions of the runtime of a name, which every source sees after those around it, or zero.
//
// Those that the compiler provides keep their full name.
func findRuntimeFunctions(body: *Body, name: NameId, known: SymbolId)->SymbolId
{
    let program = body.program
    let text    = program.names.get(name)
    if isProvided(program, name)
    {
        return 0
    }

    let space = runtimeScope(program)
    var found = findVisible(program, body.unit, space, name)
    if found == 0 and loadMissing(program, space, text)
    {
        found = findVisible(program, body.unit, space, name)
    }

    return found != known and found != 0 and program.symbols[found].kind == .Function ? found : 0_u32
}

// Finds a name among those lent to a scope.
func findLent(program: *Program, unit: u32, place: SymbolId, name: NameId)->Found
{
    var result = Found{name: name}
    var next   = program.symbols[place].usings
    while next != 0
    {
        // The other sources of the module lend to the same scope.
        let item = program.usings[next - 1]
        next = item.next
        if not isLentTo(program, item, unit)
        {
            continue
        }

        if program.symbols[item.from].parent == RootSymbol and
           item.from == runtimeScope(program) and
           not program.units[unit].isOwn and
           isProvided(program, name)
        {
            continue
        }

        let type   = program.symbols[item.from].type
        let isEnum = program.symbols[item.from].kind == .Enum
        if isEnum
        {
            completeType(program, type)
        }

        var found = findVisible(program, unit, item.from, name)
        if found == 0 and isMissingContext(program, item.from, name) and loadContext(program)
        {
            found = findVisible(program, unit, item.from, name)
        }

        let hasValue = isEnum and enumValue(program, type, name).kind != .Nothing
        if found == 0 and not hasValue
        {
            continue
        }

        // Two scopes can lend the same declaration.
        if hasValue ? result.owner == type : result.symbol == found or result.other == found
        {
            continue
        }

        if result.symbol == 0 and result.owner == Native.Invalid
        {
            result.symbol = hasValue ? 0_u32 : found
            result.owner  = hasValue ? type : Native.Invalid
            continue
        }

        let isOverload = result.symbol != 0 and
                         found != 0 and
                         program.symbols[found].kind == .Function and
                         program.symbols[result.symbol].kind == .Function
        if isOverload and result.other == 0
        {
            result.other = found
        }
        else
        {
            result.isMany = true
        }
    }

    return result
}

// Returns the operand of a name that was found.
func foundOperand(body: *Body, found: Found, node: NodeId)->Operand
{
    let program = body.program
    if found.isMany
    {
        let kind = found.owner != Native.Invalid ? SymbolKind.Enum : program.symbols[found.symbol].kind
        var what = "name"
        switch kind
        {
        case .Enum:     what = found.owner != Native.Invalid ? "enum value name" : "enum name"
        case .Constant: what = "constant name"
        case .Function: what = "function name"
        case .Struct:   what = "struct name"
        case .Alias:    what = "alias name"
        case .Global:   what = "variable name"
        default:        break
        }

        return body.reject(.SemaErrAmbiguousSymbol, node, {"what", what}, {"sym", program.names.get(found.name)})
    }

    if found.owner != Native.Invalid
    {
        return enumValue(program, found.owner, found.name)
    }

    var result = symbolOperand(body, found.symbol, node)
    if result.kind == .Functions and result.second == 0
    {
        result.second = found.other
    }

    return result
}

// Applies the `using` declarations met since the last time.
//
// One whose target is not known yet waits for the conditions of the program, unless `isLast` tells
// that there is nothing left to wait for.
func applyUsings(program: *Program, isLast: bool)
{
    // Reading the runtime for one of them comes back here, and the list is already being emptied.
    if program.isApplying
    {
        return
    }

    program.isApplying = true
    defer program.isApplying = false
    var i = 0_u64
    while i < program.waitingUsings.count
    {
        let item = program.waitingUsings[i]
        if applyUsing(program, item, isLast)
        {
            program.waitingUsings.removeAtOrdered(i)
            i = 0
            continue
        }

        i += 1
    }
}

private func applyUsing(program: *Program, item: WaitingUsing, isLast: bool)->bool
{
    if program.units[item.unit].syntax.tokens.skipped
    {
        // The conditions of the source are false.
        return true
    }

    let tree = program.treeOf(item.unit)
    let list = tree.childList(item.node, Slot.UsingDecl.Children)
    var body = Body.forConstants(program, item.unit, item.place)
    for child in list
    {
        var first = child
        while tree.kindOf(first) == .MemberAccessExpr
        {
            first = tree.slot(first, 0)
        }

        // The error waits until every name is known.
        let isKnown = tree.kindOf(first) != .Identifier or findSymbol(ref body, body.nameOf(first)) != 0
        if not isKnown and not isLast
        {
            return false
        }

        let target = evaluate(ref body, child)
        var from   = 0_u32
        if target.kind == .Scope
        {
            from = target.first
        }
        else if target.kind == .Type
        {
            switch program.types.kindOf(target.type)
            {
            case .Struct: from = program.types.structOf(target.type).symbol
            case .Enum:   from = program.types.enumOf(target.type).symbol
            default:      break
            }
        }

        // A module already sees its own names.
        let own = program.units[item.unit].module
        if from != 0 and own != NoModule and program.modules[own].space == from
        {
            program.report(item.unit, .SemaErrUsingModuleNamespace, child, {"sym", program.names.get(program.symbols[from].name)})
            continue
        }

        if from == 0
        {
            if not target.isError()
            {
                let name = program.tokenText(item.unit, tree.node(child).token)
                program.report(item.unit, .SemaErrUsingNotScope, child, {"sym", name})
            }

            continue
        }

        addUsing(program, {item.place, item.unit, from, item.isPrivate})
    }

    return true
}

// Returns whether the code of a source can use the names that a scope lends.
//
// A module shares those of its namespaces, as it shares what they declare.
private func isLentTo(program: *const Program, item: Using, unit: u32)->bool
{
    return item.unit == unit or
           not item.isPrivate and
           program.units[item.unit].module == program.units[unit].module
}

private func addUsing(program: *Program, item: Using)
{
    var last = 0_u32
    var next = program.symbols[item.place].usings
    while next != 0
    {
        let known = program.usings[next - 1]
        if known.from == item.from and
           isLentTo(program, known, item.unit) and
           (known.unit == item.unit or not known.isPrivate)
        {
            return
        }

        last = next
        next = known.next
    }

    program.usings.add(item)
    let added = cast(u32, program.usings.count)
    if last == 0
    {
        program.symbols[item.place].usings = added
    }
    else
    {
        program.usings[last - 1].next = added
    }
}
