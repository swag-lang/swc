// Checks that programs of many kinds give the results and the messages of the C++ compiler.

#test
{
    let source =
        """#[Swag.Mixin] func decl() { var aa: u64
            var bb: u64 }
           #main { decl()
            bb = 1
            Swag.print(bb) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """enum State { Ready = 0
            Alias = Ready
            Running
            Done }
           func rank(state: State, p: bool)->s32 { switch state { case .Ready where p: return 1
            case .Ready where true: return 2
            case .Running to .Done: return 3 } }
           #main { Swag.print(rank(.Ready, true), rank(.Alias, false), rank(.Done, true)) }"""
    expectOutput(source, "123")
}

#test
{
    let source =
        """enum Slot { A, B, C }
           #main { let values: [Slot] s32 = [10, 20, 30]
            for v, s in values { #assert(#typeof(s) == Slot)
             Swag.print(v, cast(s32, s)) } }"""
    expectOutput(source, "100201302")
}

#test
{
    let source =
        """#[Swag.EnumFlags] enum Bits: u32 { A, B, C }
           #main { for i in Bits.count { #assert(#typeof(i) == u32)
            Swag.print(i) } }"""
    expectOutput(source, "012")
}

#test
{
    let source =
        """enum E { A, B }
           #[Swag.Strict] alias S = E
           #main { let s = S.B
            #assert(#typeof(s) == E)
            Swag.print(s == E.B) }"""
    expectOutput(source, "true")
}

#test
{
    let source =
        """struct I { x: s32 }
           struct O { using p: maybe *I }
           #main { var i: I
            i.x = 6
            var a: O
            a.p = ref i
            let x = a.x
            Swag.print(x) }"""
    expectOutput(source, "6")
}

#test
{
    let source =
        """func f(x: s32, y: s32 = 100)->s32 => x + y
           #main { let p = ref f
            Swag.print(p(50)) }"""
    expectOutput(source, "150")
}

#test
{
    let source =
        """#main { #assert(#typeof({values: [9, 4, 1], bias: 1}.values) == [3] const s32)
            Swag.print(1) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """struct T { f: maybe [..] const s32 }
           func s(t: T)->s32 { var r = 0
            for i in t.f.count { let p = ref t.f[i]
             r += deref p }
            return r }
           #main { Swag.print(s(T{[1, 2, 3]})) }"""
    let expected =
        """3:35 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#[Swag.Strict] alias SP = [*] s32
           #main { var d = [1, 2]
            let a = cast(SP, cast([*] s32, ref d[0]))
            let b = cast(SP, cast([*] s32, ref d[1]))
            Swag.print((a <=> b) == -1, a <=> b, a < b) }"""
    expectOutput(source, "true-1true")
}

#test
{
    let source =
        """const A: [?] u32 = [[1], [2]]
           #assert(#typeof(A) == #type [2] [1] u32)
           #main { Swag.print(A[1][0]) }"""
    expectOutput(source, "2")
}

#test
{
    let source =
        """#main { let f = true
            #assert(#typeof(f ? [0_u16, 1] : [2_u16, 3]) == #type [2] u16)
            let l = f ? [2, 3] : [0_u8, 1]
            #assert(#typeof(l) == #type [2] u8)
            Swag.print(l[1]) }"""
    expectOutput(source, "3")
}

#test
{
    let source =
        """struct P { x: s32 }
           alias B6 = *const ([4] s32)
           alias B4 = **const P
           #main { Swag.print(#nameof(B6), " ", #nameof(B4), " ", #nameof([4] s32), " ", #nameof(#type *[4] s32), " ", #nameof(#type *const s32), " ", #nameof(#type [..] [2] s32), " ", #nameof(#type *const (*P))) }"""
    expectOutput(source, "*const ([4] s32) **const P [4] s32 *[4] s32 *const s32 [..] [2] s32 *const (*P)")
}

