#global private

using Core

// The syntax layer ends with its line, and the command with the last one.
#test
{
    var work: DriverWorkspace
    work.add("ok.swg", "#main { Swag.print(1) }\n")
    work.add("bad.swg", "#main {\n    for }\n")
    work.require("syntax -f ok.swg", "syntax ok: 1 file\ncommand ok: syntax ok.swg\nexit 0\n")
    work.require("syntax -f ok.swg -s", "exit 0\n")
    work.require("syntax -f bad.swg -f ok.swg", "bad.swg:2:9-10: error[parser_err_unexpected_token]: symbol '}' does not belong here\n    for }\nbad.swg:2:5-8: error[parser_err_expected_control_block]: controlled statement needs a '{ ... }' block\n    for }\n    2:9-10: the controlled statement starts here\nhelp: enclose the controlled statement in braces\nsyntax error: 2 files\ncommand error: syntax 2 files, 2 errors\nexit 5\n")
}

// Several sources make one program, whose errors name their own source.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { Swag.print(twice(21), \"\\n\") }\n")
    work.add("b.swg", "func twice(x: s32)->s32 => x * 2\n")
    work.add("c.swg", "\n\nfunc wrong()->s32 => \"text\"\n")
    work.require("run -f a.swg -f b.swg", "sema ok: 2 files, 29 tokens\n42\nrun ok: jit\ncommand ok: run 2 files, devmode\nexit 0\n")
    work.require("run -d . -e interpreter", "c.swg:3:22-28: error[sema_err_cannot_cast]: return value has type 'string', but function 'wrong' returns 's32'\n    func wrong()->s32 => \"text\"\nsema error: 3 files, 38 tokens\ncommand error: run ., devmode, 1 error\nexit 5\n")
}

// A test that stops is reported where it stopped, and the next ones still run.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", "#test\n{\n    var a: [2] s32\n    var i = 4\n    i += 1\n    Swag.require(a[i] == 0)\n}\n\n#test { Swag.require(true) }\n")
    for engine in ["jit", "interpreter"]
    {
        let actual = work.run(Format.toString("test -f t.swg -e %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "t.swg:6:20-21: error[safety_err_runtime]: index is outside the collection\n    Swag.require(a[i] == 0)\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "event=fail executed=1 failed=1 name=t.swg:1\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "event=pass executed=2 failed=1 name=t.swg:9\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "test error: 1 passed, 1 did not pass\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "exit 5\n"), actual.toString())
    }
}

// A test keeps its name when a function that stops is copied in it.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", "func check(isMet: bool) { Swag.assert(isMet) }\n\n#test\n{\n    var i = 4\n    i += 1\n    check(i == 4)\n}\n")
    for configuration in ["devmode", "release"]
    {
        let actual = work.run(Format.toString("test -f t.swg -bc %", configuration))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "t.swg:1:32-38: error["), actual.toString())
        Swag.require(Utf8.contains(bytes, "event=fail executed=1 failed=1 name=t.swg:3\n"), actual.toString())
    }
}

// The test command expects the messages that the source states, and reports those that did not come.
#test
{
    var work: DriverWorkspace
    let mark = String.join("// swc-expected", "-error {", "{sema_err_unknown_symbol}}\n")
    work.add("met.swg", String.join("var x: s32 = foo ", mark))
    work.add("not.swg", String.join("const X: s32 = 1 ", mark))
    let met = work.run("test -f met.swg --sema-only")
    Swag.require(Utf8.contains(cast([..] const u8, met), "exit 0\n"), met.toString())
    let missing = work.run("test -f not.swg --sema-only")
    let bytes   = cast([..] const u8, missing)
    Swag.require(Utf8.contains(bytes, "error[unittest_err_not_raised]: "), missing.toString())
    Swag.require(Utf8.contains(bytes, "exit 5\n"), missing.toString())
}

