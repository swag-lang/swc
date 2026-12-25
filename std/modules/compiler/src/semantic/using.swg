#global internal
#global namespace Semantic

using Core

// Tells what a name refers to.
struct Found
{
    symbol:   SymbolId     // Declaration, or zero
    other:    SymbolId     // Functions of the same name that another scope lends, or zero
    declared: SymbolId     // Declaration around the code that the lent name would hide, or zero
    owner:    TypeId       // Enum that has a value of this name, or `Invalid`
    name:     NameId       // Name
    isMany:   bool         // The name stands for different things
}

// Finds what a name refers to in the scopes around the code.
//
// A scope is searched before those that lend it their names, and both before the scope around. A lent name that
// would hide a declaration, of the scope itself in another source or of a scope around, stands for both, which is
// an error.
func findName(body: *Body, name: NameId)->Found
{
    let program = body.program
    var result  = Found{name: name}
    var parent  = body.parent
    var vain    = 0_u32
    while parent != 0
    {
        let symbol = ref program.symbols[parent]
        let own    = findVisible(program, body.unit, parent, name)
        if own == 0 and symbol.kind == .Enum and namesValue(program, symbol.type, name)
        {
            result.owner = symbol.type
            return result
        }

        if symbol.hasUsing
        {
            let lent      = findLent(program, body.unit, parent, name)
            let isOwnVain = isVain(program, body.unit, own)
            if isOwnVain and lent.symbol != 0 and not isVain(program, body.unit, lent.symbol)
            {
                return lent
            }

            if isOwnVain or own == 0 and isVain(program, body.unit, lent.symbol)
            {
                vain   = vain != 0 ? vain : own != 0 ? own : lent.symbol
                parent = scopeAround(program, body.unit, parent)
                continue
            }

            if own == 0 and (lent.symbol != 0 or lent.owner != Native.Invalid)
            {
                let near = ownNamespace(program, body.unit, lent.symbol, name)
                if near == 0 or isVain(program, body.unit, near)
                {
                    return withDeclared(program, body.unit, parent, 0, lent)
                }

                result.symbol = near
                return result
            }

            let isElsewhere = own != 0 and
                              program.units[body.unit].module != NoModule and
                              parent == program.modules[program.units[body.unit].module].space and
                              program.symbols[own].unit != body.unit and
                              program.symbols[own].kind != .Namespace and
                              lent.symbol != 0 and
                              (program.symbols[own].kind != .Function or program.symbols[lent.symbol].kind != .Function)
            if isElsewhere and lendsAlone(program, body.unit, parent, name)
            {
                return withDeclared(program, body.unit, parent, own, lent)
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

        parent = scopeAround(program, body.unit, parent)
    }

    result.symbol = vain
    return result
}

// ------------------------------------------------------------------------------------------------
// Members that fields lend
//
// A struct has the members of its `using` fields. The one that crosses the fewest of them is the member, and two
// that cross as many are refused.

struct Lending
{
    first: u32     // Index of the `using` field that leads to the member, or `NoValue`
    other: u32     // Another one that leads to it across as many fields, or `NoValue`
    depth: u32     // Number of `using` fields to cross
}

// Finds the `using` fields of a struct that lead to a member of a name. `declares` tells whether a type has it.
func findLending(body: *Body, type: TypeId, name: NameId, declares: func(*Body, TypeId, NameId)->bool, level = 0_u32)->Lending
{
    let program = body.program
    let layout  = deref program.types.structOf(type)
    var result  = Lending{first: NoValue, other: NoValue}
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if not field.isUsing
        {
            continue
        }

        let inner     = lentType(program, field.type)
        let kind      = program.types.kindOf(inner)
        let isStruct  = kind == .Struct or kind == .Record
        let isRunning = isStruct and program.types.structOf(inner).state == .Running
        if isStruct and not isRunning
        {
            completeType(program, inner)
        }

        var depth = declares(body, inner, name) ? 1_u32 : 0
        if depth == 0 and isStruct and not isRunning and level < 8
        {
            let below = findLending(body, inner, name, declares, level + 1)
            depth = below.first != NoValue ? below.depth + 1 : 0
        }

        if depth == 0
        {
            continue
        }

        if result.first == NoValue or depth < result.depth
        {
            result = {i, NoValue, depth}
        }
        else if depth == result.depth and result.other == NoValue
        {
            result.other = i
        }
    }

    return result
}

// Returns the type whose members a `using` field of this type lends.
func lentType(program: *const Program, type: TypeId)->TypeId
{
    return TypeTable.isAddress(program.types.kindOf(type)) ? program.types.get(type).element : type
}

// Reports a member that two `using` fields of `type` lead to.
func rejectLending(body: *Body, type: TypeId, name: NameId, lending: Lending, node: NodeId)->Operand
{
    let program = body.program
    let first   = program.types.structOf(type).firstField
    let text    = program.names.get(name)
    return body.reject(.SemaErrAmbiguousLentMember, node, {"sym", text}, {"value", program.names.get(program.types.fields[first + lending.first].name)}, {"arg", program.names.get(program.types.fields[first + lending.other].name)})
}

// Returns what a scope lends under a name, marked when it would hide a declaration: `own`, the one of the scope,
// or the nearest one around.
//
// Namespaces lend their members together, the functions of a name are all candidates of a call, and an attribute
// only counts where one is named.
private func withDeclared(program: *const Program, unit: u32, place: SymbolId, own: SymbolId, lent: Found)->Found
{
    let isSymbol = lent.symbol != 0
    if isSymbol and program.symbols[lent.symbol].kind == .Namespace
    {
        return lent
    }

    var declared = own
    var around   = place
    while declared == 0
    {
        around = scopeAround(program, unit, around)
        if around == 0
        {
            return lent
        }

        declared = findVisible(program, unit, around, lent.name)
    }

    let kind = program.symbols[declared].kind
    if declared == lent.symbol or
       kind == .Namespace or
       isSymbol and
       kind == .Function and
       program.symbols[lent.symbol].kind == .Function or
       isSymbol and
       isAttributeName(program, declared) != isAttributeName(program, lent.symbol)
    {
        return lent
    }

    var result = lent
    result.declared = declared
    result.isMany   = true
    return result
}

// Reports a name that a `using` lends although a declaration around the code has it.
private func rejectHiding(body: *Body, found: Found, node: NodeId)->Operand
{
    let program = body.program
    let text    = program.names.get(found.name)
    var lent: String
    if found.symbol != 0
    {
        lent = program.fullName(found.symbol)
    }
    else
    {
        lent = Format.toString("%.%", program.typeName(found.owner), text)
    }

    let declared = program.fullName(found.declared)
    body.report(.SemaErrAmbiguousLentName, node, {"sym", text}, {"value", lent.toString()}, {"arg", declared.toString()})
    let item = deref ref program.symbols[found.declared]
    let what = familyOf(item.kind)
    if item.token != NoToken and what.count != 0
    {
        program.reportToken(item.unit, .SemaNoteCouldBe, item.token, {"sym", text}, {"a-sym-fam", articleOf(item.kind)})
    }

    return Operand.error()
}

// Returns whether an enum has a value of this name, for the code of its functions.
private func namesValue(program: *Program, type: TypeId, name: NameId)->bool
{
    if program.types.enumOf(type).state == .Running
    {
        return false
    }

    completeType(program, type)
    return enumValue(program, type, name).kind != .Nothing
}

// Returns the namespace of the module of a source that comes before `lent`, one of the same name that another
// module declares, or zero.
private func ownNamespace(program: *const Program, unit: u32, lent: SymbolId, name: NameId)->SymbolId
{
    let module = program.units[unit].module
    if module == NoModule or lent == 0 or program.symbols[lent].kind != .Namespace
    {
        return 0
    }

    let space = program.modules[module].space
    var item  = lent
    while item != 0 and item != space
    {
        item = program.symbols[item].parent
    }

    let own = item != 0 or space == 0 ? 0_u32 : findVisible(program, unit, space, name)
    return own != 0 and program.symbols[own].kind == .Namespace ? own : 0
}

// Returns whether a namespace does not have the member that is asked of it, which one of the same name further
// out can have.
private func isVain(program: *const Program, unit: u32, symbol: SymbolId)->bool
{
    return program.askedMember != 0 and
           symbol != 0 and
           program.symbols[symbol].kind == .Namespace and
           findVisible(program, unit, symbol, program.askedMember) == 0
}

// Returns the scope around another one for the code of a source, or zero.
//
// The functions of a type are inside the namespace of their source, even when the type is in another one.
private func scopeAround(program: *const Program, unit: u32, inner: SymbolId)->SymbolId
{
    let outer = program.symbols[inner].parent
    let own   = program.units[unit].place
    if program.symbols[inner].kind == .Namespace or
       outer == 0 or
       program.symbols[outer].kind != .Namespace or
       own == RootSymbol
    {
        return outer
    }

    var item = outer
    while item != 0
    {
        if item == own
        {
            return outer
        }

        item = program.symbols[item].parent
    }

    return own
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

        parent = scopeAround(program, body.unit, parent)
    }

    return 0
}