#test
{
    let source =
        """#[Swag.Strict] alias QP = *s32
           #[Swag.Strict] alias QS = [..] s32
           #main { Swag.print(#fullnameof(#type const QP), " ", #fullnameof(#type const QS), " ", #nameof(#type const QP), " ", #nameof(#type QP)) }"""
    expectOutput(source, "*const s32 [..] const s32 *const s32 QP")
}

#test
{
    let source =
        """func pick(x: f64)->f64 => x
           namespace N { func pick(x: f32)->f32 => x
            func pick(x: f64)->f64 => x }
           using N
           #main { let a: f32 = 1.0
            #assert(#typeof(pick(a)) == f32)
            let b: f64 = 2.0
            Swag.print(pick(a) == 1.0, pick(b) == 2.0) }"""
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """#[Swag.Macro] func mac(payload: s32)->s32 { let cb = func|payload|()->s32 { return payload }
            return cb() }
           #main { Swag.print(mac(5)) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """func pp(v: *void)->*void => v
           const V = #run pp(cast(*void, 0x1234_u64))
           #main { Swag.print(cast(u64, V)) }"""
    expectOutput(source, "4660")
}

#test
{
    let source =
        """func tp(c: bool, a, b: maybe *const s32)->maybe *const s32 => c ? a : b
           const V = #run tp(false, null, null)
           #main { Swag.print(V == null) }"""
    expectOutput(source, "true")
}

#test
{
    let source =
        """#main { var arr: [3] s32 = [1, 2, 3]
            for v in (arr).reversed() { Swag.print(v) }
            for v in arr.reversed() { Swag.print(v) } }"""
    expectOutput(source, "321321")
}

#test
{
    let source =
        """enum R { Red, Green }
           enum C { Red, Blue }
           func e(c: C)->s32 => 1 + cast(s32, c)
           func e(rendition: R)->s32 => 102 + cast(s32, rendition)
           #main { let r = R.Red
            switch r { case .Red: Swag.print(e(.Red), e(rendition: .Red), e(.Blue))
            default: break } }"""
    expectOutput(source, "1021022")
}

#test
{
    let source =
        """#main { let f = true
            let v = 3_u8
            Swag.print(#nameof(#typeof(f ? [0_u16, 1] : [2_u16, 3])), " ", #nameof(#typeof([1, 2])), " ", #nameof(#typeof({values: [9, 4, 1], bias: 1}.values)), " ", #nameof(#typeof({values: [9, 4, 1], bias: 1})))
            let r = {values: [9, 4, 1], bias: 1}
            Swag.print(" ", #nameof(#typeof(r.values)), " ", #nameof(#typeof(r)), " ", #nameof(#typeof([v, 2])))
            let q = [1, 2]
            Swag.print(" ", #nameof(#typeof(q)), " ", #nameof(#typeof(f ? [v, 1] : [v, 2])))
            let l = f ? [0_u8, 1] : [2, 3]
            Swag.print(" ", #nameof(#typeof(l)), " ", #nameof(#typeof(f ? [0_u8, 1] : [2, 3])), " ", #nameof(#typeof(f ? q : [2, 3]))) }"""
    expectOutput(source, "[2] u16 [2] const s32 [3] const s32 {values: [3] s32, bias: s32} [3] s32 {values: [3] s32, bias: s32} [2] const u8 [2] s32 [2] u8 [2] u8 [2] u8 [2] s32")
}

#test
{
    let source =
        """#main { let a = [{x: 1, y: 2_u8}, {x: 3_u8, y: 4}]
            Swag.print(#nameof(#typeof(a)))
            let b = [{x: [1, 2], y: 2_u8}, {x: [3_u8, 5], y: 4}]
            Swag.print(" ", #nameof(#typeof(b)))
            let c = [{x: 1.5}, {x: 2}]
            Swag.print(" ", #nameof(#typeof(c))) }"""
    expectOutput(source, "[2] {x: s32, y: s32} [2] {x: [2] s32, y: s32} [2] {x: f32}")
}

