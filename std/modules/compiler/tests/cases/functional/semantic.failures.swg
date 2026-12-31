#global #[Swag.StrictSafety]
using Core

// Functions that can fail.

#test
{
    let source =
        """
            struct E { using base: Swag.BaseError
             code: s32 }
            func f(x: s32)->s32 fail { if x < 0 { fail E{base: Swag.BaseError{"neg"}, code: x} }
             return x * 2 }
            #main { let a = catch f(4) orelse 0
             let b = catch f(-1) orelse 9
             Swag.print(a, " ", b) }
            """
    expectOutput(source, "8 9")
}

#test
{
    let source =
        """
            func f(x: s32) fail { if x < 0 { fail 42_s32 }
             Swag.print("ok") }
            #main { catch f(1)
             catch f(-1) { Swag.print("H") }
             catch f(-1) as e { Swag.print(e is s32, e is s64, assume cast(s32, e)) } }
            """
    expectOutput(source, "okHtruefalse42")
}

#test
{
    let source =
        """
            #main { catch { fail 42_s32 } as e { Swag.print(assume cast(s32, e)) }
             catch { fail 1.5 } as e { Swag.print(assume cast(f32, e)) }
             catch { fail 3 } as e { Swag.print(e is s32) }
             catch { fail "txt" } as e { Swag.print(assume cast(string, e)) }
             catch { fail true } as e { Swag.print(assume cast(bool, e)) } }
            """
    expectOutput(source, "421.50000000truetxttrue")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var s = 0
             for i in 5_u32 { let v = catch f(2 - i) { continue }
              s += v }
             for i in 5_u32 { let v = catch f(2 - i) { break }
              s += v * 10 }
             Swag.print(s) }
            """
    expectTrap(source, .Overflow, 4, 37)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { defer Swag.print("d")
             if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { defer Swag.print("g")
             let v = try f(x)
             defer Swag.print("h")
             return v }
            #main { Swag.print(catch g(1) orelse 7, " ")
             Swag.print(catch g(-1) orelse 7) }
            """
    expectOutput(source, "dhg1 dg7")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { defer #fail Swag.print("F")
             defer #nofail Swag.print("N")
             defer Swag.print("A")
             return try f(x) }
            #main { Swag.print(catch g(1) orelse 7, " ")
             Swag.print(catch g(-1) orelse 7) }
            """
    expectOutput(source, "AN1 AF7")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { catch { let a = try f(1)
              Swag.print(a)
              let b = try f(-1)
              Swag.print(b) } as e { Swag.print("E", assume cast(s32, e)) }
             Swag.print("Z") }
            """
    expectOutput(source, "1E-1Z")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { Swag.print(expect f(3))
             Swag.print(assume f(4))
             Swag.print(expect f(-3)) }
            """
    expectUncaught(source, "[[s32]]", 5, 13)
}

#test
{
    let source =
        """#main { fail 3 }"""
    expectTrap(source, .Uncaught, 1, 9)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { discard catch f(x)
             discard try f(x)
             return 1 }
            #main { Swag.print(catch g(-3) orelse 5, catch g(3) orelse 5) }
            """
    expectOutput(source, "51")
}

#test
{
    let source =
        """
            struct P { a, b, c: s64 }
            func f(x: s32)->P fail { if x < 0 { fail x }
             return P{1, 2, 3} }
            #main { let p = catch f(1) orelse P{4, 5, 6}
             let q = catch f(-1) orelse {7, 8, 9}
             Swag.print(p.a, p.c, q.a, q.c, (expect f(2)).b) }
            """
    expectOutput(source, "13792")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var err: Swag.Error
             let v = catch f(-7) into err orelse 3
             Swag.print(v, err.isEmpty(), assume cast(s32, err.value()))
             let w = catch f(7) into err orelse 3
             Swag.print(w, err.isEmpty(), err.value() == null) }
            """
    expectOutput(source, "3false-77truetrue")
}

