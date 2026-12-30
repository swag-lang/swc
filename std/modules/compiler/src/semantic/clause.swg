#global internal
#global namespace Semantic

using Core

// The clauses of the signatures: what a function says after `where` about its views, its locks and its effects.
//
// They are read with the signature, where each name must exist. Nothing checks yet that the body does what they say: see
// `docs/design/safety`.

// Tells what a clause says.
enum ClauseKind: u8
{
    Result     // `result from <places>`: what the result shows, or `result keeps <place>`: what a new object shows
    Keeps      // `<place> keeps <parameter>`
    Ends       // `ends <place>`, `ends any <type>.<field>`
    Apart      // `<place> apart from <parameters>`: the end of the place reaches nothing that these show
    Drops      // `drops <type>`: a value of this type can end
    Lends      // `lends <place> to <group>`, or `lends <place>` until the end of the call
    Holds      // `holds <lock>`: the caller has it
    Locks      // `locks <level>`: the lowest level that it takes
    Waits      // `waits <level>`, or `waits` alone, without a name
    On         // `on <executor>`: where it runs
}

// Tells what a clause says that a function never does.
#[Swag.EnumFlags]
enum Effects: u32
{
    Zero = 0
    Panics
    Allocates
    Locks
    Waits
    Recurses
    Varies
    Disk
    Network
    Process
    Writes
}

// Tells where the fields of a place start.
enum PlaceRoot: u8
{
    Param       // A parameter, the receiver among them
    Global      // A global variable
    Class       // Every object of a type
    Thread      // The variables `tls`
    Nothing     // The place shows nothing that belongs to the caller
}

// Holds a place that a clause names.
struct ClausePlace
{
    root:       PlaceRoot     // Where it starts
    index:      u32           // Number of the parameter, or symbol of the global
    type:       TypeId        // Type of the object for a class, then type of the place
    firstField: u32           // First of its names in [[Compiler.Semantic.Program.clauseFields]]
    fieldCount: u32           // Number of these
}

// Holds a clause of a function.
struct Clause
{
    kind:       ClauseKind      // What it says
    node:       NodeId          // Its declaration
    subject:    ClausePlace     // What keeps, is lent or is apart
    firstPlace: u32             // First of its places in [[Compiler.Semantic.Program.clausePlaces]]
    placeCount: u32             // Number of these
    name:       NameId          // The level or the executor, whose declaration is not looked for
    isNew:      bool            // The result can be an object that the function made, which shows the places
}

private const EffectNames: [..] const struct {name: string, effect: Effects} = [
    {"panics",    .Panics},
    {"allocates", .Allocates},
    {"locks",     .Locks},
    {"waits",     .Waits},
    {"recurses",  .Recurses},
    {"varies",    .Varies},
    {"writes",    .Writes}]

private const TouchedNames: [..] const struct {name: string, effect: Effects} = [
    {"disk",    .Disk},
    {"network", .Network},
    {"process", .Process}]

