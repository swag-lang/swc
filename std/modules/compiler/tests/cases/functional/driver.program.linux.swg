#global if #os == Swag.TargetOs.Linux
#global private

using Core

// The program that `build` writes runs alone, and its panic ends it.
#test
{
    var work: DriverWorkspace
    work.add("ok.swg", "#main { Swag.print(\"built\\n\") }\n")
    work.add("stop.swg", "#test\n{\n    Swag.require(false)\n}\n")
    let built = work.run("build -f ok.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, built), "command ok: build ok.swg, devmode\nexit 0\n"), built.toString())
    let process = expect Env.runProcess(Path.combine(work.directory, "out/ok"))
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "built\n")

    // A second build replaces the file.
    work.require("run -f ok.swg -od out -e native -s", "built\nexit 0\n")

    let stopped = work.run("test -f stop.swg -od out -e native")
    Swag.require(Utf8.contains(cast([..] const u8, stopped), "error[cmd_err_native_tests_failed]: generated executable 'out/stop.test' result: 1 did not pass\n"), stopped.toString())
}

// A source without `#main` makes a library and an object, but no executable.
#test
{
    var work: DriverWorkspace
    work.add("lib.swg", "#global public\nfunc add(a, b: s32)->s32 => a + b\n")
    let refused = work.run("build -f lib.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "error[cmd_err_native_main_missing]: "), refused.toString())

    // The hooks of a module are code to run.
    work.add("hooks.swg", "#init {}\n")
    let hooked = work.run("build -f hooks.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, hooked), "exit 0\n"), hooked.toString())

    for kind in ["shared-library", "object"]
    {
        let actual = work.run(Format.toString("build -f lib.swg -ak % -od out", kind))
        Swag.require(Utf8.contains(cast([..] const u8, actual), "exit 0\n"), actual.toString())
    }

    Swag.require(File.exists(Path.combine(work.directory, "out/lib.so")))
    Swag.require(File.exists(Path.combine(work.directory, "out/lib.o")))
}

// `Swag.mulAdd` rounds twice in every configuration: alone, next to the same sum written with operators, in a loop
// on arrays, on vectors, and in a constant. A strict function does too once its caller holds a copy of it.
#test
{
    const Program = """
        const Exact = Swag.mulAdd(1.0_f64 + 1.0 / 134217728.0, 1.0_f64 + 1.0 / 134217728.0, -1.0_f64 - 1.0 / 67108864.0)

        #[Swag.NoInline]
        func alone(a, b, c: f64)->f64 => Swag.mulAdd(a, b, c)

        #[Swag.NoInline]
        func both(a, b, c: f64)->f64
        {
            let twice = Swag.mulAdd(a, b, c)
            let once  = a * b + c
            return once * 4.0 + twice * 2.0
        }

        // The last number is a product too, which the call receives rounded.
        #[Swag.NoInline]
        func nested(a, b, c: f64)->f64 => Swag.mulAdd(c, 1.0, a * b)

        #[Swag.NoInline]
        func many(target: [*] f64, a, b, c: [*] const f64, count: u64)
        {
            for i in count
            {
                target[i] = Swag.mulAdd(a[i], b[i], c[i])
            }
        }

        #[Swag.NoInline]
        func lanes(a, b, c: #simd [4] f64)->#simd [4] f64 => Swag.mulAdd(a, b, c)

        #[Swag.StrictFloat, Swag.Inline]
        func strictLanes(a, b, c: #simd [4] f64)->#simd [4] f64 => a * b + c

        #[Swag.NoInline]
        func copiedLanes(a, b, c: #simd [4] f64)->#simd [4] f64 => strictLanes(a, b, c)

        #[Swag.NoInline]
        func freeLanes(a, b, c: #simd [4] f64)->#simd [4] f64 => a * b + c

        #[Swag.StrictFloat, Swag.Inline]
        func strict(a, b, c: f64)->f64 => a * b + c

        #[Swag.NoInline]
        func copied(a, b, c: f64)->f64
        {
            var sum = 0.0_f64
            for 3
            {
                sum += strict(a, b, c)
            }

            return sum
        }

        var g_X = 1.0_f64 + 1.0 / 134217728.0
        var g_Y = -1.0_f64 - 1.0 / 67108864.0

        #main
        {
            let rest = 1.0_f64 / 18014398509481984.0
            var a, c, sums: [37] f64
            for i in 37
            {
                a[i] = g_X
                c[i] = g_Y
            }

            many(ref sums, ref a, ref a, ref c, 37)
            var isRounded = true
            for value in sums
            {
                isRounded = isRounded and value == 0.0
            }

            let x: #simd [4] f64 = [g_X, g_X, g_X, g_X]
            let y: #simd [4] f64 = [g_Y, g_Y, g_Y, g_Y]
            let lane = lanes(x, x, y)
            Swag.print(Exact == 0.0, " ", alone(g_X, g_X, g_Y) == 0.0, " ", isRounded, " ", lane[0] == 0.0 and lane[3] == 0.0, " ")
            Swag.print(nested(g_X, g_X, g_Y) == 0.0, " ", copied(g_X, g_X, g_Y) == 0.0, " ", both(g_X, g_X, g_Y) / rest, " ")
            Swag.print(copiedLanes(x, x, y)[1] == 0.0, " ", freeLanes(x, x, y)[1] / rest, "\\n")
        }
        """

    var work: DriverWorkspace
    work.add("file.swg", Program)
    for configuration in ["devmode", "release-safe", "release"]
    {
        let built = work.run(Format.toString("build -f file.swg -bc % -od out", configuration))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
        let process = expect Env.runProcess(Path.combine(work.directory, "out", "file"))
        Swag.require(process.exitCode() == 0)
        let output = process.standardOutput()
        Swag.require(output == (configuration != "devmode" ? "true true true true true true 4.0 true 1.0\n" : "true true true true true true 0.0 true 0.0\n"), output)
    }
}

// `release` and `release-safe` round a product and a sum once, except under `Swag.StrictFloat`, which the declarations
// inside a function or a file inherit. An executable, `run` and what runs at compile time give the same numbers.
#test
{
    const Functions = """
        #[Swag.NoInline]
        func free(a, b, c: f64)->f64 => a * b + c

        #[Swag.StrictFloat, Swag.NoInline]
        func strict(a, b, c: f64)->f64 => a * b + c

        #[Swag.StrictFloat]
        func small(a, b, c: f64)->f64 => a * b + c

        #[Swag.NoInline]
        func inside(a, b, c: f64)->f64
        {
            #[Swag.StrictFloat]
            {
                #[Swag.NoInline]
                func inner(a, b, c: f64)->f64 => a * b + c
                return a * b + c + inner(a, b, c)
            }
        }

        #[Swag.StrictFloat, Swag.NoInline]
        func outer(a, b, c: f64)->f64
        {
            #[Swag.NoInline]
            func inner(a, b, c: f64)->f64 => a * b + c
            return inner(a, b, c)
        }

        var g_X = 1.0_f64 + 1.0 / 134217728.0
        var g_Y = -1.0_f64 - 1.0 / 67108864.0

        const Early = #run free(1.0_f64 + 1.0 / 134217728.0, 1.0_f64 + 1.0 / 134217728.0, -1.0_f64 - 1.0 / 67108864.0)

        #main
        {
            Swag.print(Early != 0.0, " ", free(g_X, g_X, g_Y) != 0.0, " ", strict(g_X, g_X, g_Y) != 0.0, " ")
            Swag.print(inside(g_X, g_X, g_Y) != 0.0, " ", outer(g_X, g_X, g_Y) != 0.0, " ", small(g_X, g_X, g_Y) != 0.0, "\\n")
        }
        """

    var work: DriverWorkspace
    work.add("free.swg", Functions)
    work.add("file.swg", String.join("\n", "#global #[Swag.StrictFloat]", Functions))
    for configuration in ["devmode", "release-safe", "release"]
    {
        for name in ["free", "file"]
        {
            let expected = configuration != "devmode" and name == "free" ? "true true false false false false\n" : "false false false false false false\n"
            work.require(Format.toString("run -f %.swg -s -bc %", name, configuration), Format.toString("%exit 0\n", expected))
            let built = work.run(Format.toString("build -f %.swg -bc % -od out", name, configuration))
            Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
            let process = expect Env.runProcess(Path.combine(work.directory, "out", name))
            Swag.require(process.exitCode() == 0)
            Swag.require(process.standardOutput() == expected, process.standardOutput())
        }
    }
}

// The names of the private functions are for a debugger: a program only has them with `--debug`.
#test
{
    var work: DriverWorkspace
    work.add("n.swg", "#main { Swag.print(\"names\\n\") }\n")
    for options in ["-bc release", "-bc release --debug", "-bc devmode", "-bc devmode --debug"]
    {
        let built = work.run(Format.toString("build -f n.swg -od out %", options))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
        let bytes = expect File.readAllBytes(Path.combine(work.directory, "out/n"))
        Swag.require((ElfReader.open(bytes.toSlice(), 2).find(".symtab") != 0) == Utf8.contains(cast([..] const u8, options), "--debug"), options)
    }
}

// What cleans up after a failure belongs to the source of the caller, also when the call that fails is in a macro of
// another source, which has fewer nodes.
#test
{
    var text = String.from("#global private\n")
    for i in 3000
    {
        text.append(Format.toString("func unused%(x: s32)->s32 => x * 3 + %\n", i, i))
    }

    text.append(#raw """
        func work(value: s32) fail
        {
            defer #fail Swag.print("cleaned ")
            try twice(value)
        }
        #main
        {
            catch work(1)
            catch work(-1)
            Swag.print("end")
        }
        """)
    var work: DriverWorkspace
    work.add("a.swg", text.toString())
    work.add("b.swg", #raw """
        // The runtime copies the texts of an error, as with an errorAllocator.
        struct Negative { using base: Swag.BaseError }
        func check(value: s32)->s32 fail
        {
            if value < 0 { fail Negative{} }
            return value
        }
        #[Swag.Macro]
        func twice(value: s32) fail { discard try check(value) + try check(value) }
        """)
    for config in ["devmode", "release"]
    {
        let built = work.run(Format.toString("build -f a.swg -f b.swg -od out -bc %", config))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
        let process = expect Env.runProcess(Path.combine(work.directory, "out/a"))
        Swag.require(process.standardOutput() == "cleaned end", process.standardOutput())
    }
}

// The name of a function is known where a scope around it has none, also when it is shorter than that of the module.
#test
{
    var work: DriverWorkspace
    work.add("averylongnameofmodule.swg", #raw """
        #global private
        using Swag

        #[ConstExpr]
        func lazySignalParameterType!{F}()->typeinfo => cast(typeinfo, unwrap (#typeof(F).parameters)![0].pointedType)

        struct LazySignal!{T}
        {
            arr:      maybe [..] T
            disabled: s32
        }

        impl LazySignal
        {
            mtd call(params: ...)
            {
                if .disabled
                {
                    return
                }

                for fn in .arr
                {
                    fn(assume cast(#decltype(lazySignalParameterType!{T}()), params[0]))
                }
            }
        }

        struct LazyMovie
        {
            sigFrameChanged: LazySignal!{func||(*LazyMovie)}
        }

        impl LazyMovie
        {
            mtd nextFrame()
            {
                .sigFrameChanged.call(me)
            }
        }

        #run
        {
            var movie: LazyMovie
            movie.nextFrame()
        }
        """)
    let actual = work.run("sema -f averylongnameofmodule.swg")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "exit 0\n"), actual.toString())
}

// A program without the panics of the runtime tells why it stops, where its configuration checks it.
#test
{
    var work: DriverWorkspace
    work.add("count.swg", "#main\n{\n    var count = 3\n    count -= 6\n    for count {}\n    Swag.print(\"end\")\n}\n")
    work.add("shift.swg", "#main\n{\n    var count = 3\n    count -= 6\n    Swag.print(1 << count)\n}\n")
    for name, i in ["count", "shift"]
    {
        let built = work.run(Format.toString("build -f %.swg -bc devmode -od out", name))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
        let process  = expect Env.runProcess(Path.combine(work.directory, "out", name))
        let expected = i == 0 ? "loop count is negative" : "shift amount is negative or not below the bit width of the shifted value"
        Swag.require(process.exitCode() == 102)
        Swag.require(Utf8.contains(cast([..] const u8, process.standardError()), expected), process.standardError())
    }
}