#test
{
    let source =
        """#main { let c = [{x: 1_u8}, {x: 2_u16}]
            Swag.print(" ", #nameof(#typeof(c))) }"""
    expectOutput(source, " [2] {x: u16}")
}

#test
{
    let source =
        """#main { let c = [{x: 1_u8}, {x: 300}]
            Swag.print(" ", #nameof(#typeof(c)), c[1].x) }"""
    expectOutput(source, " [2] {x: s32}300")
}

#test
{
    let source =
        """#main { let c = [{x: 1}, {x: 3_u8}]
            Swag.print(" ", #nameof(#typeof(c)), c[1].x) }"""
    expectOutput(source, " [2] {x: s32}3")
}

#test
{
    let source =
        """#main { let c = [1_u8, 6]
            let d = [6, 1_u8]
            Swag.print(" ", #nameof(#typeof(c)), #nameof(#typeof(d))) }"""
    expectOutput(source, " [2] u8[2] u8")
}

#test
{
    let source =
        """#main { let r = {scale: 1.5, code: 9_u8}
            let s = {a: 1.5, b: 2}
            Swag.print(#nameof(#typeof(r)), " ", #nameof(#typeof(s)), " ", #nameof(#typeof(1.5))) }"""
    expectOutput(source, "{scale: f32, code: u8} {a: f32, b: s32} f32")
}

#test
{
    let source =
        """struct H { v: s32 }
           func h()->H => H{7}
           #main { let r = {scale: 1.5, o: h(), rank: 5, code: 9_u8}
            Swag.print(#nameof(#typeof(r))) }"""
    expectOutput(source, "{scale: f32, o: H, rank: s32, code: u8}")
}

