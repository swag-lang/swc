#global #[Swag.StrictSafety]
#global private

using Core

// A false invariant stops a normal Release test and a guarded delivery. An unguarded delivery continues.
#test
{
    var work: DriverWorkspace
    work.add("invariant.swg", """
        func verifyProgram()
        {
            Swag.assert(false, "delivery invariant failed")
        }

        #main
        {
            verifyProgram()
            Swag.print("continued\\n")
        }

        #test
        {
            verifyProgram()
            Swag.print("continued\\n")
        }

        """)
    work.require("run -f invariant.swg -bc release --engine native -s", "continued\nexit 0\n")
    let normal = work.run("test -f invariant.swg -bc release --no-test-jit")
    Swag.require(Utf8.contains(normal, "delivery invariant failed") and Utf8.endsWith(normal, "exit 5\n"), normal)

    let release = work.run("test -f invariant.swg -bc release --delivery --test-file invariant.swg")
    Swag.require(Utf8.contains(release, "optimization=O2, safety=0x0000, assertions=off") and
                 Utf8.contains(release, "continued") and
                 Utf8.endsWith(release, "exit 0\n"),
                 release)
    let artifact = #os == .Windows ? ".output/invariant.test.exe" : ".output/invariant.test"
    Swag.require(work.has(artifact))

    let safe = work.run("test -f invariant.swg -bc release-safe --delivery --test-file invariant.swg")
    Swag.require(Utf8.contains(safe, "optimization=O2, safety=0xFFFF, assertions=on") and
                 Utf8.contains(safe, "delivery invariant failed") and
                 not Utf8.contains(safe, "jit ok:") and
                 Utf8.endsWith(safe, "exit 5\n"),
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
    requirePart(override, "optimization=O1, safety=0x0001, assertions=off")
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
