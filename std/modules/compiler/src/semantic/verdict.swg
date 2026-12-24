#global internal
#global namespace Semantic

using Core

// `Swag.check`, whose failure lets the test go on. The test fails when it ends.

// What a failed check does, and what comes before and after each test.
//
// `g_TestFailed` is the one of the runtime, which this text replaces: a test can read it, and clear it.
private const VerdictText = """
namespace Swag
{
    var g_TestFailed: bool

    func __failCheck(host: u64, message: maybe string, loc: SourceCodeLocation)
    {
        let text = message orelse ""
        let file = loc.fileName orelse ""
        if __ReportCheck(host, cast(u64, text.buffer), text.count, cast(u64, file.buffer), file.count, loc.lineStart, loc.colStart) == 0
        {
            __failWith(host, 4, message, loc)
        }

        g_TestFailed = true
    }

    func __beginTest() { g_TestFailed = false; }
    func __endTest(host: u64) { __EndChecks(host, g_TestFailed ? 1 : 0); }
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
func lowerCheck(body: *Body, node: NodeId, given: *const GivenAssertion)->Operand
{
    let builder = ref body.builder
    let facts   = saveFacts(body)
    let passed  = builder.addBlock()
    let failed  = builder.addBlock()
    discard lowerCondition(body, given.value, passed, failed)
    beginAfter(builder, failed)
    lowerMessage(body, node, given, .Check)
    body.locate(node)
    if not builder.isDead
    {
        if stopsAlone(body)
        {
            // What runs these tests stops them at the first failure.
            builder.trap(.Assert)
        }
        else
        {
            builder.jump(passed)
        }
    }

    beginAfter(builder, passed)
    restoreFacts(body, ref facts)
    return Operand.nothing()
}

// Gives each test a function that tells the host whether one of its checks failed. Returns whether it added some.
//
// The imported modules can ask for the checks before the tests of the program are met, so each
// call takes those that the previous ones did not see.
func judgeTests(program: *Program)->bool
{
    if not program.library.hasVerdict
    {
        return false
    }

    let first = program.judgedFrom
    let count = cast(u32, program.functions.count)
    let had   = program.judged.count
    program.judgedFrom = count
    for i in first until count where program.functions[i].kind == .Test
    {
        let test    = program.function(i).target
        let unit    = program.function(i).unit
        let index   = addFunction(program, {kind: .Judged, signatureState: .Done, bodyState: .Done, container: RootSymbol, returnType: Native.Void})
        let target  = targetOf(program, index)
        var body    = Body.forConstants(program, unit, RootSymbol)
        let builder = ref body.builder
        builder.start("#test.judged", .Void)
        discard callLibrary(ref body, "__beginTest", [], 0)
        discard builder.call(.Call, .Void, test, [])
        discard callLibrary(ref body, "__endTest", [Operand.value(Native.U64, hostContext(ref body))], 0)
        builder.leave()
        builder.finish()
        deref ref program.module.functions[target] = #move builder.target
        program.judged.add({i, target})
    }

    return program.judged.count != had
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
