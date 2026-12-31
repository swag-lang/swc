#global #[Swag.StrictSafety]
// Structs, arrays, slices, strings, pointers and enums.

#test
{
    let source =
        """
            struct B { v: s32 }
            struct A { b: maybe *B }
            #main
            {
                var b = B{3}
                var a = A{ref b}
                if a.b != null
                {
                    Swag.print(a.b.v)
                }
            }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct P { x: s32, y: s32 }
            #main
            {
                let p: P = {1, 2}
                let q    = P{x: 3, y: 4}
                var r    = q
                r.x = 9
                Swag.print(p.x, p.y, q.x, r.x, r == q, #sizeof(P))
            }
            """
    expectOutput(source, "1239false8")
}

#test
{
    let source =
        """
            struct A
            {
                x: s8
                y: s64
                z: s16
            }

            #main { Swag.print(#sizeof(A), #alignof(A)) }
            """
    expectOutput(source, "248")
}

#test
{
    let source =
        """
            struct Mat { m: [4, 4] f32 }

            impl Mat
            {
                func identity()->Mat
                {
                    var r: Mat
                    for i in 4
                    {
                        r.m[i, i] = 1
                    }

                    return r
                }

                mtd const mul(o: Mat)->Mat
                {
                    var r: Mat
                    for i in 4
                    {
                        for j in 4
                        {
                            var s = 0_f32
                            for k in 4
                            {
                                s += .m[i, k] * o.m[k, j]
                            }

                            r.m[i, j] = s
                        }
                    }

                    return r
                }
            }

            #main
            {
                var a = Mat.identity()
                a.m[0, 3] = 5
                let b = a.mul(a).mul(a)
                Swag.print(b.m[0, 3], b.m[3, 3], b.m[1, 0])
            }
            """
    expectOutput(source, "15.01.00.0")
}

#test
{
    let source =
        """
            struct Node { value: s32, next: maybe *Node }
            struct List { nodes: [16] Node, count: u32, head: maybe *Node }

            impl List
            {
                mtd push(v: s32)
                {
                    let n = ref .nodes[.count]
                    n.value = v
                    n.next  = .head
                    .head   = n
                    .count  += 1
                }

                mtd const sum()->s32
                {
                    var s  = 0
                    var it = .head
                    while it != null
                    {
                        s  += it.value
                        it = it.next
                    }

                    return s
                }
            }

            #main
            {
                var l: List
                for i in 5
                {
                    l.push(cast(s32, i) * 3)
                }

                Swag.print(l.sum(), " ", l.count, l.head!.value)
            }
            """
    expectOutput(source, "30 512")
}

#test
{
    let source =
        """
            struct A
            {
                a: s32
                b: [3] s32
            }

            struct B
            {
                p: A
                q: [2] A
            }

            #main
            {
                var b: B
                b.q[1].b[2] = 7
                b.p         = b.q[1]
                b.q[0]      = {a: 4, b: [1, 2, 3]}
                Swag.print(b.p.b[2], b.q[0].a, b.q[0].b[1], #sizeof(B))
                let r = ref b.q[0]
                r.a    += 10
                r.b[0] = 9
                Swag.print(b.q[0].a, b.q[0].b[0])
            }
            """
    expectOutput(source, "74248149")
}

#test
{
    let source =
        """
            #main
            {
                var a: [2, 3] s32
                a[1, 2] = 5
                var n = 0
                for v in a
                {
                    n += 1
                    Swag.print(v)
                }

                Swag.print(n)
                for v in a[1]
                {
                    Swag.print(v)
                }

                Swag.print(a[1][2])
            }
            """
    expectOutput(source, "00000560055")
}

#test
{
    let source =
        """
            #main
            {
                var a: [2, 3] s32
                a[1, 2] = 5
                for v in a[1]
                {
                    Swag.print(v)
                }
            }
            """
    expectOutput(source, "005")
}

#test
{
    let source =
        """
            #main
            {
                var a: [2, 3] s32
                a[1, 2] = 5
                a[0, 0] = 1
                Swag.print(a[1, 2] + a[0, 0], a.count, #sizeof(a))
                let m: [2] [2] s32 = [[1, 2], [3, 4]]
                Swag.print(m[1][0])
            }
            """
    expectOutput(source, "66243")
}

