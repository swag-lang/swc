#global #[Swag.StrictSafety]
using Core

// Rules of the language that cross several constructs.

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { var a = [1, 2]
             let c = [1, 2]
             var p = [P{1}, P{2}]
             let s: [..] s32 = a
             Swag.print(#stringof(#typeof(ref a[0])), " ", #stringof(#typeof(ref a)), " ", #stringof(#typeof(ref p[0])), " ", #stringof(#typeof(ref s[0])), " ", #stringof(#typeof(ref p[0].x)))
             discard c }
            """
    expectOutput(source, "*s32 [*] [2] s32 *P *s32 *s32")
}

#test
{
    let source =
        """
            #main { let c = [1, 2]
             Swag.print(#stringof(#typeof(ref c[0]))) }
            """
    expectOutput(source, "*const s32")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(p: P)->s32 => p.x
            #main { var p = [P{1}, P{2}]
             for q in p { Swag.print(f(q), " ", #stringof(#typeof(q))) } }
            """
    expectOutput(source, "1 *const P2 *const P")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(p: P)->s32 => p.x
            #main { var p = P{3}
             let q = ref p
             Swag.print(f(q))
             let r: P = q
             Swag.print(r.x) }
            """
    expectOutput(source, "33")
}

#test
{
    let source =
        """
            #main { for i in 3 { Swag.print(#stringof(#typeof(i))) }
             for i in 3_u32 { Swag.print(#stringof(#typeof(i))) }
             for i in 0_u32 until 4 { Swag.print(#stringof(#typeof(i))) }
             for i in 0 until 4 { Swag.print(#stringof(#typeof(i))) } }
            """
    expectOutput(source, "s32s32s32u32u32u32u32u32u32u32s32s32s32s32")
}

#test
{
    let source =
        """
            func b(p: *u32) { deref p += 1 }
            #main { for i in 0 until 4_u32 { b(ref i)
             Swag.print(i) } }
            """
    expectOutput(source, "13")
}

#test
{
    let source =
        """
            enum E { A = 4
             B }
            #main { Swag.print(E.A == 4) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            enum E { A = 4
             B }
            #main { let e = E.A
             Swag.print(e == 4) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #main { let a = "a"
             Swag.print(a orelse "b") }
            """
    expectOutput(source, "a")
}

#test
{
    let source =
        """
            #main { var x = 1
             let p = ref x
             let q = p orelse p
             Swag.print(deref q) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func f(x: s32) => x < 0 ? -1 : 1
            func g(x: s32) => x < 0 ? -1.5 : 1.5
            #main { Swag.print(#stringof(#typeof(f(1))), #stringof(#typeof(g(1))), f(1)) }
            """
    expectOutput(source, "s32f641")
}

#test
{
    let source =
        """
            func f(v: s32)->s32 { var h = 0
             switch v { case 1: if v == 1 { h += 1
             fallthrough }
             case 2: h += 10 }
             return h }
            #main { Swag.print(f(1), " ", f(2)) }
            """
    expectOutput(source, "11 10")
}

#test
{
    let source =
        """
            func f(a: [2] s32) { a[0] = 5 }
            #main { var b = [1, 2]
             f(b)
             Swag.print(b[0]) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func f(a: [2] s32) { a[0] = 5 }
            #main { let b = [1, 2]
             f(b)
             Swag.print(b[0]) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func f(a: [*] s32)->s32 => a[1]
            #main { var a = [1, 2]
             let p = ref a[0]
             Swag.print(f(p)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(a: [*] s32)->s32 => a[0]
            #main { var a = 1
             Swag.print(f(ref a)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var a = [1, 2]
             var p: [*] s32 = ref a[0]
             Swag.print(p[1])
             var q: [*] s32 = ref a
             Swag.print(q[1]) }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            #main { var a = [1, 2]
             var p: [*] s32 = a
             var x = 3
             p = ref x
             Swag.print(p[0]) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(a: maybe [*] s32)->bool => a != null
            #main { var a = [1, 2]
             Swag.print(f(ref a[0])) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func f(a: *[2] s32)->s32 => (deref a)[1]
            #main { var a = [1, 2]
             Swag.print(f(ref a)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(a: *void) { discard a }
            func g(a: [*] void) { discard a }
            #main { var a = 1
             var b = [1, 2]
             f(ref a)
             g(ref a)
             g(ref b)
             g(b)
             f(b) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(a: *P)->s32 => a.x
            #main { var a = P{3}
             Swag.print(f(a)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(a: *const P)->s32 => a.x
            #main { var a = P{3}
             Swag.print(f(a)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(a: [2] s32)->s32 => a[1]
            #main { var a = [1, 2]
             let p = ref a
             Swag.print(f(p)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct P { a: [2] s32 }
            #main { var p: P
             let q = ref p.a
             Swag.print(#stringof(#typeof(q)))
             var s: [..] s32 = p.a
             Swag.print(#stringof(#typeof(ref s))) }
            """
    expectOutput(source, "[*] [2] s32*[..] s32")
}

#test
{
    let source =
        """
            #main { for i in 0 until 5 { var j = ref i
             deref j += 1
             Swag.print(i) } }
            """
    expectOutput(source, "135")
}

#test
{
    let source =
        """
            #main { for i in 5 { var j = ref i
             deref j += 1
             Swag.print(i) } }
            """
    expectOutput(source, "135")
}

#test
{
    let source =
        """
            #main { for i in 5 { i += 1
             Swag.print(i) } }
            """
    expectOutput(source, "135")
}

#test
{
    let source =
        """
            #main { var a = [1, 2, 3]
             for v, i in a { let j = ref i
             deref j += 1
             Swag.print(v, i) } }
            """
    expectOutput(source, "112233")
}

#test
{
    let source =
        """
            func f(p: maybe *s32)->s32 { let q = p ? p : unwrap p
             return deref q }
            #main { var x = 1
             Swag.print(f(ref x)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { var a = P{3}
             var p: *P = a
             p.x = 5
             Swag.print(a.x) }

            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func f(p: *s32)->s32 => deref p
            #main { var x = 1
             let v: *void = ref x
             Swag.print(f(v)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var x = 1
             let v: *void = ref x
             let q: *u8 = v
             Swag.print(deref q) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func f(p: [*] s32)->s32 => p[1]
            #main { var a: [2, 2] s32 = [[1, 2], [3, 4]]
             Swag.print(f(a)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(p: [*] s32)->s32 => p[1]
            #main { var a: [2, 2] s32 = [[1, 2], [3, 4]]
             Swag.print(f(ref a)) }
            """
    expectOutput(source, "2")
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
            func g(p: *A)->s32 => p.x
            #main { var c: C
             c.x = 7
             let p: *A = ref c
             Swag.print(g(ref c), p.x, c.b.a.x) }
            """
    expectOutput(source, "777")
}

#test
{
    let source =
        """
            func f(p: [3] s32) { p[1] = 9 }
            #main { let v = 5
             var a = [1, 2, v]
             f(a)
             Swag.print(a[1]) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            func g()->s32 => 4
            func f(p: [3] s32) { p[1] = 9 }
            #main { let a = [1, 2, g()]
             f(a)
             Swag.print(a[1]) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(p: [3] s32)->s32 { p[1] = 9
             return p[1] }
            #main { Swag.print(f([1, 2, 3])) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            struct S { a: [3] s32 }
            func f(p: [3] s32) { p[1] = 9 }
            #main { var s: S
             f(s.a)
             Swag.print(s.a[1]) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            func g(p: [3] s32) { p[0] = 8 }
            func f(p: [3] s32) { g(p) }
            #main { var a: [3] s32
             f(a)
             Swag.print(a[0]) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            func f(p: [3] s32) { var q: [*] s32 = p
             q[0] = 4
             let s: [..] s32 = p
             s[1] = 5 }
            #main { var a: [3] s32
             f(a)
             Swag.print(a[0], a[1]) }
            """
    expectOutput(source, "45")
}

#test
{
    let source =
        """
            #main { let s: string = "a"
             let t = s orelse "b"
             Swag.print(t, #stringof(#typeof(t))) }
            """
    expectOutput(source, "astring")
}

#test
{
    let source =
        """
            #main { let s: maybe string = null
             let t: maybe string = "z"
             let u = s orelse t
             Swag.print(#stringof(#typeof(u))) }
            """
    expectOutput(source, "maybe string")
}

#test
{
    let source =
        """
            #main { var x = 1
             let p = ref x
             Swag.print(p == null, null != p) }
            """
    expectOutput(source, "falsetrue")
}

#test
{
    let source =
        """
            #main { let s = "abc"
             let f: [..] const u8 = s
             Swag.print(s == null, f != null) }
            """
    expectOutput(source, "falsetrue")
}

#test
{
    let source =
        """
            struct N { p: maybe *N
             v: s32 }
            func f(n: *N)->s32 { if n.p { return n.p.v }
             return -1 }
            #main { var a: N
             a.v = 4
             var b: N
             b.p = ref a
             Swag.print(f(ref a), f(ref b)) }
            """
    expectOutput(source, "-14")
}

#test
{
    let source =
        """
            #main { var a: *s32
             var v = 99
             if v == 99 { a = ref v } else { a = ref v }
             Swag.print(deref a) }
            """
    expectOutput(source, "99")
}

#test
{
    let source =
        """
            struct S { p: *s32
             q: s32 }
            #main { var a: S
             var v = 3
             a.p = ref v
             a.q = 2
             Swag.print(a.q + deref a.p) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { p: string
             q: maybe *s32 }
            #main { var a: S
             a.p = "ab"
             a.q = null
             let b = a
             Swag.print(b.p) }
            """
    expectOutput(source, "ab")
}

#test
{
    let source =
        """
            #main { var a, b: string
             a = "x"
             b = "y"
             Swag.print(a, b) }
            """
    expectOutput(source, "xy")
}

#test
{
    let source =
        """
            #main { var a: string
             defer Swag.print(a)
             a = "x" }
            """
    expectOutput(source, "x")
}

#test
{
    let source =
        """
            func f(a: s32)->string { var r: string
             switch a { case 0: r = "a"
             case 1: r = "b"
             default: return "z" }
             return r }
            #main { Swag.print(f(0), f(1), f(2)) }
            """
    expectOutput(source, "abz")
}

#test
{
    let source =
        """
            struct S { p: string }
            #main { var s: S
             s.p = "x"
             let q = ref s.p
             Swag.print(deref q) }
            """
    expectOutput(source, "x")
}

#test
{
    let source =
        """
            struct S { p: string }
            struct T { a: S = {"x"}
             b: string = "y" }
            #main { var t: T
             Swag.print(t.a.p, t.b) }
            """
    expectOutput(source, "xy")
}

#test
{
    let source =
        """
            #main { var t: (s32, string)
             t.item0 = 1
             t.item1 = "a"
             Swag.print(t.item0) }

            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct H { items: [..] const string }
            const A: H = {[]}
            #main { var h: H = {[]}
             Swag.print(h.items.count, A.items.count) }

            """
    expectOutput(source, "00")
}

#test
{
    let source =
        """
            func f(v: u64, b: bool) { let x = v ^ (b ? 1 : 0)
             Swag.print(#nameof(#typeof(x)), x) }
            #main { f(4, true) }
            """
    expectOutput(source, "u645")
}

#test
{
    let source =
        """
            func f(v: u8, b: bool) { let y = b ? 1 : 0
             let x = v + y
             Swag.print(x) }
            #main { f(4, true) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func f(v: f32, b: bool) { let x = v + (b ? 1 : 0)
             Swag.print(x)
             #assert(#typeof(x) == f32) }
            #main { f(4, true) }
            """
    expectOutput(source, "5.0")
}

#test
{
    let source =
        """
            func f(v: f32, b: bool) { let x = v + (b ? 1.5 : 0.5)
             Swag.print(x)
             #assert(#typeof(x) == f32) }
            #main { f(4, true) }
            """
    expectOutput(source, "5.50000000")
}

#test
{
    let source =
        """
            func f(v: u64, b: bool)->bool => v == (b ? 1 : 0)
            #main { Swag.print(f(1, true)) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func f(v: u64, b: bool)->u64 => v + (b ? 1 + 1 : 0 * 3)
            #main { Swag.print(f(1, true)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(v: [..] s32, b: bool)->s32 => v[b ? 1 : 0]
            #main { var a = [1, 2]
             Swag.print(f(a, true)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """#main { Swag.print(Swag.abs(-128_s8), Swag.abs(Swag.S32.Min)) }"""
    expectOutput(source, "-128-2147483648")
}

#test
{
    let source =
        """
            func f(v: s8)->s8 => Swag.abs(v)
            #main { Swag.print(f(-128)) }
            """
    expectOutput(source, "-128")
}

#test
{
    let source =
        """
            func f(v: u64, b, c: bool)->u64 => v + (b ? (c ? 1 : 2) : 3)
            #main { Swag.print(f(1, true, false)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #main { let v = [1, 2]
             for _, index in v { Swag.print(index) } }
            """
    expectOutput(source, "01")
}

#test
{
    let source =
        """
            func f(v: [*] const u8, i: u64)->u8 => Swag.countOnes(v[i])
            func g(v: [*] const u8, i: u64)->u8 => Swag.leadingZeros(v[i])
            func h(v: [*] const u8, i: u64)->u8 => Swag.trailingZeros(v[i])
            #main { let v = [1_u8, 2, 0x80, 0]
             for i in 4 { Swag.print(f(ref v[0], i), " ", g(ref v[0], i), " ", h(ref v[0], i), ",") } }
            """
    expectOutput(source, "1 7 0,1 6 1,1 0 7,0 8 8,")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { let a: P = {1}
             let p = ref a
             #assert(#typeof(p) == *const P)
             Swag.print(p.x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { let a: P = {1}
             let p = ref a.x
             #assert(#typeof(p) == *const s32)
             Swag.print(deref p) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { let a = 4
             let p = ref a
             #assert(#typeof(p) == *const s32)
             Swag.print(deref p) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct P { x: [2] s32 }
            #main { let a: P = {[1, 2]}
             let p = ref a.x[1]
             #assert(#typeof(p) == *const s32)
             Swag.print(deref p) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            const A = [1, 2]
            #main { let p = ref A[1]
             #assert(#typeof(p) == *const s32)
             Swag.print(deref p) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let r = {b: 1, a: 2}
             let s: S = r
             Swag.print(s.a, s.b) }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let r = {a: 1, b: 2}
             let s: S = r
             Swag.print(s.a, s.b) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let r = {a: 1, b: 2}
             let s = cast(S, r)
             Swag.print(s.a, s.b) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            #main { let r: struct {x: s32, y: s32} = {1, 2}
             let s: struct {y: s32, x: s64} = r
             Swag.print(s.x, s.y) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            #main { var a, b = 3
             let r = {b, a}
             let s: struct {a: s32, b: s32} = r
             Swag.print(s.a, s.b) }
            """
    expectOutput(source, "33")
}

#test
{
    let source =
        """
            struct S { a: s32
             b: [3] string
             c: [2] s32 }
            #main { let r: S = {1, "x", 4}
             let q = S{a: 1, b: "u", c: 9}
             Swag.print(r.b[2], r.c[1], q.b[1], q.c[0]) }
            """
    expectOutput(source, "x4u9")
}

#test
{
    let source =
        """
            #main { var p: maybe *s32 = null
             var v = 4
             if v == 4 { p = ref v }
             Swag.assert(p != null)
             Swag.print(deref p) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            func f() { Swag.print("f") }
            #main { let p: *const void = cast(*const void, ref f)
             let q = cast(func(), p)
             q() }
            """
    expectOutput(source, "f")
}

#test
{
    let source =
        """
            #main { let a = [[1, 2], [3, 4.5]]
             #assert(#typeof(a) == #type [2][2] f32)
             let b = [[1, 2], [3_u8, 4]]
             #assert(#typeof(b) == #type [2][2] s32)
             Swag.print(a[1][1], a[0][1], b[1][0]) }
            """
    expectOutput(source, "4.500000002.03")
}

#test
{
    let source =
        """
            const P = cast(*void, 0x1234_u64)
            #assert(P == cast(*void, 0x1234_u64))
            #main { Swag.print(cast(u64, P)) }
            """
    expectOutput(source, "4660")
}

#test
{
    let source =
        """
            func sq(x: s32)->s32 => x * x
            alias al = sq
            #main { Swag.print(al(4)) }
            """
    expectOutput(source, "16")
}

#test
{
    let source =
        """#main { Swag.print(Swag.F32.NaN == Swag.F32.NaN, Swag.F64.Inf > 1, Swag.F32.MinNormal > 0) }"""
    expectOutput(source, "falsetruetrue")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { var a: [2] R
             a[0], a[1] = {1, 2}
             Swag.print(a[1].y) }

            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func G(x: f32) => x < 0 ? -1 : 1
            func H(x: f64) => x < 0 ? -1.5 : 1.5
            #main { #assert(#typeof(G(1)) == s32)
             #assert(#typeof(H(1)) == f64)
             Swag.print(H(-1)) }
            """
    expectOutput(source, "-1.50000000")
}

#test
{
    let source =
        """
            #main { let a = [1.5, 2.5]
             #assert(#typeof(a) == #type [2] f32)
             #assert(#typeof(a) == #type [2] f32)
             let b = 1.5
             #assert(#typeof(b) == f32) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(b: bool, x: f32) { let a = b ? 1.5 : x
             #assert(#typeof(a) == f32) }
            #main { f(true, 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let a = [2, 3]
             #assert(#typeof([1, 2]) == #type [2] const s32)
             #assert(#typeof(a) == #type [2] s32)
             let v: [..] const s32 = [1, 2]
             #assert(#typeof(v[0]) == s32) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x, y: s32 }
            #main { let a = A{1, 2}
             let b = {x: 1, y: 2}
             Swag.print(a == b)
             let c = {y: 2, x: 1}
             Swag.print(a == c, c == a) }
            """
    expectOutput(source, "truetruetrue")
}

#test
{
    let source =
        """
            struct A { x, y: s32 }
            #main { let a = A{1, 2}
             Swag.print(a == {1, 2}, a == {x: 1, y: 3}) }

            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #main { let s: S = 5
             Swag.print(s.x) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #main { let a = [1_u8, 300]
             #assert(#typeof(a) == #type [2] s32)
             let b = [1_u8, 200]
             #assert(#typeof(b) == #type [2] u8)
             let c = [1, 200_u8, 3]
             #assert(#typeof(c) == #type [3] u8)
             let d = [300, 200_u8]
             #assert(#typeof(d) == #type [2] s32)
             let e = [1.5, 200_u8]
             #assert(#typeof(e) == #type [2] f32)
             let f = [-1, 200_u8]
             #assert(#typeof(f) == #type [2] s32) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let a = 1_u8
             let b = 3_u16
             var x = 3_u8
             let c = [a, b]
             #assert(#typeof(c) == #type [2] u16)
             let d = [x, b]
             #assert(#typeof(d) == #type [2] u16) }

            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 2.5
             Swag.print(#sizeof(a))
             Swag.print(a) }
            #main { f(true) }
            """
    expectOutput(source, "41.50000000")
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 1
             Swag.print(#sizeof(a))
             Swag.print(a) }
            #main { f(true) }
            """
    expectOutput(source, "41.50000000")
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 1
             let q: f64 = a
             Swag.print(q) }
            #main { f(true) }
            """
    expectOutput(source, "1.50000000")
}

#test
{
    let source =
        """
            func f(b: bool) => b ? 1.5 : 1
            #main { #assert(#typeof(f(true)) == f64) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var s: maybe string
             Swag.print(s == null) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #main { var s: maybe string = null
             Swag.print(s == null) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #main { var s: maybe *s32
             Swag.print(s == null) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func f() => 1.5
            func g(b: bool) => b ? 1 : 2
            func h(b: bool) => b ? 'a' : 'b'
            func i(b: bool)=> (b ? 1.5 : 2.5) + 1
            func j(b: bool)=> { a: b ? 1.5 : 2.5 }
            func k(b: bool)=> b ? 1.5_f32 : 2
            #main { Swag.print(#sizeof(#typeof(f())), #sizeof(#typeof(g(true))), #sizeof(#typeof(h(true))), #sizeof(#typeof(i(true))), #sizeof(#typeof(j(true))), #sizeof(#typeof(k(true)))) }
            """
    expectOutput(source, "444884")
}

#test
{
    let source =
        """
            func f(b: bool) => (b ? 1.5 : 2.5)
            func g(b: bool) => b ? (b ? 1.5 : 1) : 3
            func l(b: bool) => b ? 3000000000 : 2
            #main { Swag.print(#sizeof(#typeof(f(true))), #sizeof(#typeof(g(true))), #sizeof(#typeof(l(true)))) }

            """
    expectOutput(source, "888")
}

#test
{
    let source =
        """
            #assert(cast #bit (u8, 0x1234_u16) == 0x34)
            #assert(cast #bit (u64, -1_s8) == 0xFFFFFFFFFFFFFFFF)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #assert(cast #bit (u32, -11) == 0xFFFF_FFF5)
            #assert(cast #bit (u64, -11) == 0xFFFF_FFFF_FFFF_FFF5)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #assert(cast #bit (u32, cast #bit (f32, -11)) == cast #bit (u32, cast #bit (f32, -11_s32)))
            #assert(cast #bit (u64, cast #bit (f64, -11)) == cast #bit (u64, cast #bit (f64, -11_s64)))
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #assert(cast #bit (u32, cast #bit (f32, 0x7FC00001_u32)) == 0x7FC00001)
            #assert(cast #bit (u32, cast #bit (f32, 0x7FA00000_u32)) == 0x7FA00000)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            enum M { A, B }
            const R = "r"
            struct L { s: M }
            const A = "x"
            impl L { mtd const f()->bool { return .s == .A } }
            #main { let l = L{.A}
             Swag.print(l.f()) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.Incomplete]
            enum E: u8 { A, B }
            #main { var x = 1_u32
             let e = cast(E, x)
             Swag.print(e == .B) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func f()->struct { a, b: s32 } { var r: #returntype
             r.a = 1
             r.b = 2
             return r }
            #main { let x = f()
             Swag.print(x.a, x.b) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            namespace N { const A = 3
             var V = 4 }
            alias M = N
            alias B = N.A
            alias W = N.V
            #main { alias Z = N
             W = 6
             var loc = 1
             alias q = loc
             q += 2
             Swag.print(M.A, B, W, Z.A, loc, q) }
            """
    expectOutput(source, "336333")
}

#test
{
    let source =
        """
            func s(v: s32...)->s32 { var r = 0
             for x in v { r += x }
             return r + cast(s32, v.count) * 100 }
            #main { Swag.print(s(), " ", s(1), " ", s(1, 2, 3)) }
            """
    expectOutput(source, "0 101 306")
}

// A method that changes its receiver is refused on the result of a function, whatever leads to this function.
#test
{
    const Types = """
        struct D { v: s32 }
        impl D { func make()->D => {1}
            mtd get()->s32 { .v += 1
            return .v } }
        func fresh()->D => {1}
        namespace N { struct D { v: s32 }
            impl D { func make()->D => {1}
            mtd get()->s32 { .v += 1
            return .v } }
            func fresh()->D => {1} }
        namespace O { namespace P { struct D { v: s32 }
            impl D { func make()->D => {1}
            mtd get()->s32 { .v += 1
            return .v } } } }

        """
    for item in ["D.make()", "N.D.make()", "O.P.D.make()", "fresh()", "N.fresh()"]
    {
        let source   = Format.toString("%#main { discard %.get() }", Types, item)
        let expected = "15:17 sema_err_cannot_cast_const: 'get' needs a receiver of type '*D', but it is called on 'D'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"
        expectMessages(source.toString(), expected)
    }
}
