#global private

using Core

#[Swag.CallingConvention(.C)]
{
    alias ReadNumber = func(s64)->s64
}

const Message = "error[safety_err_runtime]: value is null"

// Machine code that uses memory that the program does not own stops the program, at its place, and not the compiler.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", """
        struct Pair { x, y: s32 }
        func read(p: *Pair)->s32
        {
            return p.y
        }

        #main
        {
            Swag.print("before\\n")
            Swag.print(read(cast(*Pair, 4096_u64)), "\\n")
        }
        """)
    work.add("compiler", "1")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    let expected = Format.toString("before\na.swgs:5:1-7: %\n    return p.y\nexit 5\n", Message)
    work.require("a.swgs", expected)

    // The code that was kept tells the same, and the process goes on.
    work.require("a.swgs", expected)
}

// The call of an address without code stops at the call.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main\n{\n    let f = cast(func(), cast(*void, 4096_u64))\n    f()\n}\n")
    work.require("run -f a.swg -s", Format.toString("a.swg:4:6-7: %\n    f()\nexit 5\n", Message))
}

// Two programs can run at the same time.
#test
{
    var b: IrBuilder
    let read = b.begin("read", .I64, [IrType.I64])
    b.ret(.I64, b.load(.I64, 0))
    let first  = expect JitProgram.compile(ref b.module)
    let second = expect JitProgram.compile(ref b.module)
    let run    = cast(ReadNumber, first.address(read))
    let value  = 42_s64
    Swag.require(run(4096) == 0)
    Swag.require(first.trap().code == .NullAddress and first.trap().function == read)
    Swag.require(run(cast(s64, ref value)) == 42)
    Swag.require(first.trap().reason == .None and second.trap().reason == .None)
}

// Two variables at the same place of two files each have their own file.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func one()->string { let value = 1; return #location(value).fileName; }\n")
    work.add("b.swg", "func two()->string { let value = 1; return #location(value).fileName; }\n")
    work.add("c.swg", "#main { Swag.print(one(), \"\\n\", two(), \"\\n\") }\n")
    let actual = work.run("run -f a.swg -f b.swg -f c.swg -s")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "a.swg\n") and Utf8.contains(cast([..] const u8, actual), "b.swg\n"), actual.toString())
}
