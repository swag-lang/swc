#global private

using Core

const Suffix = #os == Swag.TargetOs.Windows ? ".exe" : ""

func workspaceOf()->DriverWorkspace
{
    var work: #returntype
    work.add("compiler", "1")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    return work
}

// Requires that a build succeeds, and that it compiles or keeps what the last one wrote.
func requireBuild(work: *DriverWorkspace, command: string, isKept: bool, loc = #callerlocation)
{
    // A date holds milliseconds.
    Threading.Thread.sleep(5_ms)
    let actual = work.run(command)
    let isDone = Utf8.contains(cast([..] const u8, actual), "exit 0\n")
    Swag.require(isDone and Utf8.contains(cast([..] const u8, actual), "up to date") == isKept, actual.toString(), loc)
}

// A build keeps the file of a module, until something that it comes from changes or until the file does.
#test
{
    var work = workspaceOf()
    work.add("app/module.swg", "#import(\"lib\", location: \"../modules\")\n#run {}\n")
    work.add("app/src/app.swg", "const Text = #include(\"../text.txt\")\n#main { Swag.print(Lib.twice(21), \" \", Text.count, \"\\n\") }\n")
    work.add("app/text.txt", "abc")
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", "#global public\nfunc twice(x: s32)->s32 => x * 2\n")
    let file    = String.join("app", Suffix)
    let command = "build --module app -od out"
    requireBuild(ref work, command, false)
    work.require(command, Format.toString("build ok: up to date, %\ncommand ok: build app, devmode\nexit 0\n", file))
    let place = Path.combine(work.directory, "out", file)
    let date  = (expect File.info(place)).lastWriteTime
    requireBuild(ref work, command, true)
    Swag.require((expect File.info(place)).lastWriteTime == date)

    // The command line can ask to compile, and each choice gives another program.
    requireBuild(ref work, "build --module app -od out --rebuild", false)
    requireBuild(ref work, command, true)
    requireBuild(ref work, "build --module app -od out -bc release", false)
    requireBuild(ref work, command, false)
    requireBuild(ref work, "build --module app -od out --tag a.b", false)
    requireBuild(ref work, command, false)
    requireBuild(ref work, "build --module app -od other", false)
    requireBuild(ref work, command, true)

    // The included file, a source, a new one, one less, the sources and the setup of an import, and the compiler.
    let changes = [
        ("app/text.txt", "abcd"),
        ("app/src/app.swg", "const Text = #include(\"../text.txt\")\n#main { Swag.print(Lib.twice(2), Text.count) }\n"),
        ("app/src/more.swg", "func more() {}\n"),
        ("modules/lib/src/lib.swg", "#global public\nfunc twice(x: s32)->s32 => x * 3\n"),
        ("modules/lib/module.swg", "#run { }\n"),
        ("app/module.swg", "#import(\"lib\", location: \"../modules\")\n#run { }\n"),
        ("compiler", "2")]
    for change in changes
    {
        work.add(change.item0, change.item1)
        requireBuild(ref work, command, false)
        requireBuild(ref work, command, true)
    }

    expect File.delete(Path.combine(work.directory, "app/src/more.swg"))
    requireBuild(ref work, command, false)
    requireBuild(ref work, command, true)

    // The file itself.
    expect File.writeAllText(place, "other")
    requireBuild(ref work, command, false)
    requireBuild(ref work, command, true)
    expect File.delete(place)
    requireBuild(ref work, command, false)
    Swag.require(File.exists(place))

    // `clean` removes the files, and `--cache` what is known of them.
    requireBuild(ref work, command, true)
    discard work.run("clean --cache -s")
    requireBuild(ref work, command, false)
}

// A message is not hidden by a file that is up to date.
#test
{
    var work = workspaceOf()
    work.add("a.swg", "func none()\n{\n    return\n    Swag.print(1)\n}\n#main { none() }\n")
    for 2
    {
        let actual = work.run("build -f a.swg -od out")
        Swag.require(Utf8.contains(cast([..] const u8, actual), "warning["), actual.toString())
    }

    work.add("b.swg", "#print(\"seen\\n\")\n#main {}\n")
    for 2
    {
        let actual = work.run("build -f b.swg -od out")
        Swag.require(Utf8.contains(cast([..] const u8, actual), "seen\n"), actual.toString())
    }

    work.add("c.swg", "#main {}\n")
    requireBuild(ref work, "build -f c.swg -od out", false)
    requireBuild(ref work, "build -f c.swg -od out", true)
}

// A workspace only compiles the modules that changed and those that import them. A setup sees what it asks each time.
#test
{
    var work = workspaceOf()
    work.add("w/modules/a/module.swg", "#import(\"c\")\n#run {}\n")
    work.add("w/modules/a/src/a.swg", "#main { Swag.print(C.one()) }\n")
    work.add("w/modules/b/module.swg", "#run {}\n")
    work.add("w/modules/b/src/b.swg", "#main {}\n")
    work.add("w/modules/c/module.swg", "#run { (unwrap Swag.compiler().getBuildCfg()).backendKind = .Export }\n")
    work.add("w/modules/c/src/c.swg", "#global public\nfunc one()->s32 => 1\n")
    requireBuild(ref work, "build -w w", false)
    let modules = Format.toString("build ok: up to date, b%\nmodule ok: b, up to date\nsema ok: up to date\nmodule ok: c, up to date\nbuild ok: up to date, a%\nmodule ok: a, up to date\n", Suffix, Suffix)
    work.require("build -w w", String.join(modules, "workspace ok: w, 3 modules\ncommand ok: build w, devmode\nexit 0\n"))
    Threading.Thread.sleep(5_ms)
    work.add("w/modules/c/src/c.swg", "#global public\nfunc one()->s32 => 2\n")
    let actual = work.run("build -w w")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "module ok: b, up to date\n") and
                 not Utf8.contains(cast([..] const u8, actual), "module ok: a, up to date\n") and
                 not Utf8.contains(cast([..] const u8, actual), "module ok: c, up to date\n"),
                 actual.toString())
}

