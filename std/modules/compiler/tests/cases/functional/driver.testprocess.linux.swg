#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Setup = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

// The tests of a file answer as the compiler does.
#init
{
    let arguments = Swag.args()
    if arguments.count > 1 and arguments[1] == Driver.TestProcessArgument
    {
        Env.exit(Driver.runTestProcess(arguments[1 until arguments.count], func(text) => Console.print(text)))
    }
}

private func runTests(work: *DriverWorkspace, command: string)->String
{
    work.options.testCompiler = expect Env.Process.currentExecutablePath()
    return work.run(command)
}

private func requireText(actual, part: string, loc = #callerlocation)
{
    Swag.require(Utf8.contains(cast([..] const u8, actual), part), Format.toString("'%' is not in: %", part, actual), loc)
}

// Returns the lines that a tool reads, each one after a line break.
private func eventsOf(text: string)->String
{
    var result: #returntype
    for line in Tokenize.split(text, '\n'_u8) where Utf8.startsWith(line, "[swag.test] ")
    {
        result.append("\n")
        result.append(line["[swag.test] ".count to])
    }

    return result
}

// What a stopped test holds does not disturb the next ones: its lock, its thread, its global variables, and the
// function that it gives to a signal.
#test
{
    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("w/modules/m/module.swg", Setup)
    work.add("w/modules/m/tests/t.swg", """

        #global private
        using Core
        var g_Lock:   Swag.Mutex
        var g_Beats:  Swag.AtomicValue!{u64}
        var g_Count:  u32
        var g_Thread: Threading.Thread

        #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
        func signal(number: s32, handler: *const void)->maybe *const void
        #[Swag.CallingConvention(.C)]
        func onSignal(number: s32) { discard number }

        #init { Console.print("init\\n") }
        #drop { Console.print("drop\\n") }
        #test { g_Count += 1 }
        #test
        {
        expect g_Thread.init(func(_) { for { discard g_Beats.add(1)
            Threading.Thread.sleep(1_ms) } })
        expect g_Thread.start()
        while g_Beats.load() < 3 { Threading.Thread.sleep(1_ms) }
        g_Lock.lock()
        defer g_Lock.unlock()
        g_Count += 1
        discard signal(11, cast(*const void, ref onSignal))
        Swag.require(g_Count == 9, "holds the lock")
        }
        #test
        {
        g_Lock.lock()
        defer g_Lock.unlock()
        g_Count += 1
        let first = g_Beats.load()
        Threading.Thread.sleep(20_ms)
        Console.print("third ", g_Count, " ", g_Beats.load() - first, " ", Env.isSandboxed(), "\\n")
        }
        #test { Swag.check(g_Count == 9, "first")
            Swag.check(g_Count == 8, "second")
            g_Count += 1 }
        #test { Console.print("fifth ", g_Count, "\\n")
            Swag.require(false, "stops") }
        #test { Console.print("sixth ", g_Count, "\\n") }

        """)
    for configuration in ["devmode", "release"]
    {
        let actual = runTests(ref work, Format.toString("test -w w -e jit -bc %", configuration))
        requireText(actual, "third 1 0 true\n")
        requireText(actual, "assertion does not hold: stops")
        requireText(actual, "check does not hold: first")
        requireText(actual, "check does not hold: second")
        requireText(actual, "fifth 2\n")
        requireText(actual, "sixth 0\n")
        requireText(actual, "drop\n")
        requireText(actual, "jit error: 3 passed, 3 did not pass\n")

        // The first program prints without the driver. What starts the program again is not shown.
        Swag.require(not Utf8.contains(cast([..] const u8, actual), "init\n"), actual)
        let events = eventsOf(actual)
        Swag.require(events == """

            event=start executed=0 failed=0 name=t.swg:16
            event=pass executed=1 failed=0 name=t.swg:16
            event=start executed=1 failed=0 name=t.swg:17
            event=fail executed=2 failed=1 name=t.swg:17
            event=start executed=2 failed=1 name=t.swg:29
            event=pass executed=3 failed=1 name=t.swg:29
            event=start executed=3 failed=1 name=t.swg:38
            event=fail executed=4 failed=2 name=t.swg:38
            event=start executed=4 failed=2 name=t.swg:41
            event=fail executed=5 failed=3 name=t.swg:41
            event=start executed=5 failed=3 name=t.swg:43
            event=pass executed=6 failed=3 name=t.swg:43
            """, events)
    }
}

// A native timeout retains tests that had already finished and counts the timeout as a failure.
#test
{
    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("w/modules/m/module.swg", Setup)
    work.add("w/modules/m/tests/t.swg", """

        using Core
        #test {}
        #test { Swag.check(false, "completed failure") }
        #test
        {
            for
            {
                Threading.Thread.sleep(50_ms)
            }
        }

        """)
    let actual = work.run("test -w w -e native -bc release --run-timeout 1")
    requireText(actual, "error[cmd_err_native_artifact_failed]")
    requireText(actual, "test error: 1 passed, 2 did not pass")
}

// Nothing starts a process before a test stops.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#test { Swag.check(false, \"no\") }\n#test {}\n")
    work.add("b.swg", "#test { Swag.require(false, \"no\") }\n#test {}\n")
    work.add("c.swg", "#test {}\n#test { Swag.require(false, \"no\") }\n")
    work.options.testCompiler = Path.combine(work.directory, "none")
    let first = work.run("test -f a.swg -e jit")
    requireText(first, "jit error: 1 passed, 1 did not pass")
    Swag.require(not Utf8.contains(cast([..] const u8, first), "cannot start"), first)
    let second = work.run("test -f b.swg -e jit")
    requireText(second, "error[cmd_err_program_not_loaded]: cannot start a process for the tests that follow the one that was stopped")
    let third = work.run("test -f c.swg -e jit")
    requireText(third, "jit error: 1 passed, 1 did not pass")
    Swag.require(not Utf8.contains(cast([..] const u8, third), "cannot start"), third)
}

// A test that ends its process does not pass, and the next ones run.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", """

        #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
        func _exit(status: s32)
        #test { Swag.require(false, "first") }
        #test { Swag.print("second\\n") }
        #test { Swag.print("third\\n")
            _exit(0) }
        #test { Swag.print("fourth\\n") }
        #test { Swag.print("fifth\\n")
            Swag.require(false, "last") }

        """)
    let actual = runTests(ref work, "test -f a.swg -e jit")
    requireText(actual, "second\n")
    requireText(actual, "the process of the test ended with code 0")
    requireText(actual, "fourth\n")
    requireText(actual, "assertion does not hold: last")
    requireText(actual, "jit error: 2 passed, 3 did not pass")
}
