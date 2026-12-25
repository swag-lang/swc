#global private

using Core

// What runs at compile time prints before the program, in the order of the evaluations.
#test
{
    const Source  = """

        func f()->s32 { Swag.print("f ", 5, " ", -6, " ", 7_u8, " ", 1.5, " ", true, "\\n"); return 1 }
        const A = #run f()
        #[Swag.ConstExpr]
        func g()->s32 { Swag.print("g\\n"); return 2 }
        const B = g()
        #main { Swag.print(A + B, "\\n") }

        """
    const Printed = "f 5 -6 7 1.50000000 true\ng\n"

    var work: DriverWorkspace
    work.add("a.swg", Source)
    work.require("sema -s -f a.swg", String.join(Printed, "exit 0\n"))
    work.require("run -s -f a.swg", String.join(Printed, "3\nexit 0\n"))
    work.require("run -s -e interpreter -f a.swg", String.join(Printed, "3\nexit 0\n"))
}

// A script that prints while it is compiled does so at each run: its code is not kept.
#test
{
    const Source = """

        func f()->s32 { Swag.print("f\\n"); return 1 }
        const A = #run f()
        #main { Swag.print(A, "\\n") }

        """

    var work: DriverWorkspace
    work.add("a.swgs", Source)
    work.add("compiler", "1")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    for 2
    {
        work.require("a.swgs", "f\n1\nexit 0\n")
    }
}

// What `#run` prints is written once, whatever runs the program: a file, the compiler, or both.
#test
{
    const Source = """

        func f()->s32 { Swag.print("f\\n"); return 1 }
        const A = #run f()
        var g_Value = 1
        #run { g_Value = #run f() + 2; Swag.print("ran ", g_Value, "\\n") }
        #run { Swag.print("second\\n") }
        #main { Swag.print(A, g_Value, "\\n") }
        #test { Swag.assert(g_Value == 3) }

        """

    var work: DriverWorkspace
    work.add("a.swg", Source)
    for command in ["build -f a.swg -od out", "build -f a.swg -od out -bc release",
                    "run -f a.swg", "run -f a.swg -bc release",
                    "run -f a.swg -od out -e native", "run -f a.swg -od out -e native -bc release",
                    "run -f a.swg -od out -e jit -e native", "run -f a.swg -od out -e native -e native",
                    "test -f a.swg -od out -e native", "test -f a.swg -od out -e jit",
                    "test -f a.swg -od out", "test -f a.swg -od out -bc release"]
    {
        let output = work.run(command)
        Swag.require(output.endsWith("exit 0\n"), output.toString())
        for text in ["ran 3\n", "second\n"]
        {
            Swag.require(Tokenize.split(output, text).count == 2, Format.toString("%:\n%", command, output))
        }
    }
}