#test
{
    let source =
        """
            struct E { using base: Swag.BaseError
             code: s32 }
            #main { catch { fail E{{"m"}, 4} } as e { Swag.print(e is Swag.BaseError, e is E, e is s32)
             if e is Swag.BaseError as b { Swag.print(unwrap b.message) } } }
            """
    expectOutput(source, "truetruefalsem")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #[Swag.Propagate]
            func g(x: s32)->s32 fail { let a = f(x)
             return a + f(1) }
            #main { Swag.print(catch g(2) orelse 5, catch g(-2) orelse 5) }
            """
    expectOutput(source, "35")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g()->s32 fail { defer discard try f(1)
             return 3 }
            #main { Swag.print(catch g() orelse 1) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { try { if x < 0 { fail x } }
             return x }
            #main { Swag.print(catch f(3) orelse 1, catch f(-3) orelse 1) }
            """
    expectOutput(source, "31")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var x = 5
             x = catch f(-3) orelse x + 1
             Swag.print(x)
             var a: [2] s32 = [1, 2]
             a[1] = catch f(8) orelse 1
             a[0] += catch f(8) orelse 1
             Swag.print(a[0], a[1]) }
            """
    expectOutput(source, "698")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 { catch { return try f(x) }
             return 99 }
            #main { Swag.print(g(1), g(-1)) }
            """
    expectOutput(source, "199")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { discard try f(1)
             Swag.print("a") }
            """
    expectOutput(source, "a")
}

#test
{
    let source =
        """
            func f(x: s32)->bool fail { if x < 0 { fail x }
             return x == 1 }
            #main { if catch f(1) orelse false { Swag.print("a") }
             if (catch f(-1) orelse false) or (catch f(1) orelse false) { Swag.print("b") }
             while catch f(2) orelse true { Swag.print("c")
              break } }
            """
    expectOutput(source, "ab")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { defer Swag.print("c")
             defer { Swag.print("b")
              fail 82 }
             discard try f(x)
             return 99 }
            func h() fail { defer Swag.print("3")
             defer #fail { Swag.print("2")
              fail 84 }
             Swag.print("1")
             fail 83 }
            #main { Swag.print(catch g(1) as e orelse assume cast(s32, e))
             Swag.print(catch g(-1) as e orelse assume cast(s32, e))
             catch h() as e { Swag.print(assume cast(s32, e)) } }
            """
    expectOutput(source, "bc82bc8212384")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { defer discard try f(5)
             return try f(x) }
            #main { Swag.print(catch g(1) as e orelse assume cast(s32, e))
             Swag.print(catch g(-1) as e orelse assume cast(s32, e)) }
            """
    expectOutput(source, "1-1")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { expect { var x = try f(3)
              let y = try f(4) }
             x += y
             Swag.print(x) }
            """
    expectOutput(source, "7")
}

#test
{
    let source =
        """
            func f(x: maybe *s32)->s32 => deref assume cast(*s32, x)
            func g(x: maybe *s32)->s32 fail => deref try cast(*s32, x)
            #main { var v = 5
             Swag.print(f(ref v), catch g(ref v) orelse 1, catch g(null) orelse 2) }
            """
    expectOutput(source, "552")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { y: s32
             using a: A }
            struct C { z: s32
             using b: B }
            #main { catch { fail C{1, {2, {3}}} } as e { Swag.print(e is A, e is B, e is C, (assume cast(A, e)).x, (assume cast(*const B, e)).y)
             let m = catch cast(maybe *const s32, e) orelse null
             Swag.print(m == null) } }
            """
    expectOutput(source, "truetruetrue32true")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var p: maybe *const s32 = null
             let q = 5
             catch { p = ref q
              discard try f(-1) }
             Swag.print(p == null) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g()->s32 { return catch f(-3) { return 8 } }
            func h()->s32 { catch { discard try f(-1)
              return 1 } as e { return assume cast(s32, e) } }
            #main { Swag.print(g(), h()) }
            """
    expectOutput(source, "8-1")
}

#test
{
    let source =
        """
            func f(x: s32)->string fail { if x < 0 { fail x }
             return "ab" }
            func g(x: s32)->(s32, string) fail => (x, try f(x))
            #main { let (a, b) = catch g(1) orelse (3, "z")
             let (c, d) = catch g(-1) orelse (3, "z")
             Swag.print(a, b, c, d) }
            """
    expectOutput(source, "1ab3z")
}

#test
{
    let source =
        """
            func f(n: s32)->s32 fail { if n == 0 { fail 5 }
             let r = catch f(n - 1) as e { fail assume cast(s32, e) + n }
             return r }
            #main { Swag.print(catch f(4) as e orelse assume cast(s32, e)) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            struct S { v: s32 }
            impl S { mtd get(n: s32)->s32 fail { if n > .v { fail n }
              .v += n
              return .v } }
            #main { var s = S{5}
             Swag.print(catch s.get(3) orelse 0, catch s.get(10) orelse 0, expect s.get(1)) }
            """
    expectOutput(source, "809")
}

