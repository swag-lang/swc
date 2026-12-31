#global #[Swag.StrictSafety]
// Structs whose values tell the whole they are in, and what `is` tells about types and values.

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 }
            #main { Swag.print(#typeof(D).flags & .HasDynamicStorage != .Zero, #sizeof(D), #typeof(#type [2] D).flags & .HasDynamicStorage != .Zero)
             let t = #typeof(D)
             Swag.print(t.flags & .HasDynamicStorage != .Zero) }
            """
    expectOutput(source, "true16truetrue")
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: u64 }
            union U { item: D
             bits: [2] u64 }
            #main { var u: U
             discard u }
            """
    let expected =
        """3:11 sema_err_dynamic_layout: cannot overlap storage containing a '#[Swag.DynCast]' struct; [help] keep those fields in separate storage"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: u64 }
            struct O { item: D
             #[Swag.Offset("item")]
             bits: [2] u64 }
            #main { var u: O
             discard u }
            """
    let expected =
        """3:12 sema_err_dynamic_layout: cannot overlap storage containing a '#[Swag.DynCast]' struct; [help] keep those fields in separate storage"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 }
            #[ConstExpr]
            func h(t: maybe typeinfo)->bool => t and (t.flags & Swag.TypeInfoFlags.HasDynamicStorage) ? true : false
            #[ConstExpr]
            func g(t: typeinfo)->bool { return t.flags & Swag.TypeInfoFlags.HasDynamicStorage != .Zero }
            #main { Swag.print(h(D), g(D), #typeof(D).flags & .HasDynamicStorage != .Zero) }
            """
    expectOutput(source, "truetruetrue")
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 = 1 }
            struct C { using d: D
             e: s32 = 2 }
            struct W { using a: C
             using b: C }
            interface I { mtd g()->s32 }
            impl I for C { mtd impl g()->s32 => .e }
            #main { var w: W
             w.b.e = 9
             let p: *D = ref w.b.d
             Swag.print(p is C, p is W, p is D, " ")
             if p is C as c { Swag.print(c.e) }
             if p is I as i { Swag.print(i.g()) }
             let q = expect cast(*W, p)
             Swag.print(" ", q.a.e, q.b.e, #sizeof(W)) }
            """
    expectOutput(source, "truetruetrue 92 2948")
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 = 1 }
            struct C { using d: D
             e: s32 = 2 }
            struct X { v: s32 }
            #main { var d: D
             let p = ref d
             Swag.print(p is C, p is X)
             let r = catch cast(maybe *C, p) orelse null
             Swag.print(r == null)
             let e = expect cast(*C, p)
             Swag.print(e.e) }
            """
    expectUncaught(source, "[[Swag.BaseError]] $ source value cannot be converted to the requested type", 11, 10)
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 = 1 }
            struct C { using d: D
             e: s32 = 2 }
            #main { var c = C{d: D{5}, e: 6}
             let p: *D = ref c
             Swag.print(p is C)
             var k: D = c.d
             Swag.print(ref k is C, k.value)
             c.d = D{8}
             Swag.print(p is C, c.value)
             c = C{}
             Swag.print(p is C, c.value)
             var a: [3] D
             a[1] = c.d
             Swag.print(ref a[1] is C, a[1].value, ref a[1] is D)
             let b = a
             Swag.print(b[2].value, ref a[0] == ref a[0])
             Swag.print(c.d == D{1}, k == c.d) }
            """
    expectOutput(source, "truefalse5true8true1false1true1truetruefalse")
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 = 1 }
            struct C { using d: D
             e: s32 = 2 }
            struct W { using a: C
             other: C }
            interface I { mtd g()->s32 }
            impl I for C { mtd impl g()->s32 => .e }
            #main { var w: W
             w.other.e = 9
             let p: *D = ref w.other.d
             let q: *D = ref w
             Swag.print(p is C, p is W, p is D, " ", q is C, q is W, " ")
             if p is C as c { Swag.print(c.e) }
             if p is I as i { Swag.print(i.g()) }
             Swag.print(" ", #sizeof(W)) }
            """
    expectOutput(source, "truefalsetrue truetrue 99 48")
}

#test
{
    let source =
        """
            #[Swag.DynCast]
            struct D { value: s32 = 1 }
            impl D { mtd opPostCopy() { Swag.print("C", me is E) }
             mtd opDrop() { Swag.print("D", me is E) } }
            struct E { using d: D }
            func make(v: s32)->E { var e: E
             e.value = v
             return e }
            #main { let e = make(4)
             Swag.print(ref e.d is E, e.value) }
            """
    expectOutput(source, "true4Dtrue")
}

