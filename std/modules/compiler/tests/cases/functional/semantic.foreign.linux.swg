#global #[Swag.StrictSafety]
#global private
#global if #os == Swag.TargetOs.Linux

using Core

// Structures go to a C function, and come back, in the registers and on the stack that its convention
// gives them.
#test
{
    expectOutput("""

        struct Small  { a, b, c: u8 }
        struct Mixed  { a: s32, b: f32, c: f64 }
        struct Late   { a: f64, b: s64 }
        struct Point  { a, b, c: f32 }
        struct Large  { a, b, c: s64 }
        struct Trio   { a: [3] s32 }
        struct Two    { a, b: s64 }

        #[Swag.Foreign(module: "test", callconv: .C)]
        {
        func small(v: Small, k: s32)->s64
        func makeSmall(k: s32)->Small
        func mixed(v: Mixed, k: s32)->Mixed
        func swapped(k: s32, v: Late)->Late
        func point(v: Point, k: f32)->Point
        func large(v: Large, k: s64)->Large
        func trio(v: Trio)->Trio
        func spill(a, b, c, d, e: s64, p: Two, f, g: s64)->s64
        func stacked(a: s64, v: Large, b: s64, x: f64)->s64
        func floats(a, b, c, d, e, f, g: f64, p: Point, h, i: f64)->f64
        func pairLast(a, b, c, d, e, f, g: s64, x: f64)->Two
        func narrow(a: s8, b: u8, c: s16, d: u16, e: bool)->s32
        func negate(a: s8)->s8
        }

        #[Swag.CallingConvention(.C)]
        {
        alias Pair = func(s64, s64, s64, s64, s64, s64, s64, f64)->Two
        alias Narrow = func(s8, u8, s16, u16, bool)->s32
        alias Grow   = func(Large, s64)->Large
        alias Digest = func(Small, s32)->s64
        }

        #main
        {
        Swag.print(small({1, 2, 3}, 4), " ")
        let s = makeSmall(7)
        Swag.print(s.a, s.b, s.c, " ")
        let m = mixed({-1, 1.5, 2.5}, 3)
        Swag.print(m.a, ",", cast(f64, m.b), ",", m.c, " ")
        let l = swapped(-3, {1.5, 10})
        Swag.print(l.a, ",", l.b, " ")
        let p = point({1.5, 2.5, 3.5}, 2)
        Swag.print(cast(f64, p.a), ",", cast(f64, p.b), ",", cast(f64, p.c), " ")
        var g = large({1, 2, 3}, 4)
        g = large(g, 1)
        Swag.print(g.a, ",", g.b, ",", g.c, " ")
        let t = trio({[4, 5, 6]})
        Swag.print(t.a[0], t.a[1], t.a[2], " ")
        Swag.print(spill(1, 2, 3, 4, 5, {6, 7}, 8, 9), " ")
        Swag.print(stacked(1, {2, 3, 4}, 5, 1.5), " ")
        Swag.print(floats(1, 2, 3, 4, 5, 6, 7, {8, 9, 10}, 11, 12), " ")
        let last = pairLast(1, 2, 3, 4, 5, 6, 7, 4.5)
        let pair: Pair = ref pairLast
        let same = pair(1, 2, 3, 4, 5, 6, 7, 4.5)
        Swag.print(same.a == last.a and same.b == last.b, " ")
        Swag.print(last.a, ",", last.b, " ")
        Swag.print(narrow(-1, 255, -300, 65535, true), " ", negate(5), " ")
        let n: Narrow = ref narrow
        let r: Grow   = ref large
        let d: Digest = ref small
        let h = r({1, 2, 3}, 4)
        Swag.print(n(-1, 255, -300, 65535, true), " ", h.a, ",", h.b, ",", h.c, " ", d({1, 2, 3}, 4))
        }

        """, "4123 789 2,3.0,5.50000000 -4.50000000,13 3.0,5.0,7.0 6,13,23 654 285 67 650.0 true 28,9 65490 -5 65490 5,7,10 4123")
}

// A function can take a variable number of arguments, by its name or by its address.
#test
{
    expectOutput("""

        #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
        func snprintf(buffer: [*] u8, size: u64, format: [*] const u8, args: ...)->s32

        #[Swag.CallingConvention(.C)]
        alias Print = func([*] u8, u64, [*] const u8, args: ...)->s32

        #main
        {
        var buffer: [128] u8
        var signed = -7_s8
        var word   = 65000_u16
        var real   = 1.25_f32
        let first  = ref buffer[0]
        var count  = snprintf(first, buffer.count, "%d %d %.2f %d %s".buffer, signed, word, real, true, "done".buffer)
        Swag.print(Swag.makeString(first, cast(u64, count)), "|")
        count = snprintf(first, buffer.count, "%.0f %.0f %.0f %.0f %.0f %.0f %.0f %.0f %.0f %d %d %d %d".buffer, 1.0_f32, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0_f32, 1, 2, 3, 4)
        Swag.print(Swag.makeString(first, cast(u64, count)), "|")
        Swag.print(snprintf(first, buffer.count, "literal".buffer), "|")
        let print: Print = ref snprintf
        count = print(first, buffer.count, "%d %.2f".buffer, signed, real)
        Swag.print(Swag.makeString(first, cast(u64, count)))
        }

        """, "-7 65000 1.25 1 done|1 2 3 4 5 6 7 8 9 1 2 3 4|7|-7 1.25")
}

