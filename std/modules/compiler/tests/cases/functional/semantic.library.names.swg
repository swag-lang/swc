// Names, facts and conversions that the standard library relies on.

#test
{
    let source =
        """
            namespace N { struct A!{T} { public x: T } }
            struct C { a = -1_s32
             b: N.A!{u32} }
            #main { var c: C
             c.b.x = 4
             var d: N.A!{u8}
             Swag.print(c.b.x, d.x, #sizeof(N.A!{u8}), "\\n") }
            """
    expectOutput(source, "401\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q: f32 = 1 << s
             Swag.print(#typeof(q).name, q, "\\n") }
            #main { f(4) }
            """
    expectOutput(source, "f3216.0\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q = cast(u64, 1 << s)
             Swag.print(#typeof(q).name, q, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "u641099511627776\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q: u64 = 0xFFFF << s
             Swag.print(q, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "72056494526300160\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q: s64 = -1 << s
             Swag.print(q, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "-1099511627776\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q: u64 = (1 << s) | 1
             let r: u64 = (1 << s) + (1 << (s + 1))
             Swag.print(q, r, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "10995116277773298534883328\n")
}

#test
{
    let source =
        """
            func f(s: u32) { var q = 5_u64
             q |= 1 << s
             q = 1 << s
             Swag.print(q, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "1099511627776\n")
}

#test
{
    let source =
        """
            struct S { a: u64 }
            func f(s: u32) { let q = S{1 << s}
             Swag.print(q.a, "\\n") }
            #main { f(40) }
            """
    expectOutput(source, "1099511627776\n")
}

#test
{
    let source =
        """
            func f(s: u32) { let q: u64 = 0xF000000000 >> s
             Swag.print(q, "\\n") }
            #main { f(32) }
            """
    expectOutput(source, "240\n")
}

#test
{
    let source =
        """
            func f(s: u32, c: bool) { let q: u64 = c ? 1 << s : 0
             Swag.print(q, "\\n") }
            #main { f(40, true) }
            """
    expectOutput(source, "1099511627776\n")
}

#test
{
    let source =
        """
            func f(s: u32) { Swag.print(1 << s == 8, (1 << s) > 7, "\\n") }
            #main { f(3) }
            """
    expectOutput(source, "truetrue\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64) { let a = [1_u64, 2, 3]
             Swag.print(a[(1 << s) - 1], e & (1 << s), "\\n") }
            #main { f(1, 4) }
            """
    expectOutput(source, "20\n")
}

#test
{
    let source =
        """
            struct T { x: s32 }
            func f(p: *const void)->s32 { let s = cast(*const T, p)
             return s.x }
            #main { let t = T{4}
             Swag.print(f(ref t), "\\n") }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            func f(p: *const string)->u64 { let s: string = p
             return s.count }
            #main { let s = "abc"
             Swag.print(f(ref s), "\\n") }
            """
    let expected =
        """1:49 sema_err_cannot_cast: 's' needs 'string', but its initial value has type '*const string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func lk(syncObj: *M) { syncObj.lock()
             defer syncObj.unlock() }
            struct M { }
            impl M { mtd lock() { Swag.print("L") }
             mtd unlock() { Swag.print("U") } }
            var g: M
            #main { lk(ref g)
             Swag.print("k\\n") }
            """
    expectOutput(source, "Lk\nU")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func lk(syncObj: *M) { syncObj.lock()
             defer syncObj.unlock() }
            struct M { a: s32 }
            impl M { mtd lock() { Swag.print("L") }
             mtd unlock() { Swag.print("U") } }
            #main { var g: M
             lk(ref g)
             if g.a == 0 { lk(ref g)
              Swag.print("j") }
             Swag.print("k\\n") }
            """
    expectOutput(source, "LLjUk\nU")
}

#test
{
    let source =
        """
            struct Base { public message: maybe string }
            func f(a: maybe any)->maybe string { if a == null { return null }
             return cast(*const Base, a.buffer).message }
            #main { let b = Base{"x"}
             Swag.print(f(b) orelse "n", "\\n") }
            """
    expectOutput(source, "x\n")
}

#test
{
    let source =
        """
            struct Base { public message: maybe string }
            func f(a: maybe any)->maybe string { if a == null { return null }
             let b = a.buffer
             return cast(*const Base, b).message }
            #main { let b = Base{"x"}
             Swag.print(f(b) orelse "n", "\\n") }
            """
    expectOutput(source, "x\n")
}

