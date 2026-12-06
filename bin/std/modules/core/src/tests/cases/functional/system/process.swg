#global if #command == Swag.CompilerCommand.Test
#global if WINDOWS
#global private

using Swag

#test
{
    let executable = expect Env.Process.currentExecutablePath()
    Swag.require(Path.isRooted(executable))
    Swag.require(File.exists(executable))
}

// Returns the path of a system executable this test drives.
//
// These tests launch real system programs, so they have to look outside any sandbox to find
// them. Data an application owns must never be reached this way.
func systemExecutablePath(name: string)->String
{
    let fontsDir = Env.realSpecialDirectory(Env.SpecialDirectory.Font)
    Swag.require(not fontsDir.isEmpty())

    let windowsDir = Path.directoryName(fontsDir.toString())
    Swag.require(windowsDir != null)

    let systemDir = Path.combine(windowsDir, "System32")
    return Path.combine(systemDir.toString(), name)
}

#test
{
    // A path containing a space has to survive the command line, so the shell is started from
    // a copy of itself placed under one.
    let sourceExe = systemExecutablePath("cmd.exe")
    Swag.require(File.exists(sourceExe.toString()))

    var targetExe = CoreTests.makeFilesystemTestPath("process_copy")
    targetExe += " with spaces.exe"

    defer
    {
        if File.exists(targetExe.toString())
        {
            discard catch File.delete(targetExe.toString())
        }
    }

    discard expect File.duplicate(targetExe.toString(), sourceExe.toString())
    Swag.require(File.exists(targetExe.toString()))

    let process = expect Env.runProcess(Env.StartInfo{fileName: targetExe.toString(), nativeArguments: "/c exit 7", standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(process.exitCode() == 7)
    Swag.require(not process.isRunning())
}

#test
{
    let shell = systemExecutablePath("cmd.exe")

    let process = expect Env.runProcess(Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c echo to-standard-output& echo to-standard-error 1>&2", standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(process.exitCode() == 0)

    let output = String.from(process.standardOutput())
    let errors = String.from(process.standardError())
    Swag.require(output.contains("to-standard-output"))
    Swag.require(errors.contains("to-standard-error"))
    Swag.require(not output.contains("to-standard-error"))
}

#test
{
    let shell     = systemExecutablePath("cmd.exe")
    let directory = Env.getSpecialDirectory(.Temp)

    var info    = Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c cd", workingDirectory: directory.toString(), standardOutput: .Pipe}
    let process = expect Env.runProcess(info)
    Swag.require(process.exitCode() == 0)

    // The shell reports the directory it actually started in, spelled the native way and
    // without the separator a well-known directory can end on.
    var reported = String.from(process.standardOutput())
    reported.trim()
    reported.replace("\\", "/")

    var expected = String.from(directory.toString())
    if expected.endsWith("/")
    {
        expected.removeBack()
    }

    Swag.require(Utf8.compare(reported.toSlice(), expected.toSlice(), .Latin1NoCase) == 0)
}

#test
{
    let shell = systemExecutablePath("cmd.exe")

    var environment = Env.currentEnvironment()
    Swag.require(environment.count() != 0)

    environment.set("SWAG_PROCESS_TEST", "captured-value")
    Swag.require(environment.value("SWAG_PROCESS_TEST") == "captured-value")

    // Windows matches variable names without regard to case, so a lookup finds it either way.
    Swag.require(environment.value("swag_process_test") == "captured-value")

    var info          = Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c echo %SWAG_PROCESS_TEST%", environment: ref environment, standardOutput: .Pipe}
    let granted       = expect Env.runProcess(info)
    let grantedOutput = String.from(granted.standardOutput())
    Swag.require(grantedOutput.contains("captured-value"))

    // An unset variable is left as written by the shell, which is how the child reports that
    // the override really disappeared instead of merely turning empty.
    environment.remove("SWAG_PROCESS_TEST")
    Swag.require(environment.value("SWAG_PROCESS_TEST") == null)

    let revoked       = expect Env.runProcess(info)
    let revokedOutput = String.from(revoked.standardOutput())
    Swag.require(revokedOutput.contains("%SWAG_PROCESS_TEST%"))
}

#test
{
    let sorter = systemExecutablePath("sort.exe")

    var info    = Env.StartInfo{fileName: sorter.toString(), standardInput: .Pipe, standardOutput: .Pipe}
    var process = expect Env.startProcess(info)

    expect process.writeStandardInput("second\r\nfirst\r\n")
    process.closeStandardInput()

    let exitCode = expect process.waitForExit()
    Swag.require(exitCode == 0)

    var sorted = String.from(process.standardOutput())
    sorted.trim()
    Swag.require(sorted.startsWith("first"))
}

#test
{
    // A program that keeps running until it is stopped, so the kill has something to reach.
    let waiter = systemExecutablePath("ping.exe")

    var info    = Env.StartInfo{fileName: waiter.toString(), arguments: ["-n", "20", "127.0.0.1"], standardOutput: .Discard}
    var process = expect Env.startProcess(info)
    Swag.require(process.isRunning())
    Swag.require(process.processId != 0)

    let exitedEarly = expect process.tryWaitForExit(50_ms)
    Swag.require(not exitedEarly)

    expect process.kill(9)
    let exitCode = expect process.waitForExit()
    Swag.require(exitCode == 9)
    Swag.require(not process.isRunning())

    // A discarded stream is not captured, so nothing reaches this side.
    Swag.require((process.standardOutput()).count == 0)
}

#test
{
    // A value the grammar can pass through untouched keeps its exact spelling.
    Swag.require(Env.quoteArgument("plain").toString() == "plain")
    Swag.require(Env.quoteArgument("").toString() == "\"\"")
    Swag.require(Env.quoteArgument("with space").toString() == "\"with space\"")
    Swag.require(Env.quoteArgument("say \"hi\"").toString() == "\"say \\\"hi\\\"\"")
    Swag.require(Env.quoteArgument("c:\\dir\\").toString() == "c:\\dir\\")

    // A trailing backslash inside a wrapped value has to be doubled, or it would escape the
    // closing quote and swallow the argument that follows.
    Swag.require(Env.quoteArgument("c:\\my dir\\").toString() == "\"c:\\my dir\\\\\"")
    Swag.require(Env.joinArguments(["a", "b c", ""]).toString() == "a \"b c\" \"\"")
}

#test
{
    // A variable the process really has, read one at a time.
    let path = Env.variable("Path")
    Swag.require(not path.isEmpty())
    Swag.require(Env.variable("SWAG_NO_SUCH_VARIABLE_HERE").isEmpty())
}

#test
{
    // A measured run accounts the process and everything it starts. The shell is given work that
    // takes a little time and a little memory, so none of the figures can be legitimately zero.
    let shell = systemExecutablePath("cmd.exe")

    var info = Env.StartInfo{
        fileName: shell.toString(),
        nativeArguments: "/c for /L %i in (1,1,200000) do @set _x=%i",
        standardOutput: .Discard,
        standardError: .Discard,
        measureResources: true}

    let process = expect Env.runProcess(info)
    Swag.require(process.exitCode() == 0)

    let used = process.resources()
    Swag.require(used.processCount >= 1)
    Swag.require(used.peakMemory != 0)
    Swag.require(used.peakProcessMemory != 0)
    Swag.require(used.peakMemory >= used.peakProcessMemory)
    Swag.require(used.userTime.seconds + used.kernelTime.seconds > 0)
}

#test
{
    // A run that was not measured answers zero rather than an accidental figure.
    let shell = systemExecutablePath("cmd.exe")

    let process = expect Env.runProcess(Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c exit 0", standardOutput: .Pipe, standardError: .Pipe})
    let used    = process.resources()
    Swag.require(used.peakMemory == 0)
    Swag.require(used.processCount == 0)
}

#test
{
    // Pinning a child to one processor must not change what it produces.
    let shell = systemExecutablePath("cmd.exe")

    var info    = Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c exit 3", affinityMask: 1}
    let process = expect Env.runProcess(info)
    Swag.require(process.exitCode() == 3)
}

#test
{
    // A placement failure must kill the suspended child before it can perform its first action.
    let shell         = systemExecutablePath("cmd.exe")
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let marker        = Path.combine(tempDirectory.toString(), Format.toString("core_process_%.tmp", Guid64.random()).toString())
    defer discard catch File.delete(marker)

    let arguments = Format.toString("/c echo started > \"%\"", marker.toString())
    let info      = Env.StartInfo{fileName: shell.toString(), nativeArguments: arguments.toString(), affinityMask: 0x8000000000000000}
    var outcome: Swag.Error
    discard catch Env.runProcess(info) into outcome
    Swag.require(outcome.value() != null)

    Threading.Thread.sleep(Time.Duration.fromMilliseconds(200))
    Swag.require(not File.exists(marker.toString()))
}

// A child refused a console of its own still runs, and both of its streams still arrive.
//
// Nothing here can observe the console that was not built: what the flag is for is the cost of
// building one, which only a windowed parent ever pays. What a test can hold is that refusing it
// changes nothing else about the run.
#test
{
    let shell = systemExecutablePath("cmd.exe")

    let info    = Env.StartInfo{fileName: shell.toString(), nativeArguments: "/c echo quiet-output& echo quiet-error 1>&2", standardOutput: .Pipe, standardError: .Pipe, consoleWindow: false}
    let process = expect Env.runProcess(info)
    Swag.require(process.exitCode() == 0)

    let output = String.from(process.standardOutput())
    let errors = String.from(process.standardError())
    Swag.require(output.contains("quiet-output"))
    Swag.require(errors.contains("quiet-error"))
}