// The declaration can have another name than the library, and the convention of the block around it.
#test
{
    expectOutput("""

        #[Swag.CallingConvention(.C)]
        {
        #[Swag.Foreign("libc.so.6", "abs")]
        func distance(value: s32)->s32
        #[Swag.Foreign(module: "libc.so.6")]
        func toupper(value: s32)->s32
        }

        #[Swag.NoReturn]
        func stop() { unreachable }

        func upper(value: s32)->s32
        {
        if value > 0 { return toupper(value) }
        stop()
        }

        #main
        {
        var value = 1_s32
        var place: maybe *void = ref value
        if value == 9 { place = null }
        Swag.print(distance(-5), " ", upper(97), " ", cast(s64, place) != -1)
        }

        """, "5 65 true")
}

// What a declaration lacks is an error, and so is a function that breaks `Swag.NoReturn`.
#test
{
    expectMessages("""

        #[Swag.Foreign]
        func a()
        #[Swag.Foreign("c", callconv: .C)]
        func b() {}
        #[Swag.Foreign("c", callconv: cast(Swag.CallConv, 255))]
        func c()
        #[Swag.CallingConvention(cast(Swag.CallConv, 255))]
        func d() {}
        #[Swag.Foreign("c")]
        func e()
        #[Swag.NoReturn]
        func f(x: bool)
        {
        if x
        {
            return
        }
        unreachable
        }
        #[Swag.NoReturn]
        func h() {}
        #[Swag.NoReturn]
        func g()->s32 { unreachable }
        #main
        {
        e()
        }

        """, """

            3:6 sema_err_foreign_needs_module: '#[Swag.Foreign]' needs a module; only a generated module API takes it from the file it belongs to; [help] name the library or module the function comes from
            5:6 sema_err_foreign_cannot_have_body: a function marked with '#[Swag.Foreign]' cannot have a body
            6:31 sema_err_foreign_invalid_callconv: '#[Swag.Foreign]' does not support this calling convention; [help] use 'Swag.CallConv.C', 'Swag.CallConv.WindowsX64', or 'Swag.CallConv.Swag'
            8:26 sema_err_calling_convention_invalid_callconv: '#[Swag.CallingConvention]' does not support this calling convention; [help] use 'Swag.CallConv.C', 'Swag.CallConv.WindowsX64', or 'Swag.CallConv.Swag'
            24:11 sema_err_noreturn_return_type: '#[Swag.NoReturn]' needs a function without a return type, found 's32'; [help] remove the return type, since no caller ever receives a result
            17:5 sema_err_noreturn_return: 'return' cannot leave function 'f', because it is marked '#[Swag.NoReturn]'; [help] call a terminating function here, or remove '#[Swag.NoReturn]' if callers can receive control again
            22:6 sema_err_noreturn_reaches_end: function 'h' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return
            22:10 sema_note_function_continues: the function can reach its end from here

            """)
}

// A pointer to a pointer goes to a C function whatever Swag knows of what it points to: C has no such rules.
#test
{
    let source =
        """
            #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
            func strtol(text: *const u8, last: maybe **const u8, base: s32)->s64
            #main
            {
                let text = "42x"
                var last: maybe [*] const u8 = text.buffer
                Swag.print(strtol(text.buffer, ref last, 10), last![0], "\\n")
            }
            """
    expectOutput(source, "42120\n")
}

