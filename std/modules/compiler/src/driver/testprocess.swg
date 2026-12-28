#global internal
#global namespace Driver

using Core

// Runs the tests that follow one that was stopped, in other processes.
//
// A test that stops does not give back what it holds: its locks stay taken, its threads go on, and the global
// variables are as it left them. The first program is then abandoned. Its code goes to a file, which this
// compiler loads in a new process, and each test that stops there ends its process.
//
// The new process only runs. It writes what its tests print, a mark after each of them, and a file for those that
// did not go well. This one writes every record, and compares the stops with what the sources expect.

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func chmod(path: [*] const u8, mode: u32)->s32
        private func prctl(option: s32, value: u64)->s32
    }
}

// First argument of a compiler that only runs tests, before the file of the program and the first test to run.
public const TestProcessArgument = "swag.test-process"

// Starts and ends a mark in the output of the process.
private const MarkByte = 0_u8
private const MarkName = "swag.test-process "

// Tells what ended in the process.
enum TestMark: u8
{
    Ready        // The program started, and its first test comes
    Test         // A test ended
    Finished     // The program ended after its last test
    Refused      // The program did not start
}

// Holds a program of tests, ready to run in another process.
struct TestImage
{
    code:      ScriptImage     // Its entries are the tests
    starts:    Array!{u32}     // Functions to run before the tests
    runs:      Array!{u32}     // Those of `starts` that are a `#run`, whose stop leaves the tests
    readies:   Array!{u32}     // Functions to run before each test
    ends:      Array!{u32}     // Functions to run after the last test
    arguments: String          // Those of the program, each one followed by a zero
    sandbox:   String          // Directory that the program must make, or nothing
}

// Tells how a test ended in another process.
struct TestResult
{
    stop:   ProgramStop
    checks: Array!{ProgramStop}     // Checks that did not hold
}

impl CacheWriter
{
    private mtd stop(item: *const ProgramStop)
    {
        .text(item.message)
        .value(item.id)
        .value(item.position)
        .text(item.file)
        .value(item.line)
        .value(item.column)
        .value(item.isLimit)
    }

    private mtd result(item: *const TestResult)
    {
        .stop(ref item.stop)
        .value(item.checks.count)
        for ref check in item.checks
        {
            .stop(check)
        }
    }

    private mtd tests(image: *const TestImage)
    {
        .writeImage(ref image.code)
        .items(ref image.starts)
        .items(ref image.runs)
        .items(ref image.readies)
        .items(ref image.ends)
        .text(image.arguments)
        .text(image.sandbox)
    }
}

impl CacheReader
{
    private mtd stop(item: *ProgramStop)
    {
        item.message  = .text()
        item.id       = .value!{DiagnosticId}()
        item.position = .value!{u32}()
        item.file     = .text()
        item.line     = .value!{u32}()
        item.column   = .value!{u32}()
        item.isLimit  = .value!{bool}()
    }

    private mtd result(item: *TestResult)
    {
        .stop(ref item.stop)
        for _ in .count()
        {
            var check: ProgramStop
            .stop(ref check)
            item.checks.add(check)
        }
    }

    private mtd tests(image: *TestImage)
    {
        .readImage(ref image.code)
        .items(ref image.starts)
        .items(ref image.runs)
        .items(ref image.readies)
        .items(ref image.ends)
        image.arguments = .text()
        image.sandbox   = .text()
    }
}

// Returns the file that tells how a test ended, when it did not go well.
private func resultPath(path: string, test: u64)->String => Format.toString("%.%", path, test)

// What the parent process sees

// Tells what comes next from the process.
struct TestEvent
{
    mark:   TestMark
    test:   u64
    result: TestResult
}

// Follows a process that runs tests.
#[Swag.NoCopy]
struct TestProcess
{
    private
    {
        path:    string     // File of the program
        process: Env.Process
        read:    u64      // Bytes of its output already seen
        isEnded: bool     // It ended, and all of its output is there
    }
}

impl TestProcess
{
    // Starts the tests of a file from `first`.
    func start(compiler, path: string, first: u64)->TestProcess fail
        where result from path
    {
        let number = Format.toString("%", first)
        let info   = Env.StartInfo{fileName: compiler, arguments: [TestProcessArgument, path, number.toString()], standardOutput: .Pipe, consoleWindow: false}
        return {path, try Env.startProcess(info)}
    }

    // Waits for the next mark, and gives `write` what the program prints meanwhile. Returns false when the process
    // ended without one.
    mtd next(event: *TestEvent, write: Output)->bool
    {
        for
        {
            let text  = .process.standardOutput()
            let bytes = cast([..] const u8, text)
            let mark  = findMark(text, .read)
            if mark < text.count
            {
                let last = Utf8.indexOf(bytes, MarkByte, mark + 1)
                if last < text.count
                {
                    .print(text[.read until mark], write)
                    .read = last + 1
                    .readMark(text[mark + 1 + MarkName.count until last], event)
                    return true
                }
            }

            // What starts as a mark can be cut.
            let shown = .isEnded ? text.count : Math.min(Utf8.indexOf(bytes, MarkByte, .read), text.count)
            .print(text[.read until shown], write)
            .read = shown
            if .isEnded
            {
                return false
            }

            .isEnded = catch .process.tryWaitForExit(5_ms) orelse true
        }
    }

    // Ends the process of a test that was stopped, whatever its threads do.
    mtd stop()
    {
        discard catch .process.kill()
        discard catch .process.waitForExit()
    }

    // Returns the code that the process gave when it ended.
    mtd exitCode()->s32
    {
        discard catch .process.waitForExit()
        return .process.isRunning() ? -1 : .process.exitCode()
    }

