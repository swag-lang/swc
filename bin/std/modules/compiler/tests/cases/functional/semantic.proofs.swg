// What is proven not to be null, and what makes it unknown again.

private const Methods =
    """struct S { p: maybe *s32, k: s32 }
       impl S { mtd clear() { .p = null }; mtd const look()->s32 => .k; mtd take()->s32 { .p = null; return 1 }
        mtd fails() fail { .p = null; fail 1_s32 } }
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
    return Format.toString("%impl S { % }\n#main { var x = 3_s32; var s = S{ref x, 1}; var o: S; if s.p { %\nSwag.print(deref s.p) }; o.clear() }", Methods, methods, code)
}

private func expectForgotten(code: string, methods = "", caller = #callerlocation)
{
    expectMessages(readAfter(code, methods).toString(), Format.toString("13:18 %", Message).toString(), caller)
}

private func expectKept(code: string, caller = #callerlocation)
{
    expectOutput(readAfter(code, "").toString(), "3", caller: caller)
}

// A method that changes its receiver, directly or through what holds it.
#test
{
    expectForgotten("s.clear()")
    expectForgotten("(ref s).clear()")
    expectForgotten("with s { .clear() }")
    expectForgotten("if s.k == 1 { s.clear() }")
    expectForgotten("scope { s.clear() }")
    expectForgotten("discard s.take()")
    expectForgotten("discard 1 + s.take()")
    expectForgotten("s.k = s.take()")
    expectForgotten("let t = s.k == 1 ? s.take() : 0; discard t")
    expectForgotten("discard s.k == 2 and s.take() == 1")
    expectForgotten("let o = S{null, s.take()}; discard o")
    expectForgotten("Swag.assert(s.take() == 1)")
    expectForgotten("s.free()")
}

// What cannot change it keeps the proof.
#test
{
    expectKept("discard s.look()")
    expectKept("other()")
    expectKept("s.k = 2; s.k += s.look()")
    expectKept("var o = s; o.clear()")
    expectKept("o.clear()")
    expectKept("s.clear(); s.p = ref x")
    expectKept("if s.k == 2 { s.clear(); return; }")
    expectKept("for i in 2 { discard i; o.clear() }")
    expectKept("while s.look() < 1 { break }")
    expectKept("with s { discard .look() }")
    expectKept("changeCount(ref s.k)")
}

// An address of the variable, or of what holds the field.
#test
{
    expectForgotten("change(ref s)")
    expectForgotten("changeField(ref s.p)")
    expectForgotten("let q = ref s; q.p = null")
    expectForgotten("with s { changeField(ref .p) }")
    expectForgotten("let f = ref change; f(ref s)")
}

// A closure that holds the address, when it is made, called, or given to a function.
#test
{
    expectForgotten("let f = func|ref s|() { s.p = null }; f()")
    expectForgotten("let f = func|ref s|() { s.p = null }; if not s.p { return; }; f()")
    expectForgotten("callIt(func|ref s|() { s.p = null })")
    expectForgotten("let f = func|ref s.p|() { p = null }; if not s.p { return; }; f()")
}

// Operators of the struct.
#test
{
    let methods = "mtd opSet(v: s32) { .p = null; .k = v }; mtd opIndexSet(i: u64, v: s32) { .p = null; .k = v; discard i }; mtd opIndex(i: u64)->s32 { .p = null; discard i; return 1 }; #[Swag.Implicit] mtd opCast()->bool { .p = null; return true }; mtd opSlice(a, b: u64)->string { .p = null; discard a; discard b; return \"a\" }"
    expectForgotten("s = 1", methods)
    expectForgotten("s[0] = 1", methods)
    expectForgotten("discard s[0]", methods)
    expectForgotten("if s {}", methods)
    expectForgotten("discard s[0 to 1]", methods)
    expectForgotten("for i in 2 { discard i; s[0] = 1 }", methods)
}

// A `defer` runs at the end of its scope.
#test
{
    expectForgotten("scope { defer s.clear(); other() }")
    expectForgotten("scope { defer change(ref s); other() }")
}

// Every way out of a statement counts.
#test
{
    expectForgotten("switch s.k { case 1: s.clear(); break; default: break }")
    expectForgotten("switch s.k { case 1: if s.k == 1 { s.clear(); break }; other(); default: break }")
    expectForgotten("switch s.k { case 1: s.clear(); fallthrough; default: other() }")
    expectForgotten("switch { case s.take() == 1: other(); default: break }")
    expectForgotten("switch s.take() { case 1: other(); default: break }")
    expectForgotten("if let t = text() { s.clear(); discard t }")
    expectForgotten("if let t = text() { discard t } else { s.clear() }")
    expectForgotten("if let t = text() where s.take() == 1 { discard t }")
    expectForgotten("for i in 2 { if i == 1 { s.clear(); break } }")
    expectForgotten("for i in 2 { if i == 1 { s.clear(); continue } }")
    expectForgotten("for i in 2 where s.take() == 1 { discard i }")
    expectForgotten("for i in s.take() { discard i }")
    expectForgotten("while s.k < s.take() { break }")
    expectForgotten("scope(A) { if s.k == 1 { s.clear(); break to A }; other() }")
    expectForgotten("catch s.fails()")
}

// Macros, mixins and inline functions.
#test
{
    let methods = "#[Swag.Macro] mtd macro() { .p = null }; #[Swag.Mixin] mtd mixin() { .p = null }; #[Swag.Inline] mtd short() { .p = null }"
    expectForgotten("s.macro()", methods)
    expectForgotten("s.mixin()", methods)
    expectForgotten("s.short()", methods)
}

// A loop runs its body again, after what comes later in it.
#test
{
    for loop in ["for i in 2 { discard i;", "while s.k < 3 { s.k += 1;", "for var i = 0; i < 2; i += 1 {", "for { if s.k == 9 { break };", "for i in [1, 2] { discard i;"]
    {
        for code in ["s.clear()", "change(ref s)", "with s { .clear() }", "s.free()", "let q = ref s; q.p = null", "defer s.clear()"]
        {
            let source = Format.toString("%#main { var x = 3_s32; var s = S{ref x, 1}; if s.p { %\nSwag.print(deref s.p); % } } }", Methods, loop, code)
            expectMessages(source.toString(), Format.toString("12:18 %", Message).toString())
        }

        let source = Format.toString("%#main { var x = 3_s32; var s = S{ref x, 1}; if s.p { %\nSwag.print(deref s.p); discard s.look(); break } } }", Methods, loop)
        expectOutput(source.toString(), "3")
    }
}

// The second part of a condition can change what the first one proved.
#test
{
    let source = Format.toString("%#main { var x = 3_s32; var s = S{ref x, 1}; if s.p and s.take() == 1 {\nSwag.print(deref s.p) } }", Methods)
    expectMessages(source.toString(), Format.toString("12:18 %", Message).toString())
    let other = Format.toString("%#main { var x = 3_s32; var s = S{ref x, 1}; if s.take() == 1 and s.p {\nSwag.print(deref s.p) }; if s.p == null { Swag.print(\"n\") } }", Methods)
    expectOutput(other.toString(), "n")
}

// A method that is called on `me`, or a function that receives it.
#test
{
    for code in ["\n .clear();", "\n me.clear();", "\n change(me);", "\n catch .fails();"]
    {
        let source = Format.toString("%impl S { mtd test() { if .p {% Swag.print(deref .p) } } }\n#main { var s: S; s.test() }", Methods, code)
        let column = 18 + code.count
        expectMessages(source.toString(), Format.toString("12:% %", column, Message).toString())
    }
}

// A field that comes from a `using` field has two names.
#test
{
    let types = "struct U { using base: S; o: S; n: s32 }\nimpl U { mtd reset() { .o.p = null; .p = null } }\n"
    let begin = "#main { var x = 3_s32; var u: U; u.p = ref x; u.o.p = ref x;"
    for code in ["u.base.p = null", "u.base.clear()", "u.clear()", "u.reset()", "change(ref u.base)", "u.base = {}", "u = {}"]
    {
        let source = Format.toString("% % % if u.p { %\nSwag.print(deref u.p) } }", Methods, types, begin, code)
        expectMessages(source.toString(), Format.toString("14:18 %", Message).toString())
        let whole = Format.toString("% % % if u.base.p { %\nSwag.print(deref u.base.p) } }", Methods, types, begin, code == "u.base.p = null" ? "u.p = null" : code)
        expectMessages(whole.toString(), Format.toString("14:18 %", Message).toString())
    }

    for code in ["u.o.p = null", "u.o.clear()", "change(ref u.o)", "u.o = {}", "u.n = 2", "discard u.look()"]
    {
        let source = Format.toString("% % % if u.p { %\nSwag.print(deref u.p) } }", Methods, types, begin, code)
        expectOutput(source.toString(), "3")
    }

    for code in ["u.o.clear()", "u.reset()", "change(ref u.o)"]
    {
        let source = Format.toString("% % % if u.o.p { %\nSwag.print(deref u.o.p) } }", Methods, types, begin, code)
        expectMessages(source.toString(), Format.toString("14:18 %", Message).toString())
    }

    for code in ["u.clear()", "u.base.clear()", "change(ref u.base)"]
    {
        let source = Format.toString("% % % if u.o.p { %\nSwag.print(deref u.o.p) } }", Methods, types, begin, code)
        expectOutput(source.toString(), "3")
    }
}

// A function value and the case of a tagged union stay known through a method that cannot reach them.
#test
{
    let source =
        """enum T { A, B }
           union P(T) { case .A: a: s32
            case .B: b: s32 }
           struct C { f: maybe func(), n: s32 }
           struct S { p: P, c: C, k: s32 }
           func hello() { Swag.print("h") }
           impl S { mtd count() { .k += 1; .next() }
            mtd next() { .k += 1 }
            mtd test() { if .c.f { .count(); .c.f() }
             if .p is .A { .count(); Swag.print(.p.a, .k) } } }
           #main { var s = S{p: .A{7}, c: C{ref hello, 0}, k: 0}
            s.test() }"""
    expectOutput(source, "h74")
}

#test
{
    let source =
        """enum T { A, B }
           union P(T) { case .A: a: s32
            case .B: b: s32 }
           struct C { f: maybe func(), n: s32 }
           struct S { p: P, c: C, k: s32 }
           func gives(s: *S) { s.c.f = null }
           impl S { mtd clear() { .c = {}; .p = .B{1} }
            mtd next() { .clear() }
            mtd hand() { gives(me) }
            mtd test() { if .c.f { .next()
              .c.f() }
             if .c.f { .hand()
              .c.f() }
             if .p is .A { .next()
              Swag.print(.p.a) } } }
           #main { var s = S{p: .A{7}, c: C{}, k: 0}
            s.test() }"""
    let call     = "sema_err_nullable_call: cannot call a 'maybe func()' value that can still be null; [help] test the function value against null before calling. Use '!' only when null would break an invariant"
    let payload  = "sema_err_tagged_payload_unproven: access to payload 'a' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant"
    let expected = Format.toString("11:4 %\n13:4 %\n15:18 %", call, call, payload)
    expectMessages(source, expected.toString())
}

// The receiver can be a pointer, which stays known when what it points to changes.
#test
{
    let source =
        """struct S { p: maybe *S, k: s32 }
           impl S { mtd clear() { .p = null; .k = 5 } }
           #main { var o: S; var s = S{ref o, 1}
            if s.p { s.p.clear(); Swag.print(s.p.k) } }"""
    expectOutput(source, "5")
}

// A method that is not `const` counts when its code writes the field, or hands over what holds it.
#test
{
    for code in ["", ".k = 1", "if .p { deref .p = 3 }", "discard .p", ".k += .look()", "var o: S; o.clear()", "discard .k; .act2()"]
    {
        let source = Format.toString("%impl S { mtd act() { % }; mtd act2() { .k = 4 } }\n#main { var x = 3_s32; var s = S{ref x, 1}; if s.p { s.act(); Swag.print(deref s.p) } }", Methods, code)
        expectOutput(source.toString(), "3")
    }

    for code in [".p = null", "me.p = null", ".clear()", "me.clear()", ".act2()", "change(me)", "me.change()", "let q = me; q.p = null", "let q = ref .p; deref q = null", "with me { .p = null }", "deref me = {}", "defer .p = null", "changeField(ref .p)", "let f = func|me|() { me.p = null }; f()"]
    {
        let source = Format.toString("%impl S { mtd act() { % }; mtd act2() { .act(); .p = null } }\n#main { var x = 3_s32; var s = S{ref x, 1}; if s.p { s.act()\nSwag.print(deref s.p) } }", Methods, code)
        expectMessages(source.toString(), Format.toString("13:18 %", Message).toString())
    }
}

// What a method gives itself to is followed, through an interface too.
#test
{
    let source =
        """struct V { file: maybe *s32; n: s32 }
           interface IBack { mtd frames(v: *V)->s32 }
           struct Back { x: s32 }
           impl IBack for Back { mtd impl frames(v: *V)->s32 { v.n += 1; return v.n } }
           var g: Back
           func tick(v: *V) { v.n += 1 }
           impl V { mtd frames()->s32 { let b: IBack = g; return b.frames(me) }
               mtd next() { tick(me) }
               mtd read()->s32 { if not .file { return 0 }
                   .next()
                   let n = .frames()
                   tick(me)
                   return n + deref .file } }
           #main { var x = 5_s32; var v = V{ref x, 0}; Swag.print(v.read()) }"""
    expectOutput(source, "7")
}

