#global #[Swag.StrictSafety]
#global private

using Core

// Module audits count active setup, production and test files separately.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/m/module.swg", "#global #[Swag.StrictSafety]\nfunc setupSource() {}\n")
    work.add("w/modules/m/src/build.swg", """
        #global if #command == Swag.CompilerCommand.Build
        #global #[Swag.StrictSafety]
        #[Swag.Trusted("Build source")]
        func buildSource() {}

        """)
    work.add("w/modules/m/src/common.swg", "func commonSource() {}\n")
    work.add("w/modules/m/tests/common.swg", """
        #global if #command == Swag.CompilerCommand.Test
        #global #[Swag.StrictSafety]
        #[Swag.Trusted("Test source")]
        func commonTestSource() {}
        #test { Swag.require(false, "An audit reads syntax only") }

        """)
    work.add("w/modules/m/tests/linux.swg", """
        #global if #os == Swag.TargetOs.Linux
        #[Swag.Trusted("Linux test source")]
        func linuxTestSource() {}

        """)
    work.add("w/modules/m/tests/windows.swg", """
        #global if #os == Swag.TargetOs.Windows
        #[Swag.Trusted("Windows test source")]
        func windowsTestSource() {}

        """)

    const BuildRecords = """
        syntax ok: 3 files
        trusted block: w/modules/m/src/build.swg:3:3: "Build source"
        audit files ok: setup 1/1 strict, production 1/2 strict, tests 0/0 strict
        audit ok: 3 files, 2 strict, 1 trusted block, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
        command ok: audit m
        exit 0

        """
    work.require("audit --module w/modules/m --os linux", BuildRecords)
    work.require("audit --module w/modules/m --os linux --include-tests --no-include-tests", BuildRecords)
    work.require("audit --module w/modules/m --os linux --include-tests",
                 """
                     syntax ok: 6 files
                     trusted block: w/modules/m/tests/common.swg:3:3: "Test source"
                     trusted block: w/modules/m/tests/linux.swg:2:3: "Linux test source"
                     audit files ok: setup 1/1 strict, production 0/1 strict, tests 1/2 strict
                     audit ok: 4 files, 2 strict, 2 trusted blocks, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
                     command ok: audit m
                     exit 0

                     """)
    work.require("audit --workspace w -m m --os windows --include-tests",
                 """
                     syntax ok: 6 files
                     trusted block: w/modules/m/tests/common.swg:3:3: "Test source"
                     trusted block: w/modules/m/tests/windows.swg:2:3: "Windows test source"
                     audit files ok: setup 1/1 strict, production 0/1 strict, tests 1/2 strict
                     audit ok: 4 files, 2 strict, 2 trusted blocks, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
                     module ok: m, 6 files
                     workspace ok: w [m], 1 module
                     command ok: audit w [m]
                     exit 0

                     """)
}

// The module setup uses the same target and source mode when it orders workspace modules.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/app/module.swg", """
        #global if #command == Swag.CompilerCommand.Test
        #import("needed")

        """)
    work.add("w/modules/app/src/app.swg", "func appSource() {}\n")
    work.add("w/modules/needed/module.swg", "")
    work.add("w/modules/needed/src/needed.swg", "func neededSource() {}\n")

    let production = work.run("audit --workspace w -m app --os linux")
    Swag.require(Utf8.contains(cast([..] const u8, production), "workspace ok: w [app], 1 module\n"), production.toString())
    let tests = work.run("audit --workspace w -m app --os linux --include-tests")
    Swag.require(Utf8.contains(cast([..] const u8, tests), "workspace ok: w [app], 2 modules\n"), tests.toString())

    work.add("w/modules/app/module.swg", """
        #global if #os == Swag.TargetOs.Windows
        #import("needed")

        """)
    for suffix in ["", " --include-tests"]
    {
        let linux = work.run(String.join("audit --workspace w -m app --os linux", suffix))
        Swag.require(Utf8.contains(cast([..] const u8, linux), "workspace ok: w [app], 1 module\n"), linux.toString())
        let windows = work.run(String.join("audit --workspace w -m app --os windows", suffix))
        Swag.require(Utf8.contains(cast([..] const u8, windows), "workspace ok: w [app], 2 modules\n"), windows.toString())
    }
}

// The dry run names the same test inputs as the audit.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", "")
    work.add("m/src/main.swg", "func mainSource() {}\n")
    work.add("m/tests/cases/auditcase.swg", "#test {}\n")

    let plan = work.run("audit --module m --dry-run")
    Swag.require(not Utf8.contains(cast([..] const u8, plan), "auditcase.swg"), plan.toString())
    let planWithTests = work.run("audit --module m --dry-run --include-tests")
    Swag.require(Utf8.contains(cast([..] const u8, planWithTests), "auditcase.swg"), planWithTests.toString())
}

// An explicitly selected setup contributes to the setup count under its actual name.
#test
{
    var work: DriverWorkspace
    work.add("m/config.swg", "#global #[Swag.StrictSafety]\n")
    work.add("m/src/main.swg", "func mainSource() {}\n")

    let audit = work.run("audit --module m --module-file m/config.swg --file src/main.swg")
    Swag.require(Utf8.contains(cast([..] const u8, audit),
                               "audit files ok: setup 1/1 strict, production 0/1 strict, tests 0/0 strict\n"),
                 audit.toString())
}
