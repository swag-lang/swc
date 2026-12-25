#global internal
#global namespace Semantic

using Core

// What a program uses of the modules that it imports.
//
// A later program with the same imports checks all of this before its own sources, so that the result can be kept.
// Each number stands for a declaration, by its source and its place there.
struct ImportUse
{
    functions: HashSet!{u64}     // Functions whose code was written
    symbols:   HashSet!{u64}     // Types, constants and variables that were looked at
}

impl ImportUse
{
    // Adds what a program used. What failed is left out: the next program says it again.
    mtd read(program: *Program)
    {
        let bases = basesOf(program)
        for ref info in program.functions where info.kind == .Normal and info.bodyState == .Done and info.target != NoValue
        {
            if program.units[info.unit].isLazy and
               not program.units[info.unit].isOwn and
               instanceOf(program, info.container) == 0
            {
                .functions.add(keyOf(bases[info.unit], info.node))
            }
        }

        for ref symbol in program.symbols where symbol.state == .Done and isKept(program, symbol)
        {
            if instanceOf(program, symbol.parent) == 0
            {
                .symbols.add(keyOf(bases[symbol.unit], symbol.node) + symbol.token)
            }
        }
    }

    // Checks all that is known, in a program that has no source of its own yet.
    mtd const ask(program: *Program)
        where ends program.module.functions
        where ends program.needed
        where ends program.owners
    {
        let bases = basesOf(program)
        for i in program.symbols.count
        {
            let symbol = deref ref program.symbols[i]
            if isKept(program, ref symbol) and
               .symbols.contains(keyOf(bases[symbol.unit], symbol.node) + symbol.token) and
               instanceOf(program, symbol.parent) == 0
            {
                resolveSymbol(program, cast(u32, i))
            }
        }

        for i in program.functions.count
        {
            let info = deref ref program.functions[i]
            if info.kind == .Normal and
               info.unit < bases.count and
               .functions.contains(keyOf(bases[info.unit], info.node)) and
               instanceOf(program, info.container) == 0
            {
                resolveSignature(program, cast(u32, i))
                if program.functions[i].generic == 0
                {
                    discard targetOf(program, cast(u32, i))
                }
            }
        }

        lowerNeeded(program)
    }
}

private func isKept(program: *const Program, symbol: *const Symbol)->bool
{
    switch symbol.kind
    {
    case .Constant, .Global, .Struct, .Enum, .Interface, .Alias: return symbol.node != 0 and program.units[symbol.unit].isLazy and not program.units[symbol.unit].isOwn
    default: return false
    }
}

// Returns a number for each source, which only depends on its path.
private func basesOf(program: *const Program)->Array!{u64}
{
    var result: #returntype
    for ref unit in program.units
    {
        result.add(Hash.xxHash64(cast([..] const u8, unit.source.path.toString())))
    }

    return result
}

private func keyOf(base: u64, node: NodeId)->u64 => (base + #wrap cast(u64, node)) << 24