// A pointer in a loop is not changed by a method called on it, whatever the method around is named.
#test
{
    let source =
        """struct D { n: s32 }
           impl D { mtd read(i: s32)->s32 { .n += i; return .n } }
           struct R { d: maybe *D }
           impl R { mtd read()->s32 { let d = .d
                   if not d { return 0 }
                   var sum = 0_s32
                   for i in 3 { sum += d.read(cast(s32, i)) }
                   return sum } }
           #main { var d: D; var r = R{ref d}; Swag.print(r.read()) }"""
    expectOutput(source, "4")
}

// Methods of what a field points to do not change the field.
#test
{
    let source =
        """struct Sps { width: s32 }
           impl Sps { mtd offset()->s32 { .width += 1; return .width } }
           struct Dec { sps: maybe *Sps; list: [2, 2] s32; info: [2] s32 }
           struct P { dec: maybe *Dec; qp: s32 }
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
           #main { var s: Sps; var d: Dec; d.sps = ref s; var p: P; p.dec = ref d; Swag.print(p.run()) }"""
    expectOutput(source, "2")
}

// Something on the way does write the field.
#test
{
    expectMessages("struct V { file: maybe *s32; n: s32 }\nfunc reset(v: *V) { v.n = 0\n    v.file = null }\ninterface IBack { mtd frames(v: *V) }\nstruct Back { x: s32 }\nimpl IBack for Back { mtd impl frames(v: *V) { reset(v) } }\nvar g: Back\nimpl V { mtd frames() { let b: IBack = g; b.frames(me) }\n    mtd read()->s32 { if not .file { return 0 }\n        .frames()\n        return deref .file } }\n#main { var v: V; discard v.read() }",
                   "11:22 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant")
    expectMessages("struct Sps { width: s32 }\nstruct Dec { sps: maybe *Sps }\nimpl Dec { mtd drop() { .sps = null } }\nstruct P { dec: maybe *Dec }\nimpl P { mtd apply() { .dec!.drop() }\n    mtd run()->s32 { if not .dec { return 0 }\n        if not .dec.sps { return 1 }\n        .apply()\n        return .dec.sps.width } }\n#main { var p: P; discard p.run() }",
                   "9:16 sema_err_nullable_member_access: member access through 'maybe *Sps' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant")
    expectMessages("struct V { file: maybe *s32; n: s32 }\nfunc reset(v: *V) { v.file = null }\nfunc read(v: *V)->s32\n{\n    if not v.file { return 0 }\n    reset(v)\n    return deref v.file\n}\n#main { var v: V; discard read(ref v) }",
                   "7:18 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant")
}

