#global internal
#global namespace Semantic

using Core

// The groups of clauses, which `Swag.EndsGroup` declares, for the messages that say which clause a function lacks.
//
// The clauses of a group are those of each function that names it: see [[Compiler.Semantic.readClauses]]. What follows is only used to
// propose a group in place of several of its clauses.

// Tells how many clauses of a group a function lacks before the group is proposed in their place.
private const LeastLacking = 3_u64

private const EndsAny = "ends any "

// Holds what the clauses `ends any` of a group or of a function name.
struct GroupText
{
    symbol: SymbolId
    plain:  Array!{String}     // Each type, then its field
    full:   Array!{String}     // The same, after the namespace of the type
}

// Holds the groups of a program, read when the first message needs them.
struct GroupTexts
{
    private
    {
        items:   Array!{GroupText}
        isKnown: bool
    }
}

impl GroupTexts
{
    // Puts a group in place of the clauses of `list` that it says, when there are enough of them. `function` lacks these clauses, each
    // one without its `where`.
    mtd fold(program: *Program, function: u32, list: *Array!{String})
        where ends me
        where ends list
    {
        let known = .find(program, function, list.toSlice())
        if known.name.isEmpty()
        {
            return
        }

        var rest: Array!{String}
        rest.add(Format.toString("ends %", known.name))
        for ref text in list where not says(ref .items[known.index], text.toString())
        {
            rest.add(#move text)
        }

        deref list = #move rest
    }

    // Finds the group that says the most clauses of a list. The name is empty when none says enough of them.
    mtd find(program: *Program, function: u32, list: [..] const String)->struct {index: u64, name: String}
        where ends me
    {
        var best: struct {index: u64, name: String}
        var count = LeastLacking - 1
        var size  = 0_u64
        if list.count < LeastLacking
        {
            return best
        }

        .read(program)
        for ref item, i in .items
        {
            let lacking = countLacking(item, list)
            if lacking < count or lacking == count and (size == 0 or item.plain.count >= size)
            {
                continue
            }

            let name = nameOfGroup(program, function, item.symbol)
            if not name.isEmpty()
            {
                best  = {index: i, name: name}
                count = lacking
                size  = item.plain.count
            }
        }

        return best
    }

    // Returns whether the group at an index says a clause.
    mtd const has(index: u64, text: string)->bool => says(ref .items[index], text)

    private mtd read(program: *Program)
    {
        if .isKnown
        {
            return
        }

        // A signature that is resolved can add symbols.
        .isKnown = true
        var symbols: Array!{SymbolId}
        for ref symbol, i in program.symbols where symbol.kind == .Group
        {
            symbols.add(cast(u32, i))
        }

        for symbol in symbols
        {
            let index = program.symbols[symbol].index
            resolveSignature(program, index)
            var item = endsAnyOf(program, program.function(index))
            item.symbol = symbol
            .items.add(#move item)
        }
    }
}

// Returns what the clauses `ends any` of a function say, those of the groups that it names included.
func endsAnyOf(program: *const Program, info: *const FunctionInfo)->GroupText
{
    var result: GroupText
    for ref clause in rangeOf(ref program.clauses, info.firstClause, info.clauseCount) where clause.kind == .Ends and clause.placeCount != 0
    {
        let place = ref program.clausePlaces[clause.firstPlace]
        if place.root == .Class
        {
            addPlace(program, place, ref result)
        }
    }

    return result
}

private func addPlace(program: *const Program, place: *const ClausePlace, item: *GroupText)
{
    let types = ref program.types
    var plain = program.typeName(place.type)
    for name in rangeOf(ref program.clauseFields, place.firstField, place.fieldCount)
    {
        plain += "."
        plain += program.names.get(name)
    }

    let outer = types.kindOf(place.type) == .Struct ? program.symbols[types.structOf(place.type).symbol].parent : RootSymbol
    let space = program.names.get(program.symbols[outer].name)
    item.full.add(space.count != 0 ? Format.toString("%.%", space, plain) : String.from(plain))
    item.plain.add(#move plain)
}

// Returns how many clauses of a group say one of a list, or a part of it.
private func countLacking(item: *const GroupText, list: [..] const String)->u64
{
    var count: u64
    for i in item.plain.count
    {
        for ref text in list where saysClause(item, i, text.toString())
        {
            count += 1
            break
        }
    }

    return count
}

func says(item: *const GroupText, text: string)->bool
{
    for i in item.plain.count where saysClause(item, i, text)
    {
        return true
    }

    return false
}

// Returns whether one clause of a group says `text`, which can name a field of what it ends.
private func saysClause(item: *const GroupText, index: u64, text: string)->bool
{
    if not Utf8.startsWith(text, EndsAny)
    {
        return false
    }

    let place = cast(string, cast([..] const u8, text)[EndsAny.count until text.count])
    for name in [item.plain[index].toString(), item.full[index].toString()] where Utf8.startsWith(place, name)
    {
        if place.count == name.count or cast([..] const u8, place)[name.count] == '.'
        {
            return true
        }
    }

    return false
}

// Returns the name of a group as a function can write it, or nothing when it cannot.
private func nameOfGroup(program: *Program, function: u32, group: SymbolId)->String
{
    let info   = deref program.function(function)
    let symbol = deref ref program.symbols[group]
    if not isReachable(program, info.unit, group)
    {
        return ""
    }

    // A parameter goes first.
    var isHidden: bool
    for i in info.paramCount
    {
        isHidden = isHidden or program.params[info.firstParam + i].name == symbol.name
    }

    var body = Body.forConstants(program, info.unit, info.container)
    if not isHidden and names(ref body, symbol.name, group)
    {
        return program.names.get(symbol.name)
    }

    let parent = deref ref program.symbols[symbol.parent]
    if parent.name == 0 or not names(ref body, parent.name, symbol.parent)
    {
        return ""
    }

    return Format.toString("%.%", program.names.get(parent.name), program.names.get(symbol.name))
}