#test
{
    let source =
        """func h()->s32 => 7
           #main { let r = {scale: 1.5, o: h(), rank: 5}
            Swag.print(#nameof(#typeof(r))) }"""
    expectOutput(source, "{scale: f32, o: s32, rank: s32}")
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [S] s32 = [1, 2, 3]
            let w: [3] s32 = v
            Swag.print(#typeof(v) == #typeof(w), #nameof(#typeof(v)), v[1], v[.B], v[S.C]) }"""
    let expected =
        """3:19 sema_err_cannot_cast: 'w' needs '[3] s32', but its initial value has type '[S] s32'
           3:19 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [3] s32 = [1, 2, 3]
            Swag.print(v[S.B]) }"""
    let expected =
        """3:15 sema_err_index_not_int: index needs an integer, found 'S'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [S] s32 = [1, 2, 3]
            for x, i in v { Swag.print(#nameof(#typeof(i)), v[i]) }
            for x, i in v.reversed() { Swag.print(#nameof(#typeof(i)), x) } }"""
    let expected =
        """3:6 sema_err_unused_variable: unused variable 'x'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           enum T { A, B, C }
           #main { let v: [S] s32 = [1, 2, 3]
            let u: [T] s32 = v
            Swag.print(u[1]) }"""
    let expected =
        """4:19 sema_err_cannot_cast: 'u' needs '[T] s32', but its initial value has type '[S] s32'
           4:19 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [S] s32 = [1, 2, 3]
            let i = 2
            Swag.print(v[i], v[1], v.count) }"""
    expectOutput(source, "323")
}

#test
{
    let source =
        """enum S { A, B, C }
           func f(v: [3] s32)->s32 => v[1]
           func g!{T}(v: T)->string => #nameof(T)
           #main { let v: [S] s32 = [1, 2, 3]
            Swag.print(f(v), g(v)) }"""
    let expected =
        """5:15 sema_err_cannot_cast: argument 1 for call to 'f' has type '[S] s32', but parameter 'v' needs '[3] s32'
           5:15 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           enum E: u8 { X, Y }
           #main { Swag.print(#nameof(#typeof(S.count)), #nameof(#typeof(E.count)))
            for i in E.count { Swag.print(#nameof(#typeof(i))) }
            var v: [S, 2] s32
            v[.B, 1] = 4
            for x, i in v { Swag.print(#nameof(#typeof(i)), x) } }"""
    expectOutput(source, "s32s32u32u32S0S0S0S4S0S0")
}

#test
{
    let source =
        """enum S { A, B, C }
           const K = [1, 2, 3]
           #main { let v: [S] s32 = K
            Swag.print(v[.B]) }"""
    let expected =
        """3:26 sema_err_cannot_cast: 'v' needs '[S] s32', but its initial value has type '[3] s32'
           3:26 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let w: [3] s32 = [1, 2, 3]
            let v = cast([S] s32, w)
            Swag.print(v[.B]) }"""
    expectOutput(source, "2")
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { var w: [S] s32
            w = [4, 5, 6]
            Swag.print(w[.B])
            let c = w[.A] == 4
            w = c ? [1, 2, 3] : [3, 2, 1]
            Swag.print(w[.C]) }"""
    expectOutput(source, "53")
}

#test
{
    let source =
        """enum S { A, B, C }
           enum T { X, Y }
           #main { var w: [S, T] s32
            w[.B, .Y] = 5
            var z: [2, S] u8
            Swag.print(#nameof(#typeof(w)), #nameof(#typeof(z)), #nameof(#typeof(w[.B]))) }"""
    expectOutput(source, "[S, T] s32[2, S] u8[T] s32")
}

#test
{
    let source =
        """enum S { A, B, C }
           struct Z { a: [S] s32 }
           #main { let z = Z{a: [1, 2, 3]}
            let y = Z{[4, 5, 6]}
            let r: Z = {a: [4, 5, 6]}
            Swag.print(z.a[.B] + y.a[.B] + r.a[.B], z == y) }"""
    expectOutput(source, "12false")
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [S] s32 = [1, 2, 3]
            let w: [3] s32 = [1, 2, 3]
            Swag.print(v == w) }"""
    let expected =
        """4:15 sema_err_compare_operand_type: cannot compare '[S] s32' with '[3] s32' using '=='
           4:13 sema_note_operand_has_type: operand has type '[S] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum S { A, B, C }
           #main { let v: [S] s32 = 7
            var u: [S] s32
            u = v
            u[.A] = 1
            Swag.print(u[.A], u[.C]) }"""
    expectOutput(source, "17")
}

#test
{
    let source =
        """func f(a: bool)->[2] u8 => a ? [1, 2] : [3, 4]
           #main { let t = true
            let v = 3_u8
            let q = [1, 2]
            Swag.print(#nameof(#typeof(t ? [1, 2] : [v, 3])), #nameof(#typeof(t ? [1, 300] : [v, 3])), #nameof(#typeof(t ? [1, 2] : q)), #nameof(#typeof(t ? [1.5, 2] : [1_f64, 3])))
            let z = t ? [v, 1] : [3, 7]
            Swag.print(z[0], z[1], f(t)[1]) }"""
    expectOutput(source, "[2] u8[2] s32[2] s32[2] f64312")
}

#test
{
    let source =
        """#main { let t = true
            let v = 3_u8
            let z = t ? [7, 300] : [v, 9]
            Swag.print(z[1]) }"""
    expectOutput(source, "300")
}

#test
{
    let source =
        """struct R { v: s32 }
           impl R { mtd opDrop() { Swag.print("d", .v, " ") }
            mtd opPostCopy() { .v += 10
             Swag.print("c", .v, " ") }
            mtd opPostMove() { Swag.print("m", .v, " ") } }
           func mk(v: s32)->R { return R{v}; }
           struct H { r: R }
           #main { var a = R{1}
            var b = R{2}
            a = b
            Swag.print("; ")
            a = #move b
            Swag.print("; ")
            a = mk(5)
            Swag.print("; ")
            a = R{6}
            Swag.print("; ")
            a = a
            Swag.print("; ")
            var h = H{R{7}}
            var k = H{R{8}}
            h.r = k.r
            Swag.print("; ")
            h = k
            Swag.print("; ")
            var arr = [R{3}, R{4}]
            Swag.print("; ")
            arr[0] = arr[1]
            Swag.print("; ") }"""
    expectOutput(source, "d1 c12 ; d12 m2 ; d2 m5 ; d5 m6 ; ; d7 c18 ; d18 c18 ; ; d3 c14 ; d14 d4 d8 d18 d6 ")
}

#test
{
    let source =
        """struct R { v: s32 }
           impl R { mtd opDrop() { Swag.print("d", .v, " ") }
            mtd opPostCopy() { .v += 10
             Swag.print("c", .v, " ") } }
           #main { var arr = [R{3}, R{4}]
            let p = ref arr[0]
            let q = ref arr[0]
            deref p = deref q
            Swag.print("; ")
            let s = ref arr[1]
            deref p = deref s
            Swag.print("; ") }"""
    expectOutput(source, "; d3 c14 ; d14 d4 ")
}

#test
{
    let source =
        """struct N { v: s32
            n: maybe *N }
           impl N { mtd opDrop() { Swag.print("d", .v, " ")
             .v = -1 }
            mtd opPostCopy() { Swag.print("c", .v, " ") } }
           #main { var a = N{1, null}
            var b = N{2, ref a}
            a = deref b.n
            Swag.print("; ") }"""
    let expected =
        """8:12 sema_err_nullable_deref: cannot dereference 'maybe *N', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#[Swag.DynCast]
           struct D { value: s32 = 1 }
           impl D { mtd opPostCopy() { Swag.print("C", me is E) }
            mtd opDrop() { Swag.print("D", me is E) } }
           struct E { using d: D }
           #main { var e: E
            var d: D
            e.d = d
            Swag.print(";")
            var f = e
            discard f
            Swag.print(";") }"""
    expectOutput(source, "DtrueCtrue;Ctrue;DtrueDfalseDtrue")
}

#test
{
    let source =
        """func g!{T}(a: T)->s32 { discard a; return 1; }
           func g(a: rune)->s32 { discard a; return 2; }
           #main { Swag.print(g('a')) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """func g(a: rune)->s32 { discard a; return 2; }
           func g!{T}(a: T)->s32 { discard a; return 1; }
           #main { Swag.print(g('a'), g('a'_rune)) }"""
    expectOutput(source, "12")
}

