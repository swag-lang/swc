#global #[Swag.StrictSafety]
using Core

// What is proven not to be null, and what makes it unknown again: writing it, or taking its address. Here,
// a call does not, whatever the function writes.

private const Methods =
    """
        struct S { p: maybe *s32, k: s32 }
        impl S { mtd clear() { .p = null }
            mtd const look()->s32 => .k
            mtd take()->s32 { .p = null
            return 1 }
         mtd fails() fail { .p = null
             fail 1_s32 } }
        func free(s: *S) { s.p = null }
        func change(s: *S) { s.p = null }
        func changeField(p: *maybe *s32) { deref p = null }
        func changeCount(k: *s32) { deref k = 2 }
        func callIt(f: func||()) { f() }
        func text()->maybe string { return "a" }
        func other() {}

        """

private const Message = "sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"

// Returns a program that runs `code` where `s.p` is known not to be null, then reads through it.
private func readAfter(code, methods: string)->String
{
    return Format.toString("%impl S { % }\n#main { var x = 3_s32\n    var s = S{ref x, 1}\n    var o: S\n    if s.p { %\nSwag.print(deref s.p) }\no.clear() }", Methods, methods, code)
}

private func expectForgotten(code: string, methods = "", caller = #callerlocation)
{
    let source = readAfter(code, methods)
    expectMessages(source.toString(), Format.toString("%:18 %", readLine(source.toString()), Message).toString(), caller)
}

// Finds the read whose nullable operand or trap the generated test checks.
private func readLine(source: string)->u32
{
    for line, i in Tokenize.split(source, '\n'_u8) where Utf8.startsWith(line, "Swag.print(deref ")
    {
        return cast(u32, i) + 1
    }

    return 0
}

// The proof stays, and the read stops the program.
private func expectStopped(code: string, methods = "", caller = #callerlocation)
{
    let source = readAfter(code, methods)
    expectNullAccess(source.toString(), readLine(source.toString()), 12, caller)
}

private func expectKept(code: string, methods = "", caller = #callerlocation)
{
    expectOutput(readAfter(code, methods).toString(), "3", caller: caller)
}

// A method that changes its receiver ends no proof.
#test
{
    expectStopped("s.clear()")
    expectForgotten("(ref s).clear()")
    expectStopped("with s { .clear() }")
    expectStopped("if s.k == 1 { s.clear() }")
    expectStopped("scope { s.clear() }")
    expectStopped("discard s.take()")
    expectStopped("discard 1 + s.take()")
    expectStopped("s.k = s.take()")
    expectStopped("let t = s.k == 1 ? s.take() : 0\ndiscard t")
    expectKept("discard s.k == 2 and s.take() == 1")
    expectStopped("let o = S{null, s.take()}\ndiscard o")
    expectStopped("Swag.require(s.take() == 1)")
    expectStopped("s.free()")
}

// What cannot change it keeps the proof.
#test
{
    expectKept("discard s.look()")
    expectKept("other()")
    expectKept("s.k = 2\ns.k += s.look()")
    expectKept("var o = s\no.clear()")
    expectKept("o.clear()")
    expectKept("s.clear()\ns.p = ref x")
    expectKept("if s.k == 2 { s.clear()\n    return\n}")
    expectKept("for i in 2 { discard i\n    o.clear() }")
    expectKept("while s.look() < 1 { break }")
    expectKept("with s { discard .look() }")
    expectKept("changeCount(ref s.k)")
}

// An address of the variable, or of what holds the field.
#test
{
    expectForgotten("change(ref s)")
    expectForgotten("changeField(ref s.p)")
    expectForgotten("let q = ref s\nq.p = null")
    expectForgotten("with s { changeField(ref .p) }")
    expectForgotten("let f = ref change\nf(ref s)")
}

// A closure that holds the address, when it is made, called, or given to a function.
#test
{
    expectForgotten("let f = func|ref s|() { s.p = null }\nf()")
    expectForgotten("let f = func|ref s|() { s.p = null }\nif not s.p\n{\n    return\n}\nf()")
    expectForgotten("callIt(func|ref s|() { s.p = null })")
    expectForgotten("let f = func|ref s.p|() { p = null }\nif not s.p\n{\n    return\n}\nf()")
}

// Operators of the struct.
#test
{
    let methods = "mtd opSet(v: s32) { .p = null\n    .k = v }\nmtd opIndexSet(i: u64, v: s32) { .p = null\n    .k = v\n    discard i }\nmtd opIndex(i: u64)->s32 { .p = null\n    discard i\n    return 1 }\n#[Swag.Implicit] mtd opCast()->bool { .p = null\n    return true }\nmtd opSlice(a, b: u64)->string { .p = null\n    discard a\n    discard b\n    return \"a\" }"
    expectForgotten("s = 1", methods)
    expectStopped("s[0] = 1", methods)
    expectStopped("discard s[0]", methods)
    expectStopped("if s {}", methods)
    expectStopped("discard s[0 to 1]", methods)
    expectStopped("for i in 2 { discard i\n    s[0] = 1 }", methods)
}

// A `defer` runs at the end of its scope.
#test
{
    expectStopped("scope { defer s.clear()\n    other() }")
    expectForgotten("scope { defer change(ref s)\n    other() }")
}

// Every way out of a statement counts.
#test
{
    expectStopped("switch s.k { case 1: s.clear()\n    break\n    default: break }")
    expectStopped("switch s.k { case 1: if s.k == 1 { s.clear()\n    break }\n    other()\n    default: break }")
    expectStopped("switch s.k { case 1: s.clear()\n    fallthrough\n    default: other() }")
    expectStopped("switch { case s.take() == 1: other()\n    default: break }")
    expectStopped("switch s.take() { case 1: other()\n    default: break }")
    expectStopped("if let t = text() { s.clear()\n    discard t }")
    expectKept("if let t = text() { discard t } else { s.clear() }")
    expectStopped("if let t = text() where s.take() == 1 { discard t }")
    expectStopped("for i in 2 { if i == 1 { s.clear()\n    break } }")
    expectStopped("for i in 2 { if i == 1 { s.clear()\n    continue } }")
    expectStopped("for i in 2 where s.take() == 1 { discard i }")
    expectStopped("for i in s.take() { discard i }")
    expectStopped("while s.k < s.take() { break }")
    expectStopped("scope(A) { if s.k == 1 { s.clear()\n    break to A }\n    other() }")
    expectStopped("catch s.fails()")
}

// Macros, mixins and inline functions.
#test
{
    let methods = "#[Swag.Macro] mtd macro() { .p = null }\n    #[Swag.Mixin] mtd mixin() { .p = null }\n    #[Swag.Inline] mtd short() { .p = null }"
    expectStopped("s.macro()", methods)
    expectStopped("s.mixin()", methods)
    expectStopped("s.short()", methods)
}

// A loop runs its body again, after what comes later in it.
#test
{
    for loop in ["for i in 2 { discard i", "while s.k < 3 { s.k += 1", "for var i = 0; i < 2; i += 1 {", "for { if s.k == 9 { break }", "for i in [1, 2] { discard i"]
    {
        for code in ["change(ref s)", "s.p = null", "let q = ref s\nq.p = null"]
        {
            let source = Format.toString("%#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p { %\nSwag.print(deref s.p)\n% } } }", Methods, loop, code)
            expectMessages(source.toString(), Format.toString("18:18 %", Message).toString())
        }

        for code in ["s.clear()", "with s { .clear() }", "s.free()"]
        {
            let source = Format.toString("%#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p { %\nSwag.print(deref s.p)\n% } } }", Methods, loop, code)
            expectNullAccess(source.toString(), 18, 12)
        }

        let source = Format.toString("%#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p { %\nSwag.print(deref s.p)\ndiscard s.look()\nbreak } } }", Methods, loop)
        expectOutput(source.toString(), "3")
    }
}

// The second part of a condition calls what writes the path that the first one proved.
#test
{
    let source = Format.toString("%#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p and s.take() == 1 {\nSwag.print(deref s.p) } }", Methods)
    expectNullAccess(source.toString(), 18, 12)
    let other = Format.toString("%#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.take() == 1 and s.p {\nSwag.print(deref s.p) }\nif s.p == null { Swag.print(\"n\") } }", Methods)
    expectOutput(other.toString(), "n")
}

// A method that is called on `me`, or a function that receives it.
#test
{
    for code in ["\n .clear()", "\n me.clear()", "\n change(me)", "\n catch .fails()"]
    {
        let source = Format.toString("%impl S { #[Swag.NoInline] mtd test() { if .p {%\nSwag.print(deref .p) } } }\n#main { var x = 3_s32\n    var s = S{ref x, 1}\n    s.test() }", Methods, code)
        expectNullAccess(source.toString(), readLine(source.toString()), 12)
    }
}

// A field that comes from a `using` field has two names.
#test
{
    let types = "struct U { using base: S, o: S, n: s32 }\nimpl U { mtd reset() { .o.p = null\n    .p = null } }\n"
    let begin = "#main { var x = 3_s32\n    var u: U\n    u.p = ref x\n    u.o.p = ref x"
    for code in ["u.base.p = null", "change(ref u.base)", "u.base = {}", "u = {}"]
    {
        let source = Format.toString("% % %\n    if u.p { %\nSwag.print(deref u.p) } }", Methods, types, begin, code)
        expectMessages(source.toString(), Format.toString("%:18 %", readLine(source.toString()), Message).toString())
        let whole = Format.toString("% % %\n    if u.base.p { %\nSwag.print(deref u.base.p) } }", Methods, types, begin, code == "u.base.p = null" ? "u.p = null" : code)
        expectMessages(whole.toString(), Format.toString("%:18 %", readLine(whole.toString()), Message).toString())
    }

    for code in ["u.o.p = null", "u.o.clear()", "change(ref u.o)", "u.o = {}", "u.n = 2", "discard u.look()"]
    {
        let source = Format.toString("% % %\n    if u.p { %\nSwag.print(deref u.p) } }", Methods, types, begin, code)
        expectOutput(source.toString(), "3")
    }

    let changed = Format.toString("% % %\n    if u.o.p { change(ref u.o)\nSwag.print(deref u.o.p) } }", Methods, types, begin)
    expectMessages(changed.toString(), Format.toString("%:18 %", readLine(changed.toString()), Message).toString())
    for code in ["u.clear()", "u.base.clear()", "u.reset()"]
    {
        let source = Format.toString("% % %\n    if u.p { %\nSwag.print(deref u.p) } }", Methods, types, begin, code)
        expectNullAccess(source.toString(), readLine(source.toString()), 12)
    }

    for code in ["u.clear()", "u.base.clear()", "change(ref u.base)"]
    {
        let source = Format.toString("% % %\n    if u.o.p { %\nSwag.print(deref u.o.p) } }", Methods, types, begin, code)
        expectOutput(source.toString(), "3")
    }
}

// A function value and the case of a tagged union stay known through a method that cannot reach them.
#test
{
    let source =
        """
            enum T { A, B }
            union P(T) { case .A: a: s32
             case .B: b: s32 }
            struct C { f: maybe func(), n: s32 }
            struct S { p: P, c: C, k: s32 }
            func hello() { Swag.print("h") }
            impl S { mtd count() { .k += 1
                .next() }
             mtd next() { .k += 1 }
             mtd test() { if .c.f { .count()
                 .c.f() }
              if .p is .A { .count()
                  Swag.print(.p.a, .k) } } }
            #main { var s = S{p: .A{7}, c: C{ref hello, 0}, k: 0}
             s.test() }
            """
    expectOutput(source, "h74")
}

// The receiver can be a pointer, which stays known when what it points to changes.
#test
{
    let source =
        """
            struct S { p: maybe *S, k: s32 }
            impl S { mtd clear() { .p = null
                .k = 5 } }
            #main { var o: S
                var s = S{ref o, 1}
             if s.p { s.p.clear()
                 Swag.print(s.p.k) } }
            """
    expectOutput(source, "5")
}

// A method that is not `const` keeps the proof, whether its code writes the field or not.
#test
{
    for code in ["", ".k = 1", "if .p { deref .p = 3 }", "discard .p", ".k += .look()", "var o: S\no.clear()", "discard .k\n.act2()"]
    {
        let source = Format.toString("%impl S { mtd act() { % }\n    mtd act2() { .k = 4 } }\n#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p { s.act()\n    Swag.print(deref s.p) } }", Methods, code)
        expectOutput(source.toString(), "3")
    }

    for code in [".p = null", "me.p = null", ".clear()", "me.clear()", "change(me)", "me.change()", "let q = me\nq.p = null", "with me { .p = null }", "deref me = {}", "defer .p = null", "changeField(ref .p)", "let f = func|me|() { me.p = null }\nf()"]
    {
        let source = Format.toString("%impl S { mtd act() { % }\n    mtd act2() { .act()\n    .p = null } }\n#main { var x = 3_s32\n    var s = S{ref x, 1}\n    if s.p { s.act()\nSwag.print(deref s.p) } }", Methods, code)
        expectNullAccess(source.toString(), readLine(source.toString()), 12)
    }
}

// What a method gives itself to is followed, through an interface too.
#test
{
    let source =
        """
            struct V { file: maybe *s32, n: s32 }
            interface IBack { mtd frames(v: *V)->s32 }
            struct Back { x: s32 }
            impl IBack for Back { mtd impl frames(v: *V)->s32 { v.n += 1
                return v.n } }
            var g: Back
            func tick(v: *V) { v.n += 1 }
            impl V { mtd frames()->s32 { let b: IBack = g
                return b.frames(me) }
                mtd next() { tick(me) }
                mtd read()->s32 { if not .file { return 0 }
                    .next()
                    let n = .frames()
                    tick(me)
                    return n + deref .file } }
            #main { var x = 5_s32
                var v = V{ref x, 0}
                Swag.print(v.read()) }
            """
    expectOutput(source, "7")
}

// A pointer in a loop is not changed by a method called on it, whatever the method around is named.
#test
{
    let source =
        """
            struct D { n: s32 }
            impl D { mtd read(i: s32)->s32 { .n += i
                return .n } }
            struct R { d: maybe *D }
            impl R { mtd read()->s32 { let d = .d
                    if not d { return 0 }
                    var sum = 0_s32
                    for i in 3 { sum += d.read(cast(s32, i)) }
                    return sum } }
            #main { var d: D
                var r = R{ref d}
                Swag.print(r.read()) }
            """
    expectOutput(source, "4")
}

// Methods of what a field points to do not change the field.
#test
{
    let source =
        """
            struct Sps { width: s32 }
            impl Sps { mtd offset()->s32 { .width += 1
                return .width } }
            struct Dec { sps: maybe *Sps, list: [2, 2] s32, info: [2] s32 }
            struct P { dec: maybe *Dec, qp: s32 }
            impl P { mtd apply() { .qp = .dec!.sps!.offset() }
                mtd note() { let dec = unwrap .dec
                    let a = ref dec.info[0]
                    let b = ref dec.list[1, 1]
                    deref a = 1
                    deref b = 1 }
                mtd run()->s32 { if not .dec { return 0 }
                    if not .dec.sps { return 1 }
                    .apply()
                    .note()
                    return .dec.sps.width + .qp } }
            #main { var s: Sps
                var d: Dec
                d.sps = ref s
                var p: P
                p.dec = ref d
                Swag.print(p.run()) }
            """
    expectOutput(source, "2")
}

// A `ref` to a field of what a pointer leads to is no `ref` to the pointer, and a macro does not change what it does not name.
#test
{
    let source =
        """
            struct M { n: s32 }
            impl M { mtd lock() { .n += 1 } }
            struct S { m: M, k: s32 }
            func locked(m: *M) { m.lock() }
            #[Swag.Macro]
            func twice(what: #code)
            {
                let count = 1
                defer discard count
                #inject(what)
            }
            var g: s32
            func may()->s32 fail
            {
                if g < 0 { fail 1_s32 }
                return 2
            }
            func read(s: maybe *S)->s32 fail
            {
                if not s { return 0 }
                locked(ref s.m)
                twice()
                {
                    let a = try may()
                    s.k += a
                }
                twice()
                {
                    s.k += try may()
                }
                return s.k + s.m.n
            }
            #main { var s: S
                Swag.print(catch read(ref s) orelse 9) }
            """
    expectOutput(source, "5")
}

// The code of a mixin that is a method is followed like that of the others.
#test
{
    let source =
        """
            struct Dec { n: s32 }
            struct P { dec: maybe *Dec, qp: s32 }
            impl P
            {
                #[Swag.Mixin]
                mtd bump() { .qp += 1 }
                mtd read()->s32 { .bump()
                    return .qp }
                mtd run()->s32
                {
                    if not .dec { return 0 }
                    discard .read()
                    return .dec.n + .qp
                }
            }
            #main { var d = Dec{4}
                var p = P{ref d, 1}
                Swag.print(p.run()) }
            """
    expectOutput(source, "6")
}

// A mixin that writes the field stops the program at the read too.
#test
{
    expectNullAccess("struct Dec { n: s32 }\nstruct P { dec: maybe *Dec, qp: s32 }\nimpl P\n{\n    #[Swag.Mixin]\n    mtd bump() { .dec = null }\n    mtd read()->s32 { .bump()\n        return .qp }\n    #[Swag.NoInline] mtd run()->s32\n    {\n        if not .dec { return 0 }\n        discard .read()\n        return .dec.n + .qp\n    }\n}\n#main { var d = Dec{4}\n    var p = P{ref d, 1}\n    Swag.print(p.run()) }", 13, 23)
}

// What the search for the type of a result proves does not make a `!` of the code useless.
#test
{
    let source =
        """
            struct S { p: maybe *s32 }
            #[Swag.Inline] func some(x: s32)->s32 => x
            struct R { v: s32 }
            struct St { refr: maybe *R }
            struct W { style: St }
            impl W
            {
                #[Swag.Inline]
                {
                    mtd metrics()->s32 { return .style.refr!.v }
                    mtd met2() => ref .style.refr!.v
                }
            }
            #main { var r = R{3}
                var w: W
                w.style.refr = ref r
                Swag.print(w.metrics(), deref w.met2(), w.metrics()) }
            """
    expectOutput(source, "333")
}

// What is forgotten before a loop can be asserted again in it, although nothing there changes it.
#test
{
    let source =
        """
            struct S { w: s32 }
            struct D { k: maybe *S, n: s32 }
            struct P { d: maybe *D, n: s32 }
            impl P
            {
                mtd run()->s32
                {
                    let d   = unwrap .d
                    let w   = d.k!.w
                    var sum = 0_s32
                    while .n < w
                    {
                        .n  = .n + 1
                        sum += d.k!.w
                    }

                    return sum
                }
            }
            #main { var s = S{3}
                var d: D
                d.k = ref s
                var p: P
                p.d = ref d
                Swag.print(p.run()) }
            """
    expectOutput(source, "9")
}

// A side read first to give its type to the other one proves nothing.
#test
{
    let source =
        """
            struct S { w: s32 }
            struct D { k: maybe *S, n: s32 }
            struct P { d: maybe *D, n: s32 }
            impl D { mtd test()->bool { return .n == .k!.w } }
            #main { var s = S{3}
                var d: D
                d.k = ref s
                d.n = 3
                Swag.print(d.test()) }
            """
    expectOutput(source, "true")
}

// A loop that writes nothing keeps the proof, and the buffer of a collection is none.
#test
{
    expectMessages("struct S { w: s32 }\nstruct D { k: maybe *S, n: s32 }\nstruct P { d: maybe *D, n: s32 }\nfunc f(d: *D) { if not d.k\n{\n    return\n}\n    for i in 3 { discard d.k!.w } }\n#main {}",
                   "8:26 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'")
    expectMessages("struct S { w: s32 }\nstruct D { k: maybe *S, n: s32 }\nstruct P { d: maybe *D, n: s32 }\nimpl P { mtd f(d: *D) { for i in 3 { .n = 1\n    discard d.k!.w\n    discard d.k!.w } } }\n#main {}",
                   "6:13 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'")
    expectMessages("struct D { b: maybe [*] const u8 }\nfunc f(d: *D, v: [..] const u8)\n{\n    d.b = v.buffer\n    discard d.b![0]\n    d.b = v.buffer\n    discard d.b[0]\n}\n#main {}",
                   "7:13 sema_err_nullable_index: cannot index a 'maybe [*] const u8' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant")
}

// What the condition of a loop over numbers proves is not known in its body, which can change it for the next number.
#test
{
    let source =
        #raw """
            struct Count  { v: s32 }
            struct Window { t: maybe *Count }
            func fire(t: *Count) { t.v += 1 }
            #main
            {
            var t: Count
            var w = Window{t: ref t}
            for _ in 3 where w.t
            {
               fire(unwrap w.t)
               w.t = null
            }

            Swag.print(t.v, "\n")
            }
            """
    expectOutput(source, "1\n")
}

// What the condition of a `while` asserts holds after the loop.
#test
{
    let source =
        #raw """
            struct Event  { isSeen: bool, p: s32 }
            struct Window { e: maybe *Event }
            #main
            {
            var e = Event{true, 7}
            var w = Window{e: ref e}
            while w.e!.isSeen { e.isSeen = false }
            Swag.print(w.e.p, "\n")
            }
            """
    expectOutput(source, "7\n")
}

// A `let` known at compile time keeps the proof of what it was read from, and what the compiler wrote can be called.
#test
{
    const Source = """

        struct S { x: s32 = 5 }
        #main
        {
        let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
        var s: S
        if info.opInit != null
        {
        let init = info.opInit
        let same = init
        s.x = 1
        same(ref s)
        Swag.print(s.x)
        }

        s.x = 2
        let init = unwrap info.opInit
        init(ref s)
        Swag.print(s.x)
        }

        """
    expectOutput(Source, "55")
    expectMessages("struct S { x: s32 }\nfunc f() { let i = cast(*const Swag.TypeInfoStruct, #typeof(S))\n    let d = i.opInit\n    var s: S\n    d(ref s) }", """5:5 sema_err_nullable_call: cannot call a 'maybe func(maybe *void)' value that can still be null; [help] test the function value against null before calling. Use '!' only when null would break an invariant""")
}