// Returns whether the compiler provides what a name of the runtime tells. A program only reaches it by its full name.
func isProvided(program: *Program, name: NameId)->bool
    where ends program.provided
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
//
// What the source itself asks for comes before what the others share with it.
func findLent(program: *Program, unit: u32, place: SymbolId, name: NameId)->Found
{
    let own = findLentBy(program, unit, place, name, true)
    return own.symbol != 0 or own.owner != Native.Invalid ? own : findLentBy(program, unit, place, name, false)
}

// Returns whether a source gives a name to a scope for itself alone.
private func lendsAlone(program: *Program, unit: u32, place: SymbolId, name: NameId)->bool
{
    var next = program.units[unit].usings
    while next != 0
    {
        let item = program.usings[next - 1]
        next = item.next
        if item.place == place and item.isPrivate and findVisible(program, unit, item.from, name) != 0
        {
            return true
        }
    }

    return false
}

// Returns whether a namespace, an enum or a struct does not have the member that is asked of it.
private func lacksAsked(program: *Program, unit: u32, symbol: SymbolId)->bool
{
    let kind = program.symbols[symbol].kind
    if kind != .Namespace and kind != .Enum and kind != .Struct or findVisible(program, unit, symbol, program.askedMember) != 0
    {
        return false
    }

    let type = program.symbols[symbol].type
    if kind == .Enum
    {
        completeType(program, type)
        return enumValue(program, type, program.askedMember).kind == .Nothing
    }

    return true
}