#test
{
    let source =
        """
            struct Base { public message: maybe string }
            func f(a: maybe any)->maybe string { if a == null { return null }
             let b: *void = a.buffer
             return null }
            #main { let b = Base{"x"}
             Swag.print(f(b) orelse "n", "\\n") }
            """
    let expected =
        """3:6 sema_err_unused_variable: unused variable 'b'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: maybe string)->u64 { if a == null { return 0 }
             let b: [*] const u8 = a.buffer
             return b[0] }
            #main { Swag.print(f("a"), "\\n") }
            """
    expectOutput(source, "97\n")
}

#test
{
    let source =
        """
            func f(a: maybe [..] u8)->u64 { if a == null { return 0 }
             let b: [*] u8 = a.buffer
             return b[0] }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: maybe *const Swag.TypeInfo) { var x = 5
             let v = Swag.makeAny(ref x, p)
             Swag.print(v is s32, "\\n") }
            #main { f(#typeof(s32)) }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func f(p: maybe *const void, t: typeinfo) { let v = Swag.makeAny(p, t)
             Swag.print(v == null, "\\n") }
            #main { f(null, #typeof(s32)) }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            struct Rev!{T} { values: [..] T }
            impl Rev {
             #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) when not ptr
             { for i in .values.count { #inject(stmt, item = .values[i], index = i) } }
             #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item: *T, index: u64)) when ptr
             { for i in .values.count { #inject(stmt, item = ref .values[i], index = i) } }
            }
            struct CRev!{T} { values: [..] const T }
            impl CRev {
             #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) when not ptr
             { for i in .values.count { #inject(stmt, item = .values[i], index = i) } }
            }
            struct Arr!{T} { v: [3] T }
            impl Arr {
             mtd reversed()->Rev!{T} => {values: .v}
             mtd const reversed()->CRev!{T} => {values: .v}
            }
            struct Seq { count: u32 }
            func h() {
             var a: Arr!{Seq}
             a.v[1].count = 4
             for ref q in a.reversed() { Swag.print(q.count)
              q.count += 1 }
             for q in a.reversed() { Swag.print(q.count) }
             Swag.print("\\n") }
            #main { h() }
            """
    expectOutput(source, "040151\n")
}

#test
{
    let source =
        """
            struct Rev!{T} { values: [..] T }
            impl Rev {
             #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) when not ptr
             { for i in .values.count { #inject(stmt, item = .values[i], index = i) } }
             #[Swag.Macro]
             mtd opVisit!{ptr: bool}(stmt: #code(item: *T, index: u64)) when ptr
             { for i in .values.count { #inject(stmt, item = ref .values[i], index = i) } }
            }
            struct CRev!{T} { values: [..] const T }
            impl CRev {
             #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) when not ptr
             { for i in .values.count { #inject(stmt, item = .values[i], index = i) } }
            }
            struct Arr!{T} { v: [3] T }
            impl Arr {
             mtd reversed()->Rev!{T} => {values: .v}
             mtd const reversed()->CRev!{T} => {values: .v}
            }
            struct Seq { count: u32 }
            func h() {
             var a: Arr!{Seq}
             a.v[1].count = 4
             for ref q in a.reversed() { Swag.print(q.count)
              q.count += 1 }
             for q in a.reversed() { Swag.print(q.count) }
             Swag.print("\\n") }
            #main { h() }
            """
    expectOutput(source, "040151\n")
}

#test
{
    let source =
        """
            struct Q { a: s32 }
            func f!{T}() { #static switch T
             { case bool: Swag.print("b")
               case Q: Swag.print("q")
               case string, s32: Swag.print("s")
               default: Swag.print("d") } }
            #main { f!{bool}()
             f!{Q}()
             f!{s32}()
             f!{u8}()
             Swag.print("\\n") }
            """
    expectOutput(source, "bqsd\n")
}

#test
{
    let source =
        """
            struct R!{T} { a: u64 }
            impl R {
             private func cl(f: *const s32, d: [*] u8, count: u64) { Swag.print(deref f, d[0], count) }
             mtd go(count: u64) { var x = 4_s32
              var y = 3_u8
              .cl(ref x, cast([*] u8, ref y), count) }
            }
            #main { var r: R!{s32}
             r.go(7)
             Swag.print("\\n") }
            """
    expectOutput(source, "437\n")
}

#test
{
    let source =
        """
            struct R { a: u64 }
            impl R {
             private func cl(f: *const s32, d: [*] u8, count: u64) { Swag.print(deref f, d[0], count) }
             mtd go(count: u64) { var x = 4_s32
              var y = 3_u8
              .cl(ref x, cast([*] u8, ref y), count) }
            }
            #main { var r: R
             r.go(7)
             Swag.print("\\n") }
            """
    expectOutput(source, "437\n")
}

