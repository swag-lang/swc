#global if #os == Swag.TargetOs.Linux
#global private

using Core

private func runOf(work: *DriverWorkspace, engine, arguments: string)->String
{
    var command = Format.toString("test -w w -e %", engine)
    for argument in Tokenize.split(arguments, ' '_u8) where argument.count
    {
        command.appendFormat(" --run-arg %", argument)
    }

    return work.run(command)
}

// Returns the names of the tests that ran, and those that the program only named.
private func namesOf(text: string)->String
{
    var result: #returntype
    for line in Tokenize.split(text, '\n'_u8)
    {
        const Listed = "[swag.test] path="
        let bytes = cast([..] const u8, line)
        if Utf8.startsWith(line, "[swag.test] event=start")
        {
            let name = Utf8.lastIndexOf(bytes, "name=")
            result.appendFormat("% ", line[name + "name=".count to])
        }
        else if Utf8.startsWith(line, Listed)
        {
            result.appendFormat("-% ", Path.fileName(line[Listed.count to]))
        }
    }

    return result
}

private func addSources(work: *DriverWorkspace)
{
    work.root = rootOfSources()
    work.add("w/modules/m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n")
    work.add("w/modules/m/src/a.swg", "#main {}\n#test {}\n#[Swag.TestTag(\"slow\")]\n#test {}\n")
    work.add("w/modules/m/src/b.swg", "#test {}\n#[Swag.TestTag(\"slow\")]\n#test {}\n#[Swag.TestTag(\"other\")]\n#test {}\n")
    work.add("w/modules/m/src/ab.swg", "#[Swag.TestTag(\"integration.far\")]\n#test {}\n#test {}\n")
}

// The arguments of a program choose among the tests that it holds, whatever runs it, and the counts are those of the
// tests that ran.
#test
{
    struct Choice
    {
        arguments, names, counts: string
    }

    const Choices = [
        Choice{"", "a.swg:2 a.swg:4 ab.swg:3 b.swg:1 b.swg:3 b.swg:5 ", "6 passed"},
        Choice{"swag.test-file=src/a.swg", "a.swg:2 a.swg:4 ", "2 passed"},
        Choice{"swag.test-file=src/a.swg swag.test-file=/ab.s", "a.swg:2 a.swg:4 ab.swg:3 ", "3 passed"},
        Choice{"swag.test-tag=slow", "a.swg:4 b.swg:3 ", "2 passed"},
        Choice{"swag.test-tag=slow swag.test-tag=other", "a.swg:4 b.swg:3 b.swg:5 ", "3 passed"},
        Choice{"swag.test-tag=!slow", "a.swg:2 ab.swg:3 b.swg:1 b.swg:5 ", "4 passed"},
        Choice{"swag.test-tag=!slow swag.test-tag=slow swag.test-tag=other", "b.swg:5 ", "1 passed"},
        Choice{"swag.test-file=src/b.swg swag.test-tag=slow", "b.swg:3 ", "1 passed"},
        Choice{"swag.test-list swag.test-tag=slow", "-a.swg -b.swg ", "0 tests"}]

    var work: DriverWorkspace
    addSources(ref work)
    for engine in ["jit", "native"]
    {
        for choice in Choices
        {
            let actual = runOf(ref work, engine, choice.arguments)
            Swag.require(namesOf(actual) == choice.names, actual)
            Swag.require(Utf8.contains(cast([..] const u8, actual), choice.counts) and Utf8.endsWith(cast([..] const u8, actual), "exit 0\n"), actual)
        }
    }
}

// What no test matches is a mistake.
#test
{
    const Wrong = [
        "swag.test-file=none.swg",
        "swag.test-file=src/a.swg swag.test-file=none.swg",
        "swag.test-tag=none",
        "swag.test-tag=integration.far",
        "swag.test-file=src/ab.swg swag.test-tag=slow"]

    var work: DriverWorkspace
    addSources(ref work)
    for engine in ["jit", "native"]
    {
        for arguments in Wrong
        {
            let actual = runOf(ref work, engine, arguments)
            Swag.require(namesOf(actual) == "", actual)
            Swag.require(Utf8.contains(cast([..] const u8, actual), "no '#test' function ran: none matches "), actual)
            Swag.require(Utf8.endsWith(cast([..] const u8, actual), "exit 5\n"), actual)
        }
    }
}

// The tests that follow a stopped one are chosen too.
#test
{
    var work: DriverWorkspace
    work.options.testCompiler = expect Env.Process.currentExecutablePath()
    addSources(ref work)
    work.add("w/modules/m/src/b.swg", "#test { Swag.require(false, \"no\") }\n#[Swag.TestTag(\"slow\")]\n#test {}\n#test {}\n")
    let actual = runOf(ref work, "jit", "swag.test-tag=!slow swag.test-file=/b.swg")
    Swag.require(namesOf(actual) == "b.swg:1 b.swg:4 ", actual)
    Swag.require(Utf8.contains(cast([..] const u8, actual), "1 passed, 1 did not pass"), actual)
}

// A program that ends during a test did not pass.
#test
{
    var work: DriverWorkspace
    addSources(ref work)
    work.add("w/modules/m/src/b.swg", """

        #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
        func exit(code: s32)
        #test { exit(0) }
        #test {}

        """)
    let actual = runOf(ref work, "native", "")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "ended before the last of its tests"), actual)
    Swag.require(Utf8.endsWith(cast([..] const u8, actual), "exit 5\n"), actual)
}
