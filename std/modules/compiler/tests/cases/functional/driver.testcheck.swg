#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    var work: DriverWorkspace
    work.add("selected.swg", """
        #global if #command == Swag.CompilerCommand.Test
        #global if #os == Swag.TargetOs.Windows
        #test { Swag.require(false) }

        """)
    let checked = work.run("test -f selected.swg --os windows --check-only")
    Swag.require(Utf8.contains(cast([..] const u8, checked), "check ok: 1 test\n"), checked)
    Swag.require(Utf8.endsWith(cast([..] const u8, checked), "\nexit 0\n"), checked)

    work.add("strict.swg", """
        #global if #os == Swag.TargetOs.Windows
        #global #[Swag.StrictSafety]
        var counter = 0
        #test { counter += 1 }

        """)
    let refused = work.run("test -f strict.swg --os windows --check-only")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "error[strict_err_unguarded_storage]"), refused)
    Swag.require(Utf8.endsWith(cast([..] const u8, refused), "\nexit 5\n"), refused)

    let other = #os == Swag.TargetOs.Windows ? "linux" : "windows"
    let command = Format.toString("test -f selected.swg --os %", other)
    let cannotRun = work.run(command)
    Swag.require(Utf8.contains(cast([..] const u8, cannotRun), "error[cmd_err_test_target]"), cannotRun)
    Swag.require(Utf8.endsWith(cast([..] const u8, cannotRun), "\nexit 1\n"), cannotRun)
}
