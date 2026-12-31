#global #[Swag.StrictSafety]
// Enums of any storage, and what their descriptions and those of generic functions tell.

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "two2"
             C = "" }
            #main { let a = V.A
             var b = V.B
             Swag.print(a == .A, b == .A, b == V.B, a != b, " ")
             b = .C
             Swag.print(cast(string, b).count, cast(string, a), " ", V.count, " ", #sizeof(V), #alignof(V)) }
            """
    expectOutput(source, "truefalsetruetrue 0one 3 168")
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "two2" }
            func n(v: V)->s32 { switch v
             {
             case .A: return 1
             case .B: return 2
             } }
            func m(v: V)->string => v
            #main { Swag.print(n(.A), n(V.B), m(.B)) }
            """
    let expected =
        """
            8:25 sema_err_cannot_cast: return value has type 'V', but function 'm' returns 'string'
            8:25 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "two2" }
            struct S { v: V
             w: V = .B }
            #main { var s = S{v: .A}
             var t: S
             Swag.print(cast(string, s.v), cast(string, s.w), " ", cast(string, t.v), "|")
             let arr = [V.A, V.B]
             for v in arr { Swag.print(cast(string, v)) }
             let i: V = V.A
             Swag.print(i == "one") }
            """
    let expected =
        """7:69 sema_err_definite_init_field_use: field 'v' of 't' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: maybe string { A = null
             B = "two2" }
            #main { let a = V.A
             let s = cast(maybe string, a)
             let b = V.B
             Swag.print(s == null, cast(maybe string, b) == "two2", a == .A, b == .A) }
            """
    expectOutput(source, "truetruetruefalse")
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B }
            #main { Swag.print(cast(string, V.B)) }
            """
    let expected =
        """2:2 sema_err_missing_enum_value: enum value 'B' needs an explicit initializer for underlying type 'string'; [help] assign a value to 'B'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "one"
             C = cast(string, "x") }
            #main { Swag.print(V.B == V.A, cast(string, V.C)) }
            """
    expectOutput(source, "truex")
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "b" }
            struct K { v: V }
            #main { var a = K{.A}
             var b = K{.A}
             Swag.print(a == b, " ")
             b.v = .B
             Swag.print(a == b)
             let x: any = V.B
             Swag.print(Swag.kindOf(x) == V, assume cast(V, x) == .B) }
            """
    expectOutput(source, "true falsetruetrue")
}

#test
{
    let source =
        """
            enum V: [2] const u32 { A = [1, 2]
             B = [4, 5] }
            #main { let v = V.B
             switch v
             {
             case .A: Swag.print("a")
             case .B: Swag.print("b")
             } }
            """
    let expected =
        """4:9 sema_err_switch_invalid_type: cannot switch on values of type 'V'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: [2] u32 { A = [1, 2] }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "b" }
            #main { let v = V.A
             Swag.print(v == "one", "b" == v, v != "one", " ")
             #assert(V.A == "one") }
            """
    expectOutput(source, "truefalsefalse ")
}

