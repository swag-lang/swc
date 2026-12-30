#global internal
#global namespace Semantic

using Core

// Holds one module of a program made of several.
//
// The declarations of each module are in a namespace of their own, which stands beside those of the others. A script
// has none: its own stand beside these namespaces.
struct ModuleInfo
{
    space:     SymbolId     // Namespace that holds its declarations
    needs:     [..] const u32 = []     // Modules whose names it can use, its own aside
    isLibrary: bool         // Its functions without a body are in its own library
}

// Adds the modules of the program, and gives its sources their place.
//
// Their namespaces come before every declaration, so that nothing else takes their names.
func addModules(program: *Program, modules: [..] const LoweringModule)
    where ends program.modules
    where ends program.names
{
    for ref module in modules
    {
        var info = ModuleInfo{space: RootSymbol, needs: module.needs, isLibrary: module.isLibrary}
        if module.space.count
        {
            let name = program.names.intern(module.space)
            info.space = program.declare({kind: .Namespace, state: .Done, name: name, parent: RootSymbol, token: NoToken, isPublic: true})
        }

        program.modules.add(info)
    }

    for ref unit in program.units where unit.module != NoModule
    {
        unit.place = program.modules[unit.module].space
    }
}

// Returns whether a namespace holds the declarations of a module.
func isModuleSpace(program: *const Program, space: SymbolId)->bool
{
    for ref module in program.modules where module.space == space and space != RootSymbol
    {
        return true
    }

    return false
}

// Returns the full name of a function, as the programs see it.
func shownName(program: *const Program, function: SymbolId)->String
{
    let name = program.fullName(function)
    return isHidden(program, function) ? withoutModule(program, function, name.toString()) : name
}

// Returns whether a declaration, or one that holds it, is only for its own source.
func isHidden(program: *const Program, symbol: SymbolId)->bool
{
    var outer = symbol
    while outer != 0
    {
        if program.symbols[outer].isPrivate
        {
            return true
        }

        outer = program.symbols[outer].parent
    }

    return false
}

// Returns the full name `name` of a declaration without the module that holds it.
func withoutModule(program: *const Program, symbol: SymbolId, name: string)->String
{
    var outer = program.symbols[symbol].parent
    while outer != 0 and not isModuleSpace(program, outer)
    {
        // The full name starts after a scope that has no name.
        outer = program.symbols[outer].name != 0 ? program.symbols[outer].parent : 0
    }

    let count = outer != 0 ? program.simpleName(outer).count + 1 : 0_u64
    return String.from(name[count until name.count])
}

// Returns the name of a declaration for a message about a source, with its module only when it is another one.
func nameFor(program: *const Program, unit: u32, symbol: SymbolId)->String
{
    let name = program.fullName(symbol)
    return program.units[program.symbols[symbol].unit].module == program.units[unit].module
           ? withoutModule(program, symbol, name.toString())
           : name
}

// Returns the name of the module of a source. A script has the one of its file, or of the first of them.
func moduleName(program: *Program, unit: u32)->String
{
    let module = program.units[unit].module
    if module != NoModule and program.modules[module].space != RootSymbol
    {
        return String.from(program.simpleName(program.modules[module].space))
    }

    let source = program.units.count > 1 ? ref program.units[1] : ref program.units[0]
    let path   = source.source.path.toString()
    return capitalized(Path.fileNameWithoutExtension(path) orelse "")
}

// Returns a name whose first letter is a capital, as the one of a namespace.
func capitalized(name: string)->String
{
    var result = String.from(name)
    if result.length and result[0] >= 'a' and result[0] <= 'z'
    {
        result[0] = result[0] - ('a' - 'A')
    }

    return result
}

// Returns whether the code of a source can name a declaration.
//
// A module shows its public declarations to those that need it. Compiler-owned sources see only
// other compiler-owned declarations and synthetic namespaces.
func isReachable(program: *const Program, unit: u32, id: SymbolId)->bool
{
    let symbol = ref program.symbols[id]
    if symbol.unit == unit and symbol.token != NoToken
    {
        return true
    }

    let source = ref program.units[unit]
    if source.isOwn and symbol.token != NoToken and not program.units[symbol.unit].isOwn
    {
        return false
    }

    let from = source.module
    if symbol.isPrivate
    {
        return sharesHidden(program, unit, id)
    }

    if from == NoModule
    {
        return true
    }

    if symbol.parent == RootSymbol and symbol.kind == .Namespace and symbol.token == NoToken
    {
        return isNeeded(program, from, id)
    }

    // What implements an interface is reached through the type that has it.
    let owner = program.units[symbol.unit].module
    return owner == from or
           owner == NoModule or
           symbol.isPublic or
           program.symbols[symbol.parent].kind == .Implementation
}

private func isNeeded(program: *const Program, from: u32, space: SymbolId)->bool
{
    let module = ref program.modules[from]
    if module.space == space
    {
        return true
    }

    for other in module.needs
    {
        if program.modules[other].space == space
        {
            return true
        }
    }

    // What is not a module belongs to the compiler.
    for ref other in program.modules
    {
        if other.space == space
        {
            return false
        }
    }

    return true
}

// Returns the error for a member that a type does not show: the module of the type can have one that is not public.
func unknownMemberOf(body: *const Body, type: TypeId)->DiagnosticId
{
    let program = body.program
    if program.types.kindOf(type) != .Struct
    {
        return .SemaErrUnknownSymbol
    }

    return isOfOther(body, program.types.structOf(type).symbol) ? .SemaErrUnknownPublicMember : .SemaErrUnknownSymbol
}

// Returns whether the code can only use a field through the functions of the module that declares its type.
func isForeign(body: *const Body, layout: *const StructLayout, field: *const Field)->bool
{
    if field.isPublic or not isOfOther(body, layout.symbol)
    {
        return false
    }

    // The access to a union without a name is the one of the field that has it as its type.
    let program = body.program
    return not Utf8.startsWith(cast([..] const u8, program.simpleName(layout.symbol)), "anonymous_union_")
}

// Returns whether a declaration belongs to another module.
func isOfOther(body: *const Body, id: SymbolId)->bool
{
    if id == 0
    {
        return false
    }

    let units = ref body.program.units
    let owner = units[body.program.symbols[id].unit].module
    return owner != NoModule and owner != units[body.unit].module
}
