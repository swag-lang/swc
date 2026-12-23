#global internal
#global namespace Semantic

using Core

// `Swag.check`, whose failure is reported at once while the test goes on. The test fails when it ends.

// What a failed check does, and what comes before and after each test.
//
// `g_TestFailed` is the one of the runtime, which this text replaces: a test can read it, and clear it.
private const VerdictText = """
namespace Swag
{
    var g_TestFailed: bool
    var __isTesting:  bool
    var __checkPlace: SourceCodeLocation

    func __checkFailed(host: u64, message: maybe string, loc: SourceCodeLocation)
    {
        if __jit()
        {
            __compilerMessage(host, 3, message orelse "", loc)
            return
        }

        if not __isTesting { __panic(host, message orelse "check does not hold", loc); }
        Swag.print(loc.fileName orelse "", ":", loc.lineStart, ":", loc.colStart, ": check does not hold")
        if message != null { Swag.print(": ", message); }
        Swag.print("\\n")
        if not g_TestFailed { __checkPlace = loc; }
        g_TestFailed = true
    }

    func __beginTest()
    {
        __isTesting  = true
        g_TestFailed = false
    }

    func __endTest(host: u64)
    {
        __isTesting = false
        if not g_TestFailed { return; }
        g_TestFailed = false
        __panic(host, "a check of this test does not hold", __checkPlace)
    }
}
"""

// Holds a test and the function that runs it.
struct JudgedTest
{
    function: u32     // The test
    target:   u32     // What the driver calls
}

// Reads what the checks need, unless it is already known. Returns whether it did.
func loadVerdict(program: *Program)->bool
{
    if program.library.hasVerdict or program.hasRuntime
    {
        return false
    }

    discard loadProcess(program)
    if program.library.hasVerdict
    {
        return true
    }

    program.library.hasVerdict = true
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    discard addLibrary(program, "verdict", VerdictText, RootSymbol)
    flushPostponed(program)
    return true
}

// Lowers `Swag.check`, whose condition tells nothing about the code that follows.
func lowerCheck(body: *Body, node: NodeId, list: [..] const u32)->Operand
{
    let builder = ref body.builder
    let program = body.program
    let facts   = saveFacts(body)
    let passed  = builder.addBlock()
    let failed  = builder.addBlock()
    if list.count != 0
    {
        discard lowerCondition(body, list[0], passed, failed)
    }

    beginAfter(builder, failed)
    let mark    = body.defers.count
    let type    = program.types.withFlags(Native.String, .Maybe)
    let message = list.count > 1 ? evaluateValue(body, list[1], Native.String) : Operand.constant(Native.Null, 0)
    let text    = convert(body, message, type, list.count > 1 ? list[1] : node)
    var place   = Operand.nothing()
    for i in 2 until list.count
    {
        place = evaluateValue(body, list[i])
    }

    body.locate(node)
    if program.hasRuntime
    {
        // What runs these tests stops them at the first failure.
        discard setAside(body, mark)
        if not builder.isDead
        {
            builder.trap(.Assert)
        }
    }
    else if not text.isError() and not place.isError()
    {
        discard loadVerdict(program)
        place = list.count > 2 ? place : expressionLocation(body, node)
        discard callLibrary(body, "__checkFailed", [Operand.constant(Native.U64, program.context), text, place], node)
        finishTemporaries(body, mark)
        if not builder.isDead
        {
            builder.jump(passed)
        }
    }

    beginAfter(builder, passed)
    restoreFacts(body, ref facts)
    return Operand.nothing()
}

// Gives each test a function that fails after it when one of its checks did. Returns whether it added some.
func judgeTests(program: *Program)->bool
{
    if not program.library.hasVerdict or program.isJudged
    {
        return false
    }

    program.isJudged = true
    for i in program.functions.count where program.functions[i].kind == .Test
    {
        let test    = program.function(cast(u32, i)).target
        let unit    = program.function(cast(u32, i)).unit
        let index   = addFunction(program, {kind: .Judged, signatureState: .Done, bodyState: .Done, container: RootSymbol, returnType: Native.Void})
        let target  = targetOf(program, index)
        var body    = Body.forConstants(program, unit, RootSymbol)
        let builder = ref body.builder
        builder.start("#test.judged", .Void)
        discard callLibrary(ref body, "__beginTest", [], 0)
        discard builder.call(.Call, .Void, test, [])
        discard callLibrary(ref body, "__endTest", [Operand.constant(Native.U64, program.context)], 0)
        builder.leave()
        builder.finish()
        deref ref program.module.functions[target] = #move builder.target
        program.judged.add({cast(u32, i), target})
    }

    return true
}

// Returns what runs a test.
func entryOfTest(program: *const Program, function: u32)->u32
{
    for test in program.judged where test.function == function
    {
        return test.target
    }

    return program.functions[function].target
}
