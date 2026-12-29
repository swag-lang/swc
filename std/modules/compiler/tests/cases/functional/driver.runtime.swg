#global private

using Core

// Returns the directory of the runtime of this repository.
private func runtimeDirectory()->String
{
    var result = String.from(unwrap #curlocation.fileName)
    for _ in 7
    {
        result = Path.directoryName(result.toString()) orelse ""
    }

    return Path.combine(result, "runtime")
}

// The runtime that programs share has no error, for the configuration of a program and for the one of its
// mistakes.
#test
{
    var work: DriverWorkspace
    let runtime = runtimeDirectory()
    Swag.require(Directory.exists(runtime), runtime.toString())
    let checked = work.run(Format.toString("sema -d % -bc devmode", runtime))
    Swag.require(Utf8.contains(cast([..] const u8, checked), "sema ok: "), checked.toString())
    let fast = work.run(Format.toString("sema -d % -bc release", runtime))
    Swag.require(Utf8.contains(cast([..] const u8, fast), "sema ok: "), fast.toString())
}

// The names of the runtime are for its own directory alone.
#test
{
    var work: DriverWorkspace
    let source = "func __tool()->u32 => 3\n#main { Swag.print(__tool()) }\n"
    work.add("std/modules/x/src/a.swg", source)
    work.add("other/place/a.swg", source)
    let refused = work.run("sema -d other/place")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "__tool"), refused.toString())
    Swag.require(Utf8.contains(cast([..] const u8, refused), "exit 5"), refused.toString())
}

#test
{
    const Source = #raw """
        public struct Pair { x: f64 }
        public func turn(x: f64)->f64 => Swag.atan(x)

        #main
        {
            let input = Pair{1.0}
            let angle = turn(input.x)
            Swag.print(angle > 0.78 and angle < 0.79, "\n")
        }
        """
    var work: DriverWorkspace
    work.add("mathnames.swg", Source)
    work.require("run -f mathnames.swg --silent", "true\nexit 0\n")
}
