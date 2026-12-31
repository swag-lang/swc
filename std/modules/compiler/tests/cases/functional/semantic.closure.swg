#global #[Swag.StrictSafety]
// Checks the closures: what they capture, how they are stored, and what they refuse.

// What a closure captures by value and by address.
#test
{
    let source =
        """
            struct S { a: s32 = 3 }
            func byRef(a: s32)->s32
            {
                let f = func|ref a|()->s32 { a += 1
                    return a }
                return f() * 10 + f()
            }

            func counter(n: s32)->(func||()->s32)
            {
                var k = n
                return func|var k|()->s32 { k += 1
                    return k }
            }

            #main
            {
                var k = 3
                let f = func|k|(x: s32)->s32 => x * k
                k = 5
                Swag.print(f(2), " ", #typeof(f).name, "\\n")
                let g: func||()->s32 = func|t = k + 1|()->s32 => t
                k = 0
                Swag.print(g(), byRef(1), "\\n")
                let a = counter(3)
                let b = counter(10)
                Swag.print(a(), a(), b(), a(), "\\n")
                var s: S
                let h = func|ref r = s.a|() { r += 1 }
                h()
                h()
                let i = func|s.a|()->s32 => a
                Swag.print(s.a, i(), "\\n")
                let j = func|var s|()->s32 { s.a += 1
                    return s.a }
                Swag.print(j(), j(), s.a, "\\n")
                let p = 3.5
                let q = "ab"
                let r = (1, "z")
                var u = 1_u8
                var v = 2_u64
                let m = func|p, q, r, u, v|() { Swag.print(p, q, r.item0, r.item1, u + v, "\\n") }
                m()
                var l: [3] s32 = [1, 2, 3]
                let n: [..] s32 = l
                let o = func|l, n|()->s32
                {
                    var result = 0
                    for e in l { result += e }
                    for e in n { result += e }
                    return result
                }
                l[0] = 9
                Swag.print(o(), "\\n")
                var w = 5
                let x = func|ref w|()
                {
                    let y = func|ref w|() { w *= 2 }
                    y()
                    w += 1
                }
                x()
                Swag.print(w, "\\n")
            }
            """
    expectOutput(source, "6 func||(x: s32)->s32\n623\n45116\n55\n675\n3.50000000ab1z3\n20\n11\n")
}

// Closures that are stored, passed, returned, compared and tested against null.
#test
{
    let source =
        """
            struct P { a, b, c: s64 }
            struct S
            {
                cb: maybe func||(s32)
                n:  s32
            }

            struct L!{T} { cb: maybe func||(T)->T }

            impl L
            {
                mtd go(v: T)->T
                {
                    if .cb { return .cb(v) }
                    return v
                }
            }

            func dbl(x: s32)->s32 => x * 2
            func once(f: func||()->s32)->s32 => f()
            func twice(f: func||()->s32)->s32 => once(f) + f()
            func hold!{T}(v: T)->(func||()->T) => func|v|() => v
            func map!{T, R}(v: T, f: func||(T)->R)->R => f(v)
            func same!{T}(v: T, f: func||(T)->T)->T => f(v)
            func find()->maybe (func||()->s32) { return null }

            #main
            {
                let k = 6
                Swag.print(twice(func|k|() => k), " ")
                var h: func||(s32)->s32 = ref dbl
                let plain: func(s32)->s32 = ref dbl
                Swag.print(h(4), " ")
                h = plain
                Swag.print(h(5), " ")
                h = func|k|(x) => x + k
                Swag.print(h(5), "\\n")
                var s: S
                var t = 0
                s.cb = func|ref t|(x) { t += x }
                if s.cb
                {
                    s.cb(4)
                    s.cb(5)
                }

                Swag.print(t, #sizeof(S), "\\n")
                var l: L!{s32}
                Swag.print(l.go(1))
                l.cb = func|k|(x) => x * k
                Swag.print(l.go(5), " ", hold(3)(), hold("a")(), "\\n")
                Swag.print(map(4_s32, func|k|(x) => cast(f64, x * k)), " ", same(4_s32, func|k|(x) => x * k), same(4_s32, func(x) => x), "\\n")
                let c = find()
                Swag.print(c == null)
                if let d = find() { Swag.print(d()) }
                let e = find() orelse func() => 8
                Swag.print(e(), "\\n")
                var f: func||()->s32 = func|k|() => k
                let g = f
                Swag.print(f == g, f != g)
                f = func() => 7
                Swag.print(f == g, "\\n")
                let i = t == 10 ? f : g
                Swag.print(i(), (t != 10 ? f : g)(), "\\n")
                let a: any = g
                Swag.print(a is func||()->s32, (assume cast(func||()->s32, a))(), "\\n")
                var all: [3] maybe (func||()->u64) = cast(maybe func||()->u64, null)
                for n in 0 until all.count { all[n] = func|n, k|()->u64 { return cast(u64, n + k) } }
                Swag.print(all[0]!(), all[1]!(), all[2]!(), "\\n")
                let two: [2] func||()->s32 = [func() => 1, func||() => 2]
                for one in two { Swag.print(one()) }
                let big: func||(p: P, q: f64, s: string)->P = func(p, q, s) => P{p.a, cast(s64, q), cast(s64, s.count)}
                let res = big(P{1, 2, 3}, 9.5, "four")
                Swag.print(" ", res.a, res.b, res.c, "\\n")
            }
            """
    expectOutput(source, "12 8 10 11\n980\n130 3a\n24.0 244\ntrue8\ntruefalsefalse\n67\ntrue6\n678\n12 194\n")
}