#test
{
    let source =
        """
            #main
            {
                var a: [2, 3] s32
                a[1, 2] = 5
                let s: [..] s32 = a
                Swag.print(s.count)
            }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            func sum(s: [..] const s32)->s32
            {
                var r = 0
                for v in s
                {
                    r += v
                }

                return r
            }

            #main
            {
                var a = [1, 2, 3, 4, 5]
                Swag.print(sum(a), " ", sum(a[1 to 3]), " ", sum(a[2 until 4]), " ", sum(a[3 to]), " ", sum([7, 8]))
                let s: [..] s32 = a
                s[0] = 10
                let t = s[1 until 3]
                t[0] = 20
                Swag.print(a[0], a[1], t.count, sum(s))
            }
            """
    expectOutput(source, "15 9 7 9 151020242")
}

#test
{
    let source =
        """
            func f(s: [..] s32)->[..] s32 { return s[1 to] }
            #main
            {
                var a = [1, 2, 3]
                let s = f(a)
                Swag.print(s[0], s.count)
            }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            func f()->[3] s32
            {
                var a: [3] s32
                for i in 3
                {
                    a[i] = cast(s32, i) * 2
                }

                return a
            }

            #main
            {
                let a = f()
                Swag.print(a[0], a[1], a[2], f()[2])
            }
            """
    expectOutput(source, "0244")
}

#test
{
    let source =
        """
            #main
            {
                let s = "hello"
                Swag.print(s.count, s[1], " ", s[1 to 3], " ", s == "hello", s[0 until 0] == "", s != "world")
                var n = 0
                for c in s where c == 'l'
                {
                    n += 1
                }

                Swag.print(n)
            }
            """
    expectOutput(source, "5101 ell truetruetrue2")
}

#test
{
    let source =
        """
            func f(s: string, n: u64)->string => s[0 until n]
            #main { Swag.print(f("hello", 2), f("hello", 0), "|", f("ab", 2).count) }
            """
    expectOutput(source, "he|2")
}

#test
{
    let source =
        """
            #main
            {
                let a                 = [1, 2, 3]
                let b                 = [1, 2, 3]
                let s: [..] const s32 = a
                let t: [..] const s32 = b
                Swag.print(s == t, a == b, s[0 to 1] == t[1 to 2])
            }
            """
    expectOutput(source, "truetruefalse")
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2, 3]
                var n = 5
                let s = a[1 until n]
                Swag.print(s.count)
            }
            """
    expectTrap(source, .Bounds, 5, 15)
}

#test
{
    let source =
        """
            func at(s: string, i: u64)->u8 { return s[i] }
            #main { Swag.print(at("abc", 2), at("abc", 3)) }
            """
    expectTrap(source, .Bounds, 1, 43)
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2, 3]
                var i = 3
                Swag.print(a[i])
            }
            """
    expectTrap(source, .Bounds, 5, 18)
}

#test
{
    let source =
        """
            struct P
            {
                x: s32
                y: s32 = 5
            }

            #main
            {
                var a: [3] P
                for ref p, i in a
                {
                    p.x = cast(s32, i)
                }

                var s = 0
                for p in a
                {
                    s += p.x * p.y
                }

                Swag.print(s, a[1].y)
            }
            """
    expectOutput(source, "155")
}

#test
{
    let source =
        """
            struct P { x: s32 }

            impl P
            {
                mtd inc() { .x += 1 }
                mtd two()->s32 => .x * 2
            }

            func bump(p: *P)
            {
                p.x += 10
                p.inc()
            }

            #main
            {
                var p: P
                bump(ref p)
                p.inc()
                Swag.print(p.x, p.two())
            }
            """
    expectOutput(source, "1224")
}

#test
{
    let source =
        """
            struct P { a: [3] s32 }
            #main
            {
                var p: P = {[1, 2, 3]}
                var q    = p
                q.a[0] = 9
                let t = p
                p = q
                q = t
                Swag.print(p.a[0], q.a[0], t.a[0])
            }
            """
    expectOutput(source, "911")
}

#test
{
    let source =
        """
            struct P { x: s32, y: s32 }
            #main
            {
                var p = P{1, 2}
                p = {p.y, p.x}
                Swag.print(p.x, p.y)
            }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            struct P { x: s32, y: s32 }
            #main
            {
                var a = P{1, 2}
                var b = P{3, 4}
                var c = a.x > 0 ? b : a
                c.x = 9
                Swag.print(c.x, b.x, c.y)
            }
            """
    expectOutput(source, "934")
}