// A tag selects tests, and those of the integration only run when their tag is asked for.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", "#[Swag.TestTag(\"slow\")]\n#test { }\n#[Swag.TestTag(\"integration.x\")]\n#test { }\n#test { }\n")
    const Choices: [..] const string = ["", " --test-tag slow", " --test-tag integration.x", " --test-tag slow --test-tag integration.x",
                                        " --test-tag !slow", " --test-tag slow --test-tag !slow", " --test-tag none"]
    const Lines: [..] const u32 = [25, 2, 4, 24, 5, 0, 0]     // Digits of the lines of the tests that run
    for choice, i in Choices
    {
        let actual = work.run(Format.toString("test -f t.swg%", choice))
        let bytes  = cast([..] const u8, actual)
        for line in [2_u32, 4, 5]
        {
            let isRun = Lines[i] % 10 == line or Lines[i] / 10 == line
            let place = Format.toString("failed=0 name=t.swg:%\n", line)
            Swag.require(Utf8.contains(bytes, place.toString()) == isRun, actual.toString())
        }

        let isEmpty = Lines[i] == 0
        Swag.require(Utf8.contains(bytes, "error[cmd_err_test_filter_no_match]: ") == isEmpty, actual.toString())
        Swag.require(Utf8.contains(bytes, isEmpty ? "exit 1\n" : "exit 0\n") or isEmpty and Utf8.contains(bytes, "exit 5\n"), actual.toString())
    }
}

// A module of a workspace can have no test that the filters keep, but not all of them.
#test
{
    var work: DriverWorkspace
    const Setup = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
    work.add("w/modules/a/module.swg", Setup)
    work.add("w/modules/a/src/a.swg", "#main {}\n#[Swag.TestTag(\"slow\")]\n#test { Swag.require(true) }\n")
    work.add("w/modules/b/module.swg", Setup)
    work.add("w/modules/b/src/b.swg", "#main {}\n")
    for item in [("", true), (" --test-tag slow", true), (" --test-tag none", false), (" -m b --test-tag slow", false), (" -m b", true)]
    {
        let actual = work.run(Format.toString("test -w w%", item.item0))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "error[cmd_err_test_filter_no_match]: ") != item.item1, actual.toString())
        Swag.require(Utf8.contains(bytes, item.item1 ? "\nexit 0\n" : "\nexit 5\n"), actual.toString())
    }
}

// The arguments that make no command are refused before any source is read.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "")
    work.require("bogus", "error[cmd_err_invalid_command]: unknown command 'bogus'\nnote: available commands are 'syntax|sema|run|test|build|format|suite|doc|clean|smoke|new|fix|info|audit'\n")
    work.require("sema --bogus", "error[cmd_err_invalid_arg]: unknown command-line argument '--bogus'\nhelp: run 'help <command>' to list the options for the command\n")
    work.require("sema -f", "error[cmd_err_missing_arg_val]: argument '-f' is missing its value\nhelp: supply its value after the option\n")
    work.require("sema -f none.swg", "error[cmd_err_invalid_file]: cannot use file 'none.swg': path does not exist\nexit 1\n")
    work.require("sema -d . -ff nothing", "error[cmd_err_no_input]: no source input was selected\nhelp: check the input paths and any file filter\nexit 1\n")
}

// The number of threads changes no record.
#test
{
    var work: DriverWorkspace
    for i in 60
    {
        let last = i % 7 == 0 ? "+" : ""
        work.add(Format.toString("dir%/f%.swg", i % 4, i), Format.toString("func f%()->s32\n{\n    return % %\n}\n", i, i, last))
    }

    let expected = work.run("syntax -d . -j 1")
    Swag.require(Utf8.contains(cast([..] const u8, expected), "command error: syntax ., "), expected.toString())
    for workers in [2, 3, 8, 0]
    {
        for _ in 4
        {
            let actual = work.run(Format.toString("syntax -d . -j %", workers))
            Swag.require(actual == expected, actual.toString())
        }
    }
}

// A source of the suite can expect the program to stop. It is wrong when nothing stops it.
#test
{
    var work: DriverWorkspace
    let mark = String.join("// swc-expected", "-error@+1 {", "{safety_err_runtime}}\n")
    work.add("stops.swg", Format.toString("var n: u32\n#test {\n    let list = [1, 2]\n    n = 5\n    %    Swag.assert(list[n] == 1)\n}\n", mark))
    work.add("goes.swg", Format.toString("var n: u32\n#test {\n    let list = [1, 2]\n    n = 1\n    %    Swag.assert(list[n] == 2)\n}\n", mark))

    let actual = work.run("suite -d . -e interpreter -e jit")
    let bytes  = cast([..] const u8, actual)
    Swag.require(Utf8.contains(bytes, "source passed: stops.swg\n"), actual.toString())
    Swag.require(Utf8.contains(bytes, "source wrong: goes.swg:5:"), actual.toString())
    Swag.require(Utf8.contains(bytes, "expected 'safety_err_runtime' did not come\n"), actual.toString())
}

