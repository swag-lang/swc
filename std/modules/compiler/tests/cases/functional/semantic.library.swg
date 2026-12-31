#global #[Swag.StrictSafety]
using Core

// What the standard library asks of the analysis, one small program for each point.

#test
{
    let source =
        """
            namespace M { func isZ(v: f32)->bool => v == 0 }
            using M
            struct P { x, y: f32 }
            impl P { mtd const isZ()->bool => isZ(.x) and isZ(.y) }
            #main { let p = P{0, 1}
             let q = P{0, 0}
             Swag.print(p.isZ(), q.isZ(), "\\n") }
            """
    expectOutput(source, "falsetrue\n")
}

#test
{
    let source =
        """
            func isZ(v: f32)->bool => v == 0
            struct P { x, y: f32 }
            impl P { mtd const isZ()->bool => isZ(.x) and isZ(.y) }
            #main { let p = P{0, 1}
             Swag.print(p.isZ(), "\\n") }
            """
    expectOutput(source, "false\n")
}

#test
{
    let source =
        """
            func isZ(v: f32)->bool => v == 0
            struct P { x, y: f32 }
            impl P { mtd const isZ()->bool => isZ(.x)
             mtd const isZ(k: f32)->bool { Swag.print("m")
              return .x == k } }
            #main { let p = P{0, 1}
             Swag.print(p.isZ(), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func isZ(v: f32)->bool => v == 0
            struct P { x, y: f32 }
            impl P { func isZ(v: f32, w: f32)->bool => v == w
             mtd const go()->bool => isZ(.x) }
            #main { let p = P{0, 1}
             Swag.print(p.go(), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func isZ(v: f32)->bool => v == 0
            struct P { x, y: f32 }
            impl P { func isZ(v: string)->bool => v == "a"
             mtd const go()->bool => isZ(.x) }
            #main { let p = P{0, 1}
             Swag.print(p.go(), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            struct P { x, y: f32 }
            impl P { mtd const isZ()->bool => .x == 0
             mtd const go()->bool => isZ(me) }
            #main { let p = P{0, 1}
             Swag.print(p.go(), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func isZ(p: *const P)->bool => p.y == 0
            struct P { x, y: f32 }
            impl P { mtd const isZ()->bool => .x == 0
             mtd const go()->bool => isZ(me) }
            #main { let p = P{0, 1}
             Swag.print(p.go(), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func g(v: s32)->s32 => 1
            struct P { x: f32 }
            impl P { func g(v: u64)->s32 => 2
             func h(v: string)->s32 => 3
             mtd const go() { Swag.print(g(5_s32), g(5_u64), g(5), g(5_u8), "\\n") } }
            #main { let p = P{0}
             p.go() }
            """
    let expected =
        """
            1:8 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            3:17 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            4:9 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g!{T}(v: T)->s32 => 1
            struct P { x: f32 }
            impl P { mtd const g()->s32 => 2
             mtd const go() { Swag.print(g(5_s32), .g(), "\\n") } }
            #main { let p = P{0}
             p.go() }
            """
    expectOutput(source, "12\n")
}

#test
{
    let source =
        """
            func g(v: s32)->s32 => 1
            struct P { x: f32 }
            impl P { mtd const g()->s32 => 2
             mtd const go() { Swag.print(g("a"), "\\n") } }
            #main { let p = P{0}
             p.go() }
            """
    let expected =
        """
            1:8 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            4:32 sema_err_cannot_cast: argument 1 for call to 'g' has type 'string', but parameter 'me' needs '*const P'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            using Swag
            #[Swag.Mixin]
            func mix!{V, Offset: u64}(a: *V) {
              scope {
                const S: [4] u64 = [5, 6, 7, 8]
                deref a = cast(V, S[Offset + 1])
              }
            }
            #main { var c: s32
             mix!{s32, 1}(ref c)
             Swag.print(c, "\\n") }
            """
    expectOutput(source, "7\n")
}

#test
{
    let source =
        """
            const Offset = 3
            func mix!{Offset: u64}()->u64 => Offset
            #main { Swag.print(mix!{1}(), "\\n") }
            """
    expectOutput(source, "1\n")
}