// A `ref` to a field of what a pointer leads to is no `ref` to the pointer, and a macro does not change what it does not name.
#test
{
    let source =
        """struct M { n: s32 }
           impl M { mtd lock() { .n += 1 } }
           struct S { m: M; k: s32 }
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
           #main { var s: S; Swag.print(catch read(ref s) orelse 9) }"""
    expectOutput(source, "5")
}

// The code of a mixin that is a method is followed like that of the others.
#test
{
    let source =
        """struct Dec { n: s32 }
           struct P { dec: maybe *Dec; qp: s32 }
           impl P
           {
               #[Swag.Mixin]
               mtd bump() { .qp += 1 }
               mtd read()->s32 { .bump(); return .qp }
               mtd run()->s32
               {
                   if not .dec { return 0 }
                   discard .read()
                   return .dec.n + .qp
               }
           }
           #main { var d = Dec{4}; var p = P{ref d, 1}; Swag.print(p.run()) }"""
    expectOutput(source, "6")
}

// A mixin that writes the field is one more writer.
#test
{
    expectMessages("struct Dec { n: s32 }\nstruct P { dec: maybe *Dec; qp: s32 }\nimpl P\n{\n    #[Swag.Mixin]\n    mtd bump() { .dec = null }\n    mtd read()->s32 { .bump(); return .qp }\n    mtd run()->s32\n    {\n        if not .dec { return 0 }\n        discard .read()\n        return .dec.n + .qp\n    }\n}\n#main { var d = Dec{4}; var p = P{ref d, 1}; Swag.print(p.run()) }",
                   "12:16 sema_err_nullable_member_access: member access through 'maybe *Dec' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant")
}

