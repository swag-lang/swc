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
    drops:     HashSet!{u64}     // Types whose values were ended, by [[Compiler.Semantic.typeKey]]
    starts:    HashSet!{u64}     // Functions that start a module, whose variables were listed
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

        for ref start in program.starts where start.isListed
        {
            let info = ref program.functions[start.function]
            .starts.add(keyOf(bases[info.unit], info.node))
        }

        let name = program.names.intern("opDrop")
        for i in program.functions.count where endsReceiver(program, ref program.functions[i], name)
        {
            let type = program.functions[i].receiver
            if isImported(program, type)
            {
                .drops.add(typeKey(program, type))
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
        .askDrops(program)
        var starts: HashSet!{u32}
        for ref info, i in program.functions where info.unit < bases.count and .starts.contains(keyOf(bases[info.unit], info.node))
        {
            starts.add(cast(u32, i))
        }

        listStarts(program, starts)
        lowerNeeded(program)
    }

    // Writes what ends the values of the types that have methods here.
    private mtd const askDrops(program: *Program)
    {
        var seen: HashSet!{TypeId}
        var next = 0_u64
        while next < program.functions.count
        {
            let type = program.functions[next].receiver
            next += 1
            if type != Native.Invalid and not seen.contains(type)
            {
                seen.add(type)
                if .drops.contains(typeKey(program, type)) and lifetimeOf(program, type) & .Drop
                {
                    discard hookTarget(program, type, .Drop)
                }
            }

            if next == program.functions.count
            {
                lowerNeeded(program)
            }
        }
    }
}

// Returns whether a function that is written ends the values of its receiver. `name` is the one of the method that does.
func endsReceiver(program: *const Program, info: *const FunctionInfo, name: NameId)->bool
{
    if info.receiver == Native.Invalid or info.target == NoValue
    {
        return false
    }

    return info.kind == .Hook and info.hook == .Drop or info.symbol != 0 and program.symbols[info.symbol].name == name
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
