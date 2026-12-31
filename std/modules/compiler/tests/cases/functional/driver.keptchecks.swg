#global #[Swag.StrictSafety]
#global private

using Core

func contains(text: String, part: string)->bool => Utf8.contains(cast([..] const u8, text), part)

const Source = """

    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func at(values: [..] const s32, i: u64)->s32 => values[i]
    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func sum(values: [..] const s32, places: [..] const u64)->s32
    {
    var total = 0
    for i in places { total ^= values[i] }
    return total
    }
    var g_Places: [100] u64
    var g_Count = 50_u64
    #main { Swag.print(at([1, 2, 3], g_Count - 49), sum([1, 2, 3], g_Places[until g_Count])) }

    """

// `--show-checks` counts the tests of the written code by kind, even when the file is there already, and only for `build`.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", Source)
    for _ in 2
    {
        let text = work.run("build -f a.swg -bc release --show-checks -od out")
        for expected in ["\nChecks:\n", "\n  Index: 2, 1 in loops\n", "\n  Total: "]
        {
            Swag.require(contains(text, expected), text.toString())
        }
    }

    let silent = work.run("build -f a.swg -bc release -od out")
    Swag.require(not contains(silent, "Checks:"), silent.toString())
    work.require("sema -f a.swg --show-checks",
                 "error[cmd_err_invalid_cmd_arg]: command 'sema' does not accept argument '--show-checks'\nhelp: run 'help sema' for options that apply to this command\n")
}

// A library must check a caller's storage even after the write guard is inlined.
#test
{
    var work: DriverWorkspace
    work.add("writes.swg", """
        #[Swag.Safety(.ValueBorrow, true)]
        public func fill(values: [..] u64)
        {
        for i in values.count { values[i] = i }
        }
        """)
    for level in ["0", "2"]
    {
        let command = Format.toString("build -f writes.swg -ak shared-library -bc release -O % --show-checks -od out --export-api-dir api", level)
        let text    = work.run(command)
        Swag.require(contains(text, "\n  Borrowed value: 1, 1 in loops\n"), text.toString())
    }
}
