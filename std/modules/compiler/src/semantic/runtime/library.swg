#global internal
#global namespace Semantic

using Core

// The sources of the runtime that a program can need, in the order they are added to it.
private const MathSources: [3] [..] const u8 = [
    #run codeOf(#include("../../../../../../runtime/math.swg")), #run codeOf(#include("../../../../../../runtime/math.single.swg")),
    #run codeOf(#include("../../../../../../runtime/math.tables.swg"))]

// The mathematical functions that are no intrinsic. They use the previous sources, and programs call them by name.
private const ExtendedMathSources: [2] [..] const u8 = [
    #run codeOf(#include("../../../../../../runtime/math.extended.swg")), #run codeOf(#include("../../../../../../runtime/math.hyperbolic.swg"))]

private const ExtendedMathNames: [?] string = ["acosh", "asinh", "atanh", "cbrt", "expm1", "hypot", "log1p"]

private const CpuSource: [..] const u8 = #run codeOf(#include("../../../../../../runtime/cpu.swg"))

private const IterationSource: [..] const u8 = #run codeOf(#include("../../../../../../runtime/iteration.swg"))

private const ReflectionSource: [..] const u8 = #run codeOf(#include("../../../../../../runtime/reflection.swg"))

private const AttributeSource: [..] const u8 = #run codeOf(#include("../../../../../../runtime/attributes.swg"))

// Both runtime files and separately generated sources can be added after the reservation.
private const LibraryTextLimit = 64_u32
const LibrarySources = RuntimeSourceLimit + LibraryTextLimit

// Holds the sources of the runtime a program uses. They are only read when something needs them.
struct Library
{
    mathScope:   SymbolId             // Scope of the mathematical functions, once they are read
    memoryScope: SymbolId             // Scope of what works on ranges of bytes, once it is read
    vectorScope: SymbolId             // Scope of what works on ranges of vectors, once it is read
    rangeScope:  SymbolId             // Scope of what runs a `parallel for`, once it is read
    threadScope: SymbolId             // Scope of what gives a thread its variables, once it is read
    hasExtended: bool                 // The mathematical functions that are no intrinsic are read
    hasCpu:      bool                 // The declarations about the processor are read
    hasReversed: bool                 // The declarations of `reversed` are read
    hasBuild:    bool                 // The declarations of the build configuration are read
    hasVerdict:  bool                 // What a failed `Swag.check` calls is read
    deviceUnit:  u32                  // Source of what a device computes, or zero before it is read
    infoUnit:    u32                  // Source of the records that describe types, or zero before it is read
    infoType:    TypeId               // Struct `Swag.TypeInfo`, or `Invalid` before it is known
    processUnit: u32                  // Source of the context and of what a program knows about its process, or zero before it is read
    contextUnit: u32                  // First source of the rest of the runtime, or zero before it is read
    space:       SymbolId             // Namespace `Swag`, once a source declares it and something asks for it
    spaceName:   NameId               // Its name, once something asks for it
    names:       HashSet!{string}     // What the rest of the runtime declares, once something asks
    runtime:     RuntimeFiles         // Those of the rest of the runtime
    count:       u32                  // Number of other sources read
    end:         u32                  // Position after the last source that the compiler added, or zero
    isMerging:   bool                 // The source being read also declares types that are already known
    files:       [LibraryTextLimit] SourceFile      // Texts
    syntaxes:    [LibraryTextLimit] SyntaxUnit      // Tokens and trees
}

// Adds a source of the compiler to the program, and returns its number.
//
// Without `isHost`, its functions have a body.
func addLibrary(program: *Program, name, text: string, space: SymbolId, isHost = false)->u32
{
    let library = ref program.library
    let i       = library.count
    library.count    += 1
    library.files[i] = SourceFile.fromText(name, text)
    library.syntaxes[i].parse(ref library.files[i], libraryOptions(program))
    return addParsed(program, ref library.files[i], ref library.syntaxes[i], space, isHost)
}

// Returns how to parse the sources of the compiler.
func libraryOptions(program: *const Program)->LexOptions
{
    return {command: program.hasTests ? Swag.CompilerCommand.Test : .Build, os: program.system, allowReserved: true}
}

// Adds a source of the compiler that is parsed already.
func addParsed(program: *Program, file: *const SourceFile, syntax: *SyntaxUnit, space: SymbolId, isHost = false)->u32
{
    // The place of the array was reserved: what reads a source keeps its address.
    Swag.assert(program.units.count < program.units.capacity)
    let base = program.library.end != 0 ? program.library.end : LibraryBase + cast(u32, program.units[0].source.count()) + 1
    program.library.end = base + cast(u32, file.count()) + 1
    let unit = cast(u32, program.units.count)
    program.units.add({file, syntax, base, isHost, true, true})
    collectUnit(program, unit, space)
    return unit
}

// Returns the scope that holds the mathematical functions, which no name of the program reaches.
private func mathScope(program: *Program)->SymbolId
{
    let library = ref program.library
    if program.hasRuntime
    {
        return runtimeScope(program)
    }

    if library.mathScope != 0
    {
        return library.mathScope
    }

    let space = program.declare({kind: .Namespace, state: .Done, name: program.names.intern("Swag.math"), parent: RootSymbol, token: NoToken})
    library.mathScope = space
    for text in MathSources
    {
        discard addLibrary(program, "math", cast(string, text), space)
    }

    return space
}

// Reads the mathematical functions that are no intrinsic, unless they are already known. Returns whether it did.
//
// Their scope is that of the others, and the program only sees them.
private func loadExtendedMath(program: *Program)->bool
{
    let library = ref program.library
    if library.hasExtended or program.hasRuntime
    {
        return false
    }

    library.hasExtended = true
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let space = mathScope(program)
    for text in ExtendedMathSources
    {
        discard addLibrary(program, "math", cast(string, text), space)
    }

    flushPostponed(program)

    // These sources open the namespace of the runtime, here inside the hidden scope.
    let shown = runtimeScope(program)
    let inner = program.find(space, program.library.spaceName)
    for name in ExtendedMathNames
    {
        var item = program.find(inner, program.names.intern(name))
        while item != 0
        {
            var symbol = deref ref program.symbols[item]
            item          = symbol.next
            symbol.parent = shown
            symbol.next   = 0
            symbol.last   = 0
            discard program.declare(symbol)
        }
    }

    return true
}

// Reads the declarations that describe types, unless they are already known. Returns whether it did.
//
// They add names, whose texts must be read again after this.
func loadReflection(program: *Program)->bool
{
    let library = ref program.library
    if library.infoUnit != 0 or program.hasRuntime
    {
        return false
    }

    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    library.infoUnit = addLibrary(program, "reflection", cast(string, ReflectionSource), RootSymbol)
    discard addLibrary(program, "types", InfoText, RootSymbol)
    library.isMerging = true
    discard addLibrary(program, "attributes.swg", cast(string, AttributeSource), RootSymbol)
    library.isMerging = false
    finishLibrary(program, first)
    let type = libraryType(program, "TypeInfo")
    library.infoType       = type
    program.types.infoType = type
    completeInfos(program)
    return true
}

// Finds the declarations that the compiler needs in the runtime, once its sources are collected.
func bindRuntime(program: *Program)
{
    let type = libraryType(program, "TypeInfo")
    let info = program.symbols[program.types.structOf(type).symbol]
    program.library.infoUnit = info.unit
    program.library.infoType = type
    program.types.infoType   = type
    completeInfos(program)
}

// Reads them when a name that was not found in the `Swag` namespace can be one of theirs.
func loadMissing(program: *Program, place: SymbolId, name: string)->bool
{
    let symbol = ref program.symbols[place]
    if symbol.parent != RootSymbol or program.names.get(symbol.name) != "Swag"
    {
        return false
    }

    if name == "g_TestFailed"
    {
        return loadVerdict(program)
    }

    if name == "Build" or name == "ICompiler"
    {
        return loadBuild(program)
    }

    if name == "Shader"
    {
        return loadDevice(program)
    }

    if Slice.contains(ReversedNames, name)
    {
        return loadReversed(program)
    }

    if Slice.contains(ExtendedMathNames, name)
    {
        return loadExtendedMath(program)
    }

    if isRuntimeName(program, name)
    {
        return loadProcess(program) and program.find(place, program.names.intern(name)) != 0 or loadContext(program)
    }

    return name == "hasCpuFeature" or name == "CpuFeature"
           ? loadCpu(program)
           : program.library.infoUnit == 0 and loadReflection(program)
}

// What `iteration.swg` declares.
private const ReversedNames: [?] string = ["range", "rangeTo", "IterationRange", "reversed", "reverseSlice", "ReversedSlice", "ConstReversedSlice", "ReversedCount",
                                           "ReversedRange", "ReversedCString", "Pairs", "pairs", "pairsView"]

// Returns whether the runtime has functions of a name, as far as it can be told without reading it.
func isSharedName(program: *Program, name: NameId)->bool
{
    let text = program.names.get(name)
    return Slice.contains(ReversedNames, text) or program.library.contextUnit != 0 and isRuntimeName(program, text)
}

// Reads the views that go through values in reverse, unless they are already known. Returns whether it did.
func loadReversed(program: *Program)->bool
{
    let library = ref program.library
    if library.hasReversed or program.hasRuntime
    {
        return false
    }

    library.hasReversed = true
    discard loadReflection(program)
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    discard addLibrary(program, "iteration.swg", cast(string, IterationSource), runtimeScope(program))
    finishLibrary(program, first)
    return true
}

// Reads the declarations that tell what the processor can do, unless they are already known.
private func loadCpu(program: *Program)->bool
{
    if program.library.hasCpu or program.hasRuntime
    {
        return false
    }

    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    program.library.hasCpu = true
    discard addLibrary(program, "cpu", cast(string, CpuSource), RootSymbol)
    flushPostponed(program)
    return true
}

// Returns the namespace of the runtime, or zero.
func runtimeScope(program: *Program)->SymbolId
    where ends program.names
{
    // It is asked for all the time, and stays the same once a source declares it.
    let library = ref program.library
    if library.space == 0
    {
        library.spaceName = program.names.intern("Swag")
        library.space     = findVisible(program, 0, RootSymbol, library.spaceName)
    }

    return library.space
}

// Returns the declaration `name` of the runtime, or zero.
func runtimeSymbol(program: *Program, name: string)->SymbolId
    where ends program.names
{
    return program.find(runtimeScope(program), program.names.intern(name))
}

// Returns a function of the runtime by its name, with its signature known.
func runtimeFunction(program: *Program, name: string)->u32
{
    let index = program.symbols[runtimeSymbol(program, name)].index
    resolveSignature(program, index)
    return index
}

// Returns the first declaration of `name` in the `Swag` namespace, whatever the source that it is in, or zero.
func librarySymbol(program: *Program, name: string)->SymbolId
    where ends program.names
{
    let space = program.find(RootSymbol, program.names.intern("Swag"))
    return space != 0 ? program.find(space, program.names.intern(name)) : 0_u32
}

// Returns whether a type is one of those that describe others.
func isInfoStruct(program: *const Program, type: TypeId)->bool
{
    let symbol = program.types.structOf(type).symbol
    return symbol != 0 and
           program.library.infoUnit != 0 and
           program.symbols[symbol].unit == program.library.infoUnit
}

// Returns a type of the runtime that describes others.
func runtimeType(program: *Program, name: string)->TypeId
{
    discard loadReflection(program)
    return libraryType(program, name)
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

// Calls a function with values of the types of its parameters.
func callFunction(body: *Body, index: u32, values: [..] const Operand, node: NodeId)->Operand
{
    let program = body.program
    return emitCall(body, .Call, targetOf(program, index), values, program.function(index).returnType, {}, node)
}

// Calls a function of the compiler that works on a range of bytes, with values of the types of its parameters.
func callMemory(body: *Body, name: string, values: [..] const Operand, node: NodeId)->Operand
{
    return callText(body, ref body.program.library.memoryScope, "memory", MemoryText, name, values, node)
}

// Calls a function of a source of the compiler, which is read the first time in a scope of its own.
func callText(body: *Body, space: *SymbolId, title, text, name: string, values: [..] const Operand, node: NodeId)->Operand
{
    return callFunction(body, textFunction(body.program, space, title, text, name), values, node)
}

// Finds a function of a source of the compiler, which is read the first time in a scope of its own.
private func textFunction(program: *Program, space: *SymbolId, title, text, name: string)->u32
{
    if deref space == 0
    {
        let label = Format.toString("Swag.%", title)
        deref space = program.declare({kind: .Namespace, state: .Done, name: program.names.intern(label), parent: RootSymbol, token: NoToken})
        discard addLibrary(program, title, text, deref space)
    }

    let index = program.symbols[program.find(deref space, program.names.intern(name))].index
    resolveSignature(program, index)
    return index
}

// Finds a function of the runtime. When the program does not have it, the one of the same name in a source
// of the compiler takes its place.
func runtimeOr(program: *Program, space: *SymbolId, title, text, name: string)->u32
{
    let runtime = runtimeScope(program)
    let known   = runtime != 0 ? program.find(runtime, program.names.intern(name)) : 0_u32
    if known != 0 and
       program.symbols[known].kind == .Function and
       (program.hasRuntime or not program.units[program.symbols[known].unit].isOwn)
    {
        let index = program.symbols[known].index
        resolveSignature(program, index)
        return index
    }

    return textFunction(program, space, title, text, name)
}