// The suite gives one line to each source, then counts the causes.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#test { Swag.require(1 + 1 == 2) }\n")
    work.add("b.swg", "#test { Swag.require(1 + 1 == 3) }\n")
    work.add("c.swg", "var x: s32 = foo\n")
    let actual = work.run("suite -d .")
    let bytes  = cast([..] const u8, actual)
    Swag.require(Utf8.contains(bytes, "source passed: a.swg\n"), actual.toString())
    Swag.require(Utf8.contains(bytes, "source wrong: b.swg:1:"), actual.toString())
    Swag.require(Utf8.contains(bytes, "source rejected: c.swg:1:14-17: sema_err_unknown_symbol: "), actual.toString())
    Swag.require(Utf8.contains(bytes, "suite error: 1 passed, 0 refused, 1 rejected, 1 wrong, 1 test\n"), actual.toString())
}

// The sources below a directory `sema` are only checked, but not those of a checkout that is itself in one.
#test
{
    var work: DriverWorkspace
    work.add("sema/all/good/a.swg", "#test { Swag.require(1 + 1 == 3) }\n")
    work.add("sema/all/sema/a.swg", "#test { Swag.require(1 + 1 == 3) }\n")
    let whole = work.directory
    defer work.directory = whole
    work.directory = Path.combine(whole, "sema")
    let run     = work.run("suite -d all/good")
    let checked = work.run("suite -d all/sema")
    Swag.require(Utf8.contains(cast([..] const u8, run), "1 wrong"), run.toString())
    Swag.require(Utf8.contains(cast([..] const u8, checked), "1 passed"), checked.toString())
}

// The format command writes the canonical layout, and leaves alone what it cannot parse or must not see.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func f() {}\n")
    work.add("b.swg", "func   g( ) {}\n")
    work.add("bad.swg", "for }\n")
    work.add(".hidden/h.swg", "func   h( ) {}\n")
    const Wrong = "error[cmd_err_format_failed]: cannot format 'bad.swg:1:1': the source does not parse\nformat error\ncommand error: format ., 1 error\nexit 5\n"
    work.require("format -d . -dr", Wrong)
    Swag.require(work.text("b.swg") == "func   g( ) {}\n")
    work.require("format -d . --style preserve", "format ok: 3 files, 1 parse-error file\ncommand ok: format .\nexit 0\n")
    work.require("format -d .", Wrong)
    Swag.require(work.text("b.swg") == "func g() {}\n")
    Swag.require(work.text("bad.swg") == "for }\n")
    Swag.require(work.text(".hidden/h.swg") == "func   h( ) {}\n")
    work.require("format -d .", Wrong)

    // A directory whose layout is kept can hold sources that are wrong on purpose.
    work.add(".swc-format", "style = preserve\n")
    work.require("format -d .", "format ok: 3 files, 1 parse-error file\ncommand ok: format .\nexit 0\n")
}

// A `.swc-format` file changes the options of the directories above it.
#test
{
    var work: DriverWorkspace
    let text = "func f()\n{\nlet a = 1\n}\n"
    work.add(".swc-format", "indent-width = 2\n")
    work.add("x.swg", text)
    work.add("sub/.swc-format", "end-of-line-style = crlf\n")
    work.add("sub/y.swg", text)
    work.add("other/.swc-format", "indent-width = 3\n")
    work.add("other/deep/z.swg", text)
    work.require("format -d .", "format ok: 3 files, 3 rewritten files\ncommand ok: format .\nexit 0\n")
    Swag.require(work.text("x.swg") == "func f()\n{\n  let a = 1\n}\n")
    Swag.require(work.text("sub/y.swg") == "func f()\r\n{\r\n  let a = 1\r\n}\r\n")
    Swag.require(work.text("other/deep/z.swg") == "func f()\n{\n   let a = 1\n}\n")

    // A wrong file stops the command before it writes anything.
    work.add("x.swg", text)
    work.add("sub/.swc-format", "indent-width = 2\nnope = 1\n")
    work.require("format -d .", "error[cmd_err_config_invalid_entry]: cannot apply config entry at 'sub/.swc-format:2': unknown option\nformat error\ncommand error: format ., 1 error\nexit 5\n")
    Swag.require(work.text("x.swg") == text)
}
