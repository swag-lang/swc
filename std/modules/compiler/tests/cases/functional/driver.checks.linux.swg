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
    let caught = Swag.catchPanic(func||() { Swag.check(false, "inside")
        Swag.require(false, "caught") })
    Swag.print("goes on ", caught.message(), "\\n")
    }
    #test { Swag.print("other\\n") }
    #test { inner(1) }
    func bare(k: s32, loc = #callerlocation) { Swag.require(k == 2, loc: loc) }
    #test { bare(2)
        bare(1) }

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
            "other\n[swag.test] event=pass executed=2 failed=1 name=t.swg:14\n",
            "\nt.swg:15:9-14: error[sema_err_assert_failed]: assertion does not hold: text of it\n",
            "\nt.swg:18:5-9: error[sema_err_assert_failed]: assertion does not hold\n",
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
        "other\n[swag.test] event=pass executed=2 failed=1 name=t.swg:14\n",
        "[swag.test] event=fail executed=3 failed=2 name=t.swg:15\n[swag.test] executed=3 failed=2\n",
        "t.swg:7:6: error: check does not hold: a == 4\n",
        "t.swg:9:6: error: check does not hold: second\n",
        "t.swg:10:46: error: check does not hold: inside\n",
        "t.swg:15:9: error: assertion does not hold: text of it\n",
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
        func deep(n: u64)->u64 { var a: [64] u64
            a[n & 63] = n
            return deep(n + 1) + a[n & 31] }
        #test { let r = Swag.catchPanic(func||() { Swag.print(deep(1)) })
            Swag.print(r.message()) }
        #test { Swag.require(false, "second") }
        #test { let r = Swag.catchPanic(func||() { Swag.require(false, "x") })
            Swag.require(r.message() == "x") }

        """)
    let actual = work.run("test -f t.swg --engine jit")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "t.swg:8:14-21: error[sema_err_assert_failed]: assertion does not hold: second\n"), actual.toString())
    Swag.require(Utf8.contains(cast([..] const u8, actual), "1 passed, 2 did not pass"), actual.toString())
}

// Outside a test, a check that does not hold ends the program, at compile time too.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { Swag.check(1 == 2, \"never\")\n    Swag.print(\"after\") }\n")
    work.add("b.swg", "const X = #run { Swag.check(1 == 2)\n    return 3 }\n#main { Swag.print(X) }\n")
    work.add("c.swg", "const X = #run { Swag.require(1 == 2, \"never\")\n    return 3 }\n#main { Swag.print(X) }\n")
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
    work.add("t.swg", "#test { Swag.check(false, \"expected\")\n    Swag.require(Swag.g_TestFailed)\n    Swag.g_TestFailed = false }\n#test { Swag.check(false, \"kept\", loc: #location(two)) }\nfunc two() {}\n")
    for engine in ["interpreter", "jit", "native"]
    {
        let actual = work.run(Format.toString("test -f t.swg -od out --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "event=pass executed=1 failed=0 name=t.swg:1\n") and Utf8.contains(bytes, "1 passed, 1 did not pass"), actual.toString())
        Swag.require(Utf8.contains(bytes, "t.swg:5:6"), actual.toString())
    }
}

// It can also clear the one of a check that fails in a module that the program imports, which is checked before the tests.
#test
{
    var work: DriverWorkspace
    work.add("app/module.swg", "#import(\"lib\", location: \"../modules\")\n#run {}\n")
    work.add("app/src/app.swg", "func two()->s32 => 2\n")
    work.add("app/tests/app.swg", "#test { Lib.miss()\n    Swag.require(Swag.g_TestFailed)\n    Swag.g_TestFailed = false }\n#test { Lib.miss() }\n")
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", "var g_Asks: bool\n#init { if g_Asks { miss() } }\npublic func miss() { Swag.check(false, \"expected\") }\n")
    for engine in ["jit", "native"]
    {
        let actual = work.run(Format.toString("test --module app -od out --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "event=pass executed=1 failed=0 name=app.swg:1\n") and Utf8.contains(bytes, "1 passed, 1 did not pass"), actual.toString())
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

// The configuration chooses the check of the writes to a value that a call uses. The code of this check does not hide
// what the analysis of the views knows of the other instructions.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", """

        #assert(#safety(Swag.SafetyWhat.ValueBorrow) == (#cfg != "release"))
        var drops: s32
        struct Pair { first, second, third: u64 }
        #[Swag.NoInline] func read(pair: Pair, other: *Pair)->u64 { other.first = 5
            return pair.first }

        struct V { value: s32, buffer: maybe *s32 }
        impl V { mtd opPostCopy() { .buffer = ref .value }
            mtd opDrop() { drops += 1 }
            mtd opPostMove() { .buffer = ref .value } }
        struct S { a, b: s32, value: V }
        struct R { source: V, stage: V, settings: S }
        func mk()->V { var r: V = {42}
            r.buffer = ref r.value
            return r }
        func ms()->S => {a: 1, b: 2, value: mk()}
        func mr()->R => {source: mk(), stage: mk(), settings: ms()}
        #main
        {
        drops = 0
        let settings = mr().settings
        Swag.print(settings.value.value, " ")
        var pair = Pair{1, 2, 3}
        Swag.print(read(pair, ref pair))
        }

        """)
    for configuration in ["devmode", "release"]
    {
        let actual   = work.run(Format.toString("run -f t.swg -bc %", configuration))
        let bytes    = cast([..] const u8, actual)
        let isLooked = configuration == "devmode"
        Swag.require(Utf8.contains(bytes, "42 ") and not Utf8.contains(bytes, "sanity_err"), actual.toString())
        Swag.require(Utf8.contains(bytes, "command ok") != isLooked, actual.toString())
    }
}

// The condition of an assertion can have its name, and come after the message.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main { let a = 1\n    Swag.assert(value: a == 1)\n    Swag.require(message: \"m\", value: a == 1)\n    Swag.assert(value: a == 2) }")
    work.add("b.swg", "#main { Swag.assert(true, text: \"m\") }")
    work.add("c.swg", "#main { Swag.require(message: \"m\") }")
    for item in [
        ("a", "a.swg:4:10-16: error[sema_err_assert_failed]: assertion does not hold: a == 2\n"),
        ("b", "error[sema_err_named_argument_unknown]: unknown named argument 'text' in call to 'assert'\n"),
        ("c", "error[sema_err_too_few_arguments]: call to 'require' is missing required parameter 'value'\n")]
    {
        let actual = work.run(Format.toString("run -f %.swg", item.item0))
        Swag.require(Utf8.contains(cast([..] const u8, actual), item.item1), actual.toString())
    }
}
