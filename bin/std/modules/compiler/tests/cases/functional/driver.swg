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
    work.add("t.swg", "#test\n{\n    var a: [2] s32\n    var i = 4; i += 1\n    Swag.require(a[i] == 0)\n}\n\n#test { Swag.require(true) }\n")
    for engine in ["jit", "interpreter"]
    {
        let actual = work.run(Format.toString("test -f t.swg -e %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "t.swg:5:20-21: error[safety_err_runtime]: index is outside the collection\n    Swag.require(a[i] == 0)\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "event=fail executed=1 failed=1 name=t.swg:1\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "event=pass executed=2 failed=1 name=t.swg:8\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "test error: 1 passed, 1 did not pass\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "exit 5\n"), actual.toString())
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

// The arguments that make no command are refused before any source is read.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "")
    work.require("bogus", "error[cmd_err_invalid_command]: unknown command 'bogus'\nnote: available commands are 'syntax|sema|run|test|build|format|suite'\n")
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
        for 4
        {
            let actual = work.run(Format.toString("syntax -d . -j %", workers))
            Swag.require(actual == expected, actual.toString())
        }
    }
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

// The format command lists the sources and leaves them as they are.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func f() {}\n")
    work.add("b.swg", "func   g( ) {}\n")
    work.require("format -d .", "b.swg: note: the layout is not the canonical one\nformat ok: 2 files, 1 to rewrite\ncommand ok: format .\nexit 0\n")
    let after = expect File.readAllText(Path.combine(work.directory, "b.swg"))
    Swag.require(after == "func   g( ) {}\n")
}
