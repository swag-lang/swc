#global private

using Core

const Unreachable = "func a()\n{\n    return\n    Swag.assert(true)\n}\n"

// The level of a warning comes from the command line, then from the setup, then from the attributes.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", Unreachable)
    Swag.require(countOf(work.run("sema -f a.swg"), ": warning[sema_warn_unreachable_code]") == 1)
    work.require("sema -s -f a.swg -wo sema_warn_unreachable_code", "exit 0\n")
    work.require("sema -s -f a.swg --warn-disable all", "exit 0\n")
    for options in ["-we all", "-we sema_warn_unreachable_code|sema_warn_redundant_try", "-we all -ww sema_warn_redundant_try", "-wo all -we sema_warn_unreachable_code"]
    {
        let text = work.run(String.join("sema -f a.swg ", options))
        Swag.require(countOf(text, ": error[sema_warn_unreachable_code]") == 1 and Utf8.endsWith(cast([..] const u8, text), "exit 5\n"), text.toString())
    }

    Swag.require(countOf(work.run("sema -f a.swg -we all -ww sema_warn_unreachable_code"), ": warning[") == 1)
    work.require("sema -f a.swg -we sema_warn_unreachable_cod",
                 "error[cmd_err_unknown_warning]: argument '--warn-as-error' does not accept value 'sema_warn_unreachable_cod'\nnote: it accepts a warning identifier, or 'all' for every warning\nhelp: use 'sema_warn_unreachable_code' instead\nexit 1\n")

    // The setup has the last word on the same name, but not on another one, and an attribute of the source comes after it.
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.warnings.asErrors = \"all\"\n}\n")
    work.add("m/src/a.swg", Unreachable)
    Swag.require(countOf(work.run("sema --module m -wo all"), ": error[sema_warn_unreachable_code]") == 1)
    work.require("sema -s --module m -wo sema_warn_unreachable_code", "exit 0\n")
    Swag.require(countOf(work.run("sema --module m"), ": error[sema_warn_unreachable_code]") == 1)
    work.add("m/src/a.swg", String.join("#[Swag.Warning(\"sema_warn_unreachable_code\", .Disable)]\n", Unreachable))
    work.require("sema -s --module m", "exit 0\n")
}

// A setup given by its path leaves the choice of the sources to the options, and sees what the command line asks for.
#test
{
    var work: DriverWorkspace
    work.add("m/other.swg", """\
                             #run
                             {
                                 let cfg = unwrap Swag.compiler().getBuildCfg()
                                 cfg.backendKind = .Executable
                                 Swag.print(cfg.name, "|", cfg.moduleNamespace, "|", cfg.backend.optimLevel == .O1, "|", #cpu, "\\n")
                             }
                             """)
    work.add("m/src/main.swg", "wrong\n")
    work.add("m/more/a.swg", "#main { Swag.print(other(), #cpu, \"\\n\") }\n")
    work.add("m/b.swg", "func other()->s32 => 3\n")
    work.require("run -s --module-file m/other.swg -d more -f b.swg", "m|M|true|x86_64\n3x86_64\nexit 0\n")
    work.require("run -s --module-file m/other.swg --module m -d more -f b.swg -O 0 -cpu mine --artifact-name n --module-namespace P", "n|P|false|mine\n3mine\nexit 0\n")
    work.require("run -s --module-file m/other.swg --module x -d more", "error[cmd_err_invalid_folder]: cannot use folder 'x': path does not exist\nexit 1\n")
    work.require("run -s --module m -d more", "error[cmd_err_invalid_file]: cannot use file 'm/module.swg': path does not exist\nexit 1\n")

    // The sources that the options add join those of the module.
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n")
    work.add("m/src/main.swg", "#main { Swag.print(other(), \"\\n\") }\n")
    work.require("run -s --module m -f b.swg -O=2", "3\nexit 0\n")
    Swag.require(countOf(work.run("run -s --module m"), "sema_err_unknown_symbol") == 1)
}