private func isAttributeName(program: *const Program, symbol: SymbolId)->bool => program.symbols[symbol].kind == .Attribute

private func findLentBy(program: *Program, unit: u32, place: SymbolId, name: NameId, isOwn: bool)->Found
{
    var result = Found{name: name}
    if not program.symbols[place].hasUsing
    {
        return result
    }

    // The other sources of the module lend to the same scope.
    let count = program.usings.count
    var next  = isOwn ? program.units[unit].usings : firstSharedOf(program, place)
    while next != 0 and next <= count
    {
        let item = program.usings[next - 1]
        next = isOwn ? item.next : item.nextShared
        if item.place != place or item.unit == unit and not isOwn or not isLentTo(program, item, unit)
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

        let isTold = not hasValue and result.symbol != 0
        if isTold and isAttributeName(program, found) != isAttributeName(program, result.symbol)
        {
            // An attribute only counts where one is named, and nothing else does there.
            result.symbol = isAttributeName(program, found) == program.namesAttribute ? found : result.symbol
            continue
        }

        // Namespaces and types of one name lend their members together.
        let isShared = isTold and program.askedMember != 0
        if isShared and lacksAsked(program, unit, result.symbol)
        {
            result.symbol = found
            continue
        }

        if isShared and lacksAsked(program, unit, found)
        {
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
            result.other  = result.other != 0 ? result.other : found
        }
    }

    return result
}