#test
{
    let source =
        """
            struct B { v: s32 }
            struct C { p: u64
             using b: B }
            struct W { using b: *B }
            struct R { using b: *const C }
            struct M { using b: maybe *B }
            interface I { mtd r()->s32 }
            impl I for B { mtd r()->s32 => .v }
            interface J { mtd r2()->s32 }
            impl J for C { mtd r2()->s32 => .v }
            struct G { using c: C }
            struct WW { using w: *C }
            #main {
             Swag.print(C is B, W is B, R is B, R is C, M is B, G is B, " ")
             Swag.print(B is I, C is I, W is I, R is I, M is I, G is J, WW is J, " ")
             Swag.print(R is const I, R is J, R is const J, B is const I, " ")
             Swag.print(#type *C is *B, #type *W is *B, #type *R is *B, #type *R is *const B, #type *M is *B, #type *const C is *B, #type *C is *const B, " ")
             Swag.print(#type *C is *void, #type *C is C, #type *C is I, #type *B is *B, #type *B is *const B, #type *const B is *B, #type [*] C is *B, #type [*] B is *B, #type *B is [*] B, " ")
             Swag.print(#type maybe *B is *B, #type *B is maybe *B, #type maybe *C is maybe *B, #type *s32 is *const s32, #type I is I, #type const I is I, #type I is const I, #type maybe I is I)
            }
            """
    expectOutput(source, "truetruefalsefalsetruetrue truetruetruefalsetruetruetrue truefalsetruetrue truetruefalsetruetruefalsetrue falsefalsetruetruetruefalsetruetruetrue falsetruetruetruetruefalsetruefalse")
}

#test
{
    let source =
        """#main { Swag.print(#type [2] s32 is [2] s32, #type [..] s32 is [..] const s32, #type string is [..] const u8, #type s32 is any, #type *s32 is any, #type [2] s32 is [..] s32) }"""
    expectOutput(source, "truetruefalsefalsefalsefalse")
}

#test
{
    let source =
        """
            interface I { mtd r()->s32 }
            interface K { mtd k()->s32 }
            struct B { v: s32 }
            impl I for B { mtd r()->s32 => .v }
            #[Swag.Strict]
            alias SP = *B
            alias P = *B
            enum E: s32 { A }
            #main { Swag.print(#type SP is *B, #type P is *B, #type *B is P, #type *B is SP, #type SP is SP, E is s32, #type I is K, " ")
             const T: typeinfo = B
             const U: typeinfo = s32
             Swag.print(B is T, s32 is U, B is U, U is U, U is T, T is B, T is I) }
            """
    expectOutput(source, "falsetruetruefalsetruefalsefalse truetruefalsetruefalsetruetrue")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct D { v: s32 }
            struct C { using d: D }
            #main { var c: C
             const T: typeinfo = D
             const V: typeinfo = C
             let p: *D = ref c
             Swag.print(p is T, p is V, ref c is T) }
            """
    expectOutput(source, "truetruetrue")
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            struct W { using b: *B }
            #main { var b: B
             var w = W{ref b}
             let p = catch cast(maybe *B, ref w) orelse null
             Swag.print(p == null) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct B { v: s32 = 3 }
            struct W { using b: *B }
            struct R { using b: *const B }
            #main { var b: B
             var w = W{ref b}
             var r = R{ref b}
             let p = catch cast(maybe *B, ref w) orelse null
             let q = catch cast(maybe *const B, ref w) orelse null
             let s = catch cast(maybe *const B, ref r) orelse null
             let t = catch cast(maybe *B, ref r) orelse null
             Swag.print(p == ref b, q == ref b, s == ref b, t == null)
             Swag.print(ref w is B, ref r is B) }
            """
    expectOutput(source, "truetruetruetruetruetrue")
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            struct W { using b: *B }
            #main { var b: B
             var w = W{ref b}
             Swag.print(ref w is B) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct B { v: s32 = 3 }
            struct R { using b: *const B }
            #main { var b: B
             var r = R{ref b}
             let t = catch cast(*B, ref r) orelse ref b
             discard t }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct B { v: s32 = 3 }
            struct R { using b: *B }
            #main { var b: B
             var r = R{ref b}
             let t = catch cast(*B, ref r) orelse ref b
             Swag.print(t.v) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct B { v: s32 = 3 }
            struct R { using b: maybe *B }
            #main { var b: B
             var r = R{null}
             Swag.print(ref r is B)
             r.b = ref b
             Swag.print(ref r is B)
             if ref r is B as x { Swag.print(x == ref b) } }
            """
    expectOutput(source, "falsetruetrue")
}

#test
{
    let source =
        """
            #[Swag.DynCast] struct B { v: s32 = 3 }
            struct R { using b: *B }
            struct C { using b: B }
            #main { var c: C
             var r = R{ref c}
             Swag.print(ref r is C) }
            """
    let expected =
        """6:13 sema_err_downcast_dynamic: cannot downcast a pointer to 'R' because it has no dynamic identity; [help] mark that struct or a by-value 'using' parent with '#[Swag.DynCast]'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(t: typeinfo)->bool => t is s32
            func g(t, u: typeinfo)->bool => t is u
            #main { Swag.print(f(s32), f(u32), g(s32, s32), g(string, u8), g(#type *s32, #type *s32), g(#type *s32, #type *const s32), g(#type *const s32, #type *s32)) }
            """
    expectOutput(source, "truefalsetruefalsetruetruefalse")
}

#test
{
    let source =
        """
            struct S { v: s32 }
            #main { var s: S
             let t: typeinfo = S
             Swag.print(ref s is t) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            struct R { using b: maybe *B }
            #main { var r = R{null}
             let t = expect cast(maybe *B, ref r)
             Swag.print(t == null) }
            """
    expectUncaught(source, "[[Swag.BaseError]] $ source value cannot be converted to the requested type", 4, 10)
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            struct C { using b: B }
            struct X { v: s32 }
            #main { var c: C
             let b: *B = ref c
             Swag.print(ref c is B, ref c is C)
             Swag.print(b is X) }
            """
    let expected =
        """7:13 sema_err_downcast_dynamic: cannot downcast a pointer to 'B' because it has no dynamic identity; [help] mark that struct or a by-value 'using' parent with '#[Swag.DynCast]'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            struct C { using b: B }
            #main { var c: C
             let b: *B = ref c
             Swag.print(b is C) }
            """
    let expected =
        """5:13 sema_err_downcast_dynamic: cannot downcast a pointer to 'B' because it has no dynamic identity; [help] mark that struct or a by-value 'using' parent with '#[Swag.DynCast]'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { v: s32 = 3 }
            interface I { mtd r()->s32 }
            #main { var c: B
             Swag.print(ref c is I) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            func g(v: any, t: typeinfo)->bool => v is t
            struct B { v: s32 = 3 }
            struct C { using b: B }
            interface I { mtd r()->s32 }
            impl I for B { mtd impl r()->s32 => .v }
            #main { var c: C
             Swag.print(g(ref c, C), g(ref c, B), g(ref c, I), g(ref c, s32), g(ref c, #type *C)) }
            """
    expectOutput(source, "truetruetruefalsetrue")
}

