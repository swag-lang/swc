#global internal
#global namespace Semantic

using Core

// Holds what the sources of the module do not say by themselves, for a host that shows them.
//
// The key of a node is the index of its source among those of the program, then the node. That of a field has its
// name in place of the node.
struct SourceFacts
{
    names:      HashTable!{u64, String}     // Complete name of the declaration that each node stands for, or nothing when it is not always the same
    conditions: HashTable!{u64, Outcome}
    fields:     HashTable!{u64, String}     // Type of each field of the structs, with complete names
}

// Tells how a condition ended, each time it was evaluated.
enum Outcome: u8
{
    Yes
    No
    Both
}

// Returns the key of a node or of a token in [[SourceFacts]].
func factKey(source, place: u32)->u64 => (cast(u64, source) << 32) | place

// Keeps the function that a call calls.
func noteCall(body: *const Body, node: NodeId, function: SymbolId)
{
    // Device specialization must never substitute a user overload with the same spelling.
    if body.gridWidth != NoValue and not body.gridVolume and function != 0 and body.program.quiet == 0
    {
        let program = body.program
        let symbol  = ref program.symbols[function]
        let name    = program.names.get(symbol.name)
        if (name == "clampedIndex" or
            name == "wrappedIndex" or
            name == "mirroredIndex" or
            name == "sampleOr") and
           moduleOf(program, symbol.unit) == RuntimeModule and
           symbol.kind == .Function and
           program.function(symbol.index).isMethod and
           program.symbols[symbol.parent].type == runtimeType(program, "GridIndex2")
        {
            let key = factKey(body.function, node)
            if not program.gridReads.contains(key)
            {
                program.gridReads.add(key, symbol.name)
            }
        }
    }

    let facts = body.program.facts
    if facts == null
    {
        return
    }

    let tree  = body.tree()
    var named = node
    while tree.kindOf(named) == .ParenExpr or tree.kindOf(named) == .GenericArgListExpr
    {
        named = tree.slot(named, 0)
    }

    if tree.kindOf(named) == .MemberAccessExpr or tree.kindOf(named) == .AutoMemberAccessExpr
    {
        noteName(body, facts, named, declaredName(body.program, function))
    }
}

// Keeps the value of an enum that a name after a dot stands for.
func noteValue(body: *Body, node: NodeId, value: Operand)
{
    let program = body.program
    let facts   = program.facts
    if facts and value.kind == .Constant and program.types.kindOf(value.type) == .Enum
    {
        let name = body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name))
        if enumValue(program, value.type, name).kind != .Nothing
        {
            let owner = program.types.enumOf(program.types.plainOf(value.type)).symbol
            noteName(body, facts, node, Format.toString("%.%", declaredName(program, owner), program.names.get(name)))
        }
    }
}

// Keeps the outcome of a condition, which each instance of a generic declaration evaluates.
func noteCondition(body: *const Body, node: NodeId, isTrue: bool)
{
    let program = body.program
    if program.facts and program.quiet == 0 and isOfModule(program, body.unit)
    {
        let key     = factKey(sourceOf(program, body.unit), node)
        let outcome = isTrue ? Outcome.Yes : .No
        let known   = program.facts.conditions.tryFind(key)
        if known == null
        {
            program.facts.conditions.add(key, outcome)
        }
        else if known.value != outcome
        {
            known.value = .Both
        }
    }
}

// Keeps the types of the fields, once every struct is laid out.
func noteFieldTypes(program: *Program)
{
    if program.facts == null
    {
        return
    }

    let facts = program.facts
    for ref layout in program.types.structs where layout.symbol != 0
    {
        let symbol = ref program.symbols[layout.symbol]
        if symbol.kind != .Struct or
           symbol.index != 0 or
           not isOfModule(program, symbol.unit)
        {
            continue
        }

        for ref field in program.types.fields.toSlice()[layout.firstField until layout.firstField + layout.fieldCount]
        {
            let key = factKey(sourceOf(program, symbol.unit), field.token)
            if field.name != 0 and not facts.fields.contains(key)
            {
                var text: String
                program.types.appendName(ref text, field.type, ref program.names, program)
                facts.fields.add(key, text)
            }
        }
    }
}

private func noteName(body: *const Body, facts: *SourceFacts, node: NodeId, name: String)
{
    let program = body.program
    if program.quiet != 0 or not isOfModule(program, body.unit)
    {
        return
    }

    let key   = factKey(sourceOf(program, body.unit), node)
    let known = facts.names.tryFind(key)
    if known == null
    {
        facts.names.add(key, name)
    }
    else if known.value != name
    {
        known.value.clear()
    }
}

// Returns whether a source is one of the module, rather than of those that it imports or of the compiler.
private func isOfModule(program: *const Program, unit: u32)->bool
{
    return unit != 0 and not program.units[unit].isOwn and not program.units[unit].isLazy
}

// Returns the complete name that the source gives to a declaration: an instance has the one of its generic type, and
// what implements an interface is in its type.
private func declaredName(program: *const Program, symbol: SymbolId)->String
{
    let item   = ref program.symbols[symbol]
    let name   = item.kind == .Struct and item.index != 0 ? program.generics[program.instances[item.index - 1].generic].name : item.name
    var parent = item.parent
    while parent != 0 and (program.symbols[parent].name == 0 or program.symbols[parent].kind == .Implementation)
    {
        parent = program.symbols[parent].parent
    }

    let last = program.names.get(name)
    return parent == 0 ? last : Format.toString("%.%", declaredName(program, parent), last)
}
