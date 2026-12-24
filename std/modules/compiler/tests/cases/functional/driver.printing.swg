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
