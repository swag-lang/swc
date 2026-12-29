#global internal
#global namespace Semantic

using Core

// The executors of a program, and what is bound to them.
//
// An executor is a variable of the program. The signatures and the attributes know it by its name, in its module or in one
// that imports this module.

// Holds an executor of the program.
private struct KnownExecutor
{
    symbol: SymbolId
    level:  u32
}

// Holds the executors of a program. Nothing changes them once the checkers run.
struct ThreadExecutors
{
    private
    {
        items: Array!{KnownExecutor}
        bound: HashTable!{u32, SymbolId}     // Executor that each use of `Swag.BoundTo` names, by its number
    }
}

impl ThreadExecutors
{
    // Reads the executors and what the sources bind to them, and reports the names that are none.
    mtd read(program: *Program, levels: *const ThreadLevels)
    {
        for ref symbol, i in program.symbols where symbol.kind == .Global and symbol.state == .Done and isExecutor(program, symbol.type)
        {
            let stated = levels.statedForWait(program, symbol.attributes.uses)
            .items.add({cast(u32, i), stated == NoLevel ? levels.bottomOf(moduleOf(program, symbol.unit)) : stated})
        }

        let word = program.names.intern("BoundTo")
        for i in cast(u32, program.attributeUses.count) where program.attributeUses[i].known == word
        {
            let use   = program.attributeUses[i]
            let name  = nameGiven(program, use, 0)
            let found = .find(program, levels, moduleOf(program, use.unit), name)
            if found == 0
            {
                program.report(use.unit, .SemaErrUnknownSymbol, use.item, {"sym", program.names.get(name)})
            }

            .bound.add(i + 1, found)
        }
    }

    // Returns whether the program has no executor, so that nothing is bound to one.
    mtd const isEmpty()->bool => .items.isEmpty()

    // Returns the executor that a source of `module` names, or zero.
    mtd const find(program: *const Program, levels: *const ThreadLevels, module: u32, name: NameId)->SymbolId
    {
        var result = 0_u32
        for ref item in .items where program.symbols[item.symbol].name == name
        {
            let other = moduleOf(program, program.symbols[item.symbol].unit)
            if other == module
            {
                return item.symbol
            }

            if levels.imports(module, other)
            {
                result = item.symbol
            }
        }

        return result
    }

    // Returns the executor that a variable with these attributes is bound to, or zero.
    mtd const boundOf(program: *const Program, uses: u32)->SymbolId
    {
        var item = uses
        while item != 0
        {
            if let known = .bound.tryFind(item)
            {
                return known.value
            }

            item = program.attributeUses[item - 1].previous
        }

        return 0
    }

    // Returns the level of an executor, `NoLevel` for zero.
    mtd const levelOf(symbol: SymbolId)->u32
    {
        for ref item in .items where item.symbol == symbol
        {
            return item.level
        }

        return NoLevel
    }
}

// Analyzes the variables that `Swag.BoundTo` and the clauses `on` and `waits` name, before the checkers, which change nothing.
//
// A module that imports another one analyzes a variable of it when its own code names it. An attribute names it by a text, and a
// clause by a word that is not an expression.
func resolveExecutors(program: *Program)
{
    let word = program.names.intern("BoundTo")
    var names: HashSet!{NameId}
    for i in cast(u32, program.attributeUses.count) where program.attributeUses[i].known == word
    {
        discard names.add(nameGiven(program, program.attributeUses[i], 0))
    }

    for ref clause in program.clauses where (clause.kind == .On or clause.kind == .Waits) and clause.name != 0
    {
        discard names.add(clause.name)
    }

    if names.isEmpty()
    {
        return
    }

    // Resolving a variable can add symbols.
    var i = 0_u32
    while i < program.symbols.count
    {
        if program.symbols[i].kind == .Global and names.contains(program.symbols[i].name)
        {
            resolveSymbol(program, i)
        }

        i += 1
    }
}

// Returns whether a type is the executor of the runtime.
func isExecutor(program: *const Program, type: TypeId)->bool
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    let symbol = ref program.symbols[program.types.structOf(type).symbol]
    return program.names.get(symbol.name) == "Executor" and program.names.get(program.symbols[symbol.parent].name) == "Swag"
}