#test
{
    let source =
        """
            struct Q { s: s32 }
            func inc(q: *Q) { q.s += 1 }
            func mk()->Q => {3}
            #main { let q = mk()
             inc(ref q)
             Swag.print(q.s, "\\n") }
            """
    let expected =
        """5:6 sema_err_cannot_cast_const: argument 1 for call to 'inc' cannot cast from '*const Q' to '*Q', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Q { s: s32 }
            func f(q: Q) { q.s = 4
             Swag.print(q.s) }
            #main { f({3}) }
            """
    let expected =
        """2:16 sema_err_assign_to_const: cannot modify read-only parameter 'q' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Q { s: s32 }
            func mk(a: s32)->Q => {a}
            #main { var z = 3
             z += 1
             let q = mk(z)
             q = {4}
             Swag.print(q.s) }
            """
    let expected =
        """
            6:2 sema_err_assign_to_let: cannot assign to 'let' variable 'q'; [help] declare it with 'var' if reassignment is needed
            5:6 sema_note_let_variable_declared_here: 'let' variable 'q' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { a: s32 }
            impl P { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(left, right, index: u64)) when not ptr
             { for i in 2 { #inject(stmt, left = i, right = .a, index = i) } } }
            #main { var p = P{7}
             for a, b, c in p { Swag.print(a, b, c) }
             for _, _, _ in p { Swag.print("x") }
             Swag.print("\\n") }
            """
    expectOutput(source, "070171xx\n")
}

#test
{
    let source =
        """
            struct P { a: s32 }
            impl P { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(left, right, index: u64)) when not ptr
             { for i in 2 { #inject(stmt, left = i, right = .a, index = i) } } }
            #main { var p = P{7}
             for a, b, c, d in p { Swag.print(a, b, c, d) } }
            """
    let expected =
        """
            6:15 sema_err_too_many_aliases: too many call-site aliases: expected at most 3, found 4; [help] remove the extra aliases, or declare more alias slots
            3:12 sema_note_generic_context: while checking generic function 'opVisit' with ptr = false
            6:2 sema_note_generic_requested_here: this specialization originates here
            6:2 sema_note_expansion_invoked_here: macro 'opVisit' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { for a, b, c in [1, 2] { Swag.print(a, b, c) } }"""
    let expected =
        """1:19 sema_err_foreach_too_many_names: too many bindings in 'for' loop: expected at most 2, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { for a, b, c in 0 to 3 { Swag.print(a, b, c) } }"""
    let expected =
        """1:19 sema_err_foreach_too_many_names: too many bindings in 'for' loop: expected at most 2, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B }
            #main { for a, b, c in E { Swag.print(a, b, c) } }
            """
    let expected =
        """2:19 sema_err_foreach_too_many_names: too many bindings in 'for' loop: expected at most 2, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { for a, b, c in 3 { Swag.print(a, b, c) } }"""
    let expected =
        """1:19 sema_err_foreach_too_many_names: too many bindings in 'for' loop: expected at most 2, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { a: s32 }
            impl B
            {
                mtd get()->s32 => 1
                mtd const get()->s32 => 2
            }
            func make()->B => {a: 1}
            func use(b: B, m: *B, c: *const B)
            {
                Swag.print(b.get(), m.get(), c.get())
            }
            #main
            {
                var a: B
                let b = make()
                Swag.print(a.get(), b.get(), make().get())
                use(b, ref a, ref b)
            }
            """
    expectOutput(source, "122212")
}

