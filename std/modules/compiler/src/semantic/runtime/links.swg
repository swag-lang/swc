#global internal
#global namespace Semantic

using Core

// Writes the code of a function of another program that this compiler made.
//
// Its parameters are those of the machine code, which both programs agree on.
func lowerImported(program: *Program, index: u32)
{
    let info = deref program.function(index)
    var body = Body{
        program: program,
        unit: info.unit,
        function: index,
        parent: info.container,
        receiver: info.receiver,
        returnType: info.returnType,
        before: info.before}
    openFunction(ref body, info, 0)

    let builder = ref body.builder
    var arguments: Array!{IrValue}
    var params:    Array!{IrType}
    for i in builder.target.paramCount
    {
        arguments.add(i)
        params.add(builder.target.values[i])
    }

    let type   = builder.target.returnType
    let host   = addHost(program, index, params, type, [.Void, .Void])
    let result = builder.call(.CallHost, type, host, arguments.toSlice())
    program.module.hosts[host].isShared = true
    builder.leave(result)
    builder.finish()
    builder.target.isInlined = info.attributes.flags & .NoInline == .Zero
    deref ref program.module.functions[targetOf(program, index)] = #move builder.target
    program.function(index).bodyState = .Done
}

// Lists the functions, the variables and the modules that other programs can share, once the whole program is written.
func describeLinks(program: *Program, result: *LoweredProgram)
{
    var known: HashTable!{String, u32}
    for ref info, i in program.functions where info.kind == .Normal and
                                               info.bodyState == .Done and
                                               info.symbol != 0 and
                                               info.generic == 0 and
                                               info.bindings == 0 and
                                               info.shared == 0 and
                                               program.rareOf(ref info.attributes).foreign == 0 and
                                               not info.isLambda and
                                               not program.units[info.unit].isOwn and
                                               isAtTop(program, info.symbol)
    {
        result.functions.add(LinkedFunction{
            symbol: numbered(ref known, program.fullName(info.symbol)),
            function: info.target,
            source: sourceOf(program, info.unit),
            module: program.units[info.unit].module,
            node: info.node,
            isKept: keepsBody(program, cast(u32, i))})
    }

    // What tells how this program runs stays its own.
    let trapTables  = program.names.intern("__trapTables")
    let interpreted = program.names.intern("__isInterpreted")
    let compiler    = program.names.intern("__isCompiler")
    known.clear()
    for ref symbol, i in program.symbols where symbol.kind == .Global and
                                               symbol.name != trapTables and
                                               symbol.name != interpreted and
                                               symbol.name != compiler and
                                               symbol.state == .Done and
                                               symbol.value.kind == .Place and
                                               symbol.value.count == 0 and
                                               symbol.type != Native.Invalid and
                                               isAtTop(program, cast(u32, i))
    {
        // The same private name can be in several sources.
        let unit = ref program.units[symbol.unit]
        let name = Format.toString("%@%", program.fullName(cast(u32, i)).toString(), Path.fileName(unit.source.path.toString()))
        result.variables.add(LinkedVariable{
            key: Hash.xxHash64(cast([..] const u8, numbered(ref known, name).toString())),
            offset: symbol.value.bits,
            size: program.types.sizeOf(symbol.type),
            module: unit.module})
    }

    // No variable has such a name.
    known.clear()
    for ref module in program.modules
    {
        let name = Format.toString("module %", module.space)
        result.moduleKeys.add(module.space.count ? Hash.xxHash64(cast([..] const u8, numbered(ref known, name).toString())) : 0)
    }
}

// Returns a name that no other one has: the second one gets a number.
private func numbered(known: *HashTable!{String, u32}, name: String)->String
{
    let count = known.tryFind(name)
    if count == null
    {
        known.add(name, 1)
        return name
    }

    count.value += 1
    return Format.toString("%#%", name.toString(), count.value)
}

// Tells whether a declaration belongs to no function and to no generic instance.
private func isAtTop(program: *const Program, symbol: SymbolId)->bool
{
    var place = program.symbols[symbol].parent
    while place != 0
    {
        let holder = ref program.symbols[place]
        if holder.kind == .Block or holder.kind == .Struct and holder.index != 0
        {
            return false
        }

        place = holder.parent
    }

    return true
}

// Tells whether the programs that use a function need its code: they copy it, they run it at compile time, or it gives
// the type of the result.
//
// A parameter `#fwd` makes two functions of one declaration, which could name only one of them in the library.
private func keepsBody(program: *const Program, index: u32)->bool
{
    let info = ref program.functions[index]
    return info.isInferred or
           hasForward(program, index) or
           info.attributes.flags & (AttributeFlags.Inline | .Macro | .Mixin | .ConstExpr | .Compiler | .CalleeReturn) != .Zero or
           info.target < program.evaluated.count and
           program.evaluated[info.target]
}