// Closures that can fail, with default values, a variable number of arguments, or a receiver.
#test
{
    let source =
        """
            struct R { base: s32 }

            impl R
            {
                mtd adder(offset: s32)->(func||(*R, s32)->s32)
                {
                    return mtd|offset|(value: s32)->s32 { return .base + offset + value }
                }

                mtd reader()->(func||()->s32) => func|me|() => me.base
                mtd next()->s32 { base += 1
                    return base }
            }

            func go(f: func||(s32)->s32 fail)->s32 fail => try f(3)

            #[Swag.Macro]
            func hold(v: s32)->s32
            {
                let f = func|ref v|() { v += 1 }
                f()
                return v
            }

            #main
            {
                let a = 7
                Swag.print(expect go(func(x) => x))
                Swag.print(catch go(func|a|(x) fail { if a == 7 { fail "x" }
                    return x }) orelse 8, "\\n")
                let f = func|a|(n: s32, b = 4)->s32 => n * b + a
                Swag.print(f(2), " ", f(2, 3), " ", f(b: 1, n: 9), "\\n")
                let g: func||(s32...)->u64 = func(x) => x.count
                Swag.print(g(1, 2, 3), "\\n")
                var r = R{7}
                let h = r.adder(3)
                let i = r.reader()
                Swag.print(h(ref r, 5), " ", i(), r.next(), i(), "\\n")
                var v = 4
                Swag.print(hold(v), v, "\\n")
            }
            """
    expectOutput(source, "38\n15 13 16\n3\n15 788\n54\n")
}

// What a closure cannot capture.
#test
{
    expectMessages("#main { var a = 1\n a += 1\nlet f: func||()->s32 = func() => a\n Swag.print(f()) }",
                   "3:34 sema_err_closure_capture_missing: closure does not capture outer variable 'a'; [help] capture it by value with 'func|a| ...', or use 'ref a' when the closure needs to modify the outer variable\n1:13 sema_note_capture_source_declared_here: outer-scope variable 'a' is declared here")
    expectMessages("#main { var a = 1\n a += 1\nlet f = func|b = 1|()->s32 => a + b\n Swag.print(f()) }",
                   "3:31 sema_err_closure_capture_missing: closure does not capture outer variable 'a'; [help] capture it by value with 'func|a| ...', or use 'ref a' when the closure needs to modify the outer variable\n1:13 sema_note_capture_source_declared_here: outer-scope variable 'a' is declared here")
    expectMessages("struct D { x = 1 }\nimpl D { mtd opDrop() {} }\n#main { var d: D\n let f = func|d|()->s32 => d.x\n Swag.print(f()) }",
                   "4:15 sema_err_closure_capture_lifecycle: cannot capture a value of type 'D' by value because it defines 'opDrop', 'opPostCopy', or 'opPostMove'; [help] take it with '#move', or capture it by reference with 'ref' if the source outlives the closure")
    expectMessages("#[Swag.NoCopy]\nstruct D { x = 1 }\n#main { var d: D\n let f = func|d|()->s32 => d.x\n Swag.print(f()) }",
                   "4:15 sema_err_closure_capture_nocopy: cannot capture a value of non-copyable type 'D'; [help] take it with '#move', or capture it by reference with 'ref' if the source outlives the closure")
    expectMessages("struct D { x: [17] s32 }\n#main { var d: D\n let f = func|d|()->s32 => d.x[0]\n Swag.print(f()) }",
                   "3:15 sema_err_closure_capture_too_large: closure capture of type 'D' exceeds the fixed capture buffer size of 64 bytes")
    expectMessages("#main { let a = 1\n let f = func|ref a|()->s32 => a\n Swag.print(f()) }",
                   "2:19 sema_err_closure_capture_let_by_ref: cannot capture 'let' variable 'a' by reference; [help] remove 'ref' to capture it by value, or declare it with 'var'")
    expectMessages("#main { var a = 1\n a += 1\nlet f = func|var ref a|() { a += 1 }\n f() }",
                   "3:22 sema_err_closure_capture_var_by_ref: capture 'a' is already writable because 'ref' captures the source variable itself; [help] remove 'var', or remove 'ref' to give the closure a writable copy")
    expectMessages("#main { var a = 1\n a += 1\nlet f = func|a, a|()->s32 => a\n Swag.print(f()) }",
                   "3:17 sema_err_closure_capture_duplicate: closure capture 'a' is specified more than once\n3:14 sema_note_previous_capture: previous capture of 'a' is here")
    expectMessages("#main { var a = 1\n a += 1\nlet f = func|a|()->s32 => 5\n Swag.print(f(), a) }",
                   "3:14 sema_err_unused_capture: unused closure capture 'a'; [help] remove it from the capture list")
    expectMessages("#main { let f = func|zz|()->s32 => 5\n Swag.print(f()) }",
                   "1:22 sema_err_unknown_symbol: unknown name 'zz'")
    expectMessages("func h() {}\n#main { let f = func|h|() { h() }\n f() }",
                   "2:22 sema_err_closure_capture_invalid: cannot capture 'h' because it is a function, not a variable from an outer scope")
    expectMessages("#main { const K = 4\n let f = func|K|()->s32 => K\n Swag.print(f()) }",
                   "2:15 sema_err_closure_capture_invalid: cannot capture 'K' because it is a constant, not a variable from an outer scope")
}