#test
{
    let source =
        """
            func eq(dst, src: maybe [..] const u8)->bool => dst.count == src.count
            func eq!{T}(dst, src: maybe [..] const T)->bool => dst.count == src.count + 1
            #main { var f: [3] u8
             Swag.print(eq(f, [4, 5, 6]))
             var g: [3] s32
             Swag.print(eq(g, [4, 5, 6])) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            func eq(dst, src: maybe [..] const u8)->bool => dst.count == src.count
            #main { var f: [3] u8
             Swag.print(eq(f, [4, 5, 6])) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func eq(dst, src: maybe [..] const u8)->bool => dst.count == src.count
            func eq(dst, src: maybe [..] const s8)->bool => dst.count == src.count
            #main { var f: [3] u8
             Swag.print(eq(f, [4, 5, 6])) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func eq(src: maybe [..] const u8)->bool => src.count == 3
            func eq!{T}(src: maybe [..] const T)->bool => src.count != 3
            #main { var f: [3] u8
             Swag.print(eq(f))
             Swag.print(eq([1_u8, 2, 3])) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            func eq(src: maybe [..] const u8)->bool => src.count == 3
            func eq!{T}(src: maybe [..] const T)->bool => src.count != 3
            #main {
             Swag.print(eq([1, 2, 3])) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func eq(src: [..] const u8)->s32 => 8 * cast(s32, src.count)
            func eq(src: [..] const s32)->s32 => 32 * cast(s32, src.count)
            #main { Swag.print(eq([1, 2, 3])) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'eq'
            1:6 sema_note_could_be: could refer to a function 'eq'
            2:6 sema_note_could_be: could refer to a function 'eq'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func eq(src: [..] const f32)->s32 => 8 * cast(s32, src.count)
            func eq(src: [..] const s32)->s32 => 32 * cast(s32, src.count)
            #main { Swag.print(eq([1, 2, 3])) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'eq'
            1:6 sema_note_could_be: could refer to a function 'eq'
            2:6 sema_note_could_be: could refer to a function 'eq'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd get()->s32, }
            struct A { a: s32 }
            impl I for A { mtd impl get()->s32 => .a }
            struct B { x: s32
             using base: A }
            struct C { x: s32 }
            func look(p: *void, t: *const Swag.TypeInfo)->s32
            { if let i = Swag.makeInterface(p, t, I) { return i.get() }
             return -1 }
            #main { var a = A{4}
             var b = B{1, {7}}
             var c = C{9}
             Swag.print(look(ref a, #typeof(A)), look(ref b, #typeof(B)), look(ref c, #typeof(C))) }
            """
    expectOutput(source, "47-1")
}

#test
{
    let source =
        """
            func w(s: string) { Swag.print("[", s, "]") }
            func f!{T}(value: T)
            { #static switch T
             {
             case bool: Swag.print("bool")
             case string: w(value)
             default: Swag.print("other")
             } }
            #main { let s: maybe string = "abc"
             f!{maybe string}(s) }
            """
    expectOutput(source, "other")
}

#test
{
    let source =
        """
            func f!{T}()
            { #static switch T
             {
             case bool: Swag.print("bool")
             case string: Swag.print("string")
             default: Swag.print("other")
             } }
            #main {
             f!{maybe string}() }
            """
    expectOutput(source, "other")
}