// What the search for the type of a result proves does not make a `!` of the code useless.
#test
{
    let source =
        """struct S { p: maybe *s32 }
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
           #main { var r = R{3}; var w: W; w.style.refr = ref r; Swag.print(w.metrics(), deref w.met2(), w.metrics()) }"""
    expectOutput(source, "333")
}

// What `swc` forgets before a loop can be asserted again in it, although nothing there changes it.
#test
{
    let source =
        """struct S { w: s32 }
           struct D { k: maybe *S; n: s32 }
           struct P { d: maybe *D; n: s32 }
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
           #main { var s = S{3}; var d: D; d.k = ref s; var p: P; p.d = ref d; Swag.print(p.run()) }"""
    expectOutput(source, "9")
}

// A side read first to give its type to the other one proves nothing.
#test
{
    let source =
        """struct S { w: s32 }
           struct D { k: maybe *S; n: s32 }
           struct P { d: maybe *D; n: s32 }
           impl D { mtd test()->bool { return .n == .k!.w } }
           #main { var s = S{3}; var d: D; d.k = ref s; d.n = 3; Swag.print(d.test()) }"""
    expectOutput(source, "true")
}

// A loop that writes nothing keeps the proof, and the buffer of a collection is none.
#test
{
    expectMessages("struct S { w: s32 }\nstruct D { k: maybe *S; n: s32 }\nstruct P { d: maybe *D; n: s32 }\nfunc f(d: *D) { if not d.k { return; }\n    for i in 3 { discard d.k!.w } }\n#main {}",
                   "5:26 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'")
    expectMessages("struct S { w: s32 }\nstruct D { k: maybe *S; n: s32 }\nstruct P { d: maybe *D; n: s32 }\nimpl P { mtd f(d: *D) { for i in 3 { .n = 1; discard d.k!.w; discard d.k!.w } } }\n#main {}",
                   "4:70 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'")
    expectMessages("struct D { b: maybe [*] const u8 }\nfunc f(d: *D, v: [..] const u8)\n{\n    d.b = v.buffer\n    discard d.b![0]\n    d.b = v.buffer\n    discard d.b[0]\n}\n#main {}",
                   "7:13 sema_err_nullable_index: cannot index a 'maybe [*] const u8' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant")
}