#test
{
    let source =
        """
            #main { catch { fail 3 } as e { for i in 2 { Swag.print(e == null, i) } } }

            """
    expectOutput(source, "false0false1")
}

#test
{
    // No debugger looks at a program that the compiler runs.
    expectTrap("#main { Swag.print(1)\n    Swag.breakpoint()\n    Swag.print(2) }", .Breakpoint, 2, 10)
}

// The subject of a `with` is checked before its block.
#test
{
    let source =
        """
            struct P { a: s32 }
            struct S { p: maybe *P }
            #main { var s: S
                with s.p { .a = 4 } }

            """
    expectTrap(source, .NullAddress, 4, 11)
}

// A call that fails runs the deferred ones, which do not change that its result can be ignored.
#test
{
    let source =
        """
            struct Wrong { message: string }
            #[Swag.Discardable]
            func write(x: s32)->s32 fail { if x == 3 { fail Wrong{"no"} }
                return 1 }
            func remove(x: s32) fail { if x == 2 { fail Wrong{"no"} } }
            func go() fail
            {
                let n = 5
                defer discard catch remove(n)
                try write(n)
            }

            #main
            {
                expect go()
                Swag.print("done\\n")
            }
            """
    expectOutput(source, "done\n")
}

// A function that uses the type of a field that was refused lacks some of its blocks, and nothing is said of it.
#test
{
    let source =
        """
            struct C { s: maybe *H }
            impl C { mtd v()->s32 { return .s ? .s.value : 0 } }
            #main { var c: C
                Swag.print(c.v()) }
            """
    let expected =
        """1:22 sema_err_unknown_symbol: unknown name 'H'"""
    expectMessages(source, expected)
}

// An error that nothing handles stops the program with its type and its text, which can be long.
#test
{
    let source =
        """
            struct Mine { code: s32 }
            func work(k: s32)->s32 fail
            {
                if k == 1 { fail Mine{5} }
                if k == 2 { fail Swag.SystemError{"cannot open"} }
                if k == 3 { fail Swag.BaseError{"0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789"} }
                return k
            }
            #main
            {
                let first = Swag.catchPanic(func||() { discard expect work(1) })
                Swag.print(first.message(), "|")
                let second = Swag.catchPanic(func||()
                {
                    expect
                    {
                        discard try work(2)
                    }
                })
                Swag.print(second.message(), " ", second.loc.lineStart, "|")
                let third = Swag.catchPanic(func||() { discard expect work(3) })
                Swag.print(third.message(), "|", expect work(4))
            }
            """
    const Expected = "uncaught runtime error [[Mine]]|uncaught runtime error [[Swag.SystemError]] $ cannot open 15|"
    const Longest  = "uncaught runtime error [[Swag.BaseError]] $ 01234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567|4"
    expectCompiledOutput(source, String.join("", Expected, Longest).toString())
}

// A macro of another source can fail where the function around it has a `defer #fail`.
#test
{
    let checks = SourceFile.fromText("checks.swg", """
        func check(x: s32) fail { if x < 0 { fail x } }
        #[Swag.Macro]
        func checked(x: s32)->s32 fail { try check(x)
            return x }
        """)
    let user   = SourceFile.fromText("user.swg", """
        func first(x: s32)->s32 => ((x + 1) * 2 + (x + 3) * 4) - ((x + 5) * 6 + (x + 7) * 8)
        func second(x: s32)->s32 => ((x + 1) * 2 + (x + 3) * 4) - ((x + 5) * 6 + (x + 7) * 8)
        func run(x: s32)->s32 fail
        {
            var total = first(x) + second(x)
            defer #fail { total = 0 }
            total += try checked(x)
            return total
        }
        #main
        {
            discard Swag.getContext().errorAllocator
            discard catch run(1)
        }
        """)
    var one, two: SyntaxUnit
    one.parse(ref checks)
    two.parse(ref user)
    let program = lowerSources([LoweringSource{ref checks, ref one}, LoweringSource{ref user, ref two}])
    for ref item in two.diagnostics.items
    {
        Swag.require(false, item.message.toString())
    }

    Swag.require(program.errorCount == 0)
}