// The functions that the program borrows from a library of this machine run at compile time.
#test
{
    let source =
        #raw """
            #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
            func labs(value: s64)->s64
            const Size = #run cast(s32, labs(-40)) + 2
            #main { Swag.print(Size, "\n") }
            """
    expectOutput(source, "42\n")
}

// An evaluation that calls a library leaves the next ones as they would be without it, also those that call through
// the data. It can use a large part of the stack, and return a view of one of its variables.
#test
{
    let source =
        #raw """
            #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
            func labs(value: s64)->s64
            interface IShape { mtd const sides()->s32 }
            struct Square { n: s32 }
            impl IShape for Square { mtd const impl sides()->s32 => .n }
            func count(shape: IShape)->s32 => shape.sides()
            const Text = #run
            {
            var bytes: [2_000_000] u8
            for i in 5 { bytes[i] = cast(u8, 'a'_u8 + cast(u8, labs(-cast(s64, i)))) }
            return cast(string, bytes[0 to 4])
            }
            const Sides = #run { var shape = Square{4}
                return count(ref shape) }
            #main { Swag.print(Text, Sides, "\n") }
            """
    expectOutput(source, "abcde4\n")
}

// C receives and gives structures through the address of a function of the program.
#test
{
    let source =
        #raw """
            struct Two { x, y: s32 }
            struct Mix { a: f64, b: s32 }
            struct One { v: u8 }
            struct Far { a, b: f64 }
            struct Big { a, b, c: s64 }
            #[Swag.CallingConvention(.C)]
            {
            func area(k: s32, p: Two, f: f64)->s32 => k * p.x + p.y + cast(s32, f)
            func other(k: s32, p: Two, f: f64)->s32 { discard k
                discard f
                return p.x - p.y }
            func mixed(m: Mix, t: string, o: One)->u64 => cast(u64, m.a) + cast(u64, m.b) + t.count + o.v
            func make(x: s32)->Two => {x, x + 1}
            func half(x: Far)->One => {cast(u8, x.a + x.b)}
            func write(p: Two)->s32 { var q = p
                q.x += 1
                return q.x }
            func large(x: s64)->Big => {x, x + 1, x + 2}
            alias A = func(s32, Two, f64)->s32
            alias B = func(Mix, string, One)->u64
            alias C = func(s32)->Two
            alias D = func(Two)->s32
            alias F = func(Far)->One
            alias G = func(s64)->Big
            }
            struct Table { a: A, b: B, c: C, d: D, f: F, g: G }
            #[Swag.NoInline] func use(t: *Table)
            {
            let two = t.c(4)
            let big = t.g(1)
            Swag.print(t.a(3, {5, 6}, 7), " ", t.b({2, 3}, "abcd", {9}), " ", two.x, two.y, " ", t.d({8, 1}), " ", t.f({1.5, 2.5}).v, " ", big.a, big.b, big.c, "\n")
            }
            #main
            {
            var t = Table{ref area, ref mixed, ref make, ref write, ref half, ref large}
            use(ref t)
            t.a = ref other
            use(ref t)
            }
            """
    expectCompiledOutput(source, "28 18 45 9 4 123\n-1 18 45 9 4 123\n")
    let wide =
        """
            struct Pair { a, b: s64 }
            #[Swag.CallingConvention(.C)] func g()->Pair => {1, 2}
            #main { let b = ref g
                Swag.print(b().b) }
            """
    expectCompiledOutput(wide, "2")
}

// A C function called through a value takes its default values and its named arguments.
#test
{
    let source =
        #raw """
            struct Engine { n: s32 }
            #[Swag.CallingConvention(.C)]
            struct Table { make: func(this: *Engine, k: s32, flags: s32 = 5, more: maybe *void = null, last = 4_s32)->s32 }
            #[Swag.CallingConvention(.C)] func one(this: *Engine, k: s32, flags: s32, more: maybe *void, last: s32)->s32 => this.n + k * 100 + flags + (more ? 1 : 0) + last
            #[Swag.NoInline] func use(t: *Table, e: *Engine)
            {
            Swag.print(t.make(e, 2), " ", t.make(e, 2, 3), " ", t.make(e, k: 1, last: 9), "\n")
            }
            #main
            {
            var e = Engine{1}
            var t = Table{make: ref one}
            use(ref t, ref e)
            }
            """
    expectCompiledOutput(source, "210 208 115\n")
}

// A foreign function takes the convention around it wherever `Swag.Foreign` is written, unless this one gives its own.
#test
{
    func sourceOf(attributes, tail: string)->String
    {
        return Format.toString("struct Parts { quotient, rest: s64 }\n%\nfunc ldiv(a, b: s64)->Parts\n%\n#main { let v = ldiv(17, 5)\n    Swag.print(v.quotient, v.rest) }", attributes, tail)
    }

    const Library = "Swag.Foreign(\"libc.so.6\")"
    const Native  = "Swag.CallingConvention(.C)"
    expectOutput(sourceOf(Format.toString("#[%, %]", Library, Native), ""), "32")
    expectOutput(sourceOf(Format.toString("#[%, %]", Native, Library), ""), "32")
    expectOutput(sourceOf(Format.toString("#[%,\n  %]", Library, Native), ""), "32")
    expectOutput(sourceOf(Format.toString("#[%]\n{\n#[%]", Library, Native), "}"), "32")
    expectOutput(sourceOf(Format.toString("#[%]\n{\n#[%]", Native, Library), "}"), "32")
    expectOutput(sourceOf("#[Swag.Foreign(\"libc.so.6\", callconv: .C), Swag.CallingConvention(.Swag)]", ""), "32")
}

// Nothing calls a library of this system with the convention of Windows, stated or inherited.
#test
{
    for attributes in ["Swag.Foreign(\"libc.so.6\", callconv: .WindowsX64)",
                       "Swag.CallingConvention(.WindowsX64), Swag.Foreign(\"libc.so.6\")",
                       "Swag.Foreign(\"libc.so.6\"), Swag.CallingConvention(.WindowsX64)"]
    {
        let source = Format.toString("#[%]\nfunc labs(v: s64)->s64\n#main { Swag.print(labs(-5)) }", attributes)
        expectMessages(source, "3:20 sema_err_not_supported: the call of a foreign function that does not follow the C convention is not supported yet by this compiler")
    }
}