#test
{
    let source =
        """
            enum V: f32 { A = 1.5 }
            enum B: bool { A = true }
            #main { let v = V.A
             let b = B.A
             Swag.print(v == 1.5, b == true) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            enum V: string { A = "one" }
            #main { var v: V
             Swag.print(v == .A) }
            """
    let expected =
        """3:13 sema_err_definite_init_use: 'v' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: string { A = "one" }
            struct S { v: V }
            #main { var v: S
             Swag.print(v.v == .A) }
            """
    let expected =
        """4:13 sema_err_definite_init_field_use: field 'v' of 'v' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum V: string { A = "one"
             B = "b" }
            #main { let v = V.A
             Swag.print(v < V.B) }
            """
    let expected =
        """
            4:15 sema_err_compare_operand_type: cannot compare 'string' with 'string' using '<'
            4:13 sema_note_operand_has_type: operand has type 'string'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min(x, y: s32)->s32 => cast #wrap(s32, x - x + y - y) + 100
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "100")
}

#test
{
    let source =
        """
            #[Swag.Inline]
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            #[Swag.Inline]
            func min(x, y: s32) => Swag.min(x, y)
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func min(x, y: s32)->s32 => cast #wrap(s32, x - x + y - y) + 100
            func min(x, y: s64)->s32 => cast #wrap(s32, x - x + y - y) + 200
            func min(x, y: u8)->s32 => cast #wrap(s32, x - x + y - y) + 300
            func min(x, y: f32)->s32 => cast #wrap(s32, x - x + y - y) + 400
            #main { Swag.print(min(5, 2)) }
            """
    let expected =
        """
            5:20 sema_err_ambiguous_symbol: ambiguous function name 'min'
            1:6 sema_note_could_be: could refer to a function 'min'
            2:6 sema_note_could_be: could refer to a function 'min'
            3:6 sema_note_could_be: could refer to a function 'min'
            4:6 sema_note_could_be: could refer to a function 'min'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min(x, y: s32)->s32 => cast #wrap(s32, x - x + y - y) + 100
            func min(x, y: s64)->s32 => cast #wrap(s32, x - x + y - y) + 200
            func min(x, y: u8)->s32 => cast #wrap(s32, x - x + y - y) + 300
            func min(x, y: f32)->s32 => cast #wrap(s32, x - x + y - y) + 400
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "100")
}

#test
{
    let source =
        """
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min(x, y: s64)->s32 => cast #wrap(s32, x - x + y - y) + 200
            func min(x, y: u8)->s32 => cast #wrap(s32, x - x + y - y) + 300
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func min!{T}(x, y: T)->T => Swag.min(x, y)
            func min(x, y: s64)->s32 => cast #wrap(s32, x - x + y - y) + 200
            #main { Swag.print(min(5, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(x: s64)->s32 => cast #wrap(s32, x) * 10
            func f(x: u8)->s32 => cast(s32, x) * 100
            #main { Swag.print(f(5)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            1:6 sema_note_could_be: could refer to a function 'f'
            2:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s64)->s32 => cast #wrap(s32, x) * 10
            func f(x: f32)->s32 => cast #wrap(s32, x) * 100
            #main { Swag.print(f(5)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            1:6 sema_note_could_be: could refer to a function 'f'
            2:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: f64)->s32 => cast #wrap(s32, x) * 10
            func f(x: f32)->s32 => cast #wrap(s32, x) * 100
            #main { Swag.print(f(5.0)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            1:6 sema_note_could_be: could refer to a function 'f'
            2:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s16)->s32 => cast #wrap(s32, x) * 10
            func f(x: s8)->s32 => cast #wrap(s32, x) * 100
            #main { Swag.print(f(5)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'f'
            1:6 sema_note_could_be: could refer to a function 'f'
            2:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a: maybe any = 5
             if cast(maybe any, a) != null { let b: any = a
             Swag.print(assume cast(s32, b)) } }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            namespace S { using Swag
             func f() {} }
            #[S.EnumFlags]
            enum B: u16 { A
             C
             D }
            #main { S.f()
             let b = B.A | B.D
             Swag.print(cast(u16, b)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            namespace S { using Swag
             #[Swag.AttrUsage(Swag.AttributeUsage.Enum)]
             attr EnumFlags2()
             func f() {} }
            namespace T { attr EnumFlags() }
            #[S.EnumFlags2, T.EnumFlags]
            enum B: u16 { A
             C
             D }
            #main { S.f()
             Swag.print(cast(u16, B.D)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func g!{T, N: s32}(v: T)->T { return v + N }
            #main { let t = #typeof(g!{u16, 3})
             let i = assume cast(*const Swag.TypeInfoFunc, t)
             Swag.print(i.generics.count, i.parameters.count) }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            struct A!{T} { v: T }
            struct B { v: s32 }
            #main { Swag.print(#typeof(A!{s32}).flags & .Generic != .Zero, #typeof(B).flags & .Generic != .Zero) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            #[Swag.ExportType(.Methods)]
            struct P { x: s32 = 1 }
            impl P { mtd ping()->s32 => .x + 1
             mtd const pong(a: s32) => .x + a
             #[Swag.Macro]
             mtd vm(stmt: #code) { #inject(stmt) }
             #[Swag.Mixin]
             mtd mm() { }
             #[Swag.Inline]
             mtd ii() { }
             func st() { }
             mtd gg!{T}(x: T) { discard x }
             private mtd pp() { }
             mtd opDrop() { } }
            alias F = func(*P)->s32
            #main { var pr = P{4}
             let t = assume cast(*const Swag.TypeInfoStruct, #typeof(P))
             for ref m in t.methods { let pt = unwrap m.pointedType
             let f = assume cast(*const Swag.TypeInfoFunc, pt)
             Swag.print(m.name, " ", f.parameters.count, " ", pt.name, " ", m.value != null)
             if let q = f.parameters { if q.count != 0 { Swag.print(" ", q[0].pointedType == #type *P) } }
             Swag.print(" ", f.returnType == null, "; ") }
             for ref m in t.methods where m.name == "ping" { Swag.print(cast(F, unwrap m.value)(ref pr)) } }
            """
    expectOutput(source, "ping 1 mtd(me: *P)->s32 true true false; pong 2 mtd(me: *const P, a: s32)->s32 true false false; ii 1 mtd(me: *P) true true true; st 0 func() true true; pp 1 mtd(me: *P) true true true; opDrop 1 mtd(me: *P) true true true; 5")
}