// The number of a format of the clipboard depends on the session, like the number of the process. `gui` asks for some
// when it starts, which what runs at compile time does.
#test
{
    #static if #os == Swag.TargetOs.Windows
    {
        var work = workspaceOf()
        work.add("a.swg", """
            #[Swag.Foreign(module: "user32", link: "user32")]
            func RegisterClipboardFormatA(name: [*] const u8)->u32
            const Known = #run RegisterClipboardFormatA("SwagBuildRecord".buffer) != 0
            #main { Swag.print(Known) }
            """)
        requireBuild(ref work, "build -f a.swg -od out", false)
        requireBuild(ref work, "build -f a.swg -od out", true)
    }
}

// The other files of a build are looked at too, and each kind of file and each system has its own record.
#test
{
    var work = workspaceOf()
    work.add("lib/module.swg", "#run {}\n")
    work.add("lib/src/lib.swg", "#global public\nfunc one()->s32 => 1\n")
    for command in ["build --module lib -od out -ak shared-library --export-api-dir api",
                    "build --module lib -od out -ak static-library --export-api-dir api",
                    "build --module lib -od out -ak object",
                    "build --module lib -od out -ak shared-library --os windows --debug"]
    {
        requireBuild(ref work, command, false)
        requireBuild(ref work, command, true)
    }

    let command = "build --module lib -od out -ak shared-library --os windows --debug"
    for name in ["out/lib.lib", "out/lib.pdb"]
    {
        expect File.delete(Path.combine(work.directory, name))
        requireBuild(ref work, command, false)
        Swag.require(work.has(name))
    }

    let shared = "build --module lib -od out -ak shared-library --export-api-dir api"
    requireBuild(ref work, shared, false)
    expect File.delete(Path.combine(work.directory, "api/module.swg"))
    requireBuild(ref work, shared, false)
    Swag.require(work.has("api/module.swg"))
}

// Nothing tells what a program that ran at compile time read, so it runs again. The clock is no input.
#test
{
    var work = workspaceOf()
    work.root = rootOfSources()
    work.add("clock.swgs", "#import(\"core\", location: \"swag@std\")\nconst Year = #run Core.Time.DateTime.now().year\n#main { Swag.print(Year) }\n")
    requireBuild(ref work, "build -f clock.swgs -od out", false)
    requireBuild(ref work, "build -f clock.swgs -od out", true)
    work.add("file.swgs", "#import(\"core\", location: \"swag@std\")\nconst IsThere = #run Core.File.exists(\"/swag-none\")\n#main { Swag.print(IsThere) }\n")
    requireBuild(ref work, "build -f file.swgs -od out", false)
    requireBuild(ref work, "build -f file.swgs -od out", false)
}
