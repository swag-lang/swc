#global internal
#global namespace Semantic

using Core

// Tells how a declaration depends on itself: the program keeps the declarations it is checking, and the sources tell
// where each one names the next.

// Number of functions between two declarations that are looked at to find how the first one reaches the second one.
private const PathLimit = 256

// Remembers a declaration while what it needs is checked.
#[Swag.Inline]
func openNeed(program: *Program, symbol: SymbolId)
    where ends program.needs
{
    program.needs.add(symbol)
}

// Forgets the last declaration that [[openNeed]] remembered.
#[Swag.Inline]
func closeNeed(program: *Program)
{
    discard program.needs.popBack()
}

// Reports that a declaration needs itself, with what leads from it to itself. Returns false, and reports nothing, when
// it is not among those that are being checked.
func reportNeeds(program: *Program, reached: SymbolId)->bool
{
    var start = program.needs.count
    while start != 0 and program.needs[start - 1] != reached
    {
        start -= 1
    }

    let symbol = deref ref program.symbols[reached]
    if start == 0 or reached == 0 or symbol.token == NoToken
    {
        return false
    }

    // The first time counts, since a declaration can be checked in several steps.
    for item, i in program.needs where item == reached
    {
        start = i + 1
        break
    }

    var chain: Array!{SymbolId}
    chain.add(reached)
    for item in program.needs.toSlice()[start until program.needs.count] where item != 0 and item != chain.back()
    {
        chain.add(item)
    }

    if chain.count == 1 or chain.back() != reached
    {
        chain.add(reached)
    }

    // What runs at compile time calls functions that were checked before.
    var links: Array!{SymbolId}
    links.add(reached)
    for i in 1 until chain.count
    {
        addPath(program, ref links, chain[i])
    }

    var text: String
    for link, i in links
    {
        text.append(i != 0 ? " -> " : "")
        text.append(program.names.get(program.symbols[link].name))
    }

    program.reportToken(symbol.unit, .SemaErrCyclicDependency, symbol.token, {"sym", program.names.get(symbol.name)}, {"what", text})
    for i in 1 until links.count
    {
        let source = program.symbols[links[i - 1]].unit
        let name   = program.symbols[links[i]].name
        let token  = mentionOf(program, links[i - 1], name)
        if token != NoToken
        {
            program.reportToken(source, .SemaNoteCyclicDependencyLink, token, {"tok", program.names.get(name)})
        }
    }

    return true
}

// Adds a declaration after the last one of `links`, with the functions that lead to it when the last one does not name it.
private func addPath(program: *const Program, links: *Array!{SymbolId}, goal: SymbolId)
{
    var steps:   Array!{SymbolId}
    var parents: Array!{u64}
    let name = program.symbols[goal].name
    steps.add(links.back())
    parents.add(0)
    var index = 0_u64
    while index < steps.count and
          steps.count < PathLimit and
          mentionOf(program, steps[index], name) == NoToken
    {
        for ref symbol, id in program.symbols where symbol.kind == .Function and
                                                    symbol.token != NoToken and
                                                    not Slice.contains(steps.toSlice(), cast(SymbolId, id)) and
                                                    mentionOf(program, steps[index], symbol.name) != NoToken
        {
            steps.add(cast(SymbolId, id))
            parents.add(index)
        }

        index += 1
    }

    // Without a path, the two are still what the compiler was checking.
    if index < steps.count and mentionOf(program, steps[index], name) != NoToken
    {
        let first = links.count
        while index != 0
        {
            links.insertAt(first, steps[index])
            index = parents[index]
        }
    }

    links.add(goal)
}

// Returns the first name in a declaration that is this one, or `NoToken`.
private func mentionOf(program: *const Program, symbol: SymbolId, name: NameId)->TokenId
{
    let item = ref program.symbols[symbol]
    return item.token == NoToken or item.node == 0
           ? NoToken
           : mentionIn(program, item.unit, item.node, program.names.get(name))
}

// Returns the first name in an expression or a declaration that is this one, or `NoToken`.
func mentionIn(program: *const Program, unit: u32, node: NodeId, name: string, level = 0_u32)->TokenId
{
    let tree = program.treeOf(unit)
    if tree.kindOf(node) == .Identifier and program.tokenText(unit, tree.node(node).token) == name
    {
        return tree.node(node).token
    }

    var children: Array!{NodeId}
    if level < DepthLimit
    {
        tree.children(node, ref children)
    }

    for child in children
    {
        let token = mentionIn(program, unit, child, name, level + 1)
        if token != NoToken
        {
            return token
        }
    }

    return NoToken
}