// A file holds options before those of the command line, and its paths start from its own directory.
#test
{
    var work: DriverWorkspace
    work.add("in/a.swg", Unreachable)
    work.add("in/all.cfg", "# Checks the source\ncommand = sema\nfile = \"a.swg\"\nsilent = yes\nwarn-disable = all\n")
    work.require("--config-file in/all.cfg", "exit 0\n")
    Swag.require(countOf(work.run("-cf=in/all.cfg --no-silent"), "command ok: sema in/a.swg") == 1)
    Swag.require(countOf(work.run("sema -cf in/all.cfg -we sema_warn_unreachable_code"), ": error[sema_warn") == 1)

    const Wrong = [
        {text: "fil = a",          expected: "cmd_err_config_unknown_key]: unknown config key 'fil' at 'x.cfg:1'\nhelp: use 'file' instead\n"},
        {text: "\n\nfile",         expected: "cmd_err_config_invalid_entry]: cannot apply config entry at 'x.cfg:3': expected 'name = value'\n"},
        {text: "silent = maybe",   expected: "cmd_err_config_invalid_bool]: config key 'silent' at 'x.cfg:1' needs a boolean value, found 'maybe'\n"},
        {text: "num-cores = x",    expected: "cmd_err_config_invalid_int]: config key 'num-cores' at 'x.cfg:1' needs an integer value, found 'x'\n"},
        {text: "optim-level = 1x", expected: "cmd_err_config_invalid_enum]: config key 'optim-level' at 'x.cfg:1' does not accept value '1x'\nnote: accepted values are '0|1|2'\n"}]
    for wrong in Wrong
    {
        work.add("x.cfg", wrong.text)
        let text = work.run("sema -cf x.cfg -f in/a.swg")
        Swag.require(countOf(text, wrong.expected) == 1 and not Utf8.contains(cast([..] const u8, text), "exit "), text.toString())
    }

    work.require("sema -cf none", "error[cmd_err_invalid_file]: cannot use file 'none': path does not exist\n")
}

// A file can hold arguments, and name others from its own directory.
#test
{
    var work: DriverWorkspace
    work.add("a b.swg", "func a() {}\n")
    work.add("one", "sema -f 'a b.swg'\n\t@in/two\r\n")
    work.add("in/two", "--silent ")
    work.require("@one", "exit 0\n")
    work.add("in/two", "@../one")
    work.require("@one", "error[cmd_err_rsp_file_cycle]: response file 'one' includes itself directly or through another response file\nhelp: remove an inclusion in the cycle\n")
    work.add("one", "sema \"a")
    work.require("@one", "error[cmd_err_rsp_file_unterminated]: quoted argument in response file 'one' has no closing quote\nhelp: close it with the same quote character\n")
    work.require("sema @none", "error[cmd_err_rsp_file_failed]: cannot read response file 'none': path does not exist\n")

    // An argument of a script stays as it is.
    work.add("s.swgs", "#main { Swag.print(Swag.args()[1], \"\\n\") }\n")
    work.require("s.swgs @none", "@none\nexit 0\n")
}

// Options that exclude each other, or that do not exist, are reported with what to write.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func a() {}\n")
    work.add("w/modules/a/module.swg", "#run {}\n")
    work.require("sema -f a.swg --silent --no-silent --no-rebuild -s", "exit 0\n")
    const Cases = [
        {command: "sema -w w -f a.swg",                         id: "cmd_err_conflicting_arg",                          exit: "exit 1\n", text: "argument '--workspace' cannot be combined with '--file'"},
        {command: "test -f a.swg --lex-only --sema-only",       id: "cmd_err_conflicting_arg",                          exit: "",         text: "argument '--sema-only' cannot be combined with '--lex-only'"},
        {command: "build -w w -m a --rebuild --rebuild-module", id: "cmd_err_conflicting_arg",                          exit: "",         text: "argument '--rebuild-module' cannot be combined with '--rebuild'"},
        {command: "build -w w --rebuild-module",                id: "cmd_err_rebuild_module_requires_workspace_module", exit: "",         text: "argument '--rebuild-module' needs '--workspace-module'"},
        {command: "sema -f a.swg --silent=1",                   id: "cmd_err_unexpected_value",                         exit: "",         text: "argument '--silent' does not accept a value"},
        {command: "sema -f a.swg -- b",                         id: "cmd_err_unexpected_positional",                    exit: "",         text: "positional argument 'b' is not accepted after '--'"}]
    for case_ in Cases
    {
        work.require(case_.command, Format.toString("error[%]: %\n%", case_.id, case_.text, case_.exit).toString())
    }

    work.require("sema --no-file", "error[cmd_err_invalid_bool]: cannot negate argument '--no-file'\nnote: '--file' is not a boolean\n")
    work.require("sema --sema-onyl", "error[cmd_err_invalid_arg]: unknown command-line argument '--sema-onyl'\nnote: use '--sema-only' instead\nhelp: run 'help <command>' to list the options for the command\n")
}

