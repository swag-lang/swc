using Core

// What the table of the signatures holds for each clause, written back as one line for each function.

private func writePlace(out: *String, program: *const Semantic.Program, info: Semantic.FunctionInfo, place: Semantic.ClausePlace)
{
    switch place.root
    {
    case .Param:   deref out += program.params[info.firstParam + place.index].isMe ? "me" : program.names.get(program.params[info.firstParam + place.index].name)
    case .Global:  deref out += program.names.get(program.symbols[place.index].name)
    case .Class:   deref out += program.typeName(place.type)
    case .Thread:  deref out += "tls"
    case .Nothing: deref out += "nothing"
    }

    for i in place.fieldCount
    {
        deref out += "."
        deref out += program.names.get(program.clauseFields[place.firstField + i])
    }
}

// Returns the clauses of the first function called `name`.
private func clausesOf(program: *const Semantic.Program, name: string)->String
{
    var result: String
    for ref info in program.functions where info.symbol != 0 and program.names.get(program.symbols[info.symbol].name) == name
    {
        for i in info.firstClause until info.firstClause + info.clauseCount
        {
            let clause = deref ref program.clauses[i]
            let kind   = Format.toString("%", clause.kind)
            result += result.isEmpty() ? "" : ", "
            result += kind.toString()["ClauseKind.".count until kind.count]
            if clause.kind == .Keeps or clause.kind == .Lends or clause.kind == .Apart
            {
                result += " "
                writePlace(ref result, program, info, clause.subject)
            }

            for j in clause.placeCount
            {
                result += " "
                writePlace(ref result, program, info, program.clausePlaces[clause.firstPlace + j])
            }

            result += clause.name != 0 ? " " : ""
            result += clause.name != 0 ? program.names.get(clause.name) : ""
        }

        return result
    }

    return result
}

#test
{
    const Text = """
        struct Node { value: u64 }
        struct Bag { public items: maybe [..] Node, public node: maybe *Node }
        struct Pool { public using bag: Bag, public count: u64 }
        var Kept: Pool
        impl Pool
        {
            mtd const first(other: *Node)->*const Node where result from me or other { discard other
                return unwrap .node }
            mtd clear() where ends .items where ends any Bag.items where ends any Pool.bag.items where ends any Node where ends tls { .count = 0 }
            mtd keep(value: *Node) where .node keeps value where locks Cache where holds me.count { .node = value }
        }
        interface Shape { mtd const name()->string where result from me }
        func reset(pool: *Pool) where ends Kept.bag.items where ends pool.node { pool.node = null }
        func movePool(goal, other: *Pool) where ends goal.bag where goal.bag.items apart from other { goal.node = other.node }
        func none(a: string)->string where result from nothing { discard a
            return "x" }
        func give!{T}(value: *T) when #sizeof(T) == 8 where drops T where lends value to value where on Main { discard value }
        func pure() where never panics where never touches disk {}
        #main { reset(ref Kept)
            movePool(ref Kept, ref Kept)
            discard none("a")
            var n = Node{1}
            give(ref n)
            pure() }
        """

    var file = SourceFile.fromText("t.swg", Text)
    var unit: SyntaxUnit
    unit.parse(ref file)
    var lowering = Lowering{}
    lowering.start([LoweringSource{ref file, ref unit}], {})
    let program = ref lowering.program
    Swag.require(program.errors == 0)
    const Cases: [..] const struct {name, clauses: string} = [
        {"first",    "Result me other"},
        {"clear",    "Ends me.bag.items, Ends Bag.items, Ends Pool.bag.items, Ends Node, Ends tls"},
        {"keep",     "Keeps me.bag.node value, Locks Cache, Holds me.count"},
        {"name",     "Result me"},
        {"reset",    "Ends Kept.bag.items, Ends pool.bag.node"},
        {"movePool", "Ends goal.bag, Apart goal.bag.items other"},
        {"none",     "Result nothing"},
        {"pure",     ""}]
    for item in Cases
    {
        let found = clausesOf(program, item.name)
        Swag.require(found == item.clauses, found.toString())
    }

    // An instance replaces the parameters of its generic function.
    var given: u64
    for ref info in program.functions where info.clauseCount == 3 and info.bindings != 0
    {
        given += 1
        Swag.require(program.clausePlaces[program.clauses[info.firstClause].firstPlace].type != Semantic.Native.Invalid)
    }

    Swag.require(given == 1)
    for ref info in program.functions where info.symbol != 0 and program.names.get(program.symbols[info.symbol].name) == "pure"
    {
        Swag.require(info.never == .Panics | .Disk)
    }
}

// The strict checkers keep the clauses as they read them: a signature that they resolve later adds its own to the program, whose list then
// moves.
#test
{
    var file = SourceFile.fromText("t.swg", "func same(a: string)->string where result from a => a\n#main { discard same(\"a\") }")
    var unit: SyntaxUnit
    unit.parse(ref file)
    var lowering = Lowering{}
    lowering.start([LoweringSource{ref file, ref unit}], {})
    let program = ref lowering.program
    Swag.require(program.errors == 0)
    var signatures: Semantic.StrictSignatures
    signatures.read(program)
    var function = NoValue
    for ref info, i in program.functions where info.symbol != 0 and program.names.get(program.symbols[info.symbol].name) == "same"
    {
        function = cast(u32, i)
    }

    Swag.require(function != NoValue and program.functions[function].clauseCount == 1)
    program.clauses[program.functions[function].firstClause].kind = .Locks
    let known = signatures.of(function).clauses
    Swag.require(known.count == 1 and known[0].kind == .Result)
}
