#global internal
#global namespace Semantic

using Core

// The sources of the runtime that a program can need, in the order they are added to it.
private const MathSources: [3] [..] const u8 = [
    #include("../../../../../runtime/math.swg"), #include("../../../../../runtime/math.single.swg"),
    #include("../../../../../runtime/math.tables.swg")]

// Number of sources a program can receive after its own.
const LibrarySources = 3_u32

// Holds the sources of the runtime a program uses. They are only read when something needs them.
struct Library
{
    mathScope: SymbolId           // Scope of the mathematical functions, once they are read
    files:     [3] SourceFile     // Texts
    syntaxes:  [3] SyntaxUnit     // Tokens and trees
}

// Returns the scope that holds the mathematical functions, which no name of the program reaches.
private func mathScope(program: *Program)->SymbolId
{
    let library = ref program.library
    if library.mathScope != 0
    {
        return library.mathScope
    }

    let space = program.declare({kind: .Namespace, state: .Done, name: program.names.intern("Swag.math"), parent: RootSymbol, token: NoToken})
    library.mathScope = space
    for i in MathSources.count
    {
        library.files[i] = SourceFile.fromText("math", cast(string, MathSources[i]))
        library.syntaxes[i].parse(ref library.files[i], {allowReserved: true})

        // The place of the array was reserved: what reads a source keeps its address.
        Swag.assert(program.units.count < program.units.capacity)
        let last = program.units.back()
        let base = Math.max(last.base, program.units[0].base)
        let from = base == last.base ? last.source.count() : program.units[0].source.count()
        program.units.add({ref library.files[i], ref library.syntaxes[i], base + cast(u32, from) + 1, false, true})
        collectUnit(program, cast(u32, program.units.count - 1), space)
    }

    return space
}

// Calls a mathematical function of the runtime with numbers of type `type`.
func callMath(body: *Body, name: string, type: TypeId, values: [..] const Operand, node: NodeId)->Operand
{
    let program = body.program
    let space   = mathScope(program)
    var item    = program.find(space, program.names.intern(name))
    while item != 0
    {
        let index = program.symbols[item].index
        resolveSignature(program, index)
        if program.paramsOf(index)[0].type == type
        {
            return emitCall(body, .Call, targetOf(program, index), values, type, {}, node)
        }

        item = program.symbols[item].next
    }

    return body.unsupported(node, "this mathematical function")
}
