#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Source = """
func inner(k: s32, loc = #callerlocation) { Swag.require(k == 2, "text of it", loc) }

#test
{
    let a = 3
    Swag.check(a == 4)
    Swag.check(a == 3, "no")
    Swag.check(a == 5, "second")
    let caught = Swag.catchPanic(func||() { Swag.check(false, "inside"); Swag.require(false, "caught") })
    Swag.print("goes on ", caught.message(), "\\n")
}
#test { Swag.print("other\\n") }
#test { inner(1) }
func bare(k: s32, loc = #callerlocation) { Swag.require(k == 2, loc: loc) }
#test { bare(2); bare(1) }
"""

// A check that does not hold leaves its test running, which fails at its end. An assertion ends it. Both say the
// text that they were given, or their condition, at the place that they were given.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", Source)
    for engine in ["interpreter", "jit"]
    {
        let actual = work.run(Format.toString("test -f t.swg --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        for expected in [
            "goes on caught\nt.swg:7:6-11: error[sema_err_check_failed]: check does not hold: a == 4\n",
            "\nt.swg:9:6-11: error[sema_err_check_failed]: check does not hold: second\n",
            "\nt.swg:10:46-51: error[sema_err_check_failed]: check does not hold: inside\n",
            "event=fail executed=1 failed=1 name=t.swg:4\n",
            "other\n[swag.test] event=pass executed=2 failed=1 name=t.swg:13\n",
            "\nt.swg:14:9-14: error[sema_err_assert_failed]: assertion does not hold: text of it\n",
            "\nt.swg:16:18-22: error[sema_err_assert_failed]: assertion does not hold\n",
            "1 passed, 3 did not pass"]
        {
            // An interpreter cannot come back to a `catchPanic`, and leaves this test to the other engine.
            Swag.require(engine == "interpreter" and Utf8.contains(cast([..] const u8, expected), "caught") or Utf8.contains(bytes, expected), actual.toString())
        }
    }

    // An executable stops at the first assertion: the next tests could wait for what the test held.
    let actual = work.run("test -f t.swg -od out -e native")
    let bytes  = cast([..] const u8, actual)
    for expected in [
        "goes on caught\n[swag.test] event=fail executed=1 failed=1 name=t.swg:4\n",
        "other\n[swag.test] event=pass executed=2 failed=1 name=t.swg:13\n",
        "[swag.test] event=fail executed=3 failed=2 name=t.swg:14\n[swag.test] executed=3 failed=2\n",
        "t.swg:7:6: error: check does not hold: a == 4\n",
        "t.swg:9:6: error: check does not hold: second\n",
        "t.swg:10:46: error: check does not hold: inside\n",
        "t.swg:14:9: error: assertion does not hold: text of it\n",
        "error[cmd_err_native_tests_failed]: generated executable 'out/t.test' result: 2 did not pass\n",
        "1 passed, 2 did not pass"]
    {
        Swag.require(Utf8.contains(bytes, expected), actual.toString())
    }
}

// A test that stops inside a `catchPanic` leaves nothing of it to the next ones.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", """
        #[Swag.NoInline]
        func deep(n: u64)->u64 { var a: [64] u64; a[n & 63] = n; return deep(n + 1) + a[n & 31] }
        #test { let r = Swag.catchPanic(func||() { Swag.print(deep(1)) }); Swag.print(r.message()) }
        #test { Swag.require(false, "second") }
        #test { let r = Swag.catchPanic(func||() { Swag.require(false, "x") }); Swag.require(r.message() == "x") }
        """)
    let actual = work.run("test -f t.swg --engine jit")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "t.swg:5:14-21: error[sema_err_assert_failed]: assertion does not hold: second\n"), actual.toString())
    Swag.require(Utf8.contains(cast([..] const u8, actual), "1 passed, 2 did not pass"), actual.toString())
}

// Outside a test, a check that does not hold ends the program, at compile time too.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { Swag.check(1 == 2, \"never\"); Swag.print(\"after\") }\n")
    work.add("b.swg", "const X = #run { Swag.check(1 == 2); return 3 }\n#main { Swag.print(X) }\n")
    work.add("c.swg", "const X = #run { Swag.require(1 == 2, \"never\"); return 3 }\n#main { Swag.print(X) }\n")
    const Expected: [3] [2] string = [
        ["a", "a.swg:1:14-19: error[sema_err_check_failed]: check does not hold: never\n"],
        ["b", "b.swg:1:23-28: error[sema_err_check_failed]: check does not hold: 1 == 2\n"],
        ["c", "c.swg:1:23-30: error[sema_err_assert_failed]: assertion does not hold: never\n"]]
    for item in Expected
    {
        let actual = work.run(Format.toString("run -f %.swg", item[0]))
        Swag.require(Utf8.contains(cast([..] const u8, actual), item[1]) and not Utf8.contains(cast([..] const u8, actual), "after\n"), actual.toString())
    }
}

// A test can clear the mark of a failed check, which then counts for nothing.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", "#test { Swag.check(false, \"expected\"); Swag.require(Swag.g_TestFailed); Swag.g_TestFailed = false }\n#test { Swag.check(false, \"kept\", loc: #location(two)) }\nfunc two() {}\n")
    for engine in ["interpreter", "jit", "native"]
    {
        let actual = work.run(Format.toString("test -f t.swg -od out --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "event=pass executed=1 failed=0 name=t.swg:1\n") and Utf8.contains(bytes, "1 passed, 1 did not pass"), actual.toString())
        Swag.require(Utf8.contains(bytes, "t.swg:3:6"), actual.toString())
    }
}

// An error that a source expects when it is compiled leaves its other tests in the file, and stops no other `#run`.
#test
{
    const Source = #raw """
        var first, second, last: s32
        late var place: *s32
        #[Swag.Safety(.Null, true)]
        func read()->s32
        {
            return deref place     // swc-expected-error {{safety_err_runtime}}
        }
        #run { first = 1 }
        #run
        {
            second = 2
            Swag.assert(first == 5)     // swc-expected-error {{sema_err_assert_failed}}
        }
        #run { last = first + 2 }
        #test { discard #run read() }
        #test { Swag.require(first == 1 and last == 3) }
        #test { Swag.require(last == 3) }
        """
    for config in ["devmode", "release"]
    {
        var work: DriverWorkspace
        work.add("t.swg", Source)
        let actual = work.run(Format.toString("test -f t.swg -od out -e native -bc %", config))
        Swag.require(Utf8.contains(cast([..] const u8, actual), "test ok: 2 passed"), actual.toString())
    }

    // The others still stop the build.
    var work: DriverWorkspace
    work.add("t.swg", "#run { Swag.assert(false) }\n#test {}\n")
    let actual = work.run("test -f t.swg -od out -e native")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "cannot build the program: assertion does not hold"), actual.toString())
}
