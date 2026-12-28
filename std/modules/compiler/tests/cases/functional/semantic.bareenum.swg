// Bare names of the members of an enum, indexes that are members, and the code chosen at compile time.

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { Zero = 0
             A
             B
             G = A | B }
            const T: [3] F = [ A, B, A | B ]
            func isA(c: u8) => cast(bool, (T[c] & .A))
            #main { Swag.print(isA(0), isA(1), "\\n") }
            """
    expectOutput(source, "truefalse\n")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { Zero = 0
             A
             B
             G = A | B }
            const T: [3] F = [ .A, .B, .G ]
            func isA(c: u8) => cast(bool, (T[c] & .A))
            #main { Swag.print(isA(0), isA(1), cast(u32, F.G), "\\n") }
            """
    expectOutput(source, "truefalse3\n")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { A, B }
            func fl()->F => .A
            #main { let g = false
             if not g or (fl() & .A) { Swag.print("y") }
             if fl() & .B { Swag.print("n") } }
            """
    expectOutput(source, "y")
}

#test
{
    let source =
        """
            enum F { A, B }
            const T: [2] F = [ A, B ]
            #main { Swag.print(cast(s32, T[1]), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            const T: F = B
            #main { Swag.print(cast(s32, T), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            #main { let t: F = B
             Swag.print(cast(s32, t), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            func f(x: F)->s32 => cast(s32, x)
            #main { Swag.print(f(B), "\\n") }
            """
    let expected =
        """3:22 sema_err_unknown_symbol: unknown name 'B'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            func f()->F => B
            #main { Swag.print(cast(s32, f()), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            #main { let t: [2] F = [A, B]
             Swag.print(cast(s32, t[1]), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            struct S { f: F = B
             g: [2] F = [A, B] }
            #main { let t: S
             Swag.print(cast(s32, t.f), cast(s32, t.g[1]), "\\n") }
            """
    expectOutput(source, "11\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            #main { let a = F.B
             if a == B { Swag.print("y") } }
            """
    let expected =
        """3:10 sema_err_unknown_symbol: unknown name 'B'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            #main { let t: [2] F = [A, Zed]
             Swag.print(cast(s32, t[1]), "\\n") }
            """
    let expected =
        """2:28 sema_err_unknown_symbol: unknown name 'Zed'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { A, B }
            #main { let t: F = A | B
             Swag.print(cast(s32, t), "\\n") }
            """
    expectOutput(source, "3\n")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F { A, B }
            const T: F = A | B
            #main { Swag.print(cast(s32, T), "\\n") }
            """
    expectOutput(source, "3\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            const T: struct { a: F, b: s32 } = {A, 5}
            #main { Swag.print(cast(s32, T.a), "\\n") }
            """
    let expected =
        """2:37 sema_err_unknown_symbol: unknown name 'A'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            struct S { a: F, b: s32 }
            const T: S = {B, 5}
            const U = S{B, 5}
            #main { Swag.print(cast(s32, T.a), "\\n") }
            """
    let expected =
        """
            3:15 sema_err_unknown_symbol: unknown name 'B'
            4:13 sema_err_unknown_symbol: unknown name 'B'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            func f(a: F)->F { if a == B { return A }
             return B }
            #main { Swag.print(cast(s32, f(.A)), "\\n") }
            """
    let expected =
        """2:27 sema_err_unknown_symbol: unknown name 'B'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            func f(a: F = B)->s32 => cast(s32, a)
            #main { Swag.print(f(), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            func g(a: F)->F => a
            #main { let t: F = g(B)
             Swag.print(cast(s32, t), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            #main { var t: F
             t = B
             Swag.print(cast(s32, t), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            enum F { A, B }
            func f(b: bool)->F { let k = b ? A : B
             return k }
            #main { Swag.print(cast(s32, f(true)), "\\n") }
            """
    let expected =
        """
            2:34 sema_err_unknown_symbol: unknown name 'A'
            2:38 sema_err_unknown_symbol: unknown name 'B'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F { A, B }
            func f(b: bool)->F { return b ? A : B }
            #main { Swag.print(cast(s32, f(true)), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            enum E { A, B, C }
            #main { let v: [E] s32 = [1, 2, 3]
             let i = 2
             let j = 1_u8
             Swag.print(v[1], v[i], v[j], "\\n") }
            """
    expectOutput(source, "232\n")
}

#test
{
    let source =
        """
            enum E { A, B, C }
            enum F { A, B, C }
            #main { let v: [E] s32 = [1, 2, 3]
             Swag.print(v[F.A], "\\n") }
            """
    let expected =
        """4:15 sema_err_index_enum_mismatch: array needs an index of enum type 'E', found 'F'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B, C }
            #main { var v: [E] s32 = [1, 2, 3]
             Swag.print(v[E.A to 1][0], "\\n") }
            """
    let expected =
        """3:15 sema_err_index_not_int: index needs an integer, found 'E'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E: u8 { A, B, C }
            #main { var v: [E, 2] s32 = [[1, 2], [3, 4], [5, 6]]
             Swag.print(v[1, 0], v[.C, 1], v[E.B][1], "\\n") }
            """
    expectOutput(source, "364\n")
}

