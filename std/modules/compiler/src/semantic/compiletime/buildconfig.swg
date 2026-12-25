#global internal
#global namespace Semantic

using Core

const BuildSource: [..] const u8 = #include("../../../../../../runtime/build.swg")

// What stands behind `Swag.compiler`: the configuration of the module, which its setup changes.
private const BuildText = """
namespace Swag
{
    struct __Compiler
    {
        config: Build.Config
    }
    impl ICompiler for __Compiler
    {
        mtd impl getBuildCfg()->maybe *Build.Config => ref .config
    }
    var __currentCompiler: __Compiler
    var __hasCompiler: bool
    func __compiler(config: *const void)->ICompiler
    {
        if not __hasCompiler
        {
            __hasCompiler            = true
            __currentCompiler.config = deref cast(*const Build.Config, config)
        }
        return cast(ICompiler, ref __currentCompiler)
    }
}
"""

// Reads the declarations of the build configuration, unless they are already known. Returns whether it did.
func loadBuild(program: *Program)->bool
{
    let library = ref program.library
    if library.hasBuild or program.hasRuntime
    {
        return false
    }

    library.hasBuild = true
    discard loadReflection(program)
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    library.isMerging = true
    discard addLibrary(program, "build", cast(string, BuildSource), RootSymbol)
    library.isMerging = false
    discard addLibrary(program, "build.text", BuildText, RootSymbol)
    if program.isFlushing
    {
        // The statement that is being applied can need the methods of these types.
        collectBlocks(program, first)
    }

    flushPostponed(program)
    return true
}

// Evaluates `Swag.compiler()`.
func lowerCompiler(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    discard loadBuild(program)
    if program.configPlace == 0
    {
        writeConfig(program)
    }

    let config = Operand.data(program.types.pointerTo(Native.Void, .Const), program.configPlace)
    return callLibrary(body, "__compiler", [config], node)
}

// Writes the configuration that the program starts with in its data.
private func writeConfig(program: *Program)
{
    var config: Swag.Build.Config
    if program.config != 0
    {
        config = deref cast(*const Swag.Build.Config, program.config)
    }
    else
    {
        config.backend.optimLevel = program.configuration == "devmode" ? .O1 : .O2
    }

    if not program.isSetup
    {
        config.safetyGuards = cast(Swag.SafetyWhat, program.checks & .All)
    }

    let layout = #typeof(Swag.Build.Config)
    let place  = program.addData(layout.sizeof, 16)
    Memory.copy(ref program.module.data[place], ref config, layout.sizeof)
    for offset in textsOf(layout)
    {
        let text = deref cast(*const (maybe string), cast(u64, ref config) + offset) orelse ""
        program.writeData(place + offset, 8, 0)
        if text.count != 0
        {
            program.relocate(place + offset, program.addText(text))
        }
    }

    program.configPlace = place
}

// Returns where the texts of a value of a type are, those of its fields included.
func textsOf(type: *const Swag.TypeInfoStruct)->Array!{u64}
{
    var result: #returntype
    addTexts(type, 0, ref result)
    return result
}

private func addTexts(type: *const Swag.TypeInfoStruct, start: u64, result: *Array!{u64})
{
    for ref field in type.fields
    {
        let inner = unwrap field.pointedType()
        let place = start + field.offset
        if inner.kind == .Struct
        {
            addTexts(assume cast(*const Swag.TypeInfoStruct, inner), place, result)
        }
        else if inner == string
        {
            result.add(place)
        }
    }
}

// Returns where the configuration of a program that ran its setup is in its data, or `NoSetup` when it asks for none.
func setupPlace(program: *Program)->u64
    where ends program.names
{
    let space = program.library.hasBuild ? program.find(RootSymbol, program.names.intern("Swag")) : 0_u32
    let found = space != 0 ? program.find(space, program.names.intern("__currentCompiler")) : 0_u32
    return found != 0 and program.symbols[found].state == .Done ? program.symbols[found].value.bits : NoSetup
}

// Notes what the setup of a module imports.
func addImport(program: *Program, unit: u32, node: NodeId)
    where ends program.imports
{
    func textOf(program: *const Program, unit, token: u32)->string
    {
        let text = token != 0 ? program.tokenText(unit, token) : ""
        return text.count > 2 ? text[1 until text.count - 1] : ""
    }

    let tree   = program.treeOf(unit)
    let tokens = ref program.units[unit].syntax.tokens
    let first  = tree.node(node).token
    var last   = first
    while tokens.items[last].kind != .SymRightParen
    {
        last += 1
    }

    let start = tokens.items[first].start
    program.imports.add({
        name: textOf(program, unit, tree.slot(node, cast(u32, Slot.CompilerImport.Module))),
        location: textOf(program, unit, tree.slot(node, cast(u32, Slot.CompilerImport.Location))),
        start: start,
        length: tokens.items[last].start + tokens.lengthOf(last) - start})
}
