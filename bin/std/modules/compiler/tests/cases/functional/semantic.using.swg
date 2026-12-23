// Names lent by namespaces, enums and fields.

#test
{
    let source =
        """namespace N { const A = 5
            func f()->s32 => 6 }
           using N
           #main { Swag.print(A, f()) }"""
    expectOutput(source, "56")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           const A = 3
           using N
           #main { Swag.print(A) }"""
    expectOutput(source, "3")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           const A = 3
           #main { using N
            Swag.print(A) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           #main { let A = 1
            using N
            Swag.print(A) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """enum E { A, B }
           #main { using E
            let x = B
            Swag.print(x == E.B) }"""
    expectOutput(source, "true")
}

#test
{
    let source =
        """struct S { x: s32 }
           impl S { const K = 4
            func g()->s32 => 7 }
           #main { using S
            Swag.print(K, g()) }"""
    expectOutput(source, "47")
}

#test
{
    let source =
        """namespace N { func f(x: s32) { Swag.print("N", x) } }
           func f(x: string) { Swag.print("g", x) }
           using N
           #main { f(1)
            f("a") }"""
    expectOutput(source, "N1ga")
}

#test
{
    let source =
        """namespace N { func f(x: s32) { Swag.print("N", x) } }
           func f(x: s32) { Swag.print("g", x) }
           using N
           #main { f(1) }"""
    expectOutput(source, "g1")
}

#test
{
    let source =
        """namespace N { namespace M { const A = 5 } }
           using N
           #main { using M
            Swag.print(A) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           namespace O { using N
            func f()->s32 => A }
           #main { Swag.print(O.f()) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           namespace O { using N
            func f()->s32 => A }
           #main { Swag.print(O.A) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """using N, N
           namespace N { const A = 5 }
           #main { Swag.print(A) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """namespace N { func f(x: s32) { Swag.print("N", x) } }
           #main { using N
            let v = 4
            v.f() }"""
    expectOutput(source, "N4")
}

#test
{
    let source =
        """namespace N { const A = 5 }
           #main { using N
            func g()->s32 => A
            Swag.print(g()) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """struct S { x: s32 }
           impl S { using E
            enum E { A, B }
            func g()->E => B }
           #main { Swag.print(S.g() == S.E.B) }"""
    expectOutput(source, "true")
}

#test
{
    let source =
        """namespace N { private const A = 5 }
           using N
           #main { Swag.print(A) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """#global using N
           namespace N { const A = 5 }
           #main { Swag.print(A) }"""
    expectOutput(source, "5")
}

// Each field declared after `using` lends its names.
#test
{
    expectMessages("struct S { p: s32 }\nstruct U { using base: S, n: s32 }\n#main {}",
                   "2:27 sema_err_using_member_type: 'using' needs a struct value or pointer-to-struct, found 's32'; [help] use a struct member, or a pointer to a struct")
    expectMessages("struct U { using base: *s32 }\n#main {}",
                   "1:18 sema_err_using_member_type: 'using' needs a struct value or pointer-to-struct, found '*s32'; [help] use a struct member, or a pointer to a struct")
}