#test
{
    let source =
        """
            func w(s: string) { Swag.print("[", s, "]") }
            func f!{T}(value: T)
            { w(value) }
            #main { let s: maybe string = "abc"
             f!{maybe string}(s) }
            """
    let expected =
        """
            3:5 sema_err_cannot_cast: argument 1 for call to 'w' has type 'maybe string', but parameter 's' needs 'string'
            2:6 sema_note_generic_context: while checking generic function 'f' with T = maybe string
            5:2 sema_note_generic_requested_here: this specialization originates here
            1:8 sema_note_parameter_declared_here: parameter 's' of 'w' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func w(s: string) { Swag.print("[", s, "]") }
            func f!{T}(value: T)
            { w(value) }
            #main { let s: maybe string = "abc"
             f!{maybe string}(s)
             f!{maybe string}(null) }
            """
    let expected =
        """
            3:5 sema_err_cannot_cast: argument 1 for call to 'w' has type 'maybe string', but parameter 's' needs 'string'
            2:6 sema_note_generic_context: while checking generic function 'f' with T = maybe string
            5:2 sema_note_generic_requested_here: this specialization originates here
            1:8 sema_note_parameter_declared_here: parameter 's' of 'w' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { const T = #typeof(maybe string)
             Swag.print(T == string, T == #typeof(string), #typeof(maybe string) == string) }
            """
    expectOutput(source, "truetruetrue")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            alias A = s32
            #[Swag.Strict]
            alias Z = s32
            func f!{T}(n: s32)
            { #static switch T
             {
             case *S: Swag.print(n, "ptr ")
             case *const S: Swag.print(n, "cptr ")
             case s32: Swag.print(n, "s32 ")
             case Z: Swag.print(n, "Z ")
             case #type [..] const u8: Swag.print(n, "cs ")
             case S: Swag.print(n, "S ")
             default: Swag.print(n, "other ")
             } }
            #main {
             f!{maybe *S}(1)
             f!{*S}(2)
             f!{*const S}(3)
             f!{A}(4)
             f!{Z}(5)
             f!{maybe [..] const u8}(6)
             f!{#type [..] const u8}(7)
             f!{#type [..] u8}(8)
             f!{S}(9)
             f!{maybe *const S}(10) }
            """
    expectOutput(source, "1other 2ptr 3cptr 4s32 5Z 6other 7cs 8other 9S 10other ")
}

#test
{
    let source =
        """
            func f!{T}(n: s32)
            { #static switch T
             {
             case string: Swag.print(n, "s ")
             case maybe string: Swag.print(n, "ms ")
             case maybe any: Swag.print(n, "ma ")
             case any: Swag.print(n, "a ")
             default: Swag.print(n, "other ")
             } }
            #main { f!{string}(1)
                f!{maybe string}(2)
                f!{any}(3)
                f!{maybe any}(4) }
            """
    expectOutput(source, "1s 2ms 3a 4ma ")
}

#test
{
    let source =
        """
            func f!{T}(n: s32)
            { #static switch T
             {
             case string: Swag.print(n, "s ")
             case string: Swag.print(n, "ms ")
             default: Swag.print(n, "other ")
             } }
            #main { f!{string}(1) }
            """
    let expected =
        """
            5:7 sema_err_static_switch_case_duplicate: duplicate static case value 'string'; [help] remove the duplicate case value
            1:6 sema_note_generic_context: while checking generic function 'f' with T = string
            8:9 sema_note_generic_requested_here: this specialization originates here
            4:7 sema_note_previous_case_value: previous case value is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(n: s32)
            { #static switch T
             {
             case string: Swag.print(n, "s ")
             case string: Swag.print(n, "ms ")
             default: Swag.print(n, "other ")
             } }
            #main { f!{maybe string}(1) }
            """
    let expected =
        """
            5:7 sema_err_static_switch_case_duplicate: duplicate static case value 'string'; [help] remove the duplicate case value
            1:6 sema_note_generic_context: while checking generic function 'f' with T = maybe string
            8:9 sema_note_generic_requested_here: this specialization originates here
            4:7 sema_note_previous_case_value: previous case value is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct R { x, y, w, h: s32 }
            func f(_: P)->s32 => 1
            func f(_: R)->s32 => 2
            #main { Swag.print(f({1, 2, 3, 4}), f({x: 1, h: 3})) }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct R { x, y, w, h: s32 }
            func f(_: P)->s32 => 1
            func f(_: R)->s32 => 2
            #main { Swag.print(f({1, 2})) }
            """
    let expected =
        """
            5:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            3:6 sema_note_could_be: could refer to a function 'f'
            4:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct R { x: string
             y: s32 }
            func f(_: P)->s32 => 1
            func f(_: R)->s32 => 2
            #main { Swag.print(f({1, 2}), f({"a", 2})) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct R { x: maybe string
             y: s32 }
            func f(_: P)->s32 => 1
            func f(_: R)->s32 => 2
            #main { Swag.print(f({"a", 2})) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct Q { a, b: f32 }
            func f(_: P)->s32 => 1
            func f(_: Q)->s32 => 2
            #main { Swag.print(f({1.5, 2}))
             Swag.print(f({a: 1, b: 2})) }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct Q { a, b: s32 }
            func f(_: P)->s32 => 1
            func f(_: Q)->s32 => 2
            #main { Swag.print(f({1, 2})) }
            """
    let expected =
        """
            5:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            3:6 sema_note_could_be: could refer to a function 'f'
            4:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            func f(_: P)->s32 => 1
            func f(_: s32)->s32 => 2
            #main { Swag.print(f({1, 2, 3})) }
            """
    let expected =
        """
            4:20 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            4:29 sema_note_overload_candidate_failed: candidate 'f' stops here: struct literal for 'P' provides 3 fields, but the destination needs 2
            4:23 sema_note_overload_candidate_failed: candidate 'f' stops here: record construction needs a field name
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            impl P { mtd const opBinary!{op: Swag.Operator}(o: P)->P => {.x + o.x, .y + o.y}
             mtd const opBinary!{op: Swag.Operator}(o: s32)->P => {.x + o, .y + o} }
            #main { let p = P{1, 2}
             let q = p + {3, 4}
             let r = p + 5
             Swag.print(q.x, q.y, r.x, r.y) }
            """
    expectOutput(source, "4667")
}

#test
{
    let source =
        """
            struct V { x, y: s32 }
            struct P { x, y, z: s32 }
            impl P { mtd const opBinary!{op: Swag.Operator}(o: V)->P => {.x + o.x, .y + o.y, .z} }
            #main { let p = P{1, 2, 9}
             let q = p + {3, 4}
             Swag.print(q.x, q.y) }
            """
    expectOutput(source, "46")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            impl P { mtd opAssign!{op: Swag.Operator}(o: P) { .x += o.x
                .y += o.y } }
            #main { var p = P{1, 2}
             p += {3, 4}
             Swag.print(p.x, p.y) }
            """
    expectOutput(source, "46")
}

