#global private

using Core

// Only what the compiler wrote goes away.
#test
{
    var work: DriverWorkspace
    work.add("w/.output/a/x", "12")
    work.add("w/.output/b/x", "1")
    work.add("w/.tmp/a/x", "")
    work.add("w/modules/a/module.swg", "#run {}\n")
    work.add("m/.output/x", "1")
    work.add("m/src/x.swg", "")
    work.add("out/x", "1")
    let all     = work.run("clean -w w -dr")
    let summary = "  Total: 3 files, 3 bytes\ncommand ok: clean w\nexit 0\n"
    Swag.require(Utf8.startsWith(cast([..] const u8, all), "Would remove:\n  Artifacts: ") and Utf8.endsWith(cast([..] const u8, all), summary), all.toString())
    Swag.require(work.has("w/.output/a/x"))

    discard work.run("clean -w w -m a")
    Swag.require(not work.has("w/.output/a/x") and not work.has("w/.tmp/a/x"))
    Swag.require(work.has("w/.output/b/x") and work.has("w/modules/a/module.swg"))
    work.require("clean -w w -m a", "Removed:\n  Nothing: no generated directory is left to remove\ncommand ok: clean w [a]\nexit 0\n")
    work.require("clean -s -w w -m ..", "error[cmd_err_new_module_name_invalid]: module name '..' needs to be a Swag identifier\nexit 1\n")

    work.require("clean -s -mf m -od out", "exit 0\n")
    Swag.require(not work.has("m/.output/x") and not work.has("out/x") and work.has("m/src/x.swg"))
}

// The code of the scripts and the results of the evaluations go away as a whole, or when no run used them for some days.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", "func work()->u32 { var x = 1_u32\nfor i in 100000_u32 { x = x * #wrap 31 + #wrap i }\nreturn x > 0 ? 1 : 0 }\n#main { Swag.print(#run work(), \"\\n\") }\n")
    work.add("compiler", "1")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    work.require("a.swgs", "1\nexit 0\n")
    Swag.require(Directory.exists(Path.combine(work.options.cacheDirectory, "evaluations")))
    work.require("clean -s --cache --cache-days 1", "exit 0\n")
    Swag.require(Directory.exists(work.options.cacheDirectory))
    work.require("clean -s --cache", "exit 0\n")
    Swag.require(not Directory.exists(work.options.cacheDirectory))
    work.require("clean", "error[cmd_err_clean_no_target]: command 'clean' needs '--workspace', '--module', or '--cache'\nexit 1\n")
}
