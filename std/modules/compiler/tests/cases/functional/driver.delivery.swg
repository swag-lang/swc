#global private

using Core

// A normal Release test runs the assertion. The delivered program and its native delivery test erase it.
#test
{
    var work: DriverWorkspace
    work.add("effects.swg", """
        var initialized = false

        func initialize()->bool
        {
            initialized = true
            return true
        }

        func prepare()
        {
            Swag.assert(initialize())
        }

        #main
        {
            prepare()
            Swag.print(initialized ? "ready\\n" : "uninitialized\\n")
        }

        #test
        {
            prepare()
            Swag.require(initialized, "initialization was elided")
        }

        """)
    work.require("run -f effects.swg -bc release --engine native -s", "uninitialized\nexit 0\n")
    let normal = work.run("test -f effects.swg -bc release --no-test-jit")
    Swag.require(Utf8.contains(normal, "test ok: 1 passed") and Utf8.endsWith(normal, "exit 0\n"), normal)

    let release = work.run("test -f effects.swg -bc release --delivery --test-file effects.swg")
    Swag.require(Utf8.contains(release, "optimization=O2, safety=0x0000, assertions=off") and
                 Utf8.contains(release, "initialization was elided") and
                 Utf8.endsWith(release, "exit 5\n"),
                 release)
    let artifact = #os == .Windows ? ".output/effects.test.exe" : ".output/effects.test"
    Swag.require(work.has(artifact))

    let safe = work.run("test -f effects.swg -bc release-safe --delivery --test-file effects.swg")
    Swag.require(Utf8.contains(safe, "optimization=O2, safety=0xFFFF, assertions=on") and
                 Utf8.contains(safe, "run ok: native") and
                 not Utf8.contains(safe, "jit ok:") and
                 Utf8.endsWith(safe, "exit 0\n"),
                 safe)
}

// The native test picks up the setup's overrides, and both test-verdict intrinsics still run.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", """
        #run
        {
            let cfg = unwrap Swag.compiler().getBuildCfg()
            cfg.backendKind = .SharedLibrary
            if #command == Swag.CompilerCommand.Test
            {
                cfg.safetyGuards = .All
                cfg.backend.optimLevel = .O2
            }
            else
            {
                cfg.safetyGuards = .BoundCheck
                cfg.backend.optimLevel = .O0
            }
        }

        """)
    work.add("m/src/lib.swg", "public func value()->s32 => 7\n")
    work.add("m/tests/case.swg", """
        #global if #command == Swag.CompilerCommand.Test

        #test
        {
            Swag.check(value() != 7, "check still runs")
            Swag.require(false, "require still runs")
        }

        """)
    let changed = work.run("test --module m -bc release-safe --delivery")
    Swag.require(Utf8.contains(changed, "optimization=O0, safety=0x0001, assertions=off") and
                 Utf8.contains(changed, "check still runs") and
                 Utf8.contains(changed, "require still runs") and
                 Utf8.endsWith(changed, "exit 5\n"),
                 changed)
    let artifact = #os == .Windows ? ".output/m.test.exe" : ".output/m.test"
    Swag.require(work.has(artifact))

    let override = work.run("test --module m -bc release-safe --delivery -O 1")
    Swag.require(Utf8.contains(override, "optimization=O1, safety=0x0001, assertions=off"), override)
}

// A delivery check cannot stop before native execution or succeed with an empty selection.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#test { Swag.require(true) }\n")
    for conflict in ["--check-only", "--no-output", "--no-test-native"]
    {
        let output = work.run(String.join("test -f a.swg --delivery ", conflict))
        Swag.require(Utf8.contains(output, "error[cmd_err_conflicting_arg]") and
                     Utf8.contains(output, conflict) and
                     Utf8.endsWith(output, "exit 1\n"),
                     output)
    }

    let engine = work.run("test -f a.swg --delivery --engine jit")
    Swag.require(Utf8.contains(engine, "'--delivery' needs the native engine") and Utf8.endsWith(engine, "exit 1\n"), engine)
    let missing = work.run("test -f a.swg --delivery --test-file missing.swg")
    Swag.require(Utf8.contains(missing, "error[cmd_err_test_filter_no_match]") and Utf8.endsWith(missing, "exit 5\n"), missing)
}