    private mtd const print(text: string, write: Output)
    {
        if text.count
        {
            write(text)
        }
    }

    private mtd const readMark(text: string, event: *TestEvent)
    {
        let parts = Tokenize.split(text, ' '_u8)
        deref event = {}
        event.mark  = cast #bit (TestMark, cast(u8, catch StrConv.toU32(parts[0]) orelse 0))
        event.test  = catch StrConv.toU64(parts[1]) orelse 0
        if event.mark == .Ready
        {
            return
        }

        let name = resultPath(.path, event.test)
        let held = catch File.readAllBytes(name)
        {
            return
        }

        var reader = CacheReader{bytes: held.toSlice()}
        reader.result(ref event.result)
        discard catch File.delete(name)
    }
}

// Returns the place of the next mark, whole or not, or the size of the text. A zero that the program prints is none.
private func findMark(text: string, from: u64)->u64
{
    var at = from
    while at < text.count
    {
        at = Math.min(Utf8.indexOf(cast([..] const u8, text), MarkByte, at), text.count)
        if at < text.count and Utf8.startsWith(text[at + 1 to], MarkName)
        {
            return at
        }

        at += 1
    }

    return text.count
}

// Writes the program for the other processes, in a directory that only the user can open.
func saveTests(path: string, image: *const TestImage)->bool
{
    let directory = Path.directoryName(path) orelse "."
    if not Directory.exists(directory)
    {
        catch Directory.create(directory, recurse: true)
        {
            return false
        }
    }

    #static if #os == Swag.TargetOs.Linux
    {
        const OnlyOwner = 0x1C0_u32
        var name = String.from(directory)
        name.append(0_u8)
        if chmod(name.storage(), OnlyOwner) != 0
        {
            return false
        }
    }

    var writer: CacheWriter
    writer.tests(image)
    return writeProgram(path, writer.bytes.toSlice(), false)
}

// What the new process does

// Runs the tests of a file that another compiler wrote, from a given one until one stops, and returns the code of the
// process. `arguments` are those of the command line, whose first one is [[TestProcessArgument]].
//
// `write` receives what the program prints, and must not keep it.
public func runTestProcess(arguments: [..] const string, write: Output)->s32
{
    if arguments.count != 3
    {
        return ExitCode.CommandLine
    }

    // A test that does not end must not outlive the command.
    #static if #os == Swag.TargetOs.Linux
    {
        const EndsWithParent = 1_s32
        const KillSignal     = 9_u64
        discard prctl(EndsWithParent, KillSignal)
    }

    let path  = arguments[1]
    let first = catch StrConv.toU64(arguments[2]) orelse 0
    #static if #os == Swag.TargetOs.Linux
    {
        // The file is code, and another user could have written it.
        if not isOwned(Path.directoryName(path) orelse ".")
        {
            return ExitCode.CommandLine
        }
    }

    let held = catch File.readAllBytes(path)
    {
        return ExitCode.CommandLine
    }

    var image: TestImage
    var reader = CacheReader{bytes: held.toSlice()}
    reader.tests(ref image)
    if reader.isWrong
    {
        return ExitCode.CommandLine
    }

    // The program can still run when this function returns.
    let serving = Memory.new!{TestServer}()
    serving.path  = path
    serving.write = write
    return serving.run(ref image, first) ? ExitCode.Success : ExitCode.CompileError
}

#[Swag.NoCopy]
private struct TestServer
{
    path:    String
    write:   maybe Output = null
    printed: Printed
    runner:  ProgramRunner
}

private impl TestServer
{
    // Returns false when something stopped the program.
    mtd run(image: *const TestImage, first: u64)->bool
    {
        .printed.write     = .write
        .printed.arguments = image.arguments
        let reason = .runner.loadImage(ref image.code, ref .printed)
        if reason.length
        {
            return .refuse({message: reason})
        }

        for function in image.starts
        {
            let stop = .runner.call(function)
            if stop.message.length and not image.runs.contains(function)
            {
                return .refuse(stop)
            }
        }

        if image.sandbox.length and not Directory.exists(image.sandbox)
        {
            return .refuse({message: "the program is not isolated from the machine"})
        }

        .tell(.Ready, first)
        for test in first until image.code.entries.count
        {
            for function in image.readies
            {
                discard .runner.call(function)
            }

            var result = TestResult{stop: .runner.callTest(image.code.entries[test])}
            result.checks = #move .printed.checks
            .tell(.Test, test, ref result)
            if result.stop.message.length
            {
                return false
            }
        }

        for function in image.ends
        {
            let result = TestResult{stop: .runner.call(function)}
            if result.stop.message.length
            {
                .tell(.Finished, image.code.entries.count, ref result)
                return false
            }
        }

        .tell(.Finished, image.code.entries.count)
        return true
    }

    mtd refuse(stop: ProgramStop)->bool
    {
        let result = TestResult{stop: stop}
        .tell(.Refused, 0, ref result)
        return false
    }

    // Writes a mark after what the program printed.
    mtd tell(mark: TestMark, test: u64, result: maybe *const TestResult = null)
    {
        .printed.flush()
        if result and (result.stop.message.length or not result.checks.isEmpty())
        {
            var writer: CacheWriter
            writer.result(result)
            discard writeProgram(resultPath(.path, test), writer.bytes.toSlice(), false)
        }

        var text: String
        text.append(MarkByte)
        text.append(MarkName)
        text.appendFormat("% %", cast(u8, mark), test)
        text.append(MarkByte)
        if let write = .write
        {
            write(text)
        }
    }
}