#test
{
    let source =
        """func g!{T}(a: T)->s32 { discard a; return #sizeof(T); }
           #main { let c: rune = 'b'
            Swag.print(g('a'), g(c)) }"""
    expectOutput(source, "44")
}

#test
{
    let source =
        """func g!{T}(a: T, b: s32)->s32 { discard {a, b}; return 1; }
           func g(a: rune, b: s32)->s32 { discard {a, b}; return 2; }
           #main { Swag.print(g('a', 1)) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """func g!{T}(a: T)->s32 { discard a; return 1; }
           func g(a: rune)->s32 { discard a; return 2; }
           func g(a: u8)->s32 { discard a; return 3; }
           #main { Swag.print(g('a')) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """struct S { v: s32 }
           impl S { mtd g!{T}(a: T)->s32 { discard a; return 1; }
            mtd g(a: rune)->s32 { discard a; return 2; } }
           #main { var s = S{1}
            Swag.print(s.g('a')) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """func g!{T}(a: [..] const T, v: T)->s32 { discard {a, v}; return 1; }
           func g(a: [..] const u8, v: rune)->s32 { discard {a, v}; return 2; }
           #main { let s = [1_u8, 2_u8]
            Swag.print(g(s, 'a')) }"""
    expectOutput(source, "2")
}
