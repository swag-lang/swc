#global namespace Swag

// Native #test bookkeeping. The host supplies only context recovery and hardware-fault hooks;
// selection, reporting, and the decision to continue with the next test stay platform-neutral.
var g_TestFailed:     bool
var g_TestAbandoned:  bool
var g_TestRunning:    bool
var g_TestThreadId:   u64
var g_TestsExecuted:  u32
var g_TestsFailedCnt: u32
var g_TestContext:    maybe *Context

#[Swag.NoReturn]
private func resumeFailedTest()
{
    // Context recovery skips task destructors and deferred gate releases. Any unfinished node
    // may still borrow the failed frame, so neither another test nor a drain may run afterward.
    if schedulerInstance().accepted.load() != 0
    {
        Swag.print("#test cannot resume while submitted work is unfinished; stopping this test process\n")
        __hostTestAbort()
    }

    // The host restores the stack without language cleanup. Release capture owners before
    // their stack slots disappear, and restore the runner's context if the test installed a
    // temporary one. A destructor panic during recovery takes the ordinary fatal path.
    let current = Swag.getContext()
    current.panic = null
    __abandonErrCaptures(current)
    let original = g_TestContext
    if original and original != current
    {
        Swag.setContext(original)
        original.panic = null
        __abandonErrCaptures(original)
    }

    g_TestAbandoned = true
    __hostTestResume()
}

#[Swag.NoReturn]
func __testPanicHandler(message: maybe string, loc: Swag.SourceCodeLocation)
{
    // Drop the hook first so a panic raised while printing takes the default path.
    Swag.getContext().panic = null
    __printPanicReport(message, loc)
    g_TestFailed = true
    resumeFailedTest()
}

// Records a hardware exception delivered by the host for the active test thread.
//
// A test that expects the fault runs the faulting call under 'catchPanic': the fault then reaches
// that catch as a panic and the test goes on.
func __testHardwareException(code: u32, instructionAddress: u64, accessKind: u64, accessAddress: u64)
{
    let cxt  = Swag.getContext()
    let hook = cxt.panic
    if cxt.panicCatch and hook
    {
        var loc: SourceCodeLocation
        hook(code == 0xC0000005 ? "memory access violation" : "hardware exception", loc)
    }

    Swag.print("\n#test stops on hardware exception ", cast(s64, code), "\n")
    Swag.print("#test faulting instruction address ", instructionAddress, "\n")
    let symbol = symbolizeStackAddress(cast(*void, instructionAddress))
    if symbol.hasLine
    {
        Swag.print("#test faulting symbol ", symbol.name, " (", symbol.file, ":", symbol.line, ")\n")
    }
    else if symbol.found
    {
        Swag.print("#test faulting symbol ", symbol.name, "\n")
    }

    if code == 0xC0000005 and (accessKind == 0 or accessKind == 1 or accessKind == 8)
    {
        let operation = accessKind == 0 ? "read" : accessKind == 1 ? "write" : "execute"
        Swag.print("#test attempted to ", operation, " address ", accessAddress, "\n")
    }

    g_TestFailed = true
    resumeFailedTest()
}

// Records a failed 'Swag.check' in the running test, which goes on to its end and is then counted
// as failed. Returns false when no test is running: nothing would ever count the failure, so the
// caller stops the program instead.
func __testCheckFailed(message: maybe string, loc: Swag.SourceCodeLocation)->bool
{
    // The callback belongs to the executable running the test. An independently loaded runtime
    // copy has its own globals, so it must not decide test ownership from those local copies.
    let handler = Swag.getContext().testCheck
    return handler != null and handler(message, loc)
}

private func recordTestCheckFailure(message: maybe string, loc: Swag.SourceCodeLocation)->bool
{
    if not g_TestRunning
    {
        return false
    }

    Swag.print("\ncheck does not hold\n")
    Swag.print("-------------------\n")
    if message
    {
        Swag.print("message: ", message, "\n")
    }

    Swag.print("source:  ", loc.fileName, ":", loc.lineStart, ":", loc.colStart, "\n\n")
    g_TestFailed = true
    return true
}

// A test executable launched without the `swag.test` run argument behaves like an application:
// every #test is skipped and #main runs on a state no test has touched.
func __isTestRun()->bool
{
    for arg in Swag.args() where Swag.stringCmp(arg, "swag.test")
    {
        return true
    }

    return false
}