// Returns the operand of a name that was found.
func foundOperand(body: *Body, found: Found, node: NodeId)->Operand
{
    let program = body.program
    if found.declared != 0
    {
        return rejectHiding(body, found, node)
    }

    if found.isMany
    {
        if found.owner != Native.Invalid
        {
            return body.reject(.SemaErrAmbiguousSymbol, node, {"what", "enum value name"}, {"sym", program.names.get(found.name)})
        }

        return found.other != 0
               ? rejectAmbiguous(body, node, found.name, [found.symbol, found.other])
               : rejectAmbiguous(body, node, found.name, [found.symbol])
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

        // What is after a dot can be in a source whose conditions are not known yet.
        if first != child and not isLast
        {
            let tried  = beginAttempt(program)
            let isMade = not evaluate(ref body, child).isError()
            endAttempt(program, tried)
            if not isMade
            {
                return false
            }
        }

        if not isKnown and first == child and namesVariable(program, item, body.nameOf(child))
        {
            program.report(item.unit, .SemaErrUsingNotScope, child, {"sym", program.tokenText(item.unit, tree.node(child).token)})
            continue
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

// Returns whether a name that no scope has is the one of a parameter or of a variable of the function around.
//
// The functions are not read yet: their text tells it.
private func namesVariable(program: *Program, item: WaitingUsing, name: NameId)->bool
{
    var place = item.place
    while program.symbols[place].kind == .Block and program.symbols[place].value.count < program.functions.count
    {
        let info  = ref program.functions[program.symbols[place].value.count]
        let tree  = program.treeOf(item.unit)
        let start = tree.node(info.node).token
        let last  = tree.node(item.node).token
        for token in start + 1 until last where program.tokenKind(item.unit, token) == .Identifier and program.nameOf(item.unit, token) == name
        {
            let before = program.tokenKind(item.unit, token - 1)
            let after  = program.tokenKind(item.unit, token + 1)
            let isIn   = (before == .SymLeftParen or before == .SymComma) and after == .SymColon
            if isIn or before == .KwdVar or before == .KwdLet
            {
                return true
            }
        }

        place = program.symbols[place].parent
    }

    return false
}

// Returns whether the code of a source can use the names that a scope lends.
//
// A module shares those of its namespaces, as it shares what they declare.
func isLentTo(program: *const Program, item: Using, unit: u32)->bool
{
    return item.unit == unit or
           not item.isPrivate and
           program.units[item.unit].module == program.units[unit].module
}

// Returns the first of the usings that a module shares in a scope plus one, or zero.
private func firstSharedOf(program: *const Program, place: SymbolId)->u32 => place < program.firstShared.count ? program.firstShared[place] : 0_u32

private func addUsing(program: *Program, item: Using)
{
    var next = program.units[item.unit].usings
    while next != 0
    {
        let known = program.usings[next - 1]
        if known.place == item.place and
           known.from == item.from and
           (item.isPrivate or not known.isPrivate)
        {
            return
        }

        next = known.next
    }

    let index = cast(u32, program.usings.count)
    var added = item
    added.next = program.units[item.unit].usings
    program.symbols[item.place].hasUsing = true
    program.usings.add(added)
    program.units[item.unit].usings = index + 1
    if item.isPrivate
    {
        return
    }

    next = firstSharedOf(program, item.place)
    while next != 0
    {
        let other = program.usings[next - 1]
        next = other.nextShared
        if other.from == item.from and isLentTo(program, other, item.unit)
        {
            return
        }
    }

    program.firstShared.growResize(item.place + 1)
    program.lastShared.growResize(item.place + 1)
    if program.firstShared[item.place] == 0
    {
        program.firstShared[item.place] = index + 1
    }
    else
    {
        program.usings[program.lastShared[item.place]].nextShared = index + 1
    }

    program.lastShared[item.place] = index
}