#test
{
    let source =
        """
            #main
            {
                let empty: maybe string = ""
                let z = empty orelse "fallback"
                Swag.print(z.count, (empty orelse "x") == "")
            }
            """
    expectOutput(source, "0true")
}

#test
{
    let source =
        """
            struct S { buffer: [?] s32 = [1, 2, 3, 4, 5] }
            #main
            {
                let s = S{}
                Swag.print(s.buffer.count, s.buffer[4])
            }
            """
    expectOutput(source, "55")
}

#test
{
    let source =
        """
            struct P
            {
                a: [*] u8 = cast([*] u8, 1_u64)
                n: s32
            }

            #main
            {
                let p = P{n: 3}
                let q = P{a: cast([*] u8, 7_u64), n: 1}
                let r = [cast([*] u8, 9_u64), p.a]
                Swag.print(cast(u64, p.a), cast(u64, q.a), cast(u64, r[0]), cast(u64, r[1]))
            }
            """
    expectOutput(source, "1791")
}

#test
{
    let source =
        """
            struct F
            {
                a: f32
                b: u8
                c: u64
            }

            #main
            {
                var z = 0.0
                let a = [z, 1.0]
                let b = [-z, 1.0]
                Swag.print(a == b)
                let n = z / z
                let c = [n, 1.0]
                Swag.print(c == c)
                let x = F{z, 1, 2}
                let y = F{-z, 1, 2}
                Swag.print(x == y)
                let s: [..] const f32 = a
                let t: [..] const f32 = b
                Swag.print(s == t)
            }
            """
    expectOutput(source, "truefalsetruetrue")
}

#test
{
    let source =
        """
            struct F
            {
                a: string
                b: [2] string
            }

            #main
            {
                var n = 2
                let x = F{"ab", ["c", "d"]}
                let y = F{"abc"[0 until n], ["c", "e"]}
                Swag.print(x == y, x.a == y.a)
            }
            """
    expectOutput(source, "falsetrue")
}

#test
{
    let source =
        """
            struct B { v: [40] s32 }

            func mk(k: s32)->B
            {
                var b: B
                for ref e, i in b.v
                {
                    deref e = cast(s32, i) * k
                }

                return b
            }

            #main
            {
                var b = mk(2)
                b = mk(b.v[3])
                let c = [mk(1), mk(2)]
                Swag.print(b.v[2], c[1].v[5], mk(4).v[1])
            }
            """
    expectOutput(source, "12104")
}

#test
{
    let source =
        """
            struct P { x: s32, y: s32 }
            func flip(p: P)->P => {p.y, p.x}

            func flip2(p: P)->P
            {
                var r: P
                r.x = p.y
                r.y = p.x
                return r
            }

            #main
            {
                var p = P{1, 2}
                p = flip(p)
                Swag.print(p.x, p.y)
                p = flip2(p)
                Swag.print(p.x, p.y)
                p = flip(flip2(flip(p)))
                Swag.print(p.x, p.y)
            }
            """
    expectOutput(source, "211221")
}

#test
{
    let source =
        """
            struct M { v: [4] s32 }

            func mul(a, b: M)->M
            {
                var r: M
                for i in 4
                {
                    r.v[i] = a.v[3 - i] * b.v[i]
                }

                return r
            }

            #main
            {
                var a: M = {[1, 2, 3, 4]}
                a = mul(a, a)
                Swag.print(a.v[0], " ", a.v[1], " ", mul(a, mul(a, a)).v[2])
            }
            """
    expectOutput(source, "4 6 216")
}

#test
{
    let source =
        """
            enum C { R, G, B }
            #main
            {
                var a: [C] s32
                a[.G]  = 4
                a[C.B] = 5
                Swag.print(a[.R], a[.G], a.count)
                for i in a.count
                {
                    discard i
                }
            }
            """
    expectOutput(source, "043")
}

#test
{
    let source =
        """
            func f()->(s32, f32) { return (1, 2.5) }
            #main
            {
                let (a, b) = f()
                Swag.print(a, b)
                let t = f()
                Swag.print(t.item0)
            }
            """
    expectOutput(source, "12.500000001")
}