// The compiler normalizes both sides before launching the artifact. Matching here keeps the
// executable independent of a particular invocation's file filters.
func __isTestFileSelected(path: string)->bool
{
    let prefix    = "swag.test-file="
    var hasFilter = false

    for arg in Swag.args()
    {
        if arg.count < prefix.count or Swag.memcmp(arg.buffer, prefix.buffer, prefix.count)
        {
            continue
        }

        hasFilter = true
        let filterCount = cast(u64, arg.count - prefix.count)
        if filterCount > path.count
        {
            continue
        }

        if not filterCount
        {
            return true
        }

        for offset in path.count - filterCount + 1
        {
            if not Swag.memcmp(path.buffer + offset, arg.buffer + prefix.count, filterCount)
            {
                return true
            }
        }
    }

    return not hasFilter
}

// Positive tag filters form a union, and !tag exclusions take precedence. An explicit positive
// filter is required for integration tags so ordinary test runs never create native windows or
// depend on hardware or an interactive desktop.
func __isTestTagSelected(tag: string)->bool
{
    let prefix = "swag.test-tag="
    var hasInclude, included: bool

    for arg in Swag.args()
    {
        if arg.count < prefix.count or Swag.memcmp(arg.buffer, prefix.buffer, prefix.count)
        {
            continue
        }

        let filter = Swag.makeString(arg.buffer + prefix.count, arg.count - prefix.count)
        if filter.count and filter.buffer[0] == '!'
        {
            let excluded = Swag.makeString(filter.buffer + 1, filter.count - 1)
            if Swag.stringCmp(tag, excluded)
            {
                return false
            }
        }
        else
        {
            hasInclude = true
            included   = included or Swag.stringCmp(tag, filter)
        }
    }

    if hasInclude
    {
        return included
    }

    let integration = "integration."
    return tag.count < integration.count or Swag.memcmp(tag.buffer, integration.buffer, integration.count) != 0
}

// Optimizations stay off: recovery re-enters this function with the registers captured before the
// test ran, so every local must live on the stack rather than in a register the call could reuse.
#[Swag.Optimize(false)]
func __runTest(fn: *void, name: [*] const u8, path: [*] const u8, tag: [*] const u8)
{
    if not __isTestRun()
    {
        return
    }

    let testName = Swag.makeString(name, cast(const cstring, name).count)
    let testPath = Swag.makeString(path, cast(const cstring, path).count)
    let testTag  = Swag.makeString(tag, cast(const cstring, tag).count)
    if not __isTestFileSelected(testPath) or not __isTestTagSelected(testTag)
    {
        return
    }

    Swag.print("[swag.test] event=start executed=",
               cast(s64, g_TestsExecuted),
               " failed=",
               cast(s64, g_TestsFailedCnt),
               " name=",
               testName,
               "\n")

    g_TestsExecuted += 1
    g_TestFailed    = false
    g_TestAbandoned = false
    g_TestThreadId  = __hostCurrentThreadId()

    let cxt = Swag.getContext()
    g_TestContext = cxt

    // Resolve the process-wide pool before a failure can enter recovery. This starts no workers,
    // covers work submitted from imported modules, and keeps allocation/locking out of recovery.
    discard schedulerInstance()
    let previousPanic  = cxt.panic
    let previousCheck  = cxt.testCheck
    let previousFilter = __hostTestInstallHardwareFilter()
    cxt.panic = cast(maybe func(maybe string, SourceCodeLocation), ref __testPanicHandler)

    cxt.testCheck = ref recordTestCheckFailure
    g_TestRunning = true
    __hostTestCall(fn)
    g_TestRunning = false
    cxt.testCheck = previousCheck

    cxt.panic     = previousPanic
    g_TestContext = null
    __hostTestRestoreHardwareFilter(previousFilter)

    if g_TestFailed
    {
        g_TestsFailedCnt += 1
    }

    Swag.print("[swag.test] event=",
               g_TestFailed ? "fail" : "pass",
               " executed=",
               cast(s64, g_TestsExecuted),
               " failed=",
               cast(s64, g_TestsFailedCnt),
               " name=",
               testName,
               "\n")

    // A panic skipped the test's defers and destructors. A later test could wait forever on
    // abandoned state, so publish the tally and stop this process before running another one.
    if g_TestAbandoned
    {
        __testsDone()
    }
}

func __testsDone()
{
    if not __isTestRun()
    {
        return
    }

    // Marker parsed by the compiler's test command to report the native tally.
    Swag.print("[swag.test] executed=", cast(s64, g_TestsExecuted), " failed=", cast(s64, g_TestsFailedCnt), "\n")
    if g_TestsFailedCnt
    {
        __exitError()
    }
}