#test
{
    let source =
        """
            func g(v: const any, t: typeinfo)->bool => v is t
            interface I { mtd r()->s32 }
            struct B { v: s32 = 3 }
            impl I for B { mtd impl r()->s32 => .v }
            #main { var c: B
             Swag.print(g(ref c, B), g(ref c, I), g(ref c, #type const I), g(ref c, s32)) }
            """
    expectOutput(source, "truetruetruefalse")
}

#test
{
    let source =
        """
            func g(v: maybe *s32, t: typeinfo)->bool => v is t
            #main { var c = 5
             Swag.print(g(ref c, s32), g(null, s32)) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            func f(v: maybe *s32)->*s32 { let q = cast(*s32, v)
             return q }
            #main { var a = 5
             Swag.print(deref f(ref a)) }
            """
    let expected =
        """1:39 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd a() }
            struct S { v: s32 }
            impl I for S { mtd impl a() {} }
            #main { var s = S{4}
             let i: I = ref s
             if i is S as x { Swag.print(x.v) } else { Swag.print(x.v) } }
            """
    let expected =
        """6:55 sema_err_unknown_symbol: unknown name 'x'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd a() }
            struct S { v: s32 }
            impl I for S { mtd impl a() {} }
            #main { var s = S{4}
             let i: I = ref s
             let x = 7
             discard i
             if i is s32 as y { discard y } else { Swag.print(x) }
             Swag.print(i is S) }
            """
    expectOutput(source, "7true")
}

#test
{
    let source =
        """
            func f(v: maybe [*] u8)->u8 { return deref (assume cast(*u8, v)) }
            #main { var a = [3_u8, 4]
             discard a
             Swag.print(5) }
            """
    expectOutput(source, "5")
}

// Two types around one part, whose descriptions are completed at the end.
#test
{
    let source =
        """
            #[Swag.DynCast]
            struct Node
            {
                a: u64
            }
            struct State
            {
                using node: Node
                n: u64
            }
            struct Task!{T}
            {
                using state: State
                v: T
            }
            func up(n: *Node)->*State => assume cast(*State, n)
            #main
            {
                var a: Task!{u64}
                a.n = 3
                Swag.print(up(ref a.node).n, " ")
                var b: Task!{u32}
                b.n = 4
                Swag.print(up(ref b.node).n, "")
            }
            """
    expectOutput(source, "3 4")
}