// Inside a `switch` or a `with` on an enum, its members need no dot. The innermost enum comes first.
#test
{
    let source =
        """
            enum PF { A, B }
            enum Q { B, C }
            func number(value: Q)->s32 => cast(s32, value)
            #main
            {
                let p = PF.B
                var q = Q.B
                switch p
                {
                case .B:
                    switch q
                    {
                    case .B:
                        let z = A
                        Swag.print(number(C), z == .A, number(B))
                    case .C:
                        break
                    }

                case .A:
                    break
                }

                with q { Swag.print(number(C)) }
            }
            """
    expectOutput(source, "1true01")
}

// An enum marked `Swag.Incomplete` takes values that none of its names has.
#test
{
    let source =
        """
            #[Swag.Incomplete]
            enum Level: u32
            {
                None = 0
                Fast = 1
            }
            const Second = cast(Level, 2)
            #main { Swag.print(cast(u32, Second), "\\n") }
            """
    expectOutput(source, "2\n")
}

#test
{
    let source =
        """
            enum E { A = 1
             #assert(A == 1)
             #static if #sizeof(u8) == 1 { B } else { C }
             #static switch 2 { case 1: X
              case 2: Y }
             D }
            #main { Swag.print(cast(s32, E.B), cast(s32, E.Y), cast(s32, E.D), E.count) }
            """
    expectOutput(source, "2344")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags] enum F: u8 { A, B, C }
            #main { var f = F.B
             #assert(#typeof(f | 1) == u8 and #typeof(f | F.A) == F)
             Swag.print(f | 1, 5 & f, f ^ 7_u8, (f & F.A) == 0) }
            """
    expectOutput(source, "305true")
}

#test
{
    let source =
        """
            enum G { A, B }
            #main { discard G.A | 1 }
            """
    let expected =
        """2:21 sema_err_invalid_op_enum: operator '|' cannot be applied to non-flag enum type 'G'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B }
            const N = 3
            #main { #assert(#typeof(E.count) == s32 and #typeof("ab".count) == s32)
             for x in E.count { #assert(#typeof(x) == s32)
              Swag.print(x) }
             for x in N { #assert(#typeof(x) == s32)
              Swag.print(-x) } }
            """
    expectOutput(source, "010-1-2")
}

#test
{
    // The functions of an enum see its values, before what is around the enum.
    let source =
        """
            const Red = 9
            enum Color { Red, Green }
            impl Color
            {
                const Best = Green
                mtd isRed() => me == Red
                mtd isGreen()->bool => me == Green
                func own()->s32 { let Green = 3
                 return Green }
            }
            #main { Swag.print(Color.isRed(.Red), Color.isRed(.Green), Color.Green.isGreen(), Color.own(), Color.Best == .Green, Red) }
            """
    expectOutput(source, "truefalsetrue3true9")
}