#test
{
    let source =
        """
            func f(a: s32)->s32 => a
            func f(a: s64)->s32 => cast(s32, a) + 100
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            func g!{T}(a, b, c: T)->s32 => cast(s32, a + b + c) + 300
            #main { Swag.print(g(1, 2), " ", g(1, 2, 3), " ", g(1.0, 2.0), " ", g(1_f32, 2_f32), " ", g(1_u8, 2)) }
            """
    let expected =
        """
            7:51 sema_err_ambiguous_symbol: ambiguous function name 'g'
            4:6 sema_note_could_be: could refer to a function 'g'
            5:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { let a: f64 = 18446744073709551616 }"""
    let expected =
        """1:13 sema_err_unused_variable: unused variable 'a'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let x = 18446744073709551616_f64
             let y = -x
             Swag.print(x == 1.8446744073709551616e19, y == -1.8446744073709551616e19) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            #main { var a = 3
             Swag.check(a == 3)
             Swag.check(a > 2, "m")
             let p: maybe *s32 = ref a
             Swag.check(p != null)
             Swag.print(deref p) }
            """
    let expected =
        """6:19 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u32 { R = 1
             W = 2 }
            func has!{T}(a, b: T)->bool => a & b == b
            func g!{T}(p: *T, b: T) { deref p |= b }
            #main { var f = F.R | F.W
             Swag.print(has(f, .R), has(f, .R | .W), has(f, (.R)))
             f = .R
             g(ref f, .R | .W)
             Swag.print(f == F.R | F.W) }
            """
    expectOutput(source, "truetruetruetrue")
}

#test
{
    let source =
        """
            struct D { s: f64 }
            impl D { mtd opSetLiteral!{suffix: string}(v: f64) { #static if suffix == "min" { .s = v * 60 } else { .s = v } }
             mtd opSetLiteral!{suffix: string}(v: s64) { #static if suffix == "min" { .s = cast(f64, v * 60) } else { .s = cast(f64, v) } } }
            using Swag
            #main { let d: D = 2_min
             let e: D = 2_sin
             Swag.print(d.s, " ", e.s) }
            """
    expectOutput(source, "120.0 2.0")
}

#test
{
    let source =
        """
            func min(a, b: s32)->s32 => a
            struct D { s: f64 }
            impl D { mtd opSetLiteral!{suffix: string}(v: s64) { #static if suffix == "min" { .s = cast(f64, v * 60) } else { .s = cast(f64, v) } } }
            #main { let d: D = 2_min
             Swag.print(d.s) }
            """
    let expected =
        """1:13 sema_err_unused_parameter: unused parameter 'b'; [help] name it '_', or keep the name with 'discard b'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { b: s32 }
            impl A { mtd reversed()->s32 => 1
             mtd const reversed()->s32 => 2
             mtd go(n: u64) { for i in reversed(n) { Swag.print(i) } } }
            #main { var a: A
             a.go(3)
             Swag.print(a.reversed()) }
            """
    expectOutput(source, "2101")
}

#test
{
    let source =
        """
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min!{T}(x, y, z: T)->T => Swag.min(Swag.min(x, y), z)
            func min(x, y: f32)->f32 => Swag.min(x, y)
            func min(x, y: f64)->f64 => Swag.min(x, y)
            #main { Swag.print(min(5, 2), min(5, 2, 1), min(1.5, 2.5)) }
            """
    let expected =
        """
            5:45 sema_err_ambiguous_symbol: ambiguous function name 'min'
            3:6 sema_note_could_be: could refer to a function 'min'
            4:6 sema_note_could_be: could refer to a function 'min'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func min(x, y: f32)->f32 => Swag.min(x, y)
            func min(x, y: f64)->f64 => Swag.min(x, y)
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min!{T}(x, y, z: T)->T => Swag.min(Swag.min(x, y), z)
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            namespace M { func min(x, y: f32) => Swag.min(x, y)
             func min(x, y: f64) => Swag.min(x, y)
             func min!{T}(x, y: T)->T => Swag.min(x, y) }
            #main { Swag.print(M.min(5, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct A { a: [4] u8 }
            impl A { mtd const opIndexPtr(i: u64)->*const u8 => ref .a[i]
             mtd opIndexPtr(i: u64)->*u8 => ref .a[i] }
            func mk()->A { return {a: [1, 2, 3, 4]} }
            #main { let y = mk()
             y[1] = 7
             Swag.print(y[1]) }
            """
    let expected =
        """
            6:2 sema_err_assign_to_let: cannot assign to 'let' variable 'y'; [help] declare it with 'var' if reassignment is needed
            5:13 sema_note_let_variable_declared_here: 'let' variable 'y' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { a: [4] u8 }
            impl A { mtd const opIndex(i: u64)->u8 => .a[i]
             mtd opIndexSet(i: u64, v: u8) { .a[i] = v } }
            func mk()->A { return {a: [1, 2, 3, 4]} }
            #main { let y = mk()
             y[1] = 7
             Swag.print(y[1]) }
            """
    let expected =
        """
            6:2 sema_err_assign_to_let: cannot assign to 'let' variable 'y'; [help] declare it with 'var' if reassignment is needed
            5:13 sema_note_let_variable_declared_here: 'let' variable 'y' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { for i in reversed(3_u64) { Swag.print(i) } }"""
    expectOutput(source, "210")
}

