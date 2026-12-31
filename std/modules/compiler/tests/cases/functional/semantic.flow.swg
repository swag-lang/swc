#global #[Swag.StrictSafety]
using Core

// Statements.

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                switch x
                {
                case 1, 2:   return 1
                case 3 to 5: return 2
                default:     return 3
                }
            }

            #main { Swag.print(f(1), f(4), f(9)) }
            """
    expectOutput(source, "123")
}

#test
{
    let source =
        """
            #main
            {
                for i in 5
                {
                    switch i
                    {
                    case 2:  break
                    case 3:  continue
                    default: Swag.print(i)
                    }

                    Swag.print("|")
                }
            }
            """
    expectOutput(source, "0|1||4|")
}

#test
{
    let source =
        """
            #main
            {
                for i in 5
                {
                    scope(a) {
                        if i == 2
                        {
                            break to a
                        }

                        Swag.print(i)
                    }

                    Swag.print("|")
                }
            }
            """
    expectOutput(source, "0|1||3|4|")
}

#test
{
    let source =
        """
            #main
            {
                var x = 1
                x += 0
                switch x
                {
                case 1:
                    Swag.print("a")
                    fallthrough

                case 2:
                    Swag.print("b")

                default:
                    Swag.print("c")
                }
            }
            """
    expectOutput(source, "ab")
}

#test
{
    let source =
        """
            #main
            {
                let x = 3
                switch
                {
                case x > 2: Swag.print("a")
                case x > 1: Swag.print("b")
                default:    Swag.print("c")
                }
            }
            """
    expectOutput(source, "a")
}

#test
{
    let source =
        """
            #main
            {
                var x = 3
                x += 1
                switch x
                {
                case 4 where x > 5: Swag.print("a")
                case where x == 4:  Swag.print("b")
                default: Swag.print("c")
                }
            }
            """
    expectOutput(source, "b")
}

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                switch x
                {
                case 1, 2:   return 10
                case 3 to 6: return 20
                default:     return 30
                }
            }

            #main { Swag.print(f(1), f(2), f(4), f(6), f(7)) }
            """
    expectOutput(source, "1010202030")
}

#test
{
    let source =
        """
            func f(x: string)->s32
            {
                switch x
                {
                case "a":  return 1
                case "bc": return 2
                default:   return 3
                }
            }

            #main { Swag.print(f("a"), f("bc"), f("")) }
            """
    expectOutput(source, "123")
}

#test
{
    let source =
        """
            enum C { R, G, B }

            func n(c: C)->string
            {
                switch c
                {
                case .R:     return "r"
                case .G, .B: return "x"
                }
            }

            #main { Swag.print(n(.R), n(C.B)) }
            """
    expectOutput(source, "rx")
}

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                switch x
                {
                case to 6: return 20
                case 8:    return 40
                default:   return 30
                }
            }

            #main { Swag.print(f(1), f(6), f(7), f(8)) }
            """
    expectOutput(source, "20203040")
}

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                switch x
                {
                case until 6: return 20
                default:      return 30
                }
            }

            #main { Swag.print(f(1), f(6)) }
            """
    expectOutput(source, "2030")
}

#test
{
    let source =
        """
            enum E { A, B }

            func f(x: E)->s32
            {
                switch x
                {
                case .A: return 1
                case .B: return 2
                }
            }

            #main { Swag.print(f(.A)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main
            {
                var i = 0
                for
                {
                    i += 1
                    if i == 3
                    {
                        continue
                    }

                    if i > 6
                    {
                        break
                    }

                    Swag.print(i)
                }
            }
            """
    expectOutput(source, "12456")
}

#test
{
    let source =
        """
            #main
            {
                scope(out) {
                    for i in 5
                    {
                        for j in 5
                        {
                            if i * j == 6
                            {
                                Swag.print(i, j)
                                break to out
                            }
                        }
                    }
                }

                Swag.print("e")
            }
            """
    expectOutput(source, "23e")
}