// Returns the name of the first of some effects, as the source writes it after `never`.
func nameOfEffect(effects: Effects)->string
{
    for item in EffectNames where item.effect & effects != .Zero
    {
        return item.name
    }

    switch cast(u32, effects) & (~cast(u32, effects) + #wrap 1)
    {
    case cast(u32, Effects.Disk):    return "touches disk"
    case cast(u32, Effects.Network): return "touches network"
    default: return "touches process"
    }
}

// Tells whether a function of a source can say that it never panics. This is asked before the signatures are read.
func deniesPanics(program: *const Program, unit: u32)->bool
{
    let source  = ref program.units[unit]
    let tokens  = ref source.syntax.tokens
    var isNever = false
    for ref token, i in tokens.items
    {
        let length = tokens.lengthOf(cast(u32, i))
        if isNever and length == 6 and source.source.slice(token.start, length) == "panics"
        {
            return true
        }

        isNever = length == 5 and source.source.slice(token.start, length) == "never"
    }

    return false
}

// Returns the tests that a body makes.
//
// The checker proves the ones of a function that never panics, and of the functions whose clauses it finds. They are then there
// in each configuration, so that all of them refuse the same programs.
func checksOfBody(program: *const Program, info: *const FunctionInfo)->SafetyChecks
{
    let checks = info.attributes.checks
    return provesTests(program, info) ? checks | ProvenChecks : checks
}

// The tests that a function which never panics proves.
const ProvenChecks = SafetyChecks.All & ~(SafetyChecks.ValueBorrow | .Lifecycle)

// Returns whether the checker proves the tests of a function, so that only trusted code can leave one out.
func provesTests(program: *const Program, info: *const FunctionInfo)->bool
{
    return program.units[info.unit].isCalm and
           not program.machine.isDevice and
           (info.never & .Panics or hasFoundClauses(program, info))
}

// Tells whether a function has a condition after `when`, and not only clauses.
func hasConditions(tree: *const SyntaxTree, node: NodeId, slot: u32)->bool
{
    return hasConditions(tree, tree.listOf(node, slot))
}

func hasConditions(tree: *const SyntaxTree, children: [..] const NodeId)->bool
{
    for child in children where tree.kindOf(child) != .ClauseDecl
    {
        return true
    }

    return false
}

// Reads the clauses of a function whose parameters are known.
func readClauses(body: *Body, index: u32)
{
    let program = body.program
    let info    = deref program.function(index)
    let tree    = body.tree()
    var never:   Effects
    var clauses: Array!{Clause}
    for child in tree.childList(info.node, Slot.FunctionDecl.Constraints) where tree.kindOf(child) == .ClauseDecl
    {
        let word = program.names.get(program.nameOf(info.unit, tree.child(child, Slot.ClauseDecl.Word)))
        if word == "ends" and not (tree.node(child).flags & (NodeFlag.ClauseAny | NodeFlag.ClauseTls))
        {
            let name  = tree.childList(child, Slot.ClauseDecl.Places)[0]
            var group = 0_u32
            if not findGroup(body, index, name, ref group)
            {
                continue
            }

            if group != 0
            {
                addGroup(body, group, name, child, ref clauses)
                continue
            }
        }

        if info.kind == .Group and (word != "ends" or not (tree.node(child).flags & NodeFlag.ClauseAny))
        {
            body.report(.SemaErrGroupClause, child, {"sym", program.simpleName(info.symbol)})
            continue
        }

        if word == "never"
        {
            never |= readEffect(body, child)
            continue
        }

        var clause = Clause{kind: kindOfWord(word), node: child, isNew: tree.node(child).flags & NodeFlag.ClauseNew != 0}
        var places: Array!{ClausePlace}
        let nodes  = tree.childList(child, Slot.ClauseDecl.Places)
        switch clause.kind
        {
        case .Waits where nodes.count == 0:
            break

        case .Locks, .Waits, .On:
            clause.name = tree.kindOf(nodes[0]) == .Identifier ? body.nameOf(nodes[0]) : 0_u32
            if clause.name == 0
            {
                body.report(.SemaErrClauseLevel, nodes[0], {"tok", word})
                continue
            }

        case .Drops:
            let type = resolveType(body, nodes[0])
            if type == Native.Invalid
            {
                continue
            }

            places.add(ClausePlace{root: .Class, type: type})

        default:
            let isAny     = tree.node(child).flags & NodeFlag.ClauseAny != 0
            var isRefused = false
            let name      = clause.isNew ? "keeps" : word
            for node in nodes
            {
                var place: ClausePlace
                isRefused = not (isAny ? readClass(body, node, ref place) : readPlace(body, index, node, name, ref place)) or isRefused
                places.add(place)
            }

            let subject = tree.child(child, Slot.ClauseDecl.Subject)
            let target  = tree.child(child, Slot.ClauseDecl.Target)
            isRefused = subject != 0 and not readPlace(body, index, subject, word, ref clause.subject) or isRefused
            if target != 0
            {
                var place: ClausePlace
                isRefused = not readPlace(body, index, target, word, ref place) or isRefused
                places.add(place)
            }

            if isRefused or clause.kind == .Apart and not areOthers(body, nodes, ref clause.subject, places.toSlice())
            {
                continue
            }
        }

        if tree.node(child).flags & NodeFlag.ClauseTls != 0
        {
            places.add(ClausePlace{root: .Thread})
        }

        if clause.kind == .Ends and places[0].root == .Param
        {
            let param = deref ref program.params[info.firstParam + places[0].index]
            if param.isMe and program.types.get(param.type).flags & .Const
            {
                body.report(.SemaErrClauseConstReceiver, nodes[0])
                continue
            }
        }

        clause.firstPlace = cast(u32, program.clausePlaces.count)
        clause.placeCount = cast(u32, places.count)
        program.clausePlaces.add(places.toSlice())
        clauses.add(clause)
    }

    for ref clause in clauses where clause.kind == .Apart and not endsPlace(program, clauses.toSlice(), ref clause.subject)
    {
        body.report(.SemaErrClauseApart, tree.child(clause.node, Slot.ClauseDecl.Subject), {"sym", placeText(body, index, ref clause.subject).toString()})
    }

    // Reading a place can resolve another signature, which adds its own clauses first.
    let resolved = program.function(index)
    resolved.firstClause = cast(u32, program.clauses.count)
    resolved.clauseCount = cast(u32, clauses.count)
    resolved.never       = never
    program.clauses.add(clauses.toSlice())
}

// Returns whether each place after `apart from` is a parameter, and not the one that has what ends. Reports the first other one.
private func areOthers(body: *Body, nodes: [..] const NodeId, subject: *const ClausePlace, places: [..] const ClausePlace)->bool
{
    for ref place, i in places where place.root != .Param or place.fieldCount != 0 or subject.root == .Param and subject.index == place.index
    {
        body.report(.SemaErrClauseApart, nodes[i])
        return false
    }

    return true
}

// Returns whether a clause `ends` names a place, or something that has it inside.
private func endsPlace(program: *const Program, clauses: [..] const Clause, place: *const ClausePlace)->bool
{
    let fields = rangeOf(ref program.clauseFields, place.firstField, place.fieldCount)
    for ref clause in clauses where clause.kind == .Ends
    {
        for ref ended in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
        {
            if ended.root == place.root and
               ended.index == place.index and
               ended.fieldCount <= place.fieldCount and
               Slice.equals(rangeOf(ref program.clauseFields, ended.firstField, ended.fieldCount), fields[until ended.fieldCount])
            {
                return true
            }
        }
    }

    return false
}

// Returns a place of a function as its source names it.
private func placeText(body: *Body, index: u32, place: *const ClausePlace)->String
{
    let program = body.program
    let info    = program.function(index)
    var result  = String.from(program.names.get(place.root == .Global ? program.symbols[place.index].name : program.params[info.firstParam + place.index].name))
    for name in rangeOf(ref program.clauseFields, place.firstField, place.fieldCount)
    {
        result += "."
        result += program.names.get(name)
    }

    return result
}

// Reads a group, which has a name, clauses `ends any` and an empty body.
func readGroup(body: *Body, index: u32)
{
    let program = body.program
    let info    = deref program.function(index)
    let tree    = body.tree()
    let name    = program.simpleName(info.symbol)
    let code    = tree.child(info.node, Slot.FunctionDecl.Body)
    let flags   = tree.node(info.node).flags
    var what    = ""
    if info.isMethod
    {
        what = "a receiver"
    }
    else if tree.child(info.node, Slot.FunctionDecl.GenericParams) != 0
    {
        what = "a generic parameter"
    }
    else if program.function(index).paramCount != 0
    {
        what = "a parameter"
    }
    else if tree.child(info.node, Slot.FunctionDecl.ReturnType) != 0 or flags & NodeFlag.FuncShort != 0
    {
        what = "a result"
    }
    else if info.isFallible
    {
        what = "'fail'"
    }
    else if info.hasConstraints
    {
        what = "a condition"
    }
    else if code == 0 or tree.kindOf(code) != .EmbeddedBlock or tree.listOf(code, 0).count != 0
    {
        what = "anything but an empty body"
    }

    if what.count != 0
    {
        program.reportToken(info.unit, .SemaErrGroupShape, tree.child(info.node, Slot.FunctionDecl.Name), {"sym", name}, {"what", what})
        return
    }

    // A group that leads back to this one finds it open.
    let errors = program.errors
    program.function(index).verdict = .Running
    readClauses(body, index)
    program.function(index).verdict = .Done
    if program.function(index).clauseCount == 0 and program.errors == errors
    {
        program.reportToken(info.unit, .SemaErrGroupShape, tree.child(info.node, Slot.FunctionDecl.Name), {"sym", name})
    }
}

// Returns the rank of the parameter of a function with a name, or `NoValue`.
private func parameterNamed(program: *const Program, info: *const FunctionInfo, name: NameId)->u32
{
    var result = NoValue
    for i in info.paramCount where program.params[info.firstParam + i].name == name or name == ReceiverName and program.params[info.firstParam + i].isMe
    {
        result = i
    }

    return result
}

// Finds the group that `ends` names, or leaves zero for a place. Returns false after an error.
private func findGroup(body: *Body, index: u32, node: NodeId, group: *SymbolId)->bool
{
    let program = body.program
    let tree    = body.tree()
    var at      = node
    while tree.kindOf(at) == .MemberAccessExpr
    {
        at = tree.slot(at, 0)
    }

    if tree.kindOf(at) != .Identifier
    {
        return true
    }

    let info = program.function(index)
    let name = body.nameOf(at)
    if parameterNamed(program, info, name) != NoValue
    {
        return true
    }

    let symbol = findSymbol(body, name)
    if symbol == 0 or program.symbols[symbol].kind == .Global
    {
        return true
    }

    let outer = body.namesGroup
    body.namesGroup = true
    let found = evaluateItemQuietly(body, node)
    body.namesGroup = outer
    if found.isError()
    {
        return false
    }

    if found.kind != .Functions
    {
        return true
    }

    if program.symbols[found.first].kind != .Group
    {
        body.report(.SemaErrClausePlace, node, {"sym", program.simpleName(found.first)})
        return false
    }

    deref group = found.first
    return true
}

// Adds the clauses of a group to those of a function that names it, as if this one had written them.
private func addGroup(body: *Body, group: SymbolId, node, clause: NodeId, clauses: *Array!{Clause})
{
    let program = body.program
    let index   = program.symbols[group].index
    resolveSignature(program, index)
    let info = program.function(index)
    if info.verdict == .Running
    {
        body.report(.SemaErrGroupCircle, node, {"sym", program.simpleName(group)})
        return
    }

    for item in rangeOf(ref program.clauses, info.firstClause, info.clauseCount)
    {
        clauses.add(item)
        clauses.backPtr().node = clause
    }
}

// Gives `never locks` to a function without a clause about the locks, as `Swag.NeverLocks` of its source says.
func addNeverLocks(program: *Program, index: u32)
{
    let info = program.function(index)
    if info.isLambda or
       info.kind != .Normal and
       info.kind != .Prototype or
       info.never & (Effects.Locks | .Waits) != .Zero
    {
        return
    }

    for ref clause in rangeOf(ref program.clauses, info.firstClause, info.clauseCount) where clause.kind == .Locks or clause.kind == .Waits
    {
        return
    }

    info.never |= .Locks
}

private func kindOfWord(word: string)->ClauseKind
{
    switch word
    {
    case "result": return .Result
    case "keeps":  return .Keeps
    case "ends":   return .Ends
    case "apart":  return .Apart
    case "drops":  return .Drops
    case "lends":  return .Lends
    case "holds":  return .Holds
    case "locks":  return .Locks
    case "waits":  return .Waits
    default:       return .On
    }
}

private func readEffect(body: *Body, clause: NodeId)->Effects
{
    let nodes     = body.tree().childList(clause, Slot.ClauseDecl.Places)
    let isTouches = nodes.count > 1
    let node      = nodes[nodes.count - 1]
    let word      = body.program.names.get(body.nameOf(node))
    let known     = isTouches ? TouchedNames : EffectNames
    for item in known where item.name == word
    {
        return item.effect
    }

    var names: String
    for item, i in known
    {
        names += i == 0 ? "'" : i + 1 == known.count and isTouches ? "' or '" : "', '"
        names += item.name
    }

    names += isTouches ? "'" : "' or 'touches'"
    body.report(.SemaErrClauseEffect, node, {"tok", isTouches ? "never touches" : "never"}, {"values", names}, {"value", word})
    return .Zero
}

// Reads `Type` or `Type.field`, after `ends any`. Returns false after an error.
private func readClass(body: *Body, node: NodeId, place: *ClausePlace)->bool
{
    let program = body.program
    let tree    = body.tree()
    var parts: Array!{NodeId}
    var at      = tree.kindOf(node) == .NamedType ? tree.slot(node, 0) : node
    while tree.kindOf(at) == .MemberAccessExpr
    {
        parts.add(at)
        at = tree.slot(at, 0)
    }

    // The names start with a type, that others can hold, and end with its fields.
    var owner = parts.isEmpty() ? Operand{} : evaluateItemQuietly(body, at)
    var isIn:  bool
    var names: Array!{NameId}
    for i in reversed(parts.count)
    {
        let part  = parts[i]
        let field = tree.slot(part, 1)
        if owner.kind == .Type
        {
            let held = isIn ? place.type : owner.type
            completeType(program, held)
            let found = findFields(body, held, body.nameOf(field), ref names)
            if found != Native.Invalid
            {
                isIn       = true
                place.type = found
                continue
            }

            if isIn or
               program.types.kindOf(owner.type) != .Struct or
               program.find(program.types.structOf(owner.type).symbol, body.nameOf(field)) == 0
            {
                body.report(.SemaErrMissingStructMember, field, {"requested-type", program.typeName(held)}, {"value", program.names.get(body.nameOf(field))})
                return false
            }
        }

        owner = evaluateItemQuietly(body, part)
    }

    place.root = .Class
    if isIn
    {
        keepFields(program, place, ref names)
        place.type = owner.type
        return true
    }

    place.type = resolveType(body, node)
    return place.type != Native.Invalid
}

// Reads a parameter, a global, or a field of one. Returns false after an error.
private func readPlace(body: *Body, index: u32, node: NodeId, word: string, place: *ClausePlace)->bool
{
    let program = body.program
    let tree    = body.tree()
    let info    = deref program.function(index)
    var names: Array!{NameId}
    var nodes: Array!{NodeId}
    var at      = node
    while tree.kindOf(at) == .MemberAccessExpr
    {
        nodes.add(tree.slot(at, 1))
        at = tree.slot(at, 0)
    }

    var type = Native.Invalid
    switch tree.kindOf(at)
    {
    case .AutoMemberAccessExpr where info.isMethod:
        nodes.add(tree.slot(at, 0))
        type = program.params[info.firstParam].type

    case .Identifier:
        let name  = body.nameOf(at)
        let param = parameterNamed(program, info, name)
        if param != NoValue
        {
            place.index = param
            type        = program.params[info.firstParam + param].type
        }

        if type == Native.Invalid
        {
            if nodes.isEmpty() and program.names.get(name) == "nothing" and word == "result"
            {
                place.root = .Nothing
                return true
            }

            let symbol = findSymbol(body, name)
            if symbol == 0
            {
                body.report(.SemaErrUnknownSymbol, at, {"sym", program.names.get(name)})
                return false
            }

            if program.symbols[symbol].kind == .Global
            {
                let value = evaluateItemQuietly(body, at)
                place.root  = .Global
                place.index = symbol
                type        = value.isError() ? program.symbols[symbol].type : value.type
            }
        }

    default:
        break
    }

    if type == Native.Invalid
    {
        body.report(.SemaErrClausePlace, node, {"tok", word})
        return false
    }

    place.type = type
    var isOwned: bool
    for i in reversed(nodes.count)
    {
        let field  = nodes[i]
        let owner  = place.type
        let holder = TypeTable.isAddress(program.types.kindOf(owner)) ? program.types.get(owner).element : owner
        let count  = names.count
        place.type = findFields(body, owner, body.nameOf(field), ref names)
        if place.type != Native.Invalid
        {
            isOwned = isOwnedField(program, owner, names.toSlice()[count until names.count])
            continue
        }

        // After a list that owns its objects, the name is one of their fields.
        names.resize(count)
        let item = isOwned ? ownedItemOf(program, owner, ref names) : Native.Invalid
        if item != Native.Invalid
        {
            let start = names.count
            place.type = findFields(body, item, body.nameOf(field), ref names)
            isOwned    = place.type != Native.Invalid and isOwnedField(program, item, names.toSlice()[start until names.count])
        }

        if place.type == Native.Invalid
        {
            body.report(.SemaErrMissingStructMember, field, {"requested-type", program.typeName(holder)}, {"value", program.names.get(body.nameOf(field))})
            return false
        }
    }

    keepFields(program, place, ref names)
    return true
}

// Returns whether the last of the fields that names read one after the other owns what it shows.
private func isOwnedField(program: *Program, owner: TypeId, names: [..] const NameId)->bool
{
    var item = program.types.plainOf(owner)
    for name, k in names
    {
        item = TypeTable.isAddress(program.types.kindOf(item)) ? program.types.plainOf(program.types.get(item).element) : item
        if program.types.kindOf(item) != .Struct and program.types.kindOf(item) != .Record
        {
            return false
        }

        let layout = program.types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount where program.types.fields[i].name == name
        {
            if k + 1 == names.count
            {
                return hasOwner(program, ref program.types.fields[i])
            }

            item = program.types.plainOf(program.types.fields[i].type)
            break
        }
    }

    return false
}

// Goes from a list to its elements, for a field of the objects that this list owns: `items.name` is the name of each one. Adds to `names`
// the fields of the list that lead to the elements, and returns the type of the pointers, or `Invalid`.
private func ownedItemOf(program: *const Program, list: TypeId, names: *Array!{NameId})->TypeId
{
    let types = ref program.types
    let item  = types.plainOf(list)
    let kind  = types.kindOf(item)
    if kind != .Struct
    {
        return Native.Invalid
    }

    let layout = types.structOf(item)
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = ref types.fields[i]
        let type  = types.plainOf(field.type)
        if types.kindOf(type) == .BlockPointer and types.kindOf(types.plainOf(types.get(type).element)) == .Pointer
        {
            names.add(field.name)
            return types.plainOf(types.get(type).element)
        }

        if i == layout.firstField
        {
            let count = names.count
            names.add(field.name)
            let found = ownedItemOf(program, type, names)
            if found != Native.Invalid
            {
                return found
            }

            names.resize(count)
        }
    }

    return Native.Invalid
}

// Adds fields to `names`, with the `using` fields that lead to them. Returns the type of the last one, or `Invalid`.
private func findFields(body: *Body, owner: TypeId, name: NameId, names: *Array!{NameId})->TypeId
{
    let program = body.program
    completeType(program, TypeTable.isAddress(program.types.kindOf(owner)) ? program.types.get(owner).element : owner)
    var written: WrittenPlace
    let result = addFields(program, owner, [name], ref written)
    names.add(written.names.toSlice())
    return result
}

// Keeps the names of the fields of a place, once nothing else can add some between them.
private func keepFields(program: *Program, place: *ClausePlace, names: *const Array!{NameId})
{
    place.firstField = cast(u32, program.clauseFields.count)
    place.fieldCount = cast(u32, names.count)
    program.clauseFields.add(names.toSlice())
}
