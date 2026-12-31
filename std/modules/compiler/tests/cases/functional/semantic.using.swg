#global #[Swag.StrictSafety]
// Names lent by namespaces, enums and fields.

#test
{
    let source =
        """
            namespace N { const A = 5
             func f()->s32 => 6 }
            using N
            #main { Swag.print(A, f()) }
            """
    expectOutput(source, "56")
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            const A = 3
            using N
            #main { Swag.print(A) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            const A = 3
            #main { using N
             Swag.print(A) }
            """
    expectMessages(source, """
        4:13 sema_err_ambiguous_lent_name: ambiguous name 'A': a 'using' lends 'N.A', and 'A' is declared around this code; [help] write the full name of the one you mean
        2:7 sema_note_could_be: could refer to a constant 'A'
        """)
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            #main { let A = 1
             using N
             Swag.print(A) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            enum E { A, B }
            #main { using E
             let x = B
             Swag.print(x == E.B) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { const K = 4
             func g()->s32 => 7 }
            #main { using S
             Swag.print(K, g()) }
            """
    expectOutput(source, "47")
}

#test
{
    let source =
        """
            namespace N { func f(x: s32) { Swag.print("N", x) } }
            func f(x: string) { Swag.print("g", x) }
            using N
            #main { f(1)
             f("a") }
            """
    expectOutput(source, "N1ga")
}

#test
{
    let source =
        """
            namespace N { func f(x: s32) { Swag.print("N", x) } }
            func f(x: s32) { Swag.print("g", x) }
            using N
            #main { f(1) }
            """
    expectOutput(source, "g1")
}

