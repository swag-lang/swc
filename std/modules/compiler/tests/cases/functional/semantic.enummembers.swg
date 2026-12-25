#global private

using Core

// An enum whose values use enums that come later has its own values only, in their order.
#test
{
    var work: DriverWorkspace
    work.add("e.swg", """

        enum First
        {
        A = cast(s32, Second.C)
        B
        C = cast(s32, Third.A)
        D = A
        }

        enum Second
        {
        B = 5
        C
        }

        enum Third
        {
        A = 9
        B = cast(s32, Second.B)
        }

        #main
        {
        for value in First
        {
        Swag.print(cast(s32, value), " ")
        }

        for value in Second
        {
        Swag.print(cast(s32, value), " ")
        }

        for value in Third
        {
        Swag.print(cast(s32, value), " ")
        }

        Swag.print(cast(s32, First.D), "\\n")
        }

        """)
    let actual = work.run("run -f e.swg -od out --engine jit")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "6 7 9 6 5 6 9 5 6\n"), actual.toString())
}

private func checkEnum(count: u32, attribute, last: string)->String
{
    var source = String.from(attribute)
    source.append("enum Many\n{\n")
    for i in count
    {
        source.appendFormat("    v%\n", i)
    }

    source.appendFormat("    %\n}\n\n#main { Swag.print(cast(s32, Many.v%)) }\n", last, count - 1)
    var work: DriverWorkspace
    work.add("e.swg", source)
    return work.run("sema -f e.swg")
}

// A large enum gives the same errors as a small one.
#test
{
    for count in [5_u32, 31, 32, 33, 300]
    {
        let twice = checkEnum(count, "", "v3")
        Swag.require(Utf8.contains(cast([..] const u8, twice), "error[sema_err_already_defined]"), twice.toString())
        let same = checkEnum(count, "#[Swag.NoDuplicate]\n", "last = 3")
        Swag.require(Utf8.contains(cast([..] const u8, same), "an enum value equal to another one with 'Swag.NoDuplicate'"), same.toString())
        let right = checkEnum(count, "#[Swag.NoDuplicate]\n", "last")
        Swag.require(Utf8.contains(cast([..] const u8, right), "exit 0\n"), right.toString())
    }
}
