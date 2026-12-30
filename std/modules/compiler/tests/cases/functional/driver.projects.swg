#global private

using Core

// A new script or module runs as it is, and nothing that exists changes.
#test
{
    var work: DriverWorkspace
    work.add("keep.swgs", "1")
    work.require("new script", "Created:\n  Script: hello.swgs\n  Run: swc hello.swgs\n  Learn: swc help\ncommand ok: new hello.swgs\nexit 0\n")
    Swag.require(work.text("hello.swgs") == "#main\n{\n    Swag.print(\"Hello, world!\\n\")\n}\n")
    work.require("hello.swgs", "Hello, world!\nexit 0\n")
    work.require("new script keep", "error[cmd_err_new_target_exists]: cannot create 'keep.swgs': the path already exists\ncommand error: new keep.swgs, 1 error\nexit 4\n")
    work.require("new -s script a.swg", "error[cmd_err_new_kind_missing]: command 'new' needs 'script' or 'module'\n")
    work.require("new script a.swg", "error[cmd_err_new_script_extension]: script path 'a.swg' needs the '.swgs' extension\ncommand error: new a.swg, 1 error\nexit 4\n")
    discard work.run("new script a/b/c")
    Swag.require(work.text("keep.swgs") == "1" and work.text("a/b/c.swgs") == work.text("hello.swgs"))

    work.require("new module one",
                 "Created:\n  Workspace: one\n  Module: one/modules/one\n  Run: swc run --workspace one --workspace-module one\n  Learn: swc help\ncommand ok: new one\nexit 0\n")
    discard work.run("new module two --workspace one")
    work.require("new module two --workspace one", "error[cmd_err_new_target_exists]: cannot create 'one/modules/two': the path already exists\ncommand error: new one, 1 error\nexit 4\n")
    work.require("run -w one -m two -s", "Hello, world!\nexit 0\n")
}

// A starter uses the guarded optimized preset, and an explicit choice takes precedence.
#test
{
    var work = DriverWorkspace{options: {}}
    work.add("keep", "")
    discard work.run("new script hello")
    work.add("hello.swgs", String.join(work.text("hello.swgs"), "\n#run { Swag.print(#cfg, \"\\n\") }\n"))
    work.require("hello.swgs", "release-safe\nHello, world!\nexit 0\n")
    work.require("-bc release hello.swgs", "release\nHello, world!\nexit 0\n")

    discard work.run("new module project")
    work.add("project/modules/project/src/config.swg", "#run { Swag.print(#cfg, \"\\n\") }\n")
    work.require("run -w project -m project -s", "release-safe\nHello, world!\nexit 0\n")
    work.require("run -w project -m project -s -bc devmode", "devmode\nHello, world!\nexit 0\n")
}

// The arguments of `new` are checked before anything is written.
#test
{
    var work: DriverWorkspace
    work.add("a", "")
    work.require("new", "error[cmd_err_new_kind_missing]: command 'new' needs 'script' or 'module'\n")
    work.require("new modul", "error[cmd_err_new_kind_invalid]: command 'new' does not accept project kind 'modul'\nnote: accepted values are 'script|module'\nhelp: use 'module' instead\n")
    work.require("new module", "error[cmd_err_new_module_name_missing]: new module is missing its name\nhelp: write 'new module <name>'\n")
    work.require("new module 1a", "error[cmd_err_new_module_name_invalid]: module name '1a' needs to be a Swag identifier\ncommand error: new 1a, 1 error\nexit 4\n")
    work.require("new script b c", "error[cmd_err_new_unexpected_positional]: command 'new' does not accept positional argument 'c'\n")
    work.require("new script b --workspace w", "error[cmd_err_new_script_workspace]: new script does not accept '--workspace'\nexit 1\n")
    Swag.require(not work.has("b.swgs"))
}

// The place of an edit is counted in bytes, and those of one source apply together.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { let x: s32 = return }\n")
    let output = work.run("syntax -f a.swg")
    Swag.require(not Utf8.contains(cast([..] const u8, output), ": edit: "), output.toString())

    work.add("b.swg", "func a()\n{\n    let first = 1\n    let other = 2\n}\n")
    let digest = Driver.digestOf(cast([..] const u8, work.text("b.swg")))
    let first  = Format.toString("b.swg:3:9-14: edit: replace bytes 19-24 of source % with 'one'\n", digest)
    let other  = Format.toString("b.swg:4:9-14: edit: replace bytes 37-42 of source % with 'it's'\r\n", digest)
    work.add("out", Format.toString("sema error: 1 file\n%\n%\n%", other, first, first))
    work.require("fix --edits out --dry-run", "Would apply:\n  b.swg: 2 edits\ncommand ok: fix sources\nexit 0\n")
    Swag.require(Utf8.contains(cast([..] const u8, work.text("b.swg")), "first"))
    work.require("fix --edits out", "Applied:\n  b.swg: 2 edits\ncommand ok: fix sources\nexit 0\n")
    let expected = "func a()\n{\n    let one = 1\n    let it's = 2\n}\n"
    Swag.require(work.text("b.swg") == expected)

    // The source is no longer the one of the records.
    let again = work.run("fix --edits out -s")
    Swag.require(Utf8.contains(cast([..] const u8, again), "it changed since the compiler measured its edits") and Utf8.endsWith(cast([..] const u8, again), "exit 4\n"))
    Swag.require(work.text("b.swg") == expected)
}