#test
{
    let source =
        """
            func f(n: [*] const s32)->[..] s32 { let s = Swag.makeSlice(n, 1)
             return s }
            #main { let x = [5]
             Swag.print(f(ref x[0])[0], "\\n") }
            """
    let expected =
        """2:9 sema_err_cannot_cast_const: cannot cast from '[..] const s32' to '[..] s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B }
            func f(e: E)->s32 { switch #complete e
             {
             case .A: return 1
             case .B: return 2
             } }
            #main { Swag.print(f(.B), "\\n") }
            """
    expectOutput(source, "2\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f, g, h: maybe *B }
            impl C { mtd go(b: *B) {
                .f = b
                .g, .h = .f
                Swag.print(.f.d, "\\n")
            } }
            #main { var b: B
             var c: C
             c.go(ref b) }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func new(b: *B)->*B => b
            impl C { mtd go(b: *B) {
                .f   = new(b)
                .f.d = 7
                Swag.print(.f.d, "\\n")
            } }
            #main { var b: B
             var c: C
             c.go(ref b) }
            """
    expectOutput(source, "7\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd go(b: *B) {
                if not .f { .f = b }
                let d = .f
                d.d = 7
                Swag.print(.f!.d, "\\n")
            } }
            #main { var b: B
             var c: C
             c.go(ref b) }
            """
    let expected =
        """7:16 sema_err_notnull_already_proven: '!' asserts a value of type '*B' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(s: maybe *B) {
                if not s
                {
                    return
                }
                let d = s
                d.d = 7
                Swag.print(d.d, "\\n")
            }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "7\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd go() {
                Swag.assert(.f != null)
                let w = unwrap .f
                Swag.print(w.d, "\\n")
            } }
            #main { var b: B
             var c = C{ref b}
             c.go() }
            """
    let expected =
        """5:20 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*B' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func mk(b: *B)->C => {b}
            #main { var b: B
             let c = mk(ref b)
             if c.f { let w = unwrap c.f
               Swag.print(w.d, "\\n") } }
            """
    let expected =
        """6:26 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*B' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u16 { A, B, C }
            const T: [2] F = [.A, F.B | F.C]
            func isA(c: u8)=>cast(bool, (T[c] & .A))
            func fl()->F => .C
            #main { Swag.print(isA(0), isA(1), "\\n")
             if fl() & .C { Swag.print("c\\n") }
             if (fl() & .A) or true and T[1] & .B { Swag.print("b\\n") } }
            """
    expectOutput(source, "truefalse\nc\nb\n")
}

#test
{
    let source =
        """
            struct R { x: s32 }
            impl R {
                mtd meet(o: R) { .x = o.x }
                func meet(a, b: R)->R => {a.x + b.x}
            }
            #main { var a = R{1}
             a.meet(R{5})
             let c = R.meet(a, a)
             Swag.print(a.x, c.x, "\\n") }
            """
    expectOutput(source, "510\n")
}

#test
{
    let source =
        """
            func idx(s: [..] const u8, w: [..] const u8)->s32 => 1
            func idx(s: [..] const u8, w: [..] const rune)->s32 => 2
            #main { let w: rune = 'a'
             let s = cast([..] const u8, "abc")
             Swag.print(idx(s, [w]), "\\n") }
            """
    let expected =
        """
            1:10 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'
            1:28 sema_err_unused_parameter: unused parameter 'w'; [help] name it '_', or keep the name with 'discard w'
            2:10 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'
            2:28 sema_err_unused_parameter: unused parameter 'w'; [help] name it '_', or keep the name with 'discard w'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Bas { m: string }
            struct Err { using base: Bas
             k: s32 = 4 }
            func mk()->Err => {Bas{"a"}}
            func mk2()->Err { return {Bas{"b"}} }
            #main { Swag.print(mk().m, mk2().m, mk2().k, "\\n") }
            """
    expectOutput(source, "ab4\n")
}

#test
{
    let source =
        """
            struct D { a, b: s32 }
            #main { var d: D
             d = {4, 5}
             let n = 7
             d = {n, 5}
             Swag.print(d.a, "\\n") }
            """
    expectOutput(source, "7\n")
}

#test
{
    let source =
        """
            enum E { A, B }
            func f(e: E)->u64 { switch e
             {
             case .A: return 1
             default: return 2
             } }
            #main { Swag.print(f(.B), "\\n") }
            """
    expectOutput(source, "2\n")
}