#test
{
    let source =
        """
            struct A { b: s32 }
            impl A {
             mtd go(n: u64) { for i in reversed(n) { Swag.print(i) } } }
            #main { var a: A
             a.go(3) }
            """
    expectOutput(source, "210")
}

#test
{
    let source =
        """
            struct S { a: s32
             b: s32 }
            #main { with let s = S{a: 1} { .a = 5
             .b += 2 }
             let t = S{a: 1}
             with t { Swag.print(.a) } }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct S { a: s32
             c: [4] s32 }
            impl S { mtd s(v: s32) { .a = v } }
            #main { with let s = S{a: 1} { .a = 5
             .c[1] = 3
             .s(4)
             Swag.print(s.a, s.c[1]) } }
            """
    expectOutput(source, "43")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func check(c: *C, v: s32) { g.w = null }
            func f2(a: *s32, b: s32)->s32 { Swag.print(b)
             return deref a + b }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let context = ens()
             let k = unwrap context.conn
             let m = unwrap context.conn }
            """
    let expected =
        """
            5:12 sema_err_unused_parameter: unused parameter 'c'; [help] name it '_', or keep the name with 'discard c'
            5:19 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            12:17 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*s32' that cannot be null here; [help] remove 'unwrap'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             expect ck(f2(unwrap c.conn, 1))
             expect ck(f2(unwrap c.conn, 1)) }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             discard catch ck(f2(unwrap c.conn, 1))
             discard catch ck(f2(unwrap c.conn, 1)) }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             expect ck(f2(unwrap c.conn, 1))
             let u: *s32 = c.conn
             Swag.print(deref u) }
            """
    let expected =
        """12:16 sema_err_cannot_cast: 'u' needs '*s32', but its initial value has type 'maybe *s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             discard f2(unwrap c.conn, 1)
             expect ck(1)
             let u: *s32 = c.conn
             Swag.print(deref u) }
            """
    expectOutput(source, "13")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             discard f2(unwrap c.conn, 1)
             expect ck(f2(unwrap c.conn, 1)) }
            """
    let expected =
        """12:22 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*s32' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             assume ck(f2(unwrap c.conn, 1))
             assume ck(f2(unwrap c.conn, 1)) }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             if c.conn { expect ck(1)
             Swag.print(deref c.conn) } }
            """
    expectOutput(source, "13")
}

#test
{
    let source =
        """
            struct C { conn: maybe *s32
             w: maybe *s32 }
            var g: C
            var gx = 3
            func f2(a: *s32, b: s32)->s32 => deref a + b
            func ck(v: s32) fail { if v < 0 { fail Swag.BaseError{} }
             Swag.print(v) }
            func ens()->*C => ref g
            #main { g.conn = ref gx
             let c = ens()
             var q: maybe *s32 = c.conn
             if q { expect ck(1)
             Swag.print(deref q) } }
            """
    expectOutput(source, "13")
}

#test
{
    let source =
        """
            struct V { d: [3] u8 }
            impl V { mtd reversed()->ReversedSlice!{u8} => reverseSlice(.d[0 until 3])
             mtd const reversed()->ConstReversedSlice!{u8} => reverseSlice(me.d[0 until 3]) }
            #main { var v = V{[1, 2, 3]}
             for a in v.reversed() { Swag.print(a) }
             let w = V{[1, 2, 4]}
             for a in w.reversed() { Swag.print(a) } }
            """
    expectOutput(source, "321421")
}