#test
{
    let source =
        """
            func f()->s32
            {
                var x = 1
                defer x = 5
                return x
            }

            #main
            {
                Swag.print(f())
                for i in 2
                {
                    defer Swag.print("d", i)
                    if i == 0
                    {
                        continue
                    }

                    Swag.print("b")
                }
            }
            """
    expectOutput(source, "1d0bd1")
}

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                var r = 1
                defer
                {
                    Swag.print("d1 ")
                    r = 5
                }

                defer Swag.print("d2 ")
                if x == 1
                {
                    return r
                }

                return 2
            }

            #main { Swag.print(f(1), f(2)) }
            """
    expectOutput(source, "d2 d1 d2 d1 12")
}

#test
{
    let source =
        """
            struct P { x: s32 }

            func f(p: maybe *P)->s32
            {
                if let q = p
                {
                    #assert(#typeof(q) == *P)
                    return q.x
                }
                else
                {
                    return 0
                }
            }

            #main
            {
                var p: P
                Swag.print(f(ref p), f(null))
            }
            """
    expectOutput(source, "00")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func find(k: s32, p: *P)->maybe *P { return k == p.x ? p : null }
            #main
            {
                var p: P = {3}
                if let q = find(3, ref p)
                {
                    Swag.print(q.x)
                }
                else
                {
                    Swag.print("no")
                }

                if let q = find(4, ref p)
                {
                    Swag.print(q.x)
                }
                else
                {
                    Swag.print("no")
                }
            }
            """
    expectOutput(source, "3no")
}

#test
{
    let source =
        """
            func len(x: u64)->u32
            {
                var n = x
                var c = 1_u32
                while n != 1
                {
                    n = n & 1 ? 3 * n + 1 : n / 2
                    c += 1
                }

                return c
            }

            #main { Swag.print(len(27)) }
            """
    expectOutput(source, "112")
}

#test
{
    let source =
        """
            #main
            {
                var f: [100] bool
                var n = 0
                for i in 2 until 100
                {
                    if f[i]
                    {
                        continue
                    }

                    n += 1
                    var j = i * i
                    while j < 100
                    {
                        f[j] = true
                        j    += i
                    }
                }

                Swag.print(n)
            }
            """
    expectOutput(source, "25")
}

#test
{
    let source =
        """
            func sort(a: [..] s32)
            {
                for i in a.count
                {
                    var j = i
                    while j > 0 and a[j - 1] > a[j]
                    {
                        let t = a[j]
                        a[j]     = a[j - 1]
                        a[j - 1] = t
                        j        -= 1
                    }
                }
            }

            #main
            {
                var a = [5, 2, 9, 1, 7]
                sort(a)
                for v in a
                {
                    Swag.print(v)
                }
            }
            """
    expectOutput(source, "12579")
}

#test
{
    let source =
        """
            #main
            {
                for i in 3
                {
                    Swag.print(i)
                }

                for i in 3 until 6
                {
                    Swag.print(i)
                }
            }
            """
    expectOutput(source, "012345")
}

#test
{
    let source =
        """
            #main
            {
                var a = [1, 2, 3]
                for ref v in a
                {
                    deref v += 1
                }

                for v, i in a
                {
                    Swag.print(v, ":", i, " ")
                }
            }
            """
    expectOutput(source, "2:0 3:1 4:2 ")
}

#test
{
    let source =
        """
            #main
            {
                let a = [1, 2, 3]
                for ref v in a
                {
                    Swag.print(deref v)
                }
            }
            """
    expectOutput(source, "123")
}

#test
{
    let source =
        """
            struct P
            {
                x: s32
                y: s32
            }

            #main
            {
                var a: [2] P
                for v in a
                {
                    Swag.print(v.x)
                }

                for ref v in a
                {
                    v.x = 3
                }

                Swag.print(a[1].x)
            }
            """
    expectOutput(source, "003")
}

#test
{
    let source =
        """
            #main
            {
                var s = 0
                for i in 0_u8 to 255
                {
                    s += i
                }

                Swag.print(s)
            }
            """
    expectOutput(source, "32640")
}

#test
{
    let source =
        """
            struct P { x: s32, y: [3] s32 }
            #main
            {
                for _ in 3
                {
                    var p: P
                    Swag.print(p.x, p.y[1])
                    p.x    = 5
                    p.y[1] = 6
                }
            }
            """
    expectOutput(source, "000000")
}