// What a closure cannot do.
#test
{
    expectMessages("#main { var a = 1\n a += 1\nlet f = func|a|()->s32 { a += 1\n return a }\n Swag.print(f()) }",
                   "3:26 sema_err_assign_to_capture: cannot assign to read-only capture 'a'; [help] capture it with 'func|var a|' to give the closure a writable copy, or with 'func|ref a|' to write the outer variable\n3:14 sema_note_capture_declared_here: capture 'a' is declared here")
    expectMessages("struct S { a = 1 }\n#main { var s: S\n let f = func|s|() { s = S{2} }\n f() }",
                   "3:22 sema_err_assign_to_capture: cannot assign to read-only capture 's'; [help] capture it with 'func|var s|' to give the closure a writable copy, or with 'func|ref s|' to write the outer variable\n3:15 sema_note_capture_declared_here: capture 's' is declared here")
    expectMessages("struct S { a = 1 }\nimpl S { mtd t()->s32 { let f = func|me|()->s32 => a + me.a\n return f() } }\n#main { var s: S\n Swag.print(s.t()) }",
                   "2:52 sema_err_instance_field_needs_receiver: instance field 'a' of 'S' needs a receiver, but this function literal has none; [help] capture the receiver with 'func|me|' and read 'me.a'")
    expectMessages("#main { var a = 1\n a += 1\nlet f: func()->s32 = func|a|()->s32 => a\n Swag.print(f()) }",
                   "3:22 sema_err_cannot_cast: 'f' needs 'func()->s32', but its initial value has type 'func||()->s32'")
    expectMessages("#main { var a = 1\n a += 1\nlet f: func||(s32)->s32 = func|a|(x: s64) => a\n Swag.print(f(1)) }",
                   "3:35 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'\n3:27 sema_err_cannot_cast: 'f' needs 'func||(s32)->s32', but its initial value has type 'func||(x: s64)->s32'")
    expectMessages("#main { var f: maybe func||()->s32\n f = null\n Swag.print(f()) }",
                   "3:13 sema_err_nullable_call: cannot call a 'maybe func||()->s32' value that can still be null; [help] test the function value against null before calling. Use '!' only when null would break an invariant")
    expectMessages("func f(x: mtd||(s32)) { discard x }\n#main { }",
                   "1:11 sema_err_not_supported: this function type is not supported yet by this compiler")
}

// An inline function that calls the closure it receives calls the one of its caller, not a copy of it,
// and a small struct that it hands on keeps its value.
#test
{
    expectOutput("""

        struct Small { a: s32 }
        struct Large { a, b, c: s32 }
        var small: Small
        var large: Large
        #[Swag.NoInline]
        func change(x: s32) { small.a += x
            large.a += x }
        #[Swag.NoInline]
        func readSmall(x: Small)->s32 { change(1)
            return x.a }
        #[Swag.NoInline]
        func readLarge(x: Large)->s32 => x.a + x.b + x.c
        #[Swag.Inline]
        func small1(x: Small)->s32 => readSmall(x)
        #[Swag.Inline]
        func small2(x: Small)->s32 { change(1)
            return x.a }
        #[Swag.Inline]
        func large1(x: Large)->s32 => readLarge(x) + readLarge(x)
        #[Swag.Inline]
        func once(f: func||()->s32)->s32 => f()
        #[Swag.Inline]
        func twice(f: func||()->s32)->s32 { discard f()
            return f() }

        #main
        {
        var k = 1
        k += 1
        let f = func|var k|()->s32 { k += 1
            return k }
        Swag.print(once(f), " ", once(f), " ", twice(f), " ", twice(f), " ")
        small.a = 10
        large = {1, 2, 3}
        Swag.print(small1(small), " ", small2(small), " ", large1(large), "\\n")
        }

        """, "3 4 6 8 10 11 16\n")
}

// A closure receives a variable whose value is known.
#test
{
    let source =
        """
            #main
            {
                let big = Swag.S32.Max
                let f: func||()->s32 = func|big|()->s32 { return big }
                Swag.print(f(), "\\n")
            }
            """
    expectOutput(source, "2147483647\n")
}