#test
{
    let source =
        """
            namespace N { namespace M { const A = 5 } }
            using N
            #main { using M
             Swag.print(A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            namespace O { using N
             func f()->s32 => A }
            #main { Swag.print(O.f()) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            namespace O { using N
             func f()->s32 => A }
            #main { Swag.print(O.A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            using N, N
            namespace N { const A = 5 }
            #main { Swag.print(A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            namespace N { func f(x: s32) { Swag.print("N", x) } }
            #main { using N
             let v = 4
             v.f() }
            """
    expectOutput(source, "N4")
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            #main { using N
             func g()->s32 => A
             Swag.print(g()) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { using E
             enum E { A, B }
             func g()->E => B }
            #main { Swag.print(S.g() == S.E.B) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            namespace N { private const A = 5 }
            using N
            #main { Swag.print(A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #global using N
            namespace N { const A = 5 }
            #main { Swag.print(A) }
            """
    expectOutput(source, "5")
}

// Each field declared with `using` lends its names.
#test
{
    expectMessages("struct S { p: s32 }\nstruct U { using base: S, using n: s32 }\n#main {}",
                   "2:33 sema_err_using_member_type: 'using' needs a struct value or pointer-to-struct, found 's32'; [help] use a struct member, or a pointer to a struct")
    expectMessages("struct U { using base: *s32 }\n#main {}",
                   "1:18 sema_err_using_member_type: 'using' needs a struct value or pointer-to-struct, found '*s32'; [help] use a struct member, or a pointer to a struct")
}

// A method comes through several `using` fields, for a call, a leading dot and an interface.
#test
{
    let source =
        """
            struct Base { a: s32, b: Array2 }
            struct Array2 { n: u64 }
            interface IW { mtd go(), }
            impl Base { mtd foo()->s32 => .a
                mtd bar(k: s32)->s32 => .a + k }
            struct D
            {
                public { using wnd: Base }
                c: s32
            }
            impl D { mtd run()->s32 => .foo() + .bar(3) }
            impl IW for D { mtd impl go() { Swag.print(.foo(), .a) } }
            struct E { using d: D }
            impl E { mtd two()->s32 => .foo() }
            #main { var d: D
                d.a = 4
                Swag.print(d.run())
                var e: E
                e.a = 3
                Swag.print(e.two())
                let i: IW = ref d
                i.go() }
            """
    expectOutput(source, "11344")
}

// In a `with`, what the subject borrows comes before the receiver around.
#test
{
    let source =
        """
            struct W { a: s32, f: func()->s32 }
            impl W { mtd vis()->s32 => .a
                mtd ena()->s32 => 100 }
            struct U { using w: W }
            struct V { using u: U, k: s32 }
            func seven()->s32 => 7
            impl U { mtd one()->s32 => 1 }
            impl V { mtd two(v: *V)->s32 { var r = 0
                with v { r += .vis() + .f() + .one() }
             return r }
             mtd ena()->s32 => 5
             mtd f()->s32 => 50 }
            #main { var v = V{u: {w: {3, ref seven}}, k: 1}
                var x = V{u: {w: {9, ref seven}}, k: 1}
             with ref v { Swag.print(.vis(), .f(), .ena(), .one(), " ") }
             with v { Swag.print(.vis(), .f(), .ena(), " ") }
             Swag.print(x.two(ref v)) }
            """
    expectOutput(source, "35051 3505 54")
}

// Two namespaces of one name lend their members together, and one further out answers for what the first lacks.
#test
{
    let source =
        #raw """
            namespace A { namespace X { const K = 1 } }
            namespace B { namespace X { const L = 2 } }
            namespace X { const Far = 3 }
            using A, B
            namespace Inner
            {
            using A
            func far()->s32 => X.Far + X.K
            }
            #main { Swag.print(X.K, X.L, Inner.far(), "\n") }
            """
    expectOutput(source, "124\n")
}

// An attribute and a namespace of one name do not hide each other.
#test
{
    let source =
        #raw """
            namespace A { namespace Mark { const K = 4 } }
            namespace B { attr Mark() }
            using A, B
            #[Mark]
            struct S { n: s32 = 1 }
            #main { let s: S
                Swag.print(Mark.K, s.n, #typeof(S).attributes.count, "\n") }
            """
    expectOutput(source, "411\n")
}

// A type gives the constants of the fields it lends.
#test
{
    let source =
        #raw """
            struct D { x: s32 }
            impl D { const Yes = "yes" }
            struct M { using d: D, y: s32 }
            #main { Swag.print(M.Yes, "\n") }
            """
    expectOutput(source, "yes\n")
}

// The fields that an unnamed struct or union borrows are those of the struct around too.
#test
{
    let source =
        #raw """
            struct Point { a: s16 }
            struct M { using A: union { using B: struct { x: s16, y: s16 }, using C: Point, z: s32 }, w: s32 }
            #main { var m: M
                m.x = 1
                m.A.y = 2
                Swag.print(m.z, " ", m.a, " ", m.B.y, "\n") }
            """
    expectOutput(source, "131073 1 2\n")
}

// A name that several scopes lend stands for the namespace or the type that has the member.
#test
{
    let source =
        #raw """
            namespace A { namespace Fmt { func toStr(n: s32)->s32 => n } }
            namespace B { enum Fmt { X, Y } }
            using A, B
            #main { Swag.print(Fmt.toStr(4), cast(u32, Fmt.Y), "\n") }
            """
    expectOutput(source, "41\n")
    let other =
        #raw """
            namespace A { namespace Fmt { func toStr(n: s32)->s32 => n } }
            namespace B { struct Fmt { n: s32 }
                impl Fmt { func own()->s32 => 3 } }
            using B, A
            #main { Swag.print(Fmt.toStr(4), Fmt.own(), "\n") }
            """
    expectOutput(other, "43\n")
}

// The whole that a field belongs to is found from the field itself, and not only from its address.
#test
{
    let source =
        #raw """
            #[Swag.DynCast] struct Window { v: s32 }
            struct Button { using window: Window, k: s32 }
            #main
            {
            var b: Button
            b.k = 7
            let children: [2] *Window = [ref b.window, ref b.window]
            for child in children
            {
               let button = assume cast(*Button, deref child)
               button.k += 1
            }

            Swag.print(b.k, "\n")
            }
            """
    expectOutput(source, "9\n")
}

// The address of a part that its name alone reaches can become one that writes there, which is accepted. What a
// written `me` or another address reaches stays read-only.
#test
{
    let source =
        #raw """
            struct Item { v: u8 }
            struct Buffer { at: maybe [*] u8, store: [4] u8, items: [2] Item }
            impl Buffer
            {
            #[Swag.NoInline] mtd const isOwn()->bool => at == cast([*] u8, ref store[0])
            #[Swag.NoInline] mtd const item(i: u64)->*u8 => ref .items[i].v
            }
            #[Swag.NoInline] func read(p: [*] u16, i: u64)->u16 => p[i]
            #main
            {
            var b: Buffer
            b.at = ref b.store[0]
            deref b.item(1) = 5
            let values = [1_u16, 2, 3]
            for value, index in values { Swag.print(read(ref values[index], 0) == value, " ") }
            Swag.print(b.isOwn(), " ", b.items[1].v, "\n")
            }
            """
    expectOutput(source, "true true true true 5\n")
    let refused =
        #raw """
            struct Buffer { store: [4] u8 }
            impl Buffer { mtd const at(i: u64)->*u8 => ref me.store[i] }
            #main {}
            """
    expectMessages(refused, "2:44 sema_err_cannot_cast_const: cannot cast from '*const u8' to '*u8', because it would remove the 'const' qualifier")
}