#test
{
    let source =
        """
            func f()->struct {x: s32, y: string} { return {x: 4, y: "k"} }
            #main
            {
                let {x, y} = f()
                Swag.print(x, y, f().y)
            }
            """
    expectOutput(source, "4kk")
}

#test
{
    let source =
        """
            const A = [1, 2, 3]
            const B = A[1] + A.count
            #main
            {
                Swag.print(B, A[2])
                var s = 0
                for a in A
                {
                    s += a
                }

                Swag.print(s)
            }
            """
    expectOutput(source, "536")
}

#test
{
    let source =
        """
            struct P { x: s32 = 2, y: s32 = 3 }
            const Z = P{x: 7}
            const W = Z.x + Z.y
            #main { Swag.print(W, Z.y) }
            """
    expectOutput(source, "103")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            const T = [V{1}, V{2}]
            #main
            {
                let v = T[1]
                var i = 1
                Swag.print(v.x, T[i].x, T[0].x)
            }
            """
    expectOutput(source, "221")
}

#test
{
    let source =
        """
            var g = 5
            var arr: [4] s32
            struct P { x: s32 = 4 }
            var p: P

            func inc()
            {
                g += 1
                arr[g - 6] = g
            }

            #main
            {
                inc()
                inc()
                Swag.print(g, arr[0], arr[1], p.x)
            }
            """
    expectOutput(source, "7674")
}

#test
{
    let source =
        """
            var a = b + 1
            const b = 4
            var t: [3] s32 = [1, 2, b]
            var s = "zz"
            #main
            {
                a += 1
                s = "k"
                Swag.print(a, t[2], s)
            }
            """
    expectOutput(source, "64k")
}

#test
{
    let source =
        """
            struct P { x: s32, y: s32 }
            #main
            {
                var a: [4] s32
                Swag.memset(a.buffer, 0xFF, 8)
                Swag.print(a[0], a[2])
            }
            """
    expectOutput(source, "-10")
}

#test
{
    let source =
        """
            struct N
            {
                v:    s32
                next: maybe *N
            }

            #main
            {
                var c = N{v: 3}
                var b = N{v: 2, next: ref c}
                var a = N{v: 1, next: ref b}
                var it: maybe *N = ref a
                var s = 0
                while it != null
                {
                    s  = s * 10 + it.v
                    it = it.next
                }

                Swag.print(s)
            }
            """
    expectOutput(source, "123")
}

#test
{
    let source =
        """
            struct N { v: s32 }

            func f(p: maybe *N)->s32
            {
                if p and p.v > 2
                {
                    return p.v
                }

                return p != null ? p.v : -1
            }

            #main
            {
                var n = N{5}
                var m = N{1}
                Swag.print(f(ref n), f(ref m), f(null))
            }
            """
    expectOutput(source, "51-1")
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2, 3]
                var p: [*] s32 = a.buffer
                p += 1
                Swag.print(deref p, p[1], " ", p - a.buffer)
                var x = 5
                let q = ref x
                deref q = 6
                Swag.print(x, q == ref x)
            }
            """
    expectOutput(source, "23 16true")
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2, 3, 4]
                let p = a.buffer
                Swag.print((p + 2)[0], deref (p + 1), p[3])
                let e = p + 4
                var s = 0
                var i = p
                while i < e
                {
                    s += deref i
                    i += 1
                }

                Swag.print(s)
            }
            """
    expectOutput(source, "32410")
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2]
                let p = a.buffer
                let q = p + 1
                let r = ref a[0]
                Swag.print(p < q, p == q, r == p, p <= q)
                Swag.print(r < q)
            }
            """
    expectOutput(source, "truefalsetruetruetrue")
}

#test
{
    let source =
        """
            #main
            {
                var x  = 1
                var p  = ref x
                var pp = ref p
                var y  = 2
                deref pp       = ref y
                deref p        = 7
                deref deref pp += 1
                Swag.print(x, y)
            }
            """
    expectOutput(source, "18")
}

#test
{
    let source =
        """
            #main
            {
                var p: maybe *s32 = null
                var x = 4
                let q = p orelse ref x
                Swag.print(deref q)
            }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const add(k: s32)->V => {.x + k} }
            #main
            {
                var v: V = {1}
                Swag.print(v.add(2).add(3).x, V{4}.add(1).x)
            }
            """
    expectOutput(source, "65")
}