#test
{
    let source =
        """
            #main
            {
                for _ in 3
                {
                    var a = 0
                    a += 1
                    var b: s32
                    b += 2
                    Swag.print(a, b)
                }
            }
            """
    expectOutput(source, "121212")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main
            {
                var a: [2] P
                for v in a
                {
                    Swag.print(#stringof(#typeof(v)), " ", v.x)
                }

                for ref v in a
                {
                    Swag.print(#stringof(#typeof(v)), " ", v.x)
                }

                let b: [2] P = [{1}, {2}]
                for ref v in b
                {
                    Swag.print(#stringof(#typeof(v)), " ", v.x)
                }

                for v, i in [1, 2]
                {
                    Swag.print(#stringof(#typeof(v)), #stringof(#typeof(i)))
                    discard v
                    discard i
                }

                for v in [[1, 2], [3, 4]]
                {
                    Swag.print(#stringof(#typeof(v)), v[0])
                }
            }
            """
    expectOutput(source, "*const P 0*const P 0*P 0*P 0*const P 1*const P 2s32u64s32u64[2] s321[2] s323")
}

#test
{
    let source =
        """
            #main
            {
                let a = 3_u8
                var b = 6_s32
                for i in a until b
                {
                    Swag.print(#stringof(#typeof(i)), i)
                }

                b = 2
                for i in 1 to b
                {
                    Swag.print(#stringof(#typeof(i)), i)
                }
            }
            """
    expectOutput(source, "s323s324s325s321s322")
}

#test
{
    let source =
        """
            enum E { A, B }
            #main
            {
                for e in E
                {
                    Swag.print(#stringof(#typeof(e)), e == .A)
                }
            }
            """
    expectOutput(source, "EtrueEfalse")
}

#test
{
    let source =
        """
            #main
            {
                var x = 1

                func inc(p: *s32)->s32
                {
                    deref p += 1
                    return deref p
                }

                Swag.print(x + inc(ref x) + x)
            }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func inc(p: *s32)->s32
            {
                deref p += 1
                return deref p
            }

            #main
            {
                var x = 1
                Swag.print(x + inc(ref x), " ")
                Swag.print(inc(ref x) + x, " ")
                Swag.print(x < inc(ref x), " ")
                var y = x * 2 + inc(ref x)
                Swag.print(y, " ", x == inc(ref x))
                var a = [1, 2, 3]
                var i = 0
                a[i] = inc(ref i)
                Swag.print(" ", a[0], a[1])
                a[inc(ref i)] = i
                Swag.print(" ", a[2])
                x += inc(ref x)
                Swag.print(" ", x)
            }
            """
    expectOutput(source, "3 6 true 13 false 12 2 14")
}

#test
{
    let source =
        """
            #static if #sizeof(u32) == 4 { const Q = 1 } else { const Q = 2 }
            #main { Swag.print(Q) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main
            {
                for c in "ab"
                {
                    Swag.print(c, " ")
                }
            }
            """
    expectOutput(source, "97 98 ")
}

#test
{
    let source =
        """
            #main
            {
                var i = 0
                for
                {
                    i += 1
                    if i > 4
                    {
                        break
                    }
                }

                Swag.print(i)
            }
            """
    expectOutput(source, "5")
}

// ------------------------------------------------------------------------------------------------
// What a loop keeps of the proofs made before it

#test
{
    // A write to another field, to an element or through the pointer leaves the proof.
    let source =
        """
            struct Item { next: maybe *u64 }
            struct List { count: u64, items: maybe [*] Item, one: maybe *u64 }
            #[Swag.NoInline] func touch() {}
            func fill(list: *List)
            {
                if not list.items or not list.one
                {
                    return
                }
                for i in list.count
                {
                    let item = ref list.items[i]
                    list.items[i].next = null
                    deref list.one = i
                    list.count = 2
                    touch()
                    Swag.print(item.next == null, " ")
                }
            }

            #main
            {
                var one = 5_u64
                var items: [2] Item
                var list = List{2, ref items[0], ref one}
                fill(ref list)
                Swag.print(one)
            }
            """
    expectOutput(source, "true true 1")
}

#test
{
    // The place itself, or what holds it, changes.
    expectMessages("""
        struct List { items: maybe [*] u64 }
        func f(list: *List) { if not list.items
        {
            return
        }
        for i in 3 { list.items[i] = 1
            list.items = null } }
        """,
                   """6:14 sema_err_nullable_index: cannot index a 'maybe [*] u64' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant""")
    expectMessages("""
        struct List { items: maybe [*] u64 }
        func f(list: *List, other: List) { if not list.items
        {
            return
        }
        for i in 3 { list.items[i] = 1
            deref list = other } }
        """,
                   """6:14 sema_err_nullable_index: cannot index a 'maybe [*] u64' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant""")
}

#test
{
    // A place does not take over what is proven about the one it is copied from.
    let source =
        """
            struct List { items: maybe [*] u64 }
            var gData: [3] u64
            #[Swag.NoInline] func give()->maybe [*] u64 => ref gData[0]
            func f(list: *List)
            {
                if not list.items
                {
                    let items = give()
                    if not items
                    {
                        return
                    }
                    list.items = items
                }

                list.items![1] = 4
            }

            func first(text: maybe string)->u8
            {
                if not text { return 0 }
                return text.buffer[0]
            }

            #main
            {
                var list: List
                f(ref list)
                Swag.print(gData[1], first(null), first("A"))
            }
            """
    expectOutput(source, "4065")
}

#test
{
    // Writing through a pointer keeps what is known about the pointer, and forgets the fields.
    let source =
        """
            #[Swag.NoInline] func give(at: *u64)->maybe *u64 => at
            #main
            {
                var x = 1_u64
                let p = give(ref x)
                if not p
                {
                    return
                }
                deref p = 4
                deref p += 5
                for i in 2_u32 { deref p = deref p + i }
                Swag.print(x)
            }
            """
    expectOutput(source, "10")
}

private const LetTypes = """
    struct Inner { v: s32 }
    impl Inner { mtd put() { .v = 9 }
        mtd look()->s32 => .v
        mtd const read()->s32 => .v }
    struct Box { a: s32, list: [2] s32, part: Inner, away: maybe *s32 }
    func set(p: *s32) { deref p = 7 }
    func give(p: *Box) { p.a = 7 }
    func see(p: *const Box)->s32 => p.a
    func same(p: *s32)->*s32 => p

    """

#test
{
    // A method that is not proven to write its receiver takes a 'let', whatever it writes elsewhere.
    for code in ["=> .a", "=> .list[1]", "=> .part.look()", "=> .part.read()", "=> see(me)", "=> (deref me).a",
                 "{ var sum = 0\n    for v in .list { sum += v }\n    return sum }", "{ if .away { deref .away = 3 }\n    return .a }",
                 "{ var other = deref me\n    other.a = 5\n    return .a }", "{ let p = ref .list[1]\n    return deref p }",
                 "{ let v = 3\n    var p = ref v\n    p = same(ref .a)\n    return deref p }", "{ var s = Inner{1}\n    with s { .v = 7 }\n    return s.v }",
                 "{ let look = me\n    return look.a }"]
    {
        let source = Format.toString("%impl Box { mtd look()->s32 % }\n#[Swag.NoInline] func make()->Box => Box{a: 7}\n#main { let box = make()\n    discard box.look()\n    Swag.print(box.a) }", LetTypes, code)
        expectOutput(source.toString(), "7")
    }
}

#test
{
    // One that is proven to write it by itself, through a part of it, or through what it calls does not.
    for code in [".a = 7", ".list[1] = 7", ".part.v = 7", ".part.put()", ".clear()", "me.clear()", "set(ref .a)",
                 "set(ref .list[0])", "give(me)", "let p = me\np.a = 7", "with .part { .v = 7 }",
                 "let f = func|ref a = .a|() { a = 7 }\nf()"]
    {
        let source = Format.toString("%impl Box { mtd clear() { .a = 7 }\n    mtd act() { % } }\n#[Swag.NoInline] func make()->Box => Box{a: 1}\n#main { let box = make()\n    box.act() }", LetTypes, code)
        var callLine = 14_u32
        for ch in code where ch == '\n'_u8
        {
            callLine += 1
        }
        let expected = Format.toString("%:5 sema_err_cannot_cast_const: 'act' needs a receiver of type '*Box', but it is called on '*const Box'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver", callLine)
        expectMessages(source.toString(), expected.toString())
    }
}

// A part of a constant receiver takes such a method too when a dot comes first, and nothing else constant does.
#test
{
    let types  = "struct S { x: s32 }\nimpl S { mtd get()->s32 => .x\n    mtd put() { .x = 1 } }\n"
    let source = Format.toString("%struct T { part: S, list: [2] S }\nimpl T { mtd const sum()->s32 => .part.get() + .list[1].get() }\n#main { let t = T{S{3}, [S{4}, S{5}]}\n    Swag.print(t.sum()) }", types)
    expectOutput(source.toString(), "8")

    for code, i in ["me.part.get()", ".away.get()", ".part.put()"]
    {
        let refused  = Format.toString("%struct T { part: S, away: *const S }\nimpl T { mtd const act() { % } }\n#main { let s = S{3}\n    let t = T{S{4}, ref s}\n    t.act() }", types, code)
        let name     = i == 2 ? "put" : "get"
        let expected = Format.toString("5:28 sema_err_cannot_cast_const: '%' needs a receiver of type '*S', but it is called on '*const S'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver", name)
        expectMessages(refused.toString(), expected.toString())
    }
}

// The subject of a `with` can be what it assigns.
#test
{
    let source =
        """
            struct P { a, b: s32 }
            struct H { p: maybe *P, q: P }
            var G: P
            func mk()->*P => ref G
            #main { var h: H
                with h.p = mk() { .a = 2
                .b = 3 }
            with h.q = P{1,2} { .b += 5 }
            Swag.print(G.a, G.b, h.q.b) }
            """
    expectOutput(source, "237")
}

// A pointer that can be null is checked once, when it becomes the subject of a `with`.
#test
{
    let source =
        """
            struct P { a: s32, q: maybe *P }
            impl P { mtd go() { .a += 1 }
            mtd set(n: s32)->*P { .a = n
                return me }
            mtd s()->maybe *P => .q }
            struct S { p: maybe *P, h: u64, k: s32 }
            impl S
            {
                mtd nat()->s32 => .k
                mtd one()->s32 { if not .h or not .p { return 0 }
            let n = .nat()
            let z = n >= 1 ? n - .k : 0
            return Math2.min(.k + z, .p.a) }
                mtd two() { with me.p { .go()
                    .go()
                    .a = 4
                    .a = 5 } }
            }
            namespace Math2 { func min(a, b: s32)->s32 => a < b ? a : b }
            #main { var p = P{3}
                var s = S{ref p, 1, 9}
                Swag.print(s.one())
                s.two()
                Swag.print(p.a) }
            """
    expectOutput(source, "35")
}

// The last number of a loop is reached once, at the end of each type, below zero, and when the body moves
// the counter past it.
#test
{
    let source =
        """
            func count(last: s8)->u32
            {
                var turns = 0_u32
                for i in -128_s8 to last { turns += i == last ? 1000 : 1 }
                return turns
            }

            func countFrom(first: u32)->u32
            {
                var turns = 0_u32
                for i in first to 4 { turns += 1 + i }
                return turns
            }

            #main
            {
                var a, b, c, d, e, f, g: u32
                for i in 250_u8 to 255 { a += i }
                for i in 250_u8 to 254 { b += i }
                for i in 125_s8 to 127 { c += cast(u32, i) }
                for i in -3_s8 to -1 { d += cast(u32, -i) }
                e = countFrom(5)
                for _ in 0 to 0 { f += 1 }
                for i in 250_u8 to 254
                {
                    g += 1
                    if i == 252 { i = 255 }
                }

                Swag.print(a, " ", b, " ", c, " ", d, " ", e, " ", f, " ", g, " ", count(-128), " ", count(127))
            }
            """
    expectOutput(source, "1515 1260 378 6 0 1 3 1000 1255")
}

// A macro that the code does not see changes nothing, even with the name of the function it calls.
#test
{
    let source =
        """
            struct Item { x: s32 }
            struct Other {}
            impl Other
            {
                #[Swag.Mixin]
                func next(k: s32)->s32 { found = null
                    return k }
            }

            func next(k: s32)->s32 => k + 1

            #main
            {
                var item: Item
                var found: maybe *Item = item.x == 0 ? ref item : null
                if not found
                {
                    return
                }
                for i in 3 { found.x += next(i) }
                Swag.print(item.x, "\\n")
            }
            """
    expectOutput(source, "6\n")
}

// A mixin that the code sees can change its variables.
#test
{
    let source =
        """
            struct Item { x: s32 }
            #[Swag.Mixin]
            func next(k: s32)->s32 { found = null
                return k }

            #main
            {
                var item: Item
                var found: maybe *Item = item.x == 0 ? ref item : null
                if not found
                {
                    return
                }
                for i in 3 { found.x += next(i) }
                Swag.print(item.x, "\\n")
            }
            """
    let expected =
        """14:18 sema_err_nullable_member_access: member access through 'maybe *Item' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

// A function that a method calls receives only what the call gives to it.
#test
{
    let source =
        """
            struct Item { x: s32 }
            struct Holder { current: maybe *Item, data: [4] u8, total: u32 }
            func store(line: [*] u8, value: u8) { line[0] = value }
            impl Holder
            {
                mtd fill(value: u8) { store(ref .data[0], value)
                    .total += 1 }
                mtd run()->s32
                {
                    let item = unwrap .current
                    .fill(3)
                    return .current.x + item.x
                }
            }

            #main
            {
                var item = Item{4}
                var holder = Holder{current: ref item}
                Swag.print(holder.run(), "\\n")
            }
            """
    expectOutput(source, "8\n")
}

// `with` does not make a parameter given by value one that can be written.
#test
{
    let source =
        """
            struct D { x: s32, y: [2] s32 }
            func f(d: D)->s32
            {
                with d { .y[0] = 5 }
                return d.x + d.y[0]
            }
            #main { Swag.print(f({1, [2, 3]})) }
            """
    let expected =
        """4:14 sema_err_assign_to_const: cannot modify read-only parameter 'd' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}