// One wrong edit keeps every source as it was.
#test
{
    var work: DriverWorkspace
    const Text = "0123456789"
    work.add("a", Text)
    work.add("b", Text)
    let digest = Driver.digestOf(cast([..] const u8, Text))
    const Wrong = [
        {text: "b:1:1-2: edit: replace bytes 1-3 of source % with 'x'\nb:1:1-2: edit: replace bytes 2-4 of source % with 'y'\n", because: "two edits overlap"},
        {text: "b:1:1-2: edit: replace bytes 9-11 of source % with 'x%'\n",                                                      because: "an edit reaches past the end of the file"}]
    for wrong in Wrong
    {
        let records = Format.toString(wrong.text, digest, digest)
        work.add("out", Format.toString("a:1:1-2: edit: replace bytes 0-1 of source % with ''\n%", digest, records))
        let result = work.run("fix -s --edits out")
        Swag.require(Utf8.contains(cast([..] const u8, result), wrong.because) and Utf8.endsWith(cast([..] const u8, result), "exit 4\n"), result.toString())
        Swag.require(work.text("a") == Text and work.text("b") == Text)
    }

    work.require("fix", "error[cmd_err_fix_no_edits]: command 'fix' needs '--edits' or '--clauses'\nhelp: save the compiler output to a file and pass it as '--edits <file>'\nexit 1\n")
    work.add("out", "build ok: 3 functions\n")
    work.require("fix -s --edits out", "error[cmd_err_invalid_file]: cannot use file 'out': it holds no edit record\nhelp: save the compiler output that reports 'edit' lines\nexit 4\n")

    // Its text cannot be read back.
    work.add("out", Format.toString("a:1:1-2: edit: replace bytes 0-1 of source % with '\\x01'\nb:1:1-2: edit: replace bytes 1-1 of source % with '-'\n", digest, digest).toString())
    work.require("fix --edits out", "Applied:\n  b: 1 edit\n  Left out: 1 edit, whose text is not printable ASCII\ncommand ok: fix sources\nexit 0\n")
    Swag.require(work.text("a") == Text and work.text("b") == "0-123456789")
}

// A saved syntax report can migrate both old interface terminators and same-line separators.
#test
{
    var work: DriverWorkspace
    work.add("old.swg", "#[Swag.Foreign(\"provider\", \"first\")] func first()->s32;\nfunc next()->s32 { let n = 2; return n }\n")
    let report = work.run("syntax -f old.swg -s")
    work.add("out", report)
    work.require("fix --edits out", "Applied:\n  old.swg: 2 edits\ncommand ok: fix sources\nexit 0\n")
    Swag.require(work.text("old.swg") == "#[Swag.Foreign(\"provider\", \"first\")] func first()->s32\nfunc next()->s32 { let n = 2\n return n }\n")
    Swag.require(Utf8.endsWith(work.run("syntax -f old.swg -s").toString(), "exit 0\n"))
}

// Nested function types can put several closing parentheses at one byte.
#test
{
    var work: DriverWorkspace
    work.add("old.swg", "func factory()->func()->func() fail => callback\n")
    let report = work.run("syntax -f old.swg -s")
    work.add("out", report)
    work.require("fix --edits out", "Applied:\n  old.swg: 3 edits\ncommand ok: fix sources\nexit 0\n")
    Swag.require(work.text("old.swg") == "func factory()->(func()->(func() fail)) => callback\n")
    Swag.require(Utf8.endsWith(work.run("syntax -f old.swg -s").toString(), "exit 0\n"))
}

// The places of the compiler are shown without any source.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/a/module.swg", "#run {}\n")
    work.options.compiler = Path.combine(work.directory, "swag")
    let text    = work.run("info -w w -m a")
    var version = Format.toString("Swag compiler %.%.%", CompilerVersion, CompilerRevision, CompilerBuildNum)
    version.append(Driver.versionStamp(CompilerStamp))
    version.append("\nCompiler:\n")
    Swag.require(Utf8.startsWith(cast([..] const u8, text), version) and not Utf8.contains(cast([..] const u8, text), "%"))
    Swag.require(Driver.versionStamp("(a, b)") == " (a, b)" and
                 Driver.versionStamp("-dev (a, b)") == "-dev (a, b)" and
                 Driver.versionStamp("") == "")
    for expected in ["Swag compiler ", "\nCompiler:\n", "\nInstallation:\n", "\nCaches:\n", "\nProject:\n", "/modules [present]\n", "/.output/a [absent]\n", "\nEnvironment:\n", "clean --cache --dry-run"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, text), expected), expected)
    }

    Swag.require(Utf8.endsWith(cast([..] const u8, text), "exit 0\n") and not Utf8.contains(cast([..] const u8, text), "command ok"))
    work.require("info -w x", "error[cmd_err_invalid_folder]: cannot use folder 'x': path does not exist\nexit 1\n")
    work.require("info -m a", "error[cmd_err_workspace_module_requires_workspace]: argument '--workspace-module' needs '--workspace'\nexit 1\n")
}

// A note stays with its error when it shows another source, and what an operand is stays under the error.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { f(\"x\")\n    let r = 1 / 0 }\n")
    work.add("b.swg", "\nfunc f(value: s32) { discard value }\n")
    let output = work.run("sema -f a.swg -f b.swg")
    const Expected =
        """
            a.swg:1:11-14: error[sema_err_cannot_cast]: argument 1 for call to 'f' has type 'string', but parameter 'value' needs 's32'
                #main { f("x")
            b.swg:2:8-13: note: parameter 'value' of 'f' is declared here
                func f(value: s32) { discard value }
            a.swg:2:15-16: error[safety_err_division_zero]: division by zero
                let r = 1 / 0 }
                2:17-18: zero divisor is here

            """
    Swag.require(Utf8.startsWith(cast([..] const u8, output), Expected), output.toString())
}