// What a command would do is shown without any effect, and without running the setup.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", "#run { Swag.print(\"wrong\") }\n")
    work.add("m/src/a.swg", "wrong\n")
    work.add("m/tests/b.swg", "wrong\n")
    for command in ["build --module m", "test --module m", "run -f m/src/a.swg", "sema -d m/src", "doc --module m"]
    {
        let text = work.run(String.join(command, " --dry-run"))
        Swag.require(countOf(text, "Dry Run:\n") == 1 and
                     countOf(text, "command ok: ") == 1 and
                     countOf(text, "/src/a.swg\n") > 0,
                     text.toString())
        Swag.require(countOf(text, "/tests/b.swg\n") == (Utf8.startsWith(cast([..] const u8, command), "test") ? 1_u64 : 0), text.toString())
    }

    Swag.require(not Directory.exists(Path.combine(work.directory, ".output")))
    let options = work.run("build --module m --show-config -O 0 -we all --no-output-doc")
    Swag.require(countOf(options, "does not accept argument '--no-output-doc'") == 1, options.toString())
    let shown = work.run("build --module m --show-config -O 0 -we all")
    Swag.require(countOf(shown, "  Optimization level: O0\n") == 1 and countOf(shown, "  Warnings as errors: 1 entry\n    [0]: all\n") == 1, shown.toString())
}

// The messages that a source expects can be read, and are still no failure.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func a() { zork() }     // swc-expected-error {{sema_err_unknown_symbol}}\n")
    const Shown = "error[sema_err_unknown_symbol]"
    Swag.require(countOf(work.run("test --sema-only -f a.swg"), Shown) == 0)
    Swag.require(countOf(work.run("test --sema-only -f a.swg -vv"), Shown) == 1)
    Swag.require(countOf(work.run("test --sema-only -f a.swg -vv -vvf unknown_symbol"), Shown) == 1)
    Swag.require(countOf(work.run("test --sema-only -f a.swg -vv -vvf other"), Shown) == 0)
    Swag.require(Utf8.endsWith(cast([..] const u8, work.run("test --sema-only -f a.swg -vv")), "exit 0\n"))
}

// The layout of a directory is a configuration that gives it again.
#test
{
    var work: DriverWorkspace
    work.add("a/.swc-format", "indent-width = 2\nformat-off-comment = 'off here'\n")
    work.add("a/b/x.swg", "")
    let text = work.run("format -s -f a/b/x.swg --dump-config")
    Swag.require(countOf(text, "\nindent-width = 2\n") == 1 and countOf(text, "\nformat-off-comment = \"off here\"\n") == 1, text.toString())
    let layout = text.toString()[until text.length - "exit 0\n".count]
    work.add("c/.swc-format", String.join("style = preserve\n", layout))
    Swag.require(work.run("format -s -d c --dump-config") == text)
}

func countOf(text: String, part: string)->u64
{
    var result = 0_u64
    var rest   = cast([..] const u8, text)
    while true
    {
        let place = Utf8.indexOf(rest, part)
        if place == Swag.U64.Max
        {
            return result
        }

        result += 1
        rest   = rest[place + part.count to]
    }
}