#test
{
    let source =
        """
            #main { let t: maybe typeinfo = null
             Swag.print(t == null)
             var a: any = null
             Swag.print(Swag.kindOf(a) == null) }
            """
    let expected =
        """3:15 sema_err_cannot_cast: 'a' needs 'any', but its initial value has type 'null'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let c = Swag.compiler()
             let cfg = unwrap c.getBuildCfg()
             Swag.print(cfg.errorAllocatorCapacity != 0) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            struct C { v: [2] s32 = [10, 20] }
            impl C { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64)) { for idx in 2 { #inject(stmt, item = me.v[idx], index = idx) } } }
            #main { var v = C{}
             for a, b, c in v {} }
            """
    let expected =
        """
            5:12 sema_err_too_many_aliases: too many call-site aliases: expected at most 2, found 3; [help] remove the extra aliases, or declare more alias slots
            3:12 sema_note_generic_context: while checking generic function 'opVisit' with ptr = false
            5:2 sema_note_generic_requested_here: this specialization originates here
            5:2 sema_note_expansion_invoked_here: macro 'opVisit' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var T: s64
            func ap(v: s64) { T = T * 10 + v }
            #[Swag.Mixin]
            func mx(f: bool) fail { defer #fail ap(1)
             defer #nofail ap(2)
             if f { fail Swag.BaseError{} } }
            func run(f: bool)->s64 { T = 0
             catch mx(f)
             return T }
            #main { Swag.print(run(true), " ", run(false)) }
            """
    expectOutput(source, "1 2")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias St = s32
            struct B {}
            impl B { #[Swag.Implicit]
             mtd const opCast()->St => cast(St, 12) }
            func c(v: s32) { Swag.print(v) }
            #main { var b: B
             c(b) }
            """
    let expected =
        """
            8:4 sema_err_cannot_cast: argument 1 for call to 'c' has type 'B', but parameter 'v' needs 's32'
            6:8 sema_note_parameter_declared_here: parameter 'v' of 'c' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(p: maybe *s32)->s32 { scope { Swag.assert(p != null)
             discard deref p }
             return deref p }
            #main { var a = 3
             Swag.print(g(ref a)) }
            """
    let expected =
        """3:15 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            struct M { v: s32 }
            impl I for M { mtd const impl a()->s32 => .v }
            alias A = I
            #main { var m = M{42}
             var value = cast(maybe A, cast(I, ref m))
             let boxed = Swag.makeAny(ref value, #typeof(value))
             let ex = assume cast (A, boxed)
             Swag.print(cast(I, ex).a()) }
            """
    expectOutput(source, "42")
}

#test
{
    let source =
        """
            var T: s64
            func ap(v: s64) { T = T * 10 + v }
            #[Swag.Mixin]
            func mx(f: bool) fail { defer ap(1)
             if f { fail Swag.BaseError{} }
             ap(3) }
            func run(f: bool)->s64 { T = 0
             expect mx(f)
             ap(4)
             return T }
            func run2(f: bool)->s64 { T = 0
             catch mx(f) as e { ap(5) }
             ap(4)
             return T }
            #main { Swag.print(run(false), " ", run2(false), " ", run2(true)) }
            """
    let expected =
        """12:17 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(p: maybe *s32)->s32 { scope { if p == null { return 0 } }
             return deref p }
            #main { var a = 3
             Swag.print(g(ref a)) }
            """
    let expected =
        """2:15 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = s32
            #main { var v = cast(A, 4)
             let boxed = Swag.makeAny(ref v, #typeof(v))
             Swag.print(cast(s32, assume cast (A, boxed))) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = *s32
            #main { var x = 4
             var v: maybe A = cast(A, ref x)
             let boxed = Swag.makeAny(ref v, #typeof(v))
             Swag.print(deref cast(*s32, assume cast (A, boxed))) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { struct V { x: s32 }
             func t(v: #move V) { Swag.print(v.x) }
             var v: V
             t(#move v)
             t(v) }
            """
    expectOutput(source, "00")
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|ref p|()->s32 { if p != null { return deref p }
             return -1 }
             return r() }
            #main { Swag.print(n(null)) }
            """
    let expected =
        """2:59 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|p|()->s32 { if p != null { return deref p }
             return -1 }
             return r() }
            #main { var a = 4
             Swag.print(n(null), n(ref a)) }
            """
    expectOutput(source, "-14")
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|ref p|()->s32 { if let q = p { return deref q }
             return -1 }
             p = null
             return r() }
            #main { var a = 4
             Swag.print(n(null), n(ref a)) }
            """
    expectOutput(source, "-1-1")
}

// A function of the runtime is found by its name alone when nothing else of its source was used.
#test
{
    let source =
        """
            #main
            {
                let values = [2, 4, 6]
                for left, right in pairsView(values) { Swag.print(left, right, " ") }
            }
            """
    expectOutput(source, "24 46 ")
}
