#global #[Swag.StrictSafety]
#global private

using Core

// Returns the directory of the runtime of this repository.
private func runtimeDirectory()->String
{
    var result = String.from(unwrap #curlocation.fileName)
    for _ in 7
    {
        let parent = String.from(Path.directoryName(result.toString()) orelse "")
        result = parent
    }

    return Path.combine(result, "runtime")
}

// Whole-line comments disappear without shifting lines; code and inline comments stay intact.
#test
{
    const Source = "one\r\n  // comment\r\n  two // inline\n/\n\t// last"
    const Expected = "one\n\n  two // inline\n/\n"
    let result = #run Semantic.codeOf(cast([..] const u8, Source))
    Swag.require(cast(string, result) == Expected)
}

// The runtime that programs share has no error, for the configuration of a program and for the one of its
// mistakes.
#test
{
    var work: DriverWorkspace
    let runtime = runtimeDirectory()
    Swag.require(Directory.exists(runtime), runtime.toString())
    let checked = work.run(Format.toString("sema -d % -bc devmode", runtime))
    requirePart(checked, "sema ok: ")
    let fast = work.run(Format.toString("sema -d % -bc release", runtime))
    requirePart(fast, "sema ok: ")
}

// The names of the runtime are for its own directory alone.
#test
{
    var work: DriverWorkspace
    let source = "func __tool()->u32 => 3\n#main { Swag.print(__tool()) }\n"
    work.add("std/modules/x/src/a.swg", source)
    work.add("other/place/a.swg", source)
    let refused = work.run("sema -d other/place")
    requirePart(refused, "__tool")
    requirePart(refused, "exit 5")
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

// A test module can load the runtime and generated sources without moving any source unit.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.options.workspace = Path.combine(work.root, "std")
    let checked = work.run("test --workspace-module core --check-only --test-file thread/waituntil.poll.swg -bc release")
    requirePart(checked, "check ok: 1 test")
    requirePart(checked, "exit 0\n")
}