#test
{
    let source =
        """
            struct V
            {
                x:    f32    = 1
                y:    f32    = 2
                name: string = ""
            }

            impl V
            {
                mtd const len()->f32 { return .x * .x + .y * .y }

                mtd scale(k: f32)
                {
                    .x   *= k
                    me.y *= k
                }

                func make(x: f32)->V { return {x: x, name: "m"} }
            }

            func add(a, b: V)->V { return {x: a.x + b.x, y: a.y + b.y} }
            #main
            {
                var v: V
                Swag.print(v.len(), " ")
                v.scale(2)
                Swag.print(v.len(), " ")
                let w = add(v, V.make(3))
                Swag.print(w.x, w.y, "[", w.name, "]", V.make(1).name)
                var c = w
                c.x = 0
                Swag.print(w.x == c.x, c == c, w == c)
            }
            """
    expectOutput(source, "5.0 20.0 5.06.0[]mfalsetruefalse")
}

#test
{
    let source =
        """
            enum Color: u8 { Red = 3, Green, Blue = 10 }
            impl Color { mtd isRed()->bool => me == .Red }
            #main
            {
                var c = Color.Green
                Swag.print(cast(u8, c), c == .Green, c.isRed(), Color.Red.isRed(), Color.Green < Color.Blue)
            }
            """
    expectOutput(source, "4truefalsetruetrue")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { A, B, C }
            #main
            {
                var f = F.A | .C
                if f & .C
                {
                    Swag.print("c")
                }

                if f & .B
                {
                    Swag.print("b")
                }

                f &= ~F.A
                Swag.print(cast(u32, f))
            }
            """
    expectOutput(source, "c4")
}

#test
{
    let source =
        """
            #main
            {
                var a = 1
                var b = 2
                destructure (a, b) = (b, a)
                Swag.print(a, b)
            }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            #main
            {
                var a, b: s32 = 4
                a, b = 9
                Swag.print(a + b)
            }
            """
    expectOutput(source, "18")
}

// A lone name that is also a field gives this field, after a named value, with or without the type before the braces.
#test
{
    let source =
        """
            struct P { x, y: s32 }
            #main
            {
                let y = 1, let x = 2
                let p: P = {y: y, x}
                let q    = P{y: y, x}
                Swag.print(p.x, p.y, q.x, q.y)
            }
            """
    expectOutput(source, "2121")
}

// A global of at least one cache line starts on one.
#test
{
    let source =
        """
            var A: u8 = 1
            var B: [64] u8
            var C: u8 = 1
            var D: [32] s32
            #[Swag.NoInline]
            func low(address: *const void)->u64 => cast(u64, address) % 64
            #main { Swag.print(A + C, " ", low(ref B), " ", low(ref D)) }
            """
    expectOutput(source, "2 0 0")
}

// The bytes between the fields of a struct are zero, whatever the memory held before.
#test
{
    let source =
        """
            struct S { a: u8, b: u32, c: u8 }
            func fill(x: u8)->u64 { var a: [64] u8
                for i in 64 { a[i] = x }
                var s = 0_u64
                for v in a { s += v }
                return s }
            func make(x: u8)->S { return {x, x, x} }
            func look(x: u8)->u64
            {
                let v = make(x)
                let p = cast([*] const u8, ref v)
                var s = 0_u64
                for i in 12 { s += p[i] }
                return s
            }
            #main { Swag.print(fill(255), " ", look(1)) }
            """
    expectOutput(source, "16320 3")
}

// The fields of an unnamed union share their place, and it is as large as the largest one.
#test
{
    expectOutput("""

        struct Packet { kind: u8, value: union { word: u32, half: [2] u16, wide: u64, }, last: u8 }
        #main
        {
        var packet: Packet
        Swag.print(packet.value.wide, " ")
        packet.value.word = 0x00020001
        packet.last       = 9
        let copy = packet
        Swag.print(copy.value.half[0], copy.value.half[1], copy.last, " ")
        Swag.print(#sizeof(Packet), " ", #offsetof(Packet.value), " ", #offsetof(Packet.last))
        }

        """, "0 129 24 8 16")
    expectOutput("struct S { value: union { a: s32, b: u8, } }\n#main { let s: S = {{258}}\n    Swag.print(s.value.b) }", "2")
}

// The default value of a large struct is cleared or copied, for what it holds.
#test
{
    let source =
        """
            struct Zeros { a: [100] s32, b: maybe *s32 }
            struct Last { a: [100] s32, b: s32 = 7 }
            struct Text { a: [100] s32, b = "in" }
            #[Swag.NoInline]
            func sum(values: [..] const s32)->s32
            {
                var r = 0
                for v in values { r += v }
                return r
            }

            #main
            {
                for _ in 2
                {
                    var z: Zeros
                    var l: Last
                    var t: Text
                    var m: [3] Last
                    Swag.print(sum(z.a), z.b == null, sum(l.a), l.b, sum(t.a), t.b, m[2].b, sum(m[1].a), ";")
                    z.a[50] = 5
                    l.a[99] = 6
                    t.a[0]  = 8
                    m[1].a[3] = 9
                    m[2].b = 1
                    Swag.print(sum(z.a), sum(l.a), sum(t.a), sum(m[1].a), ";")
                }
            }
            """
    expectOutput(source, "0true070in70;5689;0true070in70;5689;")
}

// The fields of an unnamed struct and of a tuple start with the default values of their types.
#test
{
    let source =
        """
            struct Item { id: u64 = 3 }
            struct Holder { inner: struct { list: [2] Item, n: s32 }, pair: (Item, bool), mix: union { n: u32, item: Item } }
            #main
            {
                var a: Holder
                var b: [2] Holder
                var c: (s32, Item)
                var d: struct { item: Item }
                Swag.print(a.inner.list[1].id, a.pair.item0.id, a.mix.n, b[1].inner.list[0].id, c.item1.id, c.item0, d.item.id)
                let e = Holder{pair: ({5}, true)}
                Swag.print(e.inner.list[0].id, e.pair.item0.id)
            }
            """
    expectOutput(source, "333330335")
}

// A value that can be null becomes a struct whose only field accepts null.
#test
{
    let source =
        """
            struct Base { message: maybe string }
            struct Failure { using base: Base, code: u64 }
            func text(isKnown: bool)->maybe string => isKnown ? "known" : null
            #main
            {
                let a = Failure{text(true), 1}
                let b = Failure{text(false), code: 2}
                Swag.print(a.message orelse "none", " ", b.message orelse "none")
            }
            """
    expectOutput(source, "known none")
}

// The elements of an array of several dimensions can follow each other.
#test
{
    let source =
        """
            const Table: [2, 3] u32 = [1, 2, 3, 4, 5, 6]
            #main { Swag.print(Table[0][2], Table[1][0], Table[1, 2]) }
            """
    expectOutput(source, "346")
}

// The members of an unnamed struct can have a default value.
#test
{
    let source =
        """
            func parse(isWhole: bool)->struct { count: s32, weight: f32 = -1, isDone: bool }
            {
                if isWhole
                {
                    return {1, 4, true}
                }

                var result: #returntype
                result.count = 2
                return result
            }
            #main
            {
                let whole = parse(true)
                let part = parse(false)
                Swag.print(whole.count, whole.weight, whole.isDone, part.count, part.weight, part.isDone, "\\n")
            }
            """
    expectOutput(source, "14.0true2-1.0false\n")
}

// A value known not to be null gives a field that never is.
#test
{
    let source =
        """
            struct Node
            {
                n: s32
            }
            func show(node: *Node)
            {
                let state = {node: node, n: 1}
                Swag.print(state.node.n)
            }
            func visit(node: maybe *Node)
            {
                if not node
                {
                    return
                }

                let state = (node, 2)
                let named = {item: node, n: 3}
                show(named.item)
                Swag.print(#stringof(#typeof(named.item)), state.item0.n, "\\n")
            }
            #main
            {
                var node = Node{5}
                visit(ref node)
            }
            """
    expectOutput(source, "5*Node5\n")
}

#test
{
    let source =
        """
            struct T { #static switch #sizeof(u16) { case 1: a: s32
              case 2: b: u8 = 7
              default: c: string }
             #assert(#sizeof(u8) == 1)
             d: u8 }
            #main { let t: T = {}
             Swag.print(t.b, #sizeof(T)) }
            """
    expectOutput(source, "72")
}

// A loop shows the tuples of a constant array, which a pattern splits.
#test
{
    let source =
        """
            #main
            {
                const Pairs = [(1_u64, 2_u64), (3_u64, 4_u64)]
                for pair in Pairs
                {
                    let (a, b) = pair
                    Swag.print(a * 10 + b, " ")
                }

                Swag.print("\\n")
            }
            """
    expectOutput(source, "12 34 \n")
}

// The parts of a literal given to a call take what an argument takes.
#test
{
    let source =
        """
            struct R { w: f32 = 0 }
            struct Q { r: R }
            #[Swag.Macro]
            func twice(r: R)->f32 => r.w * 2
            func one(q: Q)->f32 => q.r.w
            func two(q: [2] f32)->f32 => q[1]
            #main
            {
                var g = 2.5_f64
                g += 1
                Swag.print(one({r: {w: g}}), " ", two([g, g]), " ", twice({w: g}), "\\n")
            }
            """
    expectOutput(source, "3.50000000 3.50000000 7.0\n")
}

// Elsewhere they need an explicit cast.
#test
{
    let source =
        """
            struct R { w: f32 = 0 }
            #main
            {
                var g = 2.5_f64
                g += 1
                let r: R = {w: g}
                Swag.print(r.w)
            }
            """
    let expected =
        """
            6:20 sema_err_cannot_cast: value for field 'w' of 'R' has type 'f64', but the field needs 'f32'
            6:20 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

// The elements that a slice views have a place of their own, even in a field that is built where it stays.
#test
{
    let source =
        """
            struct Info { name: string, list: [..] const string, last: u64 }
            #[Swag.NoInline]
            func give(k: u32)->string => k == 0 ? "zero" : "one"
            #main
            {
                let t   = give(1)
                let one = Info{give(0), [t], 7}
                let two = Info{give(0), [give(0), t], 7}
                let all: [..] const string = [give(1), give(0), t]
                Swag.print(one.name, one.list.count, one.list[0], one.last, two.list[1], two.last, all.count, all[2])
            }
            """
    expectOutput(source, "zero1one7one73one")
}

// The initial value of an array without a size gives it, for constant elements too, wherever the array is.
#test
{
    expectOutput("""
        var g: [?] u32 = [1, 2]
        var h: [?] const u32 = [1, 2, 3]
        var m: [?] const u32 = [[1, 2], [3, 4], [5, 6]]
        const C: [?] const string = ["a", "b"]
        struct T { f: [?] const u32 = [1, 2, 3, 4] }
        func next()->u32 { global kept: [?] u32 = [1, 2]
            kept[1] += 1
            return kept[1] }
        #main
        {
        let a: [?] const u32 = [7, 8]
        let view: [..] const u32 = a
        var t: T
        g[1] += 5
        discard next()
        Swag.print(#typeof(g).name, g[1], " ", #typeof(h).name, h[2], " ", m.count, m[2][1], " ", C.count, C[1], " ")
        Swag.print(#typeof(t.f).name, t.f[3], " ", next(), " ", #typeof(a).name, view[1])
        }
        """, "[2] u327 [3] const u323 36 2b [4] const u324 4 [2] const u328")

    // The value of another variable or of a function takes the declared elements.
    expectOutput("""
        func two()->[2] u32 => [1, 2]
        #main
        {
        let plain: [2] const u32 = [3, 4]
        let a: [?] const u32 = two()
        let b: [?] u32 = plain
        Swag.print(#typeof(a).name, a[1], " ", #typeof(b).name, b[1])
        }
        """, "[2] const u322 [2] u324")
    expectMessages("#main { let a: [?] const u32 = [1, 2]\n    a[0] = 3 }",
                   "2:5 sema_err_assign_to_const: cannot assign to read-only storage")
    // Only an array has a size to give.
    expectMessages("#main { let a: [?] u32 = 5\n    discard a }",
                   "1:26 sema_err_cannot_cast: 'a' needs '[?] u32', but its initial value has type 'integer'")
    expectMessages("var a: [?] u32 = 5\n#main { discard a }",
                   "1:18 sema_err_cannot_cast: 'a' needs '[?] u32', but its initial value has type 'integer'")
    expectMessages("struct T { a: [?] u32 = 5 }\n#main { var t: T\n    discard t }",
                   "1:25 sema_err_cannot_cast: cannot cast from 'integer' to '[?] u32'")
    expectMessages("var x: [?] u32 = name\n#main { discard x }",
                   "1:18 sema_err_unknown_symbol: unknown name 'name'")
}
