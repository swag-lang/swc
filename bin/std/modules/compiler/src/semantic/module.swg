#global internal
#global namespace Semantic

using Core

// Holds one module of a program made of several.
//
// The declarations of each module are in a namespace of their own, which stands beside those of the others. A script
// has none: its own stand beside these namespaces.
struct ModuleInfo
{
    space: SymbolId     // Namespace that holds its declarations
    needs: [..] const u32 = []     // Modules whose names it can use, its own aside
}

// Adds the modules of the program, and gives its sources their place.
//
// Their namespaces come before every declaration, so that nothing else takes their names.
func addModules(program: *Program, modules: [..] const LoweringModule)
{
    for ref module in modules
    {
        var info = ModuleInfo{space: RootSymbol, needs: module.needs}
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

// Returns whether the code of a source can name a declaration.
//
// A module shows its public declarations to those that need it. The compiler sees everything, and shows everything.
func isReachable(program: *const Program, unit: u32, id: SymbolId)->bool
{
    let symbol = ref program.symbols[id]
    if symbol.unit == unit and symbol.token != NoToken
    {
        return true
    }

    let from = program.units[unit].module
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
    return not Utf8.startsWith(cast([..] const u8, program.names.get(program.symbols[layout.symbol].name)), "anonymous_union_")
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
