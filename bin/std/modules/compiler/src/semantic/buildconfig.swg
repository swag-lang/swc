#global internal
#global namespace Semantic

using Core

private const BuildSource: [..] const u8 = #include("../../../../../runtime/build.swg")

// What stands behind `Swag.compiler`: the configuration that a module has before its own setup changes it.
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
    func __compiler(guards: SafetyWhat)->ICompiler
    {
        __currentCompiler.config.safetyGuards = guards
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
    let guards = Operand.constant(runtimeType(program, "SafetyWhat"), cast(u64, cast(u16, program.checks)))
    return callLibrary(body, "__compiler", [guards], node)
}
