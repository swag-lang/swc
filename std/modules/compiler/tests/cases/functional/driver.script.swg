#global #[Swag.StrictSafety]
#global private

using Core

const Library = """

    #global public
    struct Kept { id: s32 }
    impl Kept { mtd opDrop() { Swag.print("drop ", .id, "\\n") } }
    var g_Kept: Kept
    internal func hidden() {}
    func twice(x: s32)->s32
    {
    g_Kept.id = x
    return x * 2
    }

    """

// A script runs from its path. What precedes it is for the compiler, and what follows it for the script.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", """

        #main
        {
        for text, i in Swag.args() where i != 0 { Swag.print(text, "|") }
        Swag.print(#cfg, "\\n")
        }

        """)
    work.require("a.swgs one --two run", "one|--two|run|devmode\nexit 0\n")
    work.require("-bc release a.swgs", "release\nexit 0\n")
    work.require("missing.swgs", "error[cmd_err_invalid_file]: cannot use file 'missing.swgs': path does not exist\nexit 1\n")
    work.require("--nothing a.swgs", "error[cmd_err_invalid_arg]: unknown command-line argument '--nothing'\nhelp: run 'help <command>' to list the options for the command\n")
}

// A `using` waits for the names of a source whose conditions are read later.
#test
{
    var work: DriverWorkspace
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", """

        #global export
        #global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
        #global namespace Part
        func five()->s32 => 5

        """)
    work.add("a.swgs", """

        #import("lib", location: "modules")
        using Lib.Part
        #main { Swag.print(five(), "\\n") }

        """)
    work.require("a.swgs", "5\nexit 0\n")
}

// A script imports modules as a `module.swg` does. Their global variables end after those of the script.
#test
{
    var work: DriverWorkspace
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", Library)
    work.add("a.swgs", """

        #import("lib", location: "modules")
        func own()->s32 => Lib.twice(21)
        #main { Swag.print(own(), "\\n") }

        """)
    work.add("b.swgs", "#import(\"lib\", location: \"modules\")\n#main { Lib.hidden() }\n")
    work.add("c.swgs", "#import(\"other\", location: \"modules\")\n#main { }\n")
    work.require("a.swgs", "42\ndrop 21\nexit 0\n")
    work.require("run -f a.swgs -s -e interpreter", "42\ndrop 21\nexit 0\n")
    let refused = work.run("b.swgs")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "'hidden'") and refused.toString().count != 0, refused.toString())
    let missing = work.run("c.swgs")
    Swag.require(Utf8.contains(cast([..] const u8, missing), "c.swgs:1:1-") and
                 Utf8.contains(cast([..] const u8, missing), "error[cmd_err_module_import_missing]"),
                 missing.toString())
}