#test
{
    let source =
        """
            const Offset = 3
            struct A!{Offset: u64} { x: [Offset] u8 }
            impl A { mtd f()->u64 => Offset }
            #main { var a: A!{2}
             Swag.print(a.f(), #sizeof(A!{5}), "\\n") }
            """
    expectOutput(source, "25\n")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mix!{V, N: u64}(a: *V) { deref a = cast(V, N) }
            #main { var N = 9_s32
             var c: s32
             mix!{s32, 1}(ref c)
             N += 1
             Swag.print(c, N, "\\n") }
            """
    expectOutput(source, "110\n")
}

#test
{
    let source =
        """
            struct Base { public message: maybe string }
            struct E { public { using base: Base
             line: u64 } }
            func mk(s: maybe string)->maybe string => s
            #main { let e = E{mk("a"), line: 3}
             let f = E{"b", line: 3}
             Swag.print(e.message orelse "", e.line, f.message orelse "", "\\n") }
            """
    expectOutput(source, "a3b\n")
}

#test
{
    let source =
        """
            const A = 64
            const B = 1024
            func f!{P: bool}()->u64 {
             const I = P ? A : B
             const W = I / #sizeof(u32)
             return W + 1
            }
            #main { Swag.print(f!{true}(), f!{false}(), "\\n") }
            """
    expectOutput(source, "17257\n")
}

#test
{
    let source =
        """
            #main { var e = 5_u64
             let s = 3_u64
             if 2 * e > (1 << s) { Swag.print("yes") }
             Swag.print(1 << s, 1_u8 << s, "\\n") }
            """
    expectOutput(source, "yes88\n")
}

#test
{
    let source =
        """
            struct Base { public message: maybe string }
            func f(a: any)->maybe string => cast(*const Base, a.buffer).message
            #main { Swag.print("k\\n") }
            """
    expectOutput(source, "k\n")
}

#test
{
    let source =
        """
            func f(p: maybe [*] const void)->u64 { let s = cast(maybe [..] const u8, p)
             return s.count }
            #main { let t = [1_u8, 2, 3]
             let s: [..] const u8 = t
             Swag.print(f(ref s), "\\n") }
            """
    expectOutput(source, "3\n")
}

#test
{
    let source =
        """
            func f(p: *const void)->u64 { let s = cast(maybe [..] const u8, p)
             return s.count }
            #main { let t = [1_u8, 2, 3]
             let s: [..] const u8 = t
             Swag.print(f(ref s), "\\n") }
            """
    expectOutput(source, "3\n")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func lk!{T}(syncObj: *T) { syncObj.lock()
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
            func ck(a: bool, loc = #callerlocation) { Swag.require(a, "x", loc) }
            #main { ck(true)
             Swag.print("k\\n") }
            """
    expectOutput(source, "k\n")
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            struct E { public { using base: Base
             line: u64 } }
            #main { let e = E{"mk", 7}
             Swag.print(e.message, e.n, e.line, "\\n") }
            """
    let expected =
        """5:19 sema_err_cannot_cast: value for field 'base' of 'E' has type 'string', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            struct E { public { base: Base
             line: u64 } }
            #main { let e = E{"mk", 7}
             Swag.print(e.base.message, e.base.n, e.line, "\\n") }
            """
    let expected =
        """5:19 sema_err_cannot_cast: value for field 'base' of 'E' has type 'string', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            #main { let e: Base = "x"
             Swag.print(e.message, e.n, "\\n") }
            """
    let expected =
        """3:23 sema_err_cannot_cast: 'e' needs 'Base', but its initial value has type 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            struct E { public { base: Base
             line: u64 } }
            #main { let e = E{base: "mk", line: 7}
             Swag.print(e.base.message, e.base.n, e.line, "\\n") }
            """
    let expected =
        """5:25 sema_err_cannot_cast: value for field 'base' of 'E' has type 'string', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { public a: s32 }
            struct Base { public using a: A
             n: u64 }
            struct E { public { using base: Base
             line: u64 } }
            #main { let e = E{5, line: 7}
             Swag.print(e.base.a.a, e.base.n, e.line, "\\n") }
            """
    let expected =
        """6:19 sema_err_cannot_cast: value for field 'base' of 'E' has type 'integer', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            struct E { public { using base: Base
             line: u64 } }
            #main { let e: E = {"mk", 7}
             let f = E{{"mk", 7}, 8}
             Swag.print(e.message, e.n, e.line, f.message, f.n, f.line, "\\n") }
            """
    let expected =
        """5:21 sema_err_cannot_cast: value for field 'base' of 'E' has type 'string', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public message: string
             n: u64 }
            func f(b: Base)->u64 => b.n
            #main { Swag.print(f("x"), "\\n") }
            """
    let expected =
        """
            4:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 'b' needs 'Base'
            3:8 sema_note_parameter_declared_here: parameter 'b' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Base { public v: s32
             n: u64 }
            struct E { public { using base: Base
             line: u64 } }
            #main { let e = E{"mk", 7}
             Swag.print(e.n, "\\n") }
            """
    let expected =
        """5:19 sema_err_cannot_cast: value for field 'base' of 'E' has type 'string', but the field needs 'Base'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = 64
            const I = true ? A : 1024
            #main { Swag.print(#typeof(I).name, #typeof(A).name, "\\n") }
            """
    expectOutput(source, "s32s32\n")
}

#test
{
    let source =
        """
            const A = 64
            const I = true ? A : 1024
            const W = I / #sizeof(u32)
            #main { Swag.print(#typeof(W).name, W, "\\n") }
            """
    expectOutput(source, "s6416\n")
}

#test
{
    let source =
        """
            const I: s32 = 64
            const W = I / #sizeof(u32)
            #main { Swag.print(#typeof(W).name, W, "\\n") }
            """
    expectOutput(source, "s6416\n")
}

#test
{
    let source =
        """
            const A = 64
            func f!{P: bool}() {
             const I = P ? A : 1024
             Swag.print(#typeof(I).name, "\\n") }
            #main { f!{true}() }
            """
    expectOutput(source, "s32\n")
}

#test
{
    let source =
        """
            const A = 64
            func f!{P: bool}() {
             const I = P ? A : 1024
             const W = I / #sizeof(u32)
             Swag.print(#typeof(W).name, W, "\\n") }
            #main { f!{true}() }
            """
    expectOutput(source, "s6416\n")
}

#test
{
    let source =
        """
            const I = -64_s32
            const W = I / #sizeof(u32)
            #main { Swag.print(#typeof(W).name, W, "\\n") }
            """
    expectOutput(source, "s64-16\n")
}

#test
{
    let source =
        """
            #main { let e = 5_u64
             let I = true ? 64 : 5
             const J = true ? 64 : 5
             const K: u64 = 3
             Swag.print(J + e, J + K, "\\n") }
            """
    let expected =
        """2:6 sema_err_unused_variable: unused variable 'I'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             Swag.print(#typeof(1 << s).name, "\\n") }
            """
    let expected =
        """2:6 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             Swag.print(e > (1 << s), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             Swag.print(e + (1 << s), "\\n") }
            """
    expectOutput(source, "108\n")
}

#test
{
    let source =
        """
            #main { let s = 40_u64
             let e = 100_u64
             Swag.print(e < 1 << s, e < (1 << s), "\\n") }
            """
    expectOutput(source, "truetrue\n")
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             Swag.print((1 << s) + e, "\\n") }
            """
    expectOutput(source, "108\n")
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             let x = 1 << s
             Swag.print(e > x, "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main { let s = 3_u64
             let e = 100_u64
             Swag.print(e > (1 << s) - 1, e & ((1 << s) - 1), "\\n") }
            """
    expectOutput(source, "true4\n")
}

#test
{
    let source =
        """
            #main { let s = 3_s32
             let e = 100_u64
             Swag.print(e > (s + 1), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main { let s = 3_s32
             let e = 100_u64
             Swag.print(e > s, "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main { let s = 3_s32
             let e = 100_u64
             Swag.print(e + s, "\\n") }
            """
    expectOutput(source, "103\n")
}

#test
{
    let source =
        """
            #main { var s = 3_s32
             var e = 100_u64
             s -= 5
             Swag.print(e > s, "\\n") }
            """
    let expected =
        """
            4:15 sema_err_binary_operand_type: binary operator '>' cannot be applied to types 'u64' and 's32'
            4:17 sema_note_operand_has_type: operand has type 's32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var s = 3_s32
             var e = 100_u64
             s -= 5
             Swag.print(#typeof(s + e).name, "\\n") }
            """
    let expected =
        """
            4:23 sema_err_binary_operand_type: binary operator '+' cannot be applied to types 's32' and 'u64'
            4:25 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var s = 3_s32
             var e = 100_u32
             s -= 5
             Swag.print(#typeof(s + e).name, s + e, "\\n") }
            """
    expectOutput(source, "s6498\n")
}

#test
{
    let source =
        """
            func f(s: s32, e: u64)->bool => e > s
            #main { Swag.print(f(3, 5), f(-3, 5), "\\n") }
            """
    let expected =
        """
            1:35 sema_err_binary_operand_type: binary operator '>' cannot be applied to types 'u64' and 's32'
            1:37 sema_note_operand_has_type: operand has type 's32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(s: s32, e: u32)->bool => e > s
            #main { Swag.print(f(3, 5), f(-3, 5), "\\n") }
            """
    expectOutput(source, "truetrue\n")
}

#test
{
    let source =
        """
            func f(s: s64, e: u64)->bool => e > s
            #main { Swag.print(f(3, 5), "\\n") }
            """
    let expected =
        """
            1:35 sema_err_binary_operand_type: binary operator '>' cannot be applied to types 'u64' and 's64'
            1:37 sema_note_operand_has_type: operand has type 's64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(s: s64, e: u32)->bool => e > s
            #main { Swag.print(f(3, 5), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main { let s = 3_s64
             let e = 100_u64
             let r = s < 0 ? 5 : 1 << s
             Swag.print(e > r, "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func f(s: u64, e: u64)->bool => e > (1 << s)
            #main { Swag.print(f(3, 5), f(3, 9), "\\n") }
            """
    expectOutput(source, "falsetrue\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->bool => e > (1 << s)
            #main { Swag.print(f(3, 5), f(3, 9), "\\n") }
            """
    expectOutput(source, "falsetrue\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->bool => 2 * e > (1 << s)
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    expectOutput(source, "truefalse\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->u64 => e + (1 << s)
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    expectOutput(source, "1311\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->u64 => e + (1 << s) - 1
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    expectOutput(source, "1210\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->u64 => (1 << s) + e
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    expectOutput(source, "1311\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->u64 => e + ((1 << s) - 1)
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    expectOutput(source, "1210\n")
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->u64 { let q = 1 << s
             return e + q }
            #main { Swag.print(f(3, 5), f(3, 3), "\\n") }
            """
    let expected =
        """
            2:11 sema_err_binary_operand_type: binary operator '+' cannot be applied to types 'u64' and 's32'
            2:13 sema_note_operand_has_type: operand has type 's32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(s: u32, e: u64)->bool => e > (1 << s)
            #main { Swag.print(f(40, 5), "\\n") }
            """
    expectOutput(source, "false\n")
}

#test
{
    let source =
        """
            func f(s: u32)->u64 => 1 << s
            #main { Swag.print(f(40), "\\n") }
            """
    expectOutput(source, "1099511627776\n")
}

#test
{
    let source =
        """
            func g(a: u64)->u64 => a
            func f(s: u32)->u64 => g(1 << s)
            #main { Swag.print(f(40), "\\n") }
            """
    expectOutput(source, "1099511627776\n")
}

#test
{
    let source =
        """
            #[Swag.ConstExpr]
            func canCopy(type: maybe typeinfo)->bool => type and (type.flags & Swag.TypeInfoFlags.CanCopy)
            struct Arr!{T} { v: maybe *T
             n: u64 }
            impl Arr { mtd opDrop() { .n = 0 }
             #static if canCopy(T)
             {
              mtd opPostCopy() { .n += 1 }
             } }
            struct N { a: Arr!{N}
             b: string }
            struct L { a: Arr!{R} }
            struct R { a: Arr!{L} }
            struct Ow { a: s32 }
            impl Ow { mtd opDrop() { .a = 0 } }
            struct L2 { a: Arr!{R2} }
            struct R2 { a: Arr!{L2}
             o: Ow }
            #main { Swag.print(canCopy(N), canCopy(L), canCopy(R), canCopy(Ow), canCopy(L2), canCopy(R2), "\\n") }
            """
    expectOutput(source, "truetruetruefalsefalsefalse\n")
}

#test
{
    let source =
        """
            #[Swag.ConstExpr]
            func canCopy(type: maybe typeinfo)->bool => type and (type.flags & Swag.TypeInfoFlags.CanCopy)
            struct Arr!{T} { v: maybe *T
             n: u64 }
            impl Arr { mtd opDrop() { .n = 0 }
             #static if canCopy(T)
             {
              mtd opPostCopy() { .n += 1 }
             } }
            struct N { a: Arr!{N}
             b: string }
            #main { var a = N{b: "x"}
             a.a.n = 3
             var b = a
             Swag.print(b.a.n, "\\n") }
            """
    expectOutput(source, "4\n")
}

// The runtime has mathematical functions that the compiler does not know, for both sizes, and constants can use them.
// Their bits are those that the compiler of this test gives.
#test
{
    const Bits: [..] const u8 = #include("../../helpers/mathbits.swg")

    let source = String.join(cast(string, Bits), "const Root = Swag.cbrt(64.0_f64)\n#main { Swag.print(mathBits(), \" \", Root, \" \", Swag.hypot(3.0_f32, 4)) }\n")
    expectOutput(source, Format.toString("% 4.0 5.0", mathBits()))
    expectMessages("#main { Swag.print(Swag.cbrs(1.0_f64)) }", "1:25 sema_err_unknown_symbol: namespace 'Swag' has no member 'cbrs'")
}
