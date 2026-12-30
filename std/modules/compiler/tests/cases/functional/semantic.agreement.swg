// Checks that programs of many kinds give their expected results and messages.

#test
{
    let source =
        """
            struct M { x: s32 }
            impl M { mtd opDrop() {}
             mtd opPostMove() {} }
            var g: M
            func store(v: #fwd M) { g = #nodrop #fwd v }
            #main { var m = M{70}
             store(#move m)
             Swag.print(g.x) }
            """
    expectOutput(source, "70")
}

#test
{
    let source =
        """
            struct M { x: s32 }
            impl M { mtd opDrop() {} }
            var g: M
            func store(v: #fwd M) { g = #fwd v }
            #main { var m = M{70}
             store(#move m)
             Swag.print(g.x) }
            """
    expectOutput(source, "70")
}

#test
{
    let source =
        """
            struct M { x: s32 }
            var c: s32
            impl M { mtd opDrop() { c += 1 } }
            #main { scope { var m = M{70}
             discard m }
             Swag.print(c) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct M { x: s32 }
            var c: s32
            impl M { mtd opPostCopy() { c += 1 }
             mtd opPostMove() { c += 10 } }
            #main { scope { var m = M{70}
             let n = m
             let o = #move m
             discard n
             discard o }
             Swag.print(c) }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            struct In { x: s32 }
            struct Ou { using p: maybe *In }
            #main { var i = In{6}
             var a: Ou
             a.p = ref i
             let x = a.x
             Swag.print(x) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            struct In { x: s32 }
            struct Ou { using p: maybe *In }
            func f(a: Ou)->s32 { return a.x }
            #main { var i = In{6}
             Swag.print(f(Ou{ref i})) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            func f(v: *u16) { deref v = 3 }
            #main { let a = 1_u16
             f(ref a)
             Swag.print(a) }
            """
    let expected =
        """3:4 sema_err_cannot_cast_const: argument 1 for call to 'f' cannot cast from '*const u16' to '*u16', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: u16 }
            func f(v: *u16) { deref v = 3 }
            #main { let a: S
             f(ref a.n)
             Swag.print(a.n) }
            """
    let expected =
        """4:4 sema_err_cannot_cast_const: argument 1 for call to 'f' cannot cast from '*const u16' to '*u16', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = [1_u16, 2]
             #assert(#typeof(ref a[0]) == #type *const u16) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: [..] u16) { discard v }
            #main { var a = [1_u16, 2]
             f(a) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias SA = any
            func f(v: ...)->bool => Swag.kindOf(v[0]) == s32
            #main { let b = cast(SA, 42_s32)
             Swag.print(f(b)) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias TI = typeinfo
            #main { var x = 812_s32
             let i = cast(TI, #typeof(s32))
             let b: any = Swag.makeAny(ref x, i)
             Swag.print(Swag.kindOf(b) == s32) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias SA = any
            func f(v: any)->bool => Swag.kindOf(v) == s32
            #main { let b = cast(SA, 42_s32)
             Swag.print(f(b)) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias SA = any
            #main { let b = cast(SA, 42_s32)
             let c: any = b
             Swag.print(Swag.kindOf(c) == s32) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            const T: string = #run
            {
                var data: [3] u8
                data[0] = 'a'
                data[1] = 'b'
                data[2] = 'c'
                return Swag.makeString(ref data[0], 3)
            }
            #main { Swag.print(T) }
            """
    expectOutput(source, "abc")
}

#test
{
    let source =
        """
            const T: [..] const u64 = #run
            {
                var data: [3] u64
                data[2] = 5
                return data
            }
            #main { Swag.print(T[2], T.count) }
            """
    expectOutput(source, "53")
}

#test
{
    let source =
        """
            struct H { id: u32 }
            impl H { mtd opDrop() {} }
            func open(id: u32)->H => {id}
            #main { let r = {scale: 1.5, owner: open(7), rank: 5, code: 9_u8}
             #assert(#typeof(r.rank) == s32)
             #assert(#typeof(r.scale) == f64) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            enum AB: [2] const s32 { A = [1, 2], B = [10, 20] }
            #assert(#typeof(AB).rawType == #type [2] const s32)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            const L = [[1, 2], [3, 4]]
            #assert(L.count == 2)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let f = Swag.compiler == null
             let v = 3_u8
             let a = f ? [0_u8, 1] : [2_u16, 3]
             #assert(#typeof(a) == #type [2] u16)
             let s = f ? [-1_s8, 1] : [200_u8, 3]
             #assert(#typeof(s) == #type [2] s16)
             discard v }
            """
    let expected =
        """1:22 sema_err_unknown_symbol: namespace 'Swag' has no member 'compiler'; [help] use 'Compiler' instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var f = true
             let n = f ? [[0_u8, 1], [2, 3]] : [[4_u8, 5], [6, 7]]
             #assert(#typeof(n) == #type [2] [2] u8)
             let c = f ? (f ? [0_u16, 1] : [0_u16, 2]) : [3_u16, 4]
             #assert(#typeof(c) == #type [2] u16)
             let v = 3_u8
             let r = f ? [v, 1] : [v, 2]
             #assert(#typeof(r) == #type [2] u8)
             let g = f ? [1.0_f32, 2] : [3.0_f32, 4]
             #assert(#typeof(g) == #type [2] f32) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var f = true
             let a = f ? [0_u8, 1] : [2_u16, 3]
             #assert(#typeof(a) == #type [2] u16)
             let s = f ? [-1_s8, 1] : [200_u8, 3]
             #assert(#typeof(s) == #type [2] s16) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #assert(#stringof(1.5645789_f32, 0) == "1.56457890")
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """#main { Swag.print(#stringof(1.5645789_f32, 0), " ", #stringof(1.5645789_f64), " ", #stringof(0.1_f32), " ", #stringof(1.5), " ", #stringof(1e20)) }"""
    expectOutput(source, "1.56457890 1.5645789 0.1 1.5 1e+20")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            var E: maybe P
            #assert(#typeof(E) == maybe *s32)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            var E: maybe P
            #main { Swag.print(#stringof(#typeof(E))) }
            """
    expectOutput(source, "maybe *s32")
}

#test
{
    let source =
        """
            #main { let v = [[1, 2], [5_000_000_000, 7]]
             Swag.print(v[0][0], #stringof(#typeof(v))) }
            """
    expectOutput(source, "1[2][2] s64")
}

#test
{
    let source =
        """
            enum F: f32 { Z = 0.0, N = -0.0, O = 1.0 }
            func r(s: F)->s32 { switch s { case .Z: return 0
             case .O: return 1 } }
            #main { Swag.print(r(F.N)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func f(_, _: s32)->s32 => 4
            #main { Swag.print(f(1, 2)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(e: #code->s32)->s32 { Swag.print(#stringof(#typeof(e)))
             return #inject(e) }
            #main { Swag.print(m(3)) }
            """
    expectOutput(source, "#code->s323")
}

#test
{
    let source =
        """
            alias G = func(loc = #callerlocation)->Swag.SourceCodeLocation
            func t(loc: Swag.SourceCodeLocation)->Swag.SourceCodeLocation => loc
            #main { let g: G = ref t
             Swag.print(g().lineStart) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct H { id: u32 }
            impl H { mtd opDrop() {} }
            func open(id: u32)->H => {id}
            #main { let r = {scale: 1.5, owner: open(7), rank: 5, code: 9_u8}
             Swag.print(#stringof(#typeof(r)), #stringof(#typeof(r.rank)), #stringof(#typeof(r.scale))) }
            """
    expectOutput(source, "{scale: f64, owner: H, rank: s32, code: u8}s32f64")
}

#test
{
    let source =
        """
            #main { let r = {scale: 1.5, rank: 5, code: 9_u8}
             Swag.print(#stringof(#typeof(r)), #stringof(#typeof(r.rank)), #stringof(#typeof(r.scale))) }
            """
    expectOutput(source, "{scale: f32, rank: s32, code: u8}s32f32")
}

#test
{
    let source =
        """
            #main { var v = 3_u8
             let r = {scale: 1.5, rank: 5, code: v}
             Swag.print(#stringof(#typeof(r)), #stringof(#typeof(r.rank)), #stringof(#typeof(r.scale))) }
            """
    expectOutput(source, "{scale: f64, rank: s32, code: u8}s32f64")
}

#test
{
    let source =
        """
            #main { let r = (1.5, 5)
             Swag.print(#stringof(#typeof(r)), #stringof(#typeof(r.item0))) }
            """
    expectOutput(source, "(f32, s32)f32")
}

#test
{
    let source =
        """
            #main { var r = {scale: 1.5, rank: 5}
             Swag.print(#stringof(#typeof(r)), #stringof(#typeof(r.rank)))
             r.rank = 1 }
            """
    expectOutput(source, "{scale: f32, rank: s32}s32")
}

#test
{
    let source =
        """
            #main { var f = true
             let n = f ? [[0_u8, 1], [2, 3]] : [[4_u8, 5], [6, 7]]
             Swag.print(#stringof(#typeof(n)))
             let m = [[0_u8, 1], [2, 3]]
             Swag.print(#stringof(#typeof(m)))
             let p = [[2, 3], [0_u8, 1]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2] u8[2][2] u8[2][2] s32")
}

#test
{
    let source =
        """#main { Swag.print(#stringof(#type [2] [3] s32), #stringof(#type [2, 3] s32), #stringof(#type *[2] [3] s32), #stringof(#type [2] [..] s32), #stringof(#type [2] *s32)) }"""
    expectOutput(source, "[2][3] s32[2, 3] s32*[2][3] s32[2] [..] s32[2] *s32")
}

#test
{
    let source =
        """
            #main { let a: [2] [3] s32
             let b = [[1, 2], [3, 4]]
             Swag.print(#stringof(#typeof(a)), #stringof(#typeof(b)), #stringof(#typeof([[1, 2], [3, 4]]))) }
            """
    let expected =
        """1:13 sema_err_let_missing_init: 'let' variable 'a' is missing an initializer; [help] initialize it at the declaration, or use 'var' instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { Swag.print(#stringof(1.5_f32), " ", #stringof(0.1_f32), " ", #stringof(3.14159265358979_f64), " ", #stringof(1e20), " ", #stringof(1e-7), " ", #stringof(1e15), " ", #stringof(123456789.0_f32), " ", #stringof(1.0), " ", #stringof(1e16), " ", #stringof(1.5645789_f32), " ", #stringof(1e10_f32), " ", #stringof(0.3333333333333333), " ", #stringof(0.0001), " ", #stringof(1e17)) }"""
    expectOutput(source, "1.5 0.1 3.14159265358979 1e+20 1e-07 1e+15 1.2345679e+08 1 1e+16 1.5645789 1e+10 0.3333333333333333 0.0001 1e+17")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #[Swag.Strict]
            alias St = string
            #[Swag.Strict]
            alias Sl = [..] s32
            alias Q = *s32
            var E: maybe P
            var F: maybe St
            var G: maybe Sl
            var H: maybe Q
            func f(p: maybe P) { discard p }
            #main { Swag.print(#stringof(#typeof(E)), #stringof(#typeof(F)), #stringof(#typeof(G)), #stringof(#typeof(H)), #stringof(#type maybe P), #stringof(#typeof(f)))
             let p: maybe P = null
             Swag.print(#typeof(p) == P, #typeof(unwrap E) == P, #typeof(unwrap E) == *s32) }
            """
    expectOutput(source, "maybe *s32maybe stringmaybe [..] s32maybe *s32maybe *s32func(p: maybe *s32)falsefalsetrue")
}

#test
{
    let source =
        """#main { Swag.print(#stringof(100000.0), " ", #stringof(1000000.0), " ", #stringof(1234567.0), " ", #stringof(123456789012.0), " ", #stringof(0.00001), " ", #stringof(0.00012345), " ", #stringof(0.000012345), " ", #stringof(123456789012345678.0), " ", #stringof(-2.5), " ", #stringof(1234567.0_f32), " ", #stringof(12345678.0_f32), " ", #stringof(16777216.0_f32), " ", #stringof(1200000000.0), " ", #stringof(0.0), " ", #stringof(100.0_f32), " ", #stringof(10000.0)) }"""
    expectOutput(source, "1e+05 1e+06 1234567 123456789012 1e-05 0.00012345 1.2345e-05 1.2345678901234568e+17 -2.5 1234567 12345678 16777216 1.2e+09 0 1e+02 1e+04")
}

#test
{
    let source =
        """
            #main { let p = [[0_u8, 1], [300, 3]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2] s32")
}

#test
{
    let source =
        """
            #main { let p = [[0_u8, 1], [3.5, 3]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2] f32")
}

#test
{
    let source =
        """
            #main { let p = [[0_u8, 1], [3, 3], [1_u16, 5]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[3][2] u8")
}

#test
{
    let source =
        """
            #main { let p = [[1.5, 1], [3, 3]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2] f32")
}

#test
{
    let source =
        """
            #main { let p = [[1.5_f64, 1], [3, 3]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2] f64")
}

#test
{
    let source =
        """
            #main { let p = [[[0_u8, 1], [2, 3]], [[2, 3], [4, 5]]]
             Swag.print(#stringof(#typeof(p))) }
            """
    expectOutput(source, "[2][2][2] u8")
}

#test
{
    let source =
        """
            #main { var v = 3_u8
             let r = (1.5, v)
             Swag.print(#stringof(#typeof(r))) }
            """
    expectOutput(source, "(f64, u8)")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var x = 3_s32
             let p = cast(P, ref x)
             let a: maybe P = p
             discard a }
            """
    let expected =
        """5:6 sema_err_nullable_local_contract: 'a' is declared nullable, but it can never hold null; [help] every value it receives is non-null: remove 'maybe'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var x = 3_s32
             let a: maybe P = ref x
             discard a }
            """
    let expected =
        """4:6 sema_err_nullable_local_contract: 'a' is declared nullable, but it can never hold null; [help] every value it receives is non-null: remove 'maybe'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            func f(p: maybe P) { discard p }
            #main { var x = 3_s32
             var y: maybe P = cast(P, ref x)
             var z: maybe *s32 = y
             f(z)
             y = z
             Swag.print(#typeof(y) == #typeof(z)) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            func f(p: P) { discard p }
            #main { var x = 3_s32
             f(ref x) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            func f(p: maybe *s32) { discard p }
            #main { var x = 3_s32
             f(cast(P, ref x)) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = string
            func f(p: maybe string) { discard p }
            #main { f(cast(P, "a")) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = string
            func f(p: string) { discard p }
            #main { f(cast(P, "a")) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = [..] const s32
            func f(p: maybe [..] const s32) { discard p }
            #main { let a = [1, 2]
             f(cast(P, a)) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = func()
            func f(p: maybe func()) { discard p }
            func g() {}
            #main { f(cast(P, ref g)) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            func f(p: maybe P) { discard p }
            #main { var x = 3_s32
             f(ref x)
             f(cast(P, ref x))
             f(null) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *const s32
            func f(p: maybe P, q: P) => p orelse q
            func g(p: maybe *const s32, q: P) => p orelse q
            func h(p: maybe P, q: *const s32) => p orelse q
            #main { Swag.print(#stringof(#typeof(f)), #stringof(#typeof(g)), #stringof(#typeof(h))) }
            """
    expectOutput(source, "func(p: maybe *const s32, q: P)->Pfunc(p: maybe *const s32, q: P)->Pfunc(p: maybe *const s32, q: *const s32)->*const s32")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = string
            func f(p: maybe P, q: P) => p orelse q
            func g(p: maybe string, q: P) => p orelse q
            #main { Swag.print(#stringof(#typeof(f)), #stringof(#typeof(g))) }
            """
    expectOutput(source, "func(p: maybe string, q: P)->Pfunc(p: maybe string, q: P)->P")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = string
            #main { let a = cast(P, "x")
             let b: string = a
             Swag.print(b) }
            """
    expectOutput(source, "x")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = any
            func f(p: any) { discard p }
            #main { f(cast(P, 1)) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = string
            func f(p: string) { discard p }
            #main { let x = cast(P, "a")
             f(x)
             var q: P = "z"
             q = "u"
             let s = "k"
             q = s
             discard q }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *const u32
            const A = cast(P, 0x1234_u64)
            const C = cast(*const u32, 0x1234_u64)
            #assert(C == C)
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *const u32
            const A = cast(P, 0x1234_u64)
            #main { Swag.print(A == A) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func D()
            func D() { Swag.print("d") }
            #main { D() }
            """
    expectOutput(source, "d")
}

#test
{
    let source =
        """
            func D()
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func D(a: s32)
            func D() { Swag.print("d") }
            #main { D() }
            """
    expectOutput(source, "d")
}

#test
{
    let source =
        """
            func D(a: s32)->s32
            func D(a: s32)->s32 => a
            #main { Swag.print(D(3)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func D()
            func D()
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(value: u32)->u32 { return value.count }
            #main { Swag.print(f(42), (3).count, #stringof(#typeof((3).count)), #stringof(#typeof(f(2).count))) }
            """
    expectOutput(source, "423u32u32")
}

#test
{
    let source =
        """
            #main { let v = -3
             Swag.print(v.count) }
            """
    let expected =
        """2:13 sema_err_count_negative: count cannot be negative, found '-3'; [help] use zero or a positive count"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let v = 3_s8
             let w = v.count
             Swag.print(#stringof(#typeof(w)), w) }
            """
    expectOutput(source, "s83")
}

#test
{
    let source =
        """
            enum E { A
             B }
            #[Swag.Strict]
            alias SE = E
            #main { for v, i in SE { Swag.print(#stringof(#typeof(v)), #typeof(v) == SE, cast(s32, v), i) } }
            """
    expectOutput(source, "Efalse00Efalse11")
}

#test
{
    let source =
        """
            enum E { A
             B }
            #[Swag.Strict]
            alias SE = E
            #main { Swag.print(#stringof(#typeof(SE.A)), #stringof(#typeof(E.A)))
             for i in SE.count { discard i }
             let q: SE = .A
             discard q }
            """
    expectOutput(source, "EE")
}

#test
{
    let source =
        """#main { Swag.print(#stringof('a', 'a'), #stringof('a'), #stringof(cast(rune, 0x3b1)), #stringof('é')) }"""
    expectOutput(source, "aaaαé")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var first = 1_s32
             var v: P
             Swag.init(ref v)(cast(P, ref first))
             Swag.print(deref v) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var first = 1_s32
             var v: *s32
             Swag.init(ref v)(ref first)
             Swag.print(deref v) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            using Swag
            func h()->SourceCodeLocation
            {
             let f = func(loc = #callerlocation)->SourceCodeLocation { return loc }
             return f()
            }
            #main { Swag.print(h().lineStart, " ", h().functionName) }
            """
    let expected =
        """7:44 sema_err_unknown_symbol: struct 'SourceCodeLocation' has no member 'functionName'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            using Swag
            #main { let f = func(loc = #callerlocation)->SourceCodeLocation { return loc }
             Swag.print(#stringof(#typeof(f)))
             let g: func(SourceCodeLocation)->SourceCodeLocation = f
             Swag.print(g(#location(f)).lineStart) }
            """
    expectOutput(source, "func(loc: SourceCodeLocation)->SourceCodeLocation2")
}

#test
{
    let source =
        """
            struct D!{T} { a: s32 }
            impl D { func create!{T}()->D!{T} => {}
             mtd show() { Swag.print(#stringof(T)) } }
            #main { var d = D.create!{u32}()
             d.show() }
            """
    expectOutput(source, "u32")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = s32
            enum E: A { X = cast(A, 3) }
            #main { Swag.print(#typeof(E).rawType == A, #typeof(E).rawType == s32) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = string
            enum E: A { X = cast(A, "a") }
            #main { Swag.print(#typeof(E).rawType == A, #typeof(E).rawType == string) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func m(x: string) { #assert(#scopename == x) }
            struct S {}
            impl S { m("S") }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            alias V = s32...
            func g!{T}(value: T, values: V)->T { Swag.print(values.count)
             return value }
            #main { discard g(1_u8, 2, 3, 4) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct Z {}
            const A: [3] Z = [{}, {}, {}]
            const B: [..] const Z = cast([..] const Z, A)
            #main { Swag.print(B.count) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct Z {}
            #main { var a: [3] Z
             let b: [..] const Z = a
             Swag.print(b.count) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct I { a: s32 }
            alias NA = maybe *I
            #main { var x: I
             var r: *I = ref x
             var a: NA = null
             let f = x.a == 0
             let c = f ? a : r
             let d = f ? r : a
             Swag.print(#stringof(#typeof(c)), #stringof(#typeof(d))) }
            """
    expectOutput(source, "maybe *Imaybe *I")
}

#test
{
    let source =
        """
            var A: [?] s32
            #main { Swag.print(#nameof(#typeof(A)), #typeof(A) == #type [?] bool, A.count, #sizeof(A)) }
            """
    expectOutput(source, "[?] s32false14")
}

#test
{
    let source =
        """
            func f() { var A: [?] s32
             discard A }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: *[?] s32) { discard p }
            #main { Swag.print(#stringof(#typeof(f))) }
            """
    expectOutput(source, "func(p: *[?] s32)")
}

#test
{
    let source =
        """
            func b()->bool { Swag.print("B")
             return true }
            #[Swag.Macro]
            func c(expr: #code->bool = b())->bool { return #inject(expr) or #inject(expr) }
            #main { Swag.print(c(), c(false)) }
            """
    expectOutput(source, "Btruefalse")
}

#test
{
    let source =
        """
            #main { var n = 0
             for _ in 4 { n += 1
             #inject(#code { break }, break = continue)
             n += 10 }
             Swag.print(n) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { var v = 3_s16
             let q = v.count
             Swag.print(#stringof(#typeof(q)), q) }
            """
    expectOutput(source, "s163")
}

#test
{
    let source =
        """
            #main { var v = -3_s16
             for i in v.count { Swag.print(i) }
             Swag.print(v.count) }
            """
    expectTrap(source, .BadCount, 2, 12)
}

#test
{
    let source =
        """
            #main { var v = 3_u8
             for i in v.count { Swag.print(#stringof(#typeof(i))) }
             Swag.print(#stringof(#typeof(v.count))) }
            """
    expectOutput(source, "u8u8u8u8")
}

#test
{
    let source =
        """
            #main { var v = true
             discard v.count }
            """
    let expected =
        """2:10 sema_err_invalid_countof_type: '.count' does not support values of type 'bool'; [help] use an array, slice, string, enum, or unsigned integer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = 'a'
             discard v.count }
            """
    let expected =
        """2:10 sema_err_invalid_countof_type: '.count' does not support values of type 'rune'; [help] use an array, slice, string, enum, or unsigned integer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A }
            #main { var v = E.A
             discard v.count }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var v = 3
             v.count = 5
             Swag.print(v) }
            """
    let expected =
        """2:2 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = 3.5
             discard v.count }
            """
    let expected =
        """2:10 sema_err_invalid_countof_type: '.count' does not support values of type 'f32'; [help] use an array, slice, string, enum, or unsigned integer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = 3
             let p = ref v
             discard p.count }
            """
    let expected =
        """3:12 sema_err_unknown_symbol: type '*s32' has no member 'count'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const N = 5
            #main { Swag.print(N.count, #stringof(#typeof(N.count))) }
            """
    expectOutput(source, "5s32")
}

#test
{
    let source =
        """
            #main { var a: *s32
             var b = 2_s32
             Swag.init(ref a, 1)(ref b)
             Swag.print(deref a) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct S { p: *s32 }
            #main { var a: S
             var b = 2_s32
             Swag.init(ref a)(ref b)
             Swag.print(deref a.p) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct I { a: s32 }
            #[Swag.Strict]
            alias NA = maybe *I
            #[Swag.Strict]
            alias RA = *I
            func f(c: bool, a: NA, r: *I, n: maybe *I, q: RA)
            {
             discard q
             discard a
             discard r
             discard n
             Swag.print(#stringof(#typeof(c ? a : r)), #stringof(#typeof(c ? r : a)))
             Swag.print(#stringof(#typeof(c ? null : q)), #stringof(#typeof(c ? q : null)))
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct I { a: s32 }
            #[Swag.Strict]
            alias NA = maybe *I
            #[Swag.Strict]
            alias RA = *I
            func f(c: bool, a: NA, r: *I, n: maybe *I, q: RA)
            {
             discard q
             discard a
             discard r
             discard n
             Swag.print(#stringof(#typeof(c ? n : a)))
            }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct I { a: s32 }
            #[Swag.Strict]
            alias NA = maybe *I
            #[Swag.Strict]
            alias RA = *I
            func f(c: bool, a: NA, r: *I, n: maybe *I, q: RA)
            {
             discard q
             discard a
             discard r
             discard n
             Swag.print(#stringof(#typeof(c ? n : q)), #stringof(#typeof(c ? r : q)))
            }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias NA = maybe string
            func f(c: bool, a: NA, r: string, n: maybe string)
            {
             discard a
             discard r
             discard n
             Swag.print(#stringof(#typeof(c ? a : r)), #stringof(#typeof(c ? r : a)), #stringof(#typeof(c ? "a" : a)))
            }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            enum E: u8 { A = 3 }
            #main { var v = E.A
             let c = v.count
             Swag.print(#stringof(#typeof(c)), #stringof(#typeof((E.A).count)), c, E.A.count) }
            """
    expectOutput(source, "s32s3211")
}

#test
{
    let source =
        """
            enum E { A = 3 }
            #main { var v = E.A
             let c = v.count
             Swag.print(#stringof(#typeof(c)), c) }
            """
    expectOutput(source, "s321")
}

#test
{
    let source =
        """
            enum E: string { A = "abc" }
            #main { var v = E.A
             let c = v.count
             Swag.print(#stringof(#typeof(c)), c) }
            """
    expectOutput(source, "s321")
}

#test
{
    let source =
        """
            enum E: bool { A = true }
            #main { var v = E.A
             let c = v.count
             discard c }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            enum E { A = -3 }
            #main { Swag.print((E.A).count) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            var F: [2, 3, 4] s32
            #main { Swag.print(#nameof(#typeof(F)), F.count, F[1].count) }
            """
    expectOutput(source, "[2, 3, 4] s322412")
}

#test
{
    let source =
        """
            struct S { c: u8 }
            impl S { mtd const opCount() => me.c }
            #main { var s: S
             Swag.print(#stringof(#typeof(s.count))) }
            """
    let expected =
        """
            2:20 sema_err_spec_op_signature: signature of operator overload 'opCount' does not match its contract
            2:20 sema_note_expected_signature: expected signature: 'mtd opCount() -> u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias R = [2] s32
            #main { Swag.print(#stringof(#type const R), #type const R == #type [2] const s32) }
            """
    expectOutput(source, "[2] const s32true")
}

#test
{
    let source =
        """#main { let x: s8 = 255 }"""
    let expected =
        """1:21 sema_err_literal_overflow: literal '255' overflows type 's8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { let x: u8 = 300_s32 }"""
    let expected =
        """1:21 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { let x: u16 = 70000_u32 }"""
    let expected =
        """1:22 sema_err_literal_overflow: literal '70000' overflows type 'u16'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var x = 5_s8
             x += 300 }
            """
    let expected =
        """
            2:7 sema_err_literal_overflow: literal '300' overflows type 's8'
            2:2 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { let x: s8 = 255_s32 }"""
    let expected =
        """1:21 sema_err_literal_overflow: literal '255' overflows type 's8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a: s32 }
            #main { let cb: func(#move S) = func(s: #move S) { discard s } }
            """
    let expected =
        """2:13 sema_err_unused_variable: unused variable 'cb'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = 1
             let p = ref v
             let r = 1 + p }
            """
    let expected =
        """
            3:12 sema_err_pointer_arithmetic_value_ptr: pointer arithmetic needs an arithmetic pointer, found value pointer '*s32'
            3:14 sema_note_pointer_operand_has_type: pointer operand has type '*s32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = [1, 2]
             let p = v.buffer
             let r = 1 + p
             Swag.print(deref r) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct S { a: s32
             b: s32 }
            impl S { mtd f() { .c = 1 } }
            #main {}
            """
    let expected =
        """
            3:21 sema_err_auto_scope_missing_struct_member: struct 'S' has no field 'c'
            3:21 sema_note_available_struct_fields: available fields: 'a', 'b'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let t = (1, 2)
             for v in t {} }
            """
    let expected =
        """2:11 sema_err_type_not_indexable: type '(s32, s32)' is not indexable; [help] use an array or slice, or define 'opIndex' or 'opIndexPtr' for this type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a: s32 }
            #main { var t: S
             for v in t {} }
            """
    let expected =
        """3:11 sema_err_type_not_visitable: type 'S' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { let a = #run {} }"""
    let expected =
        """1:17 sema_err_run_expr_void: a '#run' expression cannot have type 'void'; [help] use '#run' as a statement, or make it return a value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f()->bool => 0_s64 == 0_u64"""
    let expected =
        """
            1:25 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:28 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(a: s64, b: u64)->bool => a == b"""
    let expected =
        """
            1:35 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:38 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(a: s64)->bool => a == 0_u64"""
    let expected =
        """
            1:27 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:30 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(a: s8)->bool => a == 5_u8"""
    expectOutput(source, "")
}

#test
{
    let source =
        """func f(a: s8)->bool => a == 5_s32"""
    expectOutput(source, "")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s32 = 3
            #main { Swag.print(A + B) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            const A: u64 = 5
            #main { let b = 3_s64
             Swag.print(A + b) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s64 = 3
            #main { Swag.print(A + B) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            #main { let a = 5_u64 + 3_s32
             Swag.print(a) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            #main { let a = 5_u32 + 3_s32
             Swag.print(#typeof(a).name) }
            """
    expectOutput(source, "s64")
}

#test
{
    let source =
        """
            #main { let v = [1, 2]
             Swag.print(v.count - 3_s32) }
            """
    expectOutput(source, "-1")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s32 = 3
            #main { Swag.print(A == B) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s64 = 3
            #main { Swag.print(A > B) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #main { let b = 3_s64
             let a = 5_u64
             Swag.print(a > b) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            const A: u64 = 5
            #main { let b = 3_s32
             Swag.print(A > b) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            namespace SWAG {}
            namespace A.Swag {}
            #main {}
            """
    let expected =
        """
            1:11 sema_err_reserved_swag_ns: namespace 'SWAG' is reserved
            2:13 sema_err_reserved_swag_ns: namespace 'Swag' is reserved
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum A: u32 { X = 4, Y, Z = 0, W, Q = 3 }
            #main { Swag.print(cast(u32, A.Y), cast(u32, A.W)) }
            """
    expectOutput(source, "81")
}

#test
{
    let source =
        """
            #main { let f = func() => cast(#returntype, 1)
             discard f }
            """
    let expected =
        """1:32 sema_err_returntype_unknown_return_type: '#returntype' cannot be used before the function return type is known; [help] add an explicit return type before using '#returntype'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const R = #runes(1)"""
    let expected =
        """1:18 sema_err_invalid_type: expression has type 'integer', but this context needs 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { Swag.print(1_s64 == 1_u64) }"""
    let expected =
        """
            1:26 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:29 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { Swag.print(1_s64 > 1_u64) }"""
    let expected =
        """
            1:26 sema_err_binary_operand_type: binary operator '>' cannot be applied to types 's64' and 'u64'
            1:28 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { Swag.print(1_s32 > 1_u64) }"""
    let expected =
        """
            1:26 sema_err_binary_operand_type: binary operator '>' cannot be applied to types 's32' and 'u64'
            1:28 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A: u64 = 5
            #main { Swag.print(1_s64 == A) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s64 = 5
            #main { Swag.print(B == A) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """#main { Swag.print(1_s64 + 1_u64) }"""
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            const A: u64 = 5
            const B: s64 = 5
            func f()->bool => A == B
            func g()->bool => 1_s64 == 1_u64
            #main { Swag.print(f(), g()) }
            """
    let expected =
        """
            4:25 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            4:28 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g()->bool { return 1_s64 == 1_u64 }
            #main { Swag.print(g()) }
            """
    let expected =
        """
            1:31 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:34 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g()->bool { let a = 1_s64 == 1_u64
             return a }
            #main { Swag.print(g()) }
            """
    let expected =
        """
            1:32 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:35 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = 1_s64 == 1_u64
             Swag.print(a) }
            """
    let expected =
        """
            1:23 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:26 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = 1_s64 == 1_u64
            #main { Swag.print(A) }
            """
    let expected =
        """
            1:17 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 's64' and 'u64'
            1:20 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A: u64 = 0xFFFFFFFF_FFFFFFFF
            const B: s64 = -1
            #main { Swag.print(A == B) }
            """
    let expected =
        """
            3:22 sema_err_binary_operand_type: binary operator '==' cannot be applied to types 'u64' and 's64'
            3:25 sema_note_operand_has_type: operand has type 's64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->struct {x: s32, y: s32} => {1, 2}
            #main { Swag.print(f().y) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(p: struct {x: s32, y: s32}) { Swag.print(p.y) }
            #main { f({1, 2}) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            #main { var p: struct {x: s32, y: s32} = {1, 2}
             Swag.print(p.x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var p: struct {x: s32, y: s32} = {y: 1, x: 2}
             p = {4, 5}
             Swag.print(p.x) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            func f()->(s32, s32) { return {1, 2} }
            #main { Swag.print(f().item0) }
            """
    let expected =
        """1:32 sema_err_record_needs_field_name: record construction needs a field name; [help] write 'field: value', give the destination a struct type, or use '(...)' for a positional tuple"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(cb: func(s32), v: u64) { cb(v) }
            #main {}
            """
    let expected =
        """1:36 sema_err_cannot_cast: argument 1 for call to 'cb' has type 'u64', but the parameter needs 's32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: s32
             let a: bool
             discard a }
            """
    let expected =
        """
            2:6 sema_err_already_defined: 'a' is already defined in this scope
            1:13 sema_note_other_definition: previous definition of 'a' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { v: s32 }
            impl S { mtd opIndexSet(i: s32, v: s32) { discard i
             .v = v } }
            #main { const b = S{}
             b[0] = 1 }
            """
    let expected =
        """
            5:2 sema_err_assign_to_const: cannot assign to constant 'b'; [help] declare it with 'var' if reassignment is needed
            4:15 sema_note_constant_declared_here: constant 'b' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { v: s32 }
            impl S { mtd const opBinary!{op: Swag.Operator}(other: S)->S when op == .Add => {.v + other.v} }
            #main { let a = S{1}
             let b = S{2}
             let c = a - b }
            """
    let expected =
        """
            5:12 sema_err_binary_operand_type: binary operator '-' cannot be applied to types 'S' and 'S'
            5:10 sema_note_operand_has_type: operand has type 'S'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let o = 7
             let c = func|o|()->s32 { let i = func()->s32 { return o }
             return i() }
             discard c }
            """
    let expected =
        """
            2:56 sema_err_closure_capture_missing: closure does not capture outer variable 'o'; [help] capture it by value with 'func|o| ...', or use 'ref o' when the closure needs to modify the outer variable
            2:15 sema_note_capture_source_declared_here: outer-scope variable 'o' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct H { value: *const func()->s32 }
            func c()->s32 => 1
            func m()->H => {value: ref c}
            const h = #run m()
            const v = h.value
            #main {}
            """
    let expected =
        """3:24 sema_err_cannot_cast: value for field 'value' of 'H' has type 'func()->s32', but the field needs '*const func()->s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: u32) { discard v }
            #main { var a: [2] u32
             f(a[.Missing]) }
            """
    let expected =
        """3:6 sema_err_not_value_expr: expected a value expression here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { private mtd secret()->s32 => 1 }
            #main { var s: S
             with s { discard .secret() } }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func e!{T}(v: T)->T => v
            #main { discard e!(4_s32, 5) }
            """
    let expected =
        """2:17 sema_err_notnull_operand_function: '!' needs a value that can be null, but 'e' is a function; [help] remove '!' to call the function, or write its generic arguments between braces after '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(b: bool)->s32 {
             #static if true { return 1 } }
            #main {}
            """
    let expected =
        """1:8 sema_err_unused_parameter: unused parameter 'b'; [help] name it '_', or keep the name with 'discard b'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32) { let y = 3 }
            #main {}
            """
    let expected =
        """
            1:22 sema_err_unused_variable: unused variable 'y'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            1:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v: s32
             var p = ref v
             let q = #move p
             discard q }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var G: s32
            func f()->maybe *s32
            {
             #static if #hastag("Zork") { return null }
             return ref G
            }
            #main { discard f() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var G: s32
            func f()->maybe *s32
            {
             #static if false { return null }
             return ref G
            }
            #main { discard f() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var G: s32
            #[Swag.Inline]
            func f()->maybe *s32
            {
             return ref G
            }
            #main { discard f() }
            """
    let expected =
        """3:6 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var G: s32
            func f()->maybe *s32 => ref G
            #main { discard f() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { a: [3] s32 }
            func f(s: *S, i: u32)->maybe *s32 { return ref s.a[i] }
            #main { }
            """
    let expected =
        """2:6 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var G: s32
            func h()->*s32 => ref G
            func f()->maybe *s32 { return h() }
            func f2(s: string)->maybe string { return s }
            func f3(s: [..] s32)->maybe [..] s32 { return s }
            #main { }
            """
    let expected =
        """
            4:6 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen
            5:6 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd f()->maybe *s32 { return ref .a }
             mtd g()->maybe *S => me }
            #main { }
            """
    let expected =
        """2:14 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a: [..] s32 }
            impl S { mtd f()->maybe *s32 { return ref .a[0] } }
            #main { }
            """
    let expected =
        """2:14 sema_err_nullable_return_contract: the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func A(a: s32) { discard a }
            func A(a: f32) { discard a }
            #main { A("a") }
            """
    let expected =
        """
            3:9 sema_err_no_overload_match: no overload of 'A' accepts the supplied arguments
            3:11 sema_note_overload_candidate_argument_type: candidate 'A' stops here: parameter 'a' needs 's32', but argument 1 has type 'string'
            3:11 sema_note_overload_candidate_argument_type: candidate 'A' stops here: parameter 'a' needs 'f32', but argument 1 has type 'string'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func A(a: s32) { discard a }
            func A(b, a: s32) { discard a, b }
            #main { A(1, 2, 3) }
            """
    let expected =
        """
            3:9 sema_err_no_overload_match: no overload of 'A' accepts the supplied arguments
            3:17 sema_note_overload_candidate_too_many_arguments: candidate 'func(b: s32, a: s32)' stops here: accepts 2 arguments, found 3
            3:14 sema_note_overload_candidate_too_many_arguments: candidate 'func(a: s32)' stops here: accepts 1 argument, found 3
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const R = g()
            func g()->s32 { return 1 }
            var F: func(v: s32 = R2)->s32 = null
            var R2 = 1
            #main {}
            """
    let expected =
        """3:22 sema_err_expr_not_const: expression needs a compile-time value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(t: typeinfo, v: any)->bool { let r = catch cast(maybe any, cast(t, v)) orelse null
             return r != null }
            #main { Swag.print(f(s32, 1_s32), f(s64, 1_s32), "\\n") }
            """
    expectOutput(source, "truefalse\n")
}

#test
{
    let source =
        """
            #main { let a: s8 = 1
             let b: s64 = 2
             Swag.print(#offsetof(a), #offsetof(b), a, b, "\\n") }
            """
    expectOutput(source, "0812\n")
}

#test
{
    let source =
        """#main { for i in range(1, 4).reversed() { Swag.print(i) } }"""
    expectOutput(source, "321")
}

#test
{
    let source =
        """
            func f(t: typeinfo, v: any)->bool { catch cast(any, cast(t, v)) { return false }
             return true }
            #main { Swag.print(f(s32, 1_s32), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func f(t: typeinfo, v: any)->bool { catch (cast(t, v)) { return false }
             return true }
            #main { Swag.print(f(s32, 1_s32), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            func f(t: typeinfo, v: s32)->bool { catch (cast(t, v)) { return false }
             return true }
            #main { Swag.print(f(s32, 1_s32), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") } }
            func f() fail { fail E{3} }
            #main { catch f() as e { Swag.print("h\\n") }
             Swag.print("after\\n") }
            """
    let expected =
        """5:22 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 1
             Swag.print("copy\\n") } }
            func f() fail { var e = E{3}
             fail e }
            func g() fail { try f() }
            func h() fail { catch g() as e { fail e } }
            #main { catch h() as e { Swag.print((assume cast(*const E, e)).g, "h\\n") }
             Swag.print("after\\n") }
            """
    expectOutput(source, "copy\ndrop3\ncopy\ndrop4\n5h\ndrop5\nafter\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 1 } }
            func f(n: u32) fail { fail E{n} }
            #main { for i in 2 { catch f(cast(u32, i)) }
             discard catch f(9)
             Swag.print("after\\n") }
            """
    expectOutput(source, "drop0\ndrop1\ndrop1\ndrop2\ndrop9\ndrop10\nafter\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32) fail { fail E{n} }
            func t(n: u32)->u32 { catch f(n) as e { catch f(n + 1) as e2 { return 1 } }
             return 0 }
            #main { discard t(1)
             Swag.print("after\\n") }
            """
    let expected =
        """
            5:59 sema_err_unused_variable: unused variable 'e2'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            5:37 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32) fail { fail E{n} }
            #main { var err: Swag.Error
             catch f(1) into err
             Swag.print("mid\\n")
             catch f(2) into err
             Swag.print("after\\n") }
            """
    expectOutput(source, "drop1\nmid\ndrop2\ndrop11\nafter\ndrop12\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32) fail { if n != 0 { fail E{n} } }
            #main { var err: Swag.Error
             catch f(1) into err
             Swag.print("mid\\n")
             catch f(0) into err
             Swag.print("after", err.isEmpty(), "\\n") }
            """
    expectOutput(source, "drop1\nmid\ndrop11\naftertrue\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") } }
            func f() fail { fail E{4} }
            #main { catch f() }
            """
    expectOutput(source, "drop4\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") } }
            func f(n: u32) fail { var e = E{n}
             fail e }
            #main { catch f(1) }
            """
    expectOutput(source, "drop1\ndrop1\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32)->u32 fail { fail E{n} }
            func o()->u32 { Swag.print("other\\n")
             return 3 }
            #main { let x = catch f(1) orelse o()
             Swag.print(x, "\\n") }
            """
    expectOutput(source, "drop1\nother\ndrop11\n3\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32) fail { fail E{n} }
            #main { catch f(1) { Swag.print("in\\n") }
             Swag.print("after\\n") }
            """
    expectOutput(source, "drop1\nin\ndrop11\nafter\n")
}

#test
{
    let source =
        """
            struct E { g: u32 }
            impl E { mtd opDrop() { Swag.print("drop", .g, "\\n") }
             mtd opPostCopy() { .g += 10 } }
            func f(n: u32) fail { fail E{n} }
            func g() { defer Swag.print("defer\\n")
             catch f(1) as e { Swag.print((assume cast(*const E, e)).g, "\\n")
             return
             } }
            #main { g()
             Swag.print("after\\n") }
            """
    expectOutput(source, "drop1\n11\ndrop11\ndefer\nafter\n")
}

#test
{
    let source =
        """
            #global private
            func compatible(target, source: typeinfo)->bool => source is target
            #main
            {
                var copy = assume deref cast(*const Swag.TypeInfoNative, s32)
                let target: typeinfo = ref copy
                let orig: typeinfo = s32
                Swag.print(cast(u64, cast(*const void, target)) == cast(u64, cast(*const void, orig)), "\\n")
                Swag.print(compatible(target, s32), "\\n")
            }
            """
    expectOutput(source, "false\nfalse\n")
}

#test
{
    let source =
        """
            #global private
            func compatible(target, source: typeinfo)->bool => source is target
            #main
            {
                var copy = assume deref cast(*const Swag.TypeInfoNative, s32)
                let target: typeinfo = ref copy
                let r = catch cast(maybe const any, cast(target, 42_s32)) orelse null
                Swag.print(r == null, "\\n")
            }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #global private
            func compatible(target, source: typeinfo)->bool => source is target
            #main
            {
                var copy = assume deref cast(*const Swag.TypeInfoNative, s32)
                let target: typeinfo = ref copy
                let orig: typeinfo = s32
                Swag.print(cast(u64, cast(*const void, target)) == cast(u64, cast(*const void, orig)), "\\n")
                Swag.print(copy.unqualified == null, "\\n")
                Swag.print(copy.flags & .Const != .Zero, "\\n")
                Swag.print(compatible(target, s32), "\\n")
                Swag.print(compatible(orig, s32), "\\n")
            }
            """
    expectOutput(source, "false\nfalse\nfalse\nfalse\ntrue\n")
}

#test
{
    let source =
        """
            #main
            {
                var copy = assume deref cast(*const Swag.TypeInfoNative, s32)
                let target: typeinfo = ref copy
                let orig: typeinfo = s32
                Swag.print(target == orig, " ", orig == target, " ", target is s32, " ", target is s64, " ", target == s32, "\\n")
            }
            """
    expectOutput(source, "true true false false true\n")
}

#test
{
    let source =
        """
            #main
            {
                let values: [3] s32 = [1, 2, 3]
                let slice: [..] const s32 = values
                let n: maybe [..] const s32 = slice
                Swag.print(n != null, "\\n")
            }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #main
            {
                let values: [3] s32 = [1, 2, 3]
                let slice: [..] const s32 = values
                let n: maybe [..] const s32 = slice
                discard n
            }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main
            {
                var values: [3] s32 = [1, 2, 3]
                let slice: [..] s32 = values
                let n: maybe [..] s32 = slice
                discard n
            }
            """
    let expected =
        """5:9 sema_err_nullable_local_contract: 'n' is declared nullable, but it can never hold null; [help] every value it receives is non-null: remove 'maybe'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 }
            struct A { x: s32 }
            struct B { x: s32 }
            impl I for A { mtd impl f()->s32 => 1 }
            impl I for B { mtd impl f()->s32 => 2 }
            func g(i: maybe I)->s32 => i ? i.f() : 0
            func h(c: bool, a: *A, i: maybe I)->s32 => g(c ? cast(I, a) : i)
            #main { var a: A
             var b: B
             Swag.print(h(true, ref a, ref b), h(false, ref a, ref b), "\\n") }
            """
    expectOutput(source, "12\n")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
              let k = try .p!.f()
              if k == 1 and .has { try .fin() }
              if not .has { .has = true
               .n = 5 }
              .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            enum E { a, b, c }
            #main { let e = E.b
             let v = 1_u32
             switch e {
             case .a: Swag.print("a")
             case .b, .c: Swag.print(v == cast(u32, .b)) } }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            struct T { rows: u8 }
            #main { for r in 2_u8 to 4 { let t = T{rows: r}
             Swag.print(t.rows, #typeof(r).name) }
             for q in 0 until 3_u8 { let t = T{rows: q}
             Swag.print(t.rows) } }
            """
    expectOutput(source, "2u83u84u8012")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            interface I { mtd f()->s32 }
            impl I for A { mtd impl f()->s32 => .x }
            struct R { count: u32
             using a: A }
            struct S { r: R
             l: maybe I }
            func g(i: maybe I)->s32 => i ? i.f() : 0
            impl S { mtd t()->s32 => g(.r.count ? .r.a : .l) }
            #main { var a = A{7}
             var s = S{l: ref a}
             Swag.print(s.t())
             s.r.count = 1
             s.r.a.x = 3
             Swag.print(s.t()) }
            """
    expectOutput(source, "73")
}

#test
{
    let source =
        """
            interface I { mtd g()
             mtd h()->s32 }
            struct A { x: s32 }
            impl I for A { mtd impl g() {}
             mtd impl h()->s32 => 1 }
            struct S { p: maybe I }
            impl S { mtd r() {
              let k = .p!.h()
              discard k
              .p.g() } }
            #main { var a: A
             var s = S{p: ref a}
             s.r() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd g() {}
             mtd h()->s32 => 1 }
            struct S { p: maybe *A }
            impl S { mtd r() {
              let k = .p!.h()
              discard k
              .p.g() } }
            #main { var a: A
             var s = S{p: ref a}
             s.r() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd g() {} }
            struct S { p: maybe *A }
            impl S { mtd r() {
              .p!.x = 5
              .p.g() } }
            #main { var a: A
             var s = S{p: ref a}
             s.r() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             discard unwrap p
             p.g() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            let k = try .p!.f()
            discard k
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            let k = expect .p!.f()
            discard k
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            .p!.g()
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            .p!.g()
            if .has { try .fin() }
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            .p!.g()
            if not .has { .has = true }
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 fail
             mtd g() }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 fail => 1
             mtd impl g() {} }
            struct S { p: maybe I
             has: bool
             n: s32 }
            impl S {
             mtd fin() fail { .n += 1 }
             mtd r() fail {
            discard try .p!.f()
            .p.g()
             }
            }
            #main { var a: A
             var s = S{p: ref a}
             expect s.r()
             Swag.print(s.n) }
            """
    let expected =
        """13:1 sema_err_nullable_member_access: member access through 'maybe I' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f()->s32 fail => 1
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             let k = expect p!.f()
             discard k
             p.g() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f()->s32 fail => 1
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             discard expect p!.f()
             p.g() }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f()->s32 fail => 1
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             var k = 0
             k = expect p!.f()
             discard k
             p.g() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f()->s32 fail => 1
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             let k: s32 = expect p!.f()
             discard k
             p.g() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f() fail {}
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             expect p!.f()
             p.g() }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f() fail {}
             mtd g() {} }
            func t(p: maybe *A) fail { try p!.f()
             p.g() }
            #main { var a: A
             expect t(ref a) }
            """
    let expected =
        """5:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f() fail {}
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             catch p!.f()
             p.g() }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f()->s32 fail => 1
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             discard catch p!.f()
             p.g() }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd f() fail {}
             mtd g() {} }
            #main { var a: A
             var p: maybe *A = a.x == 0 ? ref a : null
             scope { p!.g() }
             p.g() }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *A' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 }
            struct A { x: s32 }
            struct B { x: s32 }
            impl I for A { mtd impl f()->s32 => 1 }
            impl I for B { mtd impl f()->s32 => 2 }
            struct S { a: A
             b: B
             l: maybe I
             n: s32 }
            impl S { mtd t()->s32 { let i: maybe I = .n == 1 ? .a : .n == 2 ? .b : .l
             return i ? i.f() : 0 } }
            #main { var s: S
             Swag.print(s.t())
             s.n = 1
             Swag.print(s.t())
             s.n = 2
             Swag.print(s.t()) }
            """
    expectOutput(source, "012")
}

#test
{
    let source =
        """#main { for r in 0_u8 until 3_u8 { Swag.print(#typeof(r).name, " ") } }"""
    expectOutput(source, "u8 u8 u8 ")
}

#test
{
    let source =
        """#main { for r in 1_u8 until 3_u16 { Swag.print(#typeof(r).name, " ") } }"""
    expectOutput(source, "u16 u16 ")
}

#test
{
    let source =
        """
            #main { let k = 3_u16
             for r in 1 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "u16 u16 ")
}

#test
{
    let source =
        """
            #main { let k = 3_s8
             for r in 0 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s8 s8 s8 ")
}

#test
{
    let source =
        """
            #main { let k = 3_s8
             for r in 0_u8 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "u8 u8 u8 ")
}

#test
{
    let source =
        """
            #main { let k = 3_s16
             for r in 0_s8 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s16 s16 s16 ")
}

#test
{
    let source =
        """
            #main { let k = 3_u8
             for r in k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "u8 u8 u8 ")
}

#test
{
    let source =
        """#main { for r in 250_u8 until 300 { Swag.print(#typeof(r).name, " ") } }"""
    let expected =
        """1:31 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { a, b, c }
            struct S { b: s32 }
            impl S { mtd t(e: E)->u32 { switch e { case .b: return cast(u32, .b)
             default: return 77 } } }
            #main { var s = S{9}
             Swag.print(s.t(.b)) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            #main { let k = 3_u8
             for r in 0_s8 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s8 s8 s8 ")
}

#test
{
    let source =
        """
            #main { let k = 3_u16
             for r in 0_s16 until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s16 s16 s16 ")
}

#test
{
    let source =
        """
            #main { var k = 3_u32
             var j = 0_s32
             for r in j until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s64 s64 s64 ")
}

#test
{
    let source =
        """
            #main { var k = 3_s16
             var j = 0_u8
             for r in j until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s16 s16 s16 ")
}

#test
{
    let source =
        """
            #main { var k = 3_s8
             var j = 0_u16
             for r in j until k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s32 s32 s32 ")
}

#test
{
    let source =
        """
            #main { var k = 3_u64
             var j = 1_s32
             for r in j until k { Swag.print(#typeof(r).name, " ") } }
            """
    let expected =
        """
            3:13 sema_err_binary_operand_type: binary operator 'until' cannot be applied to types 's32' and 'u64'
            3:19 sema_note_operand_has_type: operand has type 'u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var k = 3_u8
             for r in 0 to k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "u8 u8 u8 u8 ")
}

#test
{
    let source =
        """
            #main { var k = 3_u8
             for r in k to 5 { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "u8 u8 u8 ")
}

#test
{
    let source =
        """
            enum E { a, b, c }
            struct S { b: s32 }
            #main { let e = E.b
             switch e { case .b:
             let q = cast(u32, .c)
             let w: s64 = cast(s64, .c)
             Swag.print(q, w)
             default: break } }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            enum E { a, b, c }
            struct S { b: s32 }
            #main { let e = E.b
             switch e { case .b:
             let q = .c
             Swag.print(q == .c)
             default: break } }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            enum E { a, b, c }
            enum F { x, y }
            #main { let e = E.b
             let f = F.y
             switch e {
             case .b:
              switch f { case .y: Swag.print(cast(u32, .c))
               default: break }
             default: break } }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            enum E { a, b, c }
            #main { let e = E.b
             switch e {
             case .b: let f = [.a, .b]
              Swag.print(f[1] == .b)
             default: break } }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd const impl f()->s32 => 1 }
            struct S { a: A
             l: maybe I
             n: s32 }
            impl S { mtd const t()->s32 { let i: maybe I = .a
             return i ? i.f() : 0 } }
            #main { var s: S
             Swag.print(s.t()) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd const impl f()->s32 => 1 }
            struct S { a: A
             l: maybe I
             n: s32 }
            impl S { mtd const t()->s32 { let i: maybe I = .n == 0 ? .a : .l
             return i ? i.f() : 0 } }
            #main { var s: S
             Swag.print(s.t()) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd const impl f()->s32 => 1 }
            #main { var a = A{3}
             let i: I = a
             Swag.print(i.f()) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            interface I { mtd f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd const impl f()->s32 => 1 }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd impl f()->s32 { .x = 2
             return 1 } }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            struct A { x: s32 }
            impl I for A { mtd const impl f()->s32 => 1 }
            func t(p: *const A)->I => p
            func u(p: *const A)->I => deref p
            #main { var a: A
             Swag.print(t(ref a).f(), u(ref a).f()) }
            """
    let expected =
        """
            4:27 sema_err_cannot_cast_const: cannot cast from '*const A' to 'I', because it would remove the 'const' qualifier
            5:27 sema_err_cannot_cast_const: cannot cast from 'const A' to 'I', because it would remove the 'const' qualifier
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd const f()->s32 }
            func t(p: const I)->s32 => p.f()
            func u(p: const I)->I => p
            #main { }
            """
    let expected =
        """3:26 sema_err_cannot_cast_const: cannot cast from 'const I' to 'I', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { switch x { case 1: return 2
             default: Swag.require(false) }
             return 3 }
            #main { Swag.print(f(1)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { switch x { case 1: return 2
             default: Swag.assert(false) }
             return 3 }
            #main { Swag.print(f(1)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { Swag.require(false)
             return 3 }
            #main { Swag.print("a") }
            """
    let expected =
        """1:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { if x == 1 { return 2 }
             else { Swag.require(false) }
             return 3 }
            #main { Swag.print(f(1)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { switch x { case 1: return 2
             default: Swag.require(false) } }
            #main { Swag.print(f(1)) }
            """
    let expected =
        """
            1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown
            2:2 sema_note_switch_case_continues: this case can leave the switch and reach the end of the function
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { Swag.require(false) }
            #main { Swag.print("a") }
            """
    let expected =
        """
            1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown
            1:28 sema_note_function_continues: the function can reach its end from here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: #simd [4] s32 = [1, 2, 3, 4]
             let b = a + #wrap a
             Swag.print(b[1]) }
            """
    let expected =
        """2:14 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found '#simd [4] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: #simd [4] s32 = [1, 2, 3, 4]
             let b = a - #wrap a
             Swag.print(b[1]) }
            """
    let expected =
        """2:14 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found '#simd [4] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: #simd [4] s32 = [1, 2, 3, 4]
             a += #wrap a
             Swag.print(a[1]) }
            """
    let expected =
        """2:7 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found '#simd [4] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: #simd [4] s32 = [1, 2, 3, 4]
             let b = a + #wrap 2
             Swag.print(b[1]) }
            """
    let expected =
        """2:14 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found '#simd [4] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: #simd [4] f32 = [1, 2, 3, 4]
             let b = a + #wrap a
             Swag.print(b[1]) }
            """
    let expected =
        """2:14 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found '#simd [4] f32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a = 1.5
             let b = a + #wrap a
             Swag.print(b) }
            """
    let expected =
        """2:14 sema_err_modifier_only_integer: modifier '#wrap' needs an integer type, found 'f32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            using A
            namespace A { namespace M { func f()->s32 => 1 } }
            namespace M { func g()->s32 => 2 }
            #main { Swag.print(M.g()) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            namespace A { namespace M { func f()->s32 => 1 } }
            namespace V { namespace M { func g()->s32 => 2 }
             namespace N { using A
             func h()->s32 => M.f() } }
            #main { Swag.print(V.N.h()) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct B { n: s32 }
            impl B { #[Swag.Macro]
             mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
              for i in .n { #static if ptr { #inject(stmt, item = 1, index = i) }
               else { #inject(stmt, item = 2, index = i) } } } }
            struct S { b: B }
            impl S { mtd ptr()->s32 => 3
             mtd t() { for part in .b { Swag.print(part) } } }
            #main { var s: S
             s.b.n = 2
             s.t() }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            struct B { n: s32 }
            impl B { #[Swag.Macro]
             mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
              for i in .n { #static if ptr { #inject(stmt, item = 1, index = i) }
               else { #inject(stmt, item = 2, index = i) } } } }
            func t(ptr: u32) { var b = B{2}
             for part in b { Swag.print(part, ptr) } }
            #main { t(5) }
            """
    expectOutput(source, "2525")
}

#test
{
    let source =
        """
            struct B { n: s32 }
            impl B { #[Swag.Macro]
             mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
              for i in .n { #static if ptr { #inject(stmt, item = 1, index = i) }
               else { #inject(stmt, item = 2, index = i) } } } }
            struct S { b: B
             ptr: s32 }
            impl S {
             mtd t() { for part in .b { Swag.print(part) } } }
            #main { var s: S
             s.b.n = 2
             s.t() }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { let z = ptr ? 1 : 2
             return z }
            func t(ptr: u32) { Swag.print(m!{true}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { #static if ptr { return 1 }
             else { return 2 } }
            func t(ptr: u32) { Swag.print(m!{true}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { for i in 1 { #static if ptr { return 1 }
             else { return 2 } }
             return 3 }
            func t(ptr: u32) { Swag.print(m!{true}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{T}()->u64 => #sizeof(T)
            func t() { alias T = u8
             Swag.print(m!{u32}(), #sizeof(T)) }
            #main { t() }
            """
    expectOutput(source, "41")
}

#test
{
    let source =
        """
            const ptr = true
            #[Swag.Macro]
            func m()->s32 { #static if ptr { return 1 }
             else { return 2 } }
            func t(ptr: u32) { Swag.print(m(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { const q = ptr
             return q ? 1 : 2 }
            func t(ptr: u32) { Swag.print(m!{true}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { #static if ptr { return 1 }
             return 2 }
            func t() { let ptr = 5
             Swag.print(m!{true}(), ptr) }
            #main { t() }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}() { #static if ptr { Swag.print(1) } }
            func t(ptr: u32) { m!{true}()
             Swag.print(ptr) }
            #main { t(5) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}() { #assert(ptr) }
            func t(ptr: u32) { m!{true}()
             Swag.print(ptr) }
            #main { t(5) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{ptr: bool}()->s32 { let z = ptr ? 1 : 2
             return z }
            func t(ptr: u32) { Swag.print(m!{false}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "25")
}

#test
{
    let source =
        """
            func t(ptr: u32) {
             #[Swag.Macro]
             func m!{q: bool}()->s32 { let z = q ? 1 : 2
              return z + cast(s32, ptr) }
             Swag.print(m!{false}(), ptr) }
            #main { t(5) }
            """
    expectOutput(source, "75")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m!{T}(x: T)->T { let z: T = x + 1
             return z }
            func t(z: u32) { alias T = u8
             let k: T = 1
             Swag.print(m(7_s64), z, k) }
            #main { t(5) }
            """
    expectOutput(source, "851")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(count: s32, stmt: #code(index: s32, weight: s32)) { for i in count { let index = cast(s32, i)
             #inject(stmt, index = index, weight = 1) } }
            #main { m(2) #code(i, w) { Swag.print(w) } }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            struct C { count: u64 }
            impl C { mtd opCount() => me.count }
            func f(value: C) { for _ in value { Swag.print(1) } }
            #main { f(C{3}) }
            """
    expectOutput(source, "111")
}

#test
{
    let source =
        """
            struct D!{T} { a: T }
            impl D { func create!{T}()->D!{T} { var r: D!{T}
              return r } }
            #main { var a = D.create!{u32}()
             Swag.print(a.a) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct T1 { x: s32 }
            func sink(v: #move T1) { Swag.print(v.x) }
            #main { let f: func(v: #move T1) = ref sink
             var e = T1{5}
             f(e)
             f(#move e) }
            """
    expectOutput(source, "55")
}

#test
{
    let source =
        """
            #main { var m: [4] u8 = [1, 2, 3, 4]
             let v: [..] u8 = m
             let r: [..] const u8 = m
             Swag.print(v == [1_u8, 2_u8, 3_u8, 4_u8], [1_u8, 2_u8, 3_u8, 4_u8] == r) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            struct P { total: s32 }
            #[Swag.Macro]
            func m(payload: P)->s32 { let cb = func|ref payload|()->s32 { payload.total += 2
             return payload.total }
             return cb() + cb() }
            #main { Swag.print(m(P{4}))
             var q = P{4}
             Swag.print(m(q), q.total) }
            """
    expectOutput(source, "14144")
}

#test
{
    let source =
        """
            alias V = s32...
            func g!{T}(value: T, values: V)->T { Swag.print(values.count)
             return value }
            #main { Swag.print(g(5_u8, 1, 2, 3)) }
            """
    expectOutput(source, "35")
}

#test
{
    let source =
        """
            #main { let records = [ {lanes: [1_u8, 2_u8], tag: 3_u8}, {lanes: [4, 5], tag: 6} ]
             #assert(#typeof(records[1].tag) == s32)
             #assert(#typeof(records[1].lanes[0]) == u8)
             Swag.print(records[1].lanes[0]) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             for i in info.fields.count { let f = ref info.fields[i]
              Swag.print(f.offset) } }
            """
    expectOutput(source, "04")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             let n = info.fields.count
             for i in n { let f = ref info.fields[i]
              Swag.print(f.offset) } }
            """
    expectOutput(source, "04")
}

#test
{
    let source =
        """
            func f(s: maybe [..] const s32) { let n = s.count
             Swag.print(n, s[0]) }
            #main { f([1, 2]) }
            """
    let expected =
        """2:16 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { f: maybe [..] const s32 }
            func g(p: *const S) { let n = p.f.count
             Swag.print(n, p.f[0]) }
            #main { let s = S{[1, 2]}
             g(ref s) }
            """
    let expected =
        """3:16 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { f: maybe [..] const s32 }
            func g(p: *const S) { for i in p.f.count { Swag.print(p.f[i]) } }
            #main { let s = S{[1, 2]}
             g(ref s) }
            """
    let expected =
        """2:55 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             Swag.print(info.fields[0].offset) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             let q = info.fields
             Swag.print(q[0].offset) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { var info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             Swag.print(info.fields[0].offset) }
            """
    let expected =
        """3:13 sema_err_nullable_index: cannot index a 'maybe [..] const TypeField' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             Swag.print(info.methods[0].offset) }
            """
    let expected =
        """3:13 sema_err_nullable_index: cannot index a 'maybe [..] const TypeValue' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { f: maybe [..] const s32 }
            #main { let s = S{[1, 2]}
             Swag.print(s.f[1]) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct S { f: maybe [..] const s32 }
            #main { const s = S{[1, 2]}
             Swag.print(s.f[1]) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct S { f: maybe [..] const s32 }
            #main { let s = S{null}
             Swag.print(s.f[1]) }
            """
    let expected =
        """3:13 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             let p: s32 = info.fields }
            """
    let expected =
        """3:15 sema_err_cannot_cast: 'p' needs 's32', but its initial value has type 'maybe [..] const TypeField'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             for _ in 3 { Swag.print(cur.k)
              cur = find(all, 1)
              if not cur
              {
                  return
              } } }
            """
    expectOutput(source, "000")
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             while cur.k < 3 {
              cur = find(all, 1)
              if not cur
              {
                  return
              }
              cur.k += 1 }
             Swag.print(cur.k) }
            """
    let expected =
        """17:13 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             for i in 3 { Swag.print(cur.k)
              if i == 1 { continue }
              cur = find(all, 1)
              if i == 2 { break }
              if not cur
              {
                  return
              } }
             Swag.print(cur.k) }
            """
    let expected =
        """18:13 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             for _ in 3 { Swag.print(cur.k)
              cur = ref all[1] } }
            """
    expectOutput(source, "000")
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             for i in 3 { Swag.print(i, cur.k)
              cur = find(all, 1)
              if not cur
              {
                  return
              } }
             Swag.print(cur.k) }
            """
    let expected =
        """16:13 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32 }
            func find(all: [..] W, i: s32)->maybe *W { if i > 5 { return null }
             return ref all[0] }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             for i in 3 { if i == 7 { break }
              Swag.print(i, cur.k)
              cur = find(all, 1)
              if not cur
              {
                  return
              } }
             Swag.print(cur.k) }
            """
    let expected =
        """17:13 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { n: maybe *W, k: s32 }
            #main { var a, b: W
             a.n = ref b
             var cur = a.n
             while cur { cur.k = 2
              cur = cur.n }
             Swag.print(b.k) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct W { n: maybe *W, k: s32 }
            #main { var a, b: W
             a.n = ref b
             let p = ref a
             if not p.n
             {
                 return
             }
             for _ in 2 { Swag.print(p.n.k)
              p.n = b.n
              if not p.n
              {
                  return
              } } }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct W { n: maybe *W, k: s32 }
            #main { var a, b: W
             a.n = ref b
             let p = ref a
             let q = p.n orelse p
             var z = p.n
             for _ in 2 { let c = z orelse q
              Swag.print(c.k)
              z = null } }
            """
    expectOutput(source, "00")
}

#test
{
    let source =
        """
            struct W { n: maybe *W, k: s32 }
            #main { var a, b: W
             a.n = ref b
             var z = a.n
             with a { if not z
             {
                 return
             }
              .k = 2 }
             Swag.print(z.k) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { .k = 2
              .s!.n = 4 }
             r.s!.n = 5
             Swag.print(s.n) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             r.s!.n = 4
             r.s!.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """8:2 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             r.s!.n = 4
             with r { .k = 2 }
             r.s!.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """9:2 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { .s!.n = 4 }
             r.s!.n = 5
             Swag.print(s.n) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { .s!.n = 4 }
             r.s.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """8:2 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { .s!.n = 4
              .s!.n = 6 }
             Swag.print(s.n) }
            """
    let expected =
        """8:3 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             r.s!.n = 4
             r.k = 3
             r.s!.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """9:2 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act() { .k = 1 } }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             r.s!.n = 4
             r.act()
             r.s!.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """10:2 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             r.s!.n = 4
             with r { .s!.n = 5 }
             Swag.print(s.n) }
            """
    let expected =
        """8:11 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act(s: *S) { if not .s { .s = s
               let f = func|editor = me|()->s32 => editor.s!.n
               Swag.print(f()) } } }
            #main { var s: S
             var w: W
             w.act(ref s) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act() { if .s {
               let f = func|editor = me|()->s32 => editor.s!.n
               Swag.print(f()) } } }
            #main { var s: S
             var w: W
             w.s = ref s
             w.act() }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act() { if .s {
               let f = func|editor = me|()->s32 => editor.s.n
               Swag.print(f()) } } }
            #main { var s: S
             var w: W
             w.s = ref s
             w.act() }
            """
    let expected =
        """4:40 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act() { if .s {
               let f = func|me|()->s32 => me.s!.n
               Swag.print(f()) } } }
            #main { var s: S
             var w: W
             w.s = ref s
             w.act() }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            impl W { mtd act() { if .s { let e = me
               Swag.print(e.s!.n) } } }
            #main { var s: S
             var w: W
             w.s = ref s
             w.act() }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { if not .s
             {
                 return
             }
              .s.n = 4 }
             r.s.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """12:2 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { r.s!.n = 4 }
             r.s.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """8:2 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             let r = ref w
             with r { .s = ref s }
             r.s.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """7:2 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             with var w: W { .s = ref s
              .s.n = 3 }
             w.s.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """6:2 sema_err_nullable_member_access: member access through 'maybe *S' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             let r = ref w
             with r { .s!.n = 4 }
             with r { .s!.n = 5 }
             Swag.print(s.n) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct W { s: maybe *S, k: s32 }
            #main { var s: S
             var w: W
             w.s = ref s
             w.s!.n = 5
             let r = ref w
             r.s!.n = 5
             Swag.print(s.n) }
            """
    let expected =
        """6:2 sema_err_notnull_already_proven: '!' asserts a value of type '*S' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { on: bool
             f: maybe func||()->bool }
            struct W { b: maybe *B, k: s32 }
            func make(b: *B)->*B => b
            impl W { mtd act(b: *B) { if not .b { with .b = make(b) { .on = true
               .f = func|editor = me|()->bool { return editor.b!.on } } }
               if let x = .b { Swag.print(x.f!()) } } }
            #main { var b: B
             var w: W
             w.act(ref b) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            func each(n: s32) { for i in n { Swag.print(1) } }
            #main { each(2) }
            """
    let expected =
        """1:25 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct L { n: s32 }
            impl L { #[Swag.Macro]
             mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) { for i in .n { #inject(stmt, item = i, index = i) } } }
            #main { let l = L{2}
             for x in l { Swag.print(1) }
             for x, y in l { Swag.print(x) } }
            """
    let expected =
        """
            5:6 sema_err_unused_variable: unused variable 'x'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            6:9 sema_err_unused_variable: unused variable 'y'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code(a, b: s32)) { #inject(stmt, a = 1, b = 2) }
            #main { m() #code(i, w) { Swag.print(1) } }
            """
    let expected =
        """
            3:19 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            3:22 sema_err_unused_variable: unused variable 'w'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code(a, b: s32)) { #inject(stmt, a = 1, b = 2) }
            #main { m() #code(i, w) { Swag.print(w) } }
            """
    let expected =
        """3:19 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code(a, b: s32)) { for i in 2 { let a = cast(s32, i)
              #inject(stmt, a = a, b = 2) } }
            #main { m() #code(i, w) { Swag.print(w) } }
            """
    expectOutput(source, "22")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code(a, b: s32)) { let i = 2
              #inject(stmt, a = i, b = 2) }
            #main { m() #code(q, w) { Swag.print(w) } }
            """
    let expected =
        """4:19 sema_err_unused_variable: unused variable 'q'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code(a, b: s32)) { let i = 2_s32
              #inject(stmt, a = i, b = i + 1) }
            #main { var k = 1
             m() #code(q, w) { k += w }
             Swag.print(k) }
            """
    let expected =
        """5:12 sema_err_unused_variable: unused variable 'q'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             #assert(info.fields.count == 2)
             Swag.print(1) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             const F = info.fields
             Swag.print(F![0].offset) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { const info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             #assert(info.fields.count == 2)
             Swag.print(info.fields[1].offset) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { const F = cast(*const Swag.TypeInfoStruct, #typeof(S)).fields
             Swag.print(F[1].offset) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             var i = 1
             let f = ref info.fields[i]
             Swag.print(f.offset) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
             var i = 1
             let f = ref (unwrap info.fields)[i]
             Swag.print(f.offset) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func m(values: s32...)->s32 { return values[0] + values[1] }
            #main { Swag.print(m(10, 20)) }
            """
    expectOutput(source, "30")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(values: s32...)->u64 => values.count
            func f(values: s32...)->u64 { return m(values) + m(values[0], 2, 3) }
            #main { Swag.print(f(4, 5)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func m(values: s32...)->s32 { let cb = func|values|()->s32 { return values[0] + values[1] }
             return cb() }
            #main { Swag.print(m(10, 20)) }
            """
    expectOutput(source, "30")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(values: string..., stmt: #code) { #inject(stmt)
             Swag.print(values.count) }
            #main { Swag.print(1) }
            """
    let expected =
        """2:8 sema_err_variadic_not_last: variadic parameter 'values' is followed by parameter 'stmt'; [help] move 'values' to the end of the parameter list"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(values: s32...) { Swag.print(values[0]) }
            #main { m("a", 2) }
            """
    let expected =
        """3:11 sema_err_cannot_cast: argument 1 for call to 'm' has type 'string', but parameter 'values' needs 's32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum T: maybe string { A = "active", B = "idle" }
            func f(s: T)->bool { switch s {
             case .A, .B: return true }
             return false }
            #main { Swag.print(f(.A), f(.B)) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            enum N: u8 { A = 1, B = 2 }
            func f(s: N)->bool { switch s {
             case .A, .B: return true }
             return false }
            #main { Swag.print(f(.A), f(.B))
             var z = cast #bit(N, 0_u8)
             Swag.print(f(z)) }
            """
    expectOutput(source, "truetruefalse")
}

#test
{
    let source =
        """
            enum T: maybe string { A = "active", B = "idle" }
            func f(s: T)->bool { switch s {
             case .A, .B: return true }
             return false }
            #main { var z: T
             Swag.memset(ref z, 0, #sizeof(z))
             Swag.print(f(z)) }
            """
    expectOutput(source, "false")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var q = S{4}
             var v: maybe I = cast(I, ref q)
             let b = Swag.makeAny(ref v, #typeof(v))
             let s = expect cast(I, b)
             Swag.print(s.a(), b is I) }
            """
    expectOutput(source, "4true")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            alias K = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var q = S{4}
             var v: maybe K = cast(I, ref q)
             let b = Swag.makeAny(ref v, #typeof(v))
             let s = expect cast(K, b)
             Swag.print(s.a(), b is I) }
            """
    expectOutput(source, "4true")
}

#test
{
    let source =
        """
            #main { var v: maybe string = "abc"
             let b = Swag.makeAny(ref v, #typeof(v))
             Swag.print(b is string, b is maybe string) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            #main { var v: string = "abc"
             let b = Swag.makeAny(ref v, #typeof(v))
             Swag.print(b is string, b is maybe string) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            #main { var n = 4
             var v: maybe *s32 = null
             let b = Swag.makeAny(ref v, #typeof(v))
             discard n
             Swag.print(b is *s32, b is maybe *s32) }
            """
    expectOutput(source, "falsetrue")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            alias K = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var q = S{4}
             var v = cast(maybe K, cast(I, ref q))
             let b = Swag.makeAny(ref v, #typeof(v))
             let s = expect cast(K, b)
             Swag.print(s.a(), b is I) }
            """
    expectOutput(source, "4true")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            alias K = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var q = S{4}
             let v = cast(maybe const K, cast(I, ref q))
             let b = Swag.makeAny(ref v, #typeof(v))
             let s = expect cast(const K, b)
             Swag.print(s.a(), b is I) }
            """
    expectOutput(source, "4true")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            #[Swag.Strict]
            alias K = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var q = S{4}
             var v = cast(maybe K, cast(I, ref q))
             let b = Swag.makeAny(ref v, #typeof(v))
             let s = expect cast(K, b)
             Swag.print(cast(I, s).a()) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            func f(a: maybe O) { Swag.print(#typeof(a).name, #typeof(a).fullname, #typeof(a) == #type maybe O, #typeof(a) == #type maybe *s32, #type maybe O == #type O) }
            #main { f(null) }
            """
    expectOutput(source, "maybe *s32maybe *s32truetruefalse")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            func f(a: maybe O) { if a { let b: O = a
              Swag.print(deref b) } }
            #main { var n = 5
             f(cast(O, ref n)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            func f(a: maybe O) { if a { Swag.print(deref a) } }
            #main { var n = 5
             f(ref n) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            func f(a: maybe *s32) { if a { Swag.print(deref a) } }
            #main { var n = 5
             f(cast(O, ref n)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            func f(a: maybe O) { let c: maybe *s32 = a
              if c { Swag.print(deref c) } }
            #main { var n = 5
             f(cast(O, ref n)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = string
            func f(a: maybe O) { if a { let b: O = a
              Swag.print(cast(string, b), #typeof(a).name) } }
            #main { f(cast(O, "abc")) }
            """
    expectOutput(source, "abcmaybe string")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = string
            func f(a: maybe O) { let b: string = a orelse "x"
              Swag.print(b) }
            #main { f(cast(O, "abc")) }
            """
    expectOutput(source, "abc")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = string
            func f(a: maybe O) { Swag.print(#typeof(a) == #type maybe string) }
            #main { f("abc") }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            #main { var n = 5
             var v: *s32 = ref n
             let b: any = v
             let s = expect cast(O, b)
             Swag.print(deref s, b is O) }
            """
    expectOutput(source, "5false")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = *s32
            #main { var n = 5
             let p: *s32 = ref n
             let b: O = p
             Swag.print(deref b) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            #[Swag.Strict]
            alias O = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var s = S{2}
             var v: I = cast(I, ref s)
             let b = Swag.makeAny(ref v, #typeof(v))
             let c = expect cast(O, b)
             Swag.print(cast(I, c).a(), b is O) }
            """
    expectOutput(source, "2true")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            #[Swag.Strict]
            alias O = I
            struct S { x: s32 }
            impl I for S { mtd const impl a()->s32 => .x }
            #main { var s = S{2}
             let b: any = s
             let c = expect cast(const O, b)
             Swag.print(cast(const I, c).a(), b is O) }
            """
    expectOutput(source, "2true")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = string
            #main { let p: string = "abc"
             let b: O = p
             Swag.print(cast(string, b)) }
            """
    expectOutput(source, "abc")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias O = string
            func f(a: maybe string) { if a { let b: O = a
              Swag.print(cast(string, b)) } }
            #main { f("abc") }
            """
    expectOutput(source, "abc")
}

#test
{
    let source =
        """
            struct W { k: s32, id: s32 }
            impl W { func find(all: [..] W, id: s32)->maybe *W { for ref e in all where e.id == id { return e }
                return null } }
            #main
            {
                var all: [3] W
                all[1].id = 1
                all[2].id = 2
                var cur = W.find(all, 0)
                if not cur
                {
                    return
                }
                for i in 1 to 2
                {
                    cur = W.find(all, cur.id + 1)
                    if not cur
                    {
                        return
                    }
                }
                Swag.print(cur.id, "\\n")
            }
            """
    let expected =
        """22:16 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32, id: s32 }
            func find(all: [..] W, id: s32)->maybe *W { for ref e in all where e.id == id { return e }
                return null }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             var i = 0
             for _ in i < 3 { i += 1
               Swag.print(cur.id) }
             Swag.print(cur.id, "\\n") }
            """
    let expected =
        """11:11 sema_err_invalid_countof_type: '.count' does not support values of type 'bool'; [help] use an array, slice, string, enum, or unsigned integer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { k: s32, id: s32 }
            func find(all: [..] W, id: s32)->maybe *W { for ref e in all where e.id == id { return e }
                return null }
            #main { var all: [3] W
             var cur = find(all, 0)
             if not cur
             {
                 return
             }
             var i = 0
             for _ in i < 3 { i += 1
               Swag.print(cur.id)
               cur = find(all, 0)
               if i == 2 { break }
               if not cur
               {
                   return
               } }
             Swag.print(cur.id, "\\n") }
            """
    let expected =
        """11:11 sema_err_invalid_countof_type: '.count' does not support values of type 'bool'; [help] use an array, slice, string, enum, or unsigned integer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = (1, 2)
             let b: bool = a }
            """
    let expected =
        """2:16 sema_err_cannot_cast: 'b' needs 'bool', but its initial value has type '(s32, s32)'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { let t = (1, 2)
             let a: R = t
             Swag.print(a.x) }
            """
    let expected =
        """3:13 sema_err_cannot_cast: 'a' needs 'R', but its initial value has type '(s32, s32)'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let t = (1, 2)
             let a: struct {x, y: s32} = t
             Swag.print(a.x) }
            """
    let expected =
        """2:30 sema_err_cannot_cast: 'a' needs '{x: s32, y: s32}', but its initial value has type '(s32, s32)'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { let r: R = {1, 2}
             Swag.print(r.x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { let r: R = {y: 1, x: 2}
             Swag.print(r.x) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { let t = {y: 1, x: 2}
             let r: R = t
             Swag.print(r.x) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            func f()->R { return {1, 2} }
            #main { Swag.print(f().x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            func f()->[1] R { return [{1, 2}] }
            #main { Swag.print(f()[0].x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { let a: (s64, u8) = (1, 2)
             Swag.print(a.item1) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            #main { let (a, b) = (1, 2)
             var c, d: s32
             destructure (c, d) = (1, 2)
             Swag.print(a, b, c, d) }
            """
    expectOutput(source, "1212")
}

#test
{
    let source =
        """
            #[Swag.Pack(1)]
            struct P { a: u8 = 3, s: string = "abc" }
            var g: P
            var h: [3] P
            #main { var p: P
             let q = [P{}, P{s: "de"}]
             Swag.print(g.s, p.s, h[2].s, q[1].s, q[0].s, #sizeof(P)) }
            """
    expectOutput(source, "abcabcabcdeabc17")
}

#test
{
    let source =
        """
            #[Swag.Pack(1)]
            struct P { a: u8 = 3, s: string = "abc" }
            struct Q { z: u8, p: P }
            const C = Q{p: P{s: "xyz"}}
            #main { const D = #run C.p
             var c = C
             c.z = 1
             Swag.print(C.p.s, c.p.s, D.s) }
            """
    expectOutput(source, "xyzxyzxyz")
}

#test
{
    let source =
        """
            #[Swag.DynCast, Swag.Pack(1)]
            struct P { a: u8 = 7 }
            var g: P
            var h: [3] P
            #main { var p: P
             Swag.print(#sizeof(P), #alignof(P), cast(maybe *P, ref p) == ref p, ref g is P, ref h[1] is P, h[2].a) }
            """
    expectOutput(source, "91truetruetrue7")
}

#test
{
    let source =
        """
            #[Swag.DynCast, Swag.Pack(1)]
            struct P { a: u8 = 7 }
            struct Q { using p: P, b: u8 }
            const C = Q{b: 3}
            var g: Q
            #main { var q = C
             let r: *P = ref q.p
             let s: *P = ref g.p
             Swag.print(r is Q, s is Q, #sizeof(Q), q.b) }
            """
    expectOutput(source, "truetrue103")
}

#test
{
    let source =
        """
            #[Swag.Pack(1)]
            union U { a: [9] u8, s: string }
            struct Q { z: u8, u: U = U{s: "abc"} }
            #main { let q = Q{}
             Swag.print(q.u.s) }
            """
    expectOutput(source, "abc")
}

#test
{
    let source =
        """
            struct D!{T} { v: T, n: u64 }
            impl D { func create!{U}(x: U)->D!{U} => D!{U}{v: x, n: 2} }
            #main { let d = D.create!{u8}(5)
             Swag.print(d.v, #typeof(d).name) }
            """
    expectOutput(source, "5D!{u8}")
}

#test
{
    let source =
        """
            struct D!{T} { v: T, n: u64 }
            impl D { func size()->u64 => #sizeof(T) }
            #main { Swag.print(D!{u32}.size()) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct D!{T} { v: T, n: u64 }
            impl D { func create!{T}(x: T)->D!{T} => D!{T}{v: x, n: 2} }
            #main { let d = D.create!{u8}(5)
             let e = D.create(6_u16)
             Swag.print(d.v, #typeof(d).name, #typeof(e).name) }
            """
    expectOutput(source, "5D!{u8}D!{u16}")
}

#test
{
    let source =
        """
            #main { var data: [2] u8 = [1, 2]
             let mutable = assume cast([..] u8, data) }
            """
    let expected =
        """2:6 sema_err_unused_variable: unused variable 'mutable'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let u = 5
             let z: string = 4 }
            """
    let expected =
        """2:18 sema_err_cannot_cast: 'z' needs 'string', but its initial value has type 'integer'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let z: string = 4
             let u = 5 }
            """
    let expected =
        """1:25 sema_err_cannot_cast: 'z' needs 'string', but its initial value has type 'integer'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var v = 0
             switch v { case 0: if true { fallthrough
                 var a = 1 } case 1: break } }
            """
    let expected =
        """2:31 sema_err_fallthrough_not_last_stmt: 'fallthrough' is not the last statement of a switch case; [help] move 'fallthrough' to the end of the case"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f() { let u = 5 }
            func g() { let z: string = 4 }
            #main { f()
                g() }
            """
    let expected =
        """
            1:16 sema_err_unused_variable: unused variable 'u'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            2:28 sema_err_cannot_cast: 'z' needs 'string', but its initial value has type 'integer'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f() { let u = 5
             unknown() }
            #main { f() }
            """
    let expected =
        """2:2 sema_err_unknown_symbol: unknown name 'unknown'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let t: [..] u8 = null
             let b = Swag.makeAny(ref t, #type [..] u8)
             let c = assume cast([..] u8, b)
             Swag.print(c.count) }
            """
    let expected =
        """1:26 sema_err_cannot_cast: 't' needs '[..] u8', but its initial value has type 'null'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var a: func(void...) = null
            #main { }
            """
    let expected =
        """1:13 sema_err_bad_variadic_element_type: type 'void' cannot be used as a typed variadic element; [help] use a storable element type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var R = 3
            var b: func(v: s32 = R)->s32 = null
            #main { }
            """
    let expected =
        """2:22 sema_err_expr_not_const: expression needs a compile-time value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var R = 3
            #main { let f: func(v: s32 = R)->s32 = null
                discard f }
            """
    let expected =
        """2:30 sema_err_expr_not_const: expression needs a compile-time value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: void...) {}
            #main { }
            """
    let expected =
        """1:11 sema_err_bad_variadic_element_type: type 'void' cannot be used as a typed variadic element; [help] use a storable element type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func e()->s32 { scope(Done) { for _ in 0 { break to Done }
             var x = 2
             return x } }
            #main { Swag.print(e()) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func e()->s32 { scope(Done) { while false { break to Done }
             var x = 2
             return x } }
            #main { Swag.print(e()) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func e(v: [..] const s32)->s32 { scope(Done) { for x in v where false { discard x
                break to Done }
             var x = 2
             return x } }
            #main { Swag.print(e([1])) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            func tf(value: const any)->s32
            { switch value { case bool: return 1
                default: fallthrough
                case s32: return 2 } }
            #main { }
            """
    let expected =
        """
            1:28 sema_err_missing_return: function 'tf' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown
            3:14 sema_note_function_continues: the function can reach its end from here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func tf(value: maybe *s32, f: bool)->s32
            { switch { default: if f { fallthrough } else { return 1 }
            case let item = value: return deref item } }
            #main { }
            """
    let expected =
        """
            1:38 sema_err_missing_return: function 'tf' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown
            2:28 sema_note_function_continues: the function can reach its end from here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func d(a: s32, b: s32 = a + 1)->s32 { return a + b }
            #main { }
            """
    let expected =
        """
            1:25 sema_err_expr_not_const: expression needs a compile-time value
            1:25 sema_note_not_constant: 'a' is not a compile-time constant (it is a parameter)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func h(a: s32, v: void...) {}
            #main { }
            """
    let expected =
        """1:19 sema_err_bad_variadic_element_type: type 'void' cannot be used as a typed variadic element; [help] use a storable element type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A: string = #run { var b: [3] u8 = [65, 66, 67]
                return Swag.makeString(ref b[0], 3) }
            #main { Swag.print(A) }
            """
    expectOutput(source, "ABC")
}

#test
{
    let source =
        """
            const A: [..] const s32 = #run { let b = [65, 66, 67]
                return b }
            #main { Swag.print(A[1]) }
            """
    expectOutput(source, "66")
}

#test
{
    let source =
        """
            const A: [..] const s32 = #run { let b = [65, 66, 67]
                return b[0 until 2] }
            #main { Swag.print(A[1]) }
            """
    expectOutput(source, "66")
}

#test
{
    let source =
        """
            func f()->[..] const s32 { let b = [65, 66, 67]
                return b }
            const A: [..] const s32 = #run f()
            #main { Swag.print(A[1]) }
            """
    expectOutput(source, "66")
}

#test
{
    let source =
        """
            const a = 4
            func d(a: s32, b: s32 = a + 1)->s32 { return a + b }
            #main { Swag.print(d(3)) }
            """
    let expected =
        """
            2:25 sema_err_expr_not_const: expression needs a compile-time value
            2:25 sema_note_not_constant: 'a' is not a compile-time constant (it is a parameter)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func d(a: s32, b = a + 1)->s32 { return a + b }
            #main { Swag.print(d(3)) }
            """
    let expected =
        """
            1:20 sema_err_expr_not_const: expression needs a compile-time value
            1:20 sema_note_not_constant: 'a' is not a compile-time constant (it is a parameter)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func d(a: s32, b = a + 1)->s32 { return a + b }
            #main { }
            """
    let expected =
        """
            1:20 sema_err_expr_not_const: expression needs a compile-time value
            1:20 sema_note_not_constant: 'a' is not a compile-time constant (it is a parameter)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var R = 2
            func f(a: s32)->s32 { return a + R }
            #main { const Y = #run f(40)
             Swag.print(Y) }
            """
    expectOutput(source, "42")
}

#test
{
    let source =
        """
            var R = 2
            #[Swag.ConstExpr]
            func f(a: s32)->s32 { return a + R }
            #main { const Y = f(40)
             Swag.print(Y) }
            """
    expectOutput(source, "42")
}

#test
{
    let source =
        """
            var R: [3] s32
            func f(a: s32)->s32 { return a + cast(s32, R.count) }
            #main { const Y = f(40)
             Swag.print(Y) }
            """
    expectOutput(source, "43")
}

#test
{
    let source =
        """
            const N: u8 = 3
            #main { let k = 3
                         for r in 2_u8 to 3_s8 { Swag.print(#typeof(r).name, " ") }
                         for r in 2_u8 to 3_s16 { Swag.print(#typeof(r).name, " ") }
                         for r in N to 3_s8 { Swag.print(#typeof(r).name, " ") }
                         for r in N to k { Swag.print(#typeof(r).name, " ") }
                         for r in 3_s16 to k { Swag.print(#typeof(r).name, " ") } }
            """
    expectOutput(source, "s16 s16 s16 s16 s8 s32 s32 ")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #[Swag.Mixin]
            func d() { const Id = #run b()
             mtd const twice()->s32 => .x * 2
             func five()->s32 => 5 }
            impl S { d() }
            func b()->s32 => 42
            #main { let s = S{4}
             Swag.print(S.Id, s.twice(), S.five()) }
            """
    expectOutput(source, "4285")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func d() { const Id = 6
             func g()->s32 => Id }
            d()
            #main { Swag.print(g()) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { unknown() }
            #main { }
            """
    let expected =
        """2:10 sema_err_unknown_symbol: unknown name 'unknown'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct M {}
            #main { discard #typeof(M) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct M {}
            #main { discard M }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """#main { discard s32 }"""
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let x = 1
             discard #typeof(x) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            namespace N { }
            #main { discard N }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { var v: R
             var p: *R = ref v
             var o: R = {4, 5}
             p = o
             o.x = 6
             Swag.print(v.x, p.x) }
            """
    expectOutput(source, "06")
}

#test
{
    let source =
        """
            struct R { x, y: s32 }
            #main { let o: R = {4, 5}
             var p: *const R = o
             Swag.print(p.x) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct W { c: [2] maybe *W, n: u64 }
            #main { var a: W
                var w = ref a
             var v: maybe *W = w
             if a.n == 9 { v = null }
             if v
             {
              for i in 2 { if v.n > 5 { v = null
                  break }
               v = v!.c[i] orelse ref a }
              if v { Swag.print("yes") }
             } }
            """
    expectOutput(source, "yes")
}

#test
{
    let source =
        """
            struct W { c: [2] *W, n: u64 }
            func f(a: *W, idx: [..] const u64)
            { var v: maybe *W = a
              for i in idx { if i >= v.n { v = null
                  break }
               v = v!.c[i] }
              if v { Swag.print("yes") }
             }
            #main { }
            """
    let expected =
        """4:26 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { c: [2] *W, n: u64 }
            func f(a: maybe *W, idx: [..] const u64)
            { var v = a
              for i in idx { if i >= v.n { v = null
                  break }
               v = v!.c[i] }
              if v { Swag.print("yes") }
             }
            #main { }
            """
    let expected =
        """4:26 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct W { c: [2] maybe *W, n: u64 }
            func f(a: maybe *W, idx: [..] const u64)
            { if not a
            {
                return
            }
              var v = a
              for i in idx { if i >= v.n { v = null
                  break }
               v = v!.c[i] }
              if v { Swag.print("yes") }
             }
            #main { }
            """
    let expected =
        """8:26 sema_err_nullable_member_access: member access through 'maybe *W' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { sig: maybe func||()->s32, n: s32 }
            struct E { link: maybe *B }
            func make(b: *B)->*B => b
            impl E {
             mtd up(b: *B)
             {
              if not .link and b.n == 3
              {
               with .link = make(b)
               {
                 .n = 4
                 .sig = func|editor = me|()->s32 { return editor.link!.n }
               }
              }
             }
            }
            #main { var b = B{n: 3}
             var e: E
             e.up(ref b)
             Swag.print(b.sig!(), "\\n") }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            struct B { n: s32 }
            struct E { link: maybe *B, o: s32 }
            func open(e: *E, b: *B)
            {
              if e.link { e.link!.n = 5 }
            }
            #main { }
            """
    let expected =
        """5:15 sema_err_notnull_already_proven: '!' asserts a value of type '*B' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func open(shared: maybe *Src, d: *Dev)->Src
            {
                var result: #returntype
                if let existing = shared
                { result.device = existing.device
                    discard (unwrap result.device).n }
                else
                { result.device = d }
                let device = unwrap result.device
                device.n += 1
                return result
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func open(shared: bool, d: *Dev)
            {
                var result: Src
                if shared
                { fill(ref result.device, d)
                    discard (unwrap result.device).n }
                else
                { fill(ref result.device, d)
                    let device = unwrap result.device
                    discard device.n }
                let device = unwrap result.device
                device.n += 1
            }
            #main { }
            """
    let expected =
        """14:25 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func open(shared: bool, d: *Dev)
            {
                var result: Src
                fill(ref result.device, d)
                if shared { Swag.print(1) }
                discard (unwrap result.device).n
                let device = unwrap result.device
                device.n += 1
            }
            #main { }
            """
    let expected =
        """10:25 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func open(shared: bool, d: *Dev)
            {
                var result: Src
                if shared
                { fill(ref result.device, d)
                    let device = unwrap result.device
                    discard device.n }
                else
                { fill(ref result.device, d)
                    let device = unwrap result.device
                    discard device.n }
                let device = unwrap result.device
                device.n += 1
            }
            #main { }
            """
    let expected =
        """15:25 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func open(shared: bool, d: *Dev)
            {
                var result: Src
                if shared
                { fill(ref result.device, d)
                    discard (unwrap result.device).n }
                else
                { result.device = d }
                let device = unwrap result.device
                device.n += 1
            }
            #main { }
            """
    let expected =
        """12:25 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            func open(shared: bool, d: maybe *Dev)
            {
                if shared
                { let u = unwrap d
                  discard u.n }
                else
                { let u = unwrap d
                  discard u.n }
                let device = unwrap d
                device.n += 1
            }
            #main { }
            """
    let expected =
        """10:25 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(s: bool, e: *Src, d: *Dev)
            {
             var r: Src
             if s {
              let x = e
              r.device = x.device
              use(unwrap r.device) }
             else {
              r.device = d }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """17:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(s: bool, e: *Src, d: *Dev)
            {
             var r: Src
             if s {
              let x = e.device
              r.device = x
              use(unwrap r.device) }
             else {
              r.device = d }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """17:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(s: bool, e: *Src, d: *Dev)
            {
             var r: Src
             if let x = e.device {
              r.device = x }
             else {
              r.device = d }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """8:11 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(e: maybe *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              r.device = x.device
              use(unwrap r.device) }
             else {
              r.device = d }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(s: bool, e: *Src, d: *Dev)
            {
             var r: Src
             if s {
              var x = e
              r.device = x.device
              use(unwrap r.device) }
             else {
              r.device = d }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """17:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(s: bool, e: *Src, d: *Dev)
            {
             var r: Src
             for i in 2 {
              let x = e
              r.device = x.device
              use(unwrap r.device)
              Swag.print(i) }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """
            8:11 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'
            8:29 sema_err_unused_parameter: unused parameter 'd'; [help] name it '_', or keep the name with 'discard d'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap r.device)
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              .device = d
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             let r = mk(d)
             with r
             {
              use(unwrap r.device)
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             let r = mk(d)
             use(unwrap r.device)
             r.go()
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """13:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             let r = mk(d)
             use(unwrap r.device)
             with r {
              .go()
             }
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """15:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             let r = mk(d)
             use(unwrap r.device)
             with r {
              .device = null
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap r.device)
              .go()
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap r.device)
             }
             r.go()
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap .device)
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap r.device)
             }
             let f = func|r|() => r.go()
             f()
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              use(unwrap r.device)
             }
             with r {
              .go()
              .other = null
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             with let r = mk(d)
             {
              r.device!.n = 3
             }
             use(unwrap r.device)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            var G: Src
            func mk(d: *Dev)->*Src { G.device = d
             return ref G }
            func use(d: *Dev) { d.n += 1 }
            impl Src { mtd go() { .other = null } }
            func open(d: *Dev)
            {
             let r = mk(d)
             r.device!.n = 3
             use(unwrap r.device)
            }
            #main { }
            """
    let expected =
        """12:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              fill(ref r.device, d)
              use(unwrap r.device)
              use(x.device orelse d) }
             else {
              r.device = d }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              r.device = m
              use(unwrap r.device)
              use(x.device orelse d) }
             else {
              r.device = d }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              r.device = d
              use(x.device orelse d) }
             else {
              r.device = d }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = m {
              r.device = o.device
              use(unwrap r.device)
              use(x) }
             else {
              r.device = d }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if e {
              r.device = m
              use(unwrap r.device) }
             else {
              r.device = d }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    let expected =
        """13:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              use(unwrap r.device)
              use(x.device orelse d) }
             else {
              use(unwrap r.device) }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              if not r.device
              {
                  return
              }
              use(x.device orelse d) }
             else {
              use(unwrap r.device) }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             r.device = d
             if let x = e {
              use(x.device orelse d) }
             else {
              use(d) }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    let expected =
        """13:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              use(x.device orelse d)
              return
             }
             r.device = d
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    let expected =
        """13:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              r.device = d
              use(x.device orelse d)
             }
             else
             {
                 return
             }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              r.device = d
              use(x.device orelse d)
             }
             else { r.device = d
             return
             }
             use(unwrap r.device)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if e {
              use(unwrap m) }
             else {
              use(unwrap m) }
             use(unwrap m)
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    let expected =
        """12:13 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*Dev' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Dev { n: s32 }
            struct Src { device, other: maybe *Dev }
            func fill(p: *maybe *Dev, d: *Dev) { deref p = d }
            func use(d: *Dev) { d.n += 1 }
            func open(e: maybe *Src, m: maybe *Dev, o: *Src, d: *Dev)
            {
             var r: Src
             if let x = e {
              use(unwrap r.device)
              use(x.device orelse d) }
             else {
              r.device = d }
             if r.device { use(d) }
             if e { use(d) }
             if m { use(d) }
             if o.device { use(d) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func use(d: s32) { Swag.print(d) }
            func g()->maybe *s32 => null
            #main {
             var u: s32 = undefined
             if let x = g() { u = deref x } else { u = 2 }
             use(u) }
            """
    let expected =
        """4:15 sema_err_unknown_symbol: unknown name 'undefined'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func use(d: s32) { Swag.print(d) }
            func g()->maybe *s32 => null
            #main {
             var u: s32 = undefined
             if let x = g() { u = deref x }
             use(u) }
            """
    let expected =
        """4:15 sema_err_unknown_symbol: unknown name 'undefined'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct T { x: s32 }
            func sink(v: #move T) { Swag.print(v.x, ";") }
            #main {
             let f: func(v: #move T) = ref sink
             var e = T{5}
             f(e)
             f(#move e)
             f(T{7}) }
            """
    expectOutput(source, "5;5;7;")
}

#test
{
    let source =
        """
            struct P { t: s32 }
            #[Swag.Macro]
            func m(p: P)->s32
            {
                let cb = func|ref p|()->s32 { p.t += 2
                    return p.t }
                let a = cb()
                return a * 10 + cb()
            }
            #main { Swag.print(m(P{40}))
             var q = P{1}
             Swag.print(";", m(q), ";", q.t) }
            """
    expectOutput(source, "464;35;1")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(n: s32, stmt: #code(index: s32, w: s32)) { for i in n { let index = cast(s32, i)
             #inject(stmt, index = index, w = 2) } }
            #main { rep(4) #code(i, w) { Swag.print(w) } }
            """
    expectOutput(source, "2222")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(stmt: #code(index: s32, w: s32)) { #inject(stmt, index = 1, w = 2) }
            #main { rep() #code(i, w) { Swag.print(w) } }
            """
    let expected =
        """3:21 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(stmt: #code(index: s32, w: s32)) { #inject(stmt, index = 1, w = 2) }
            #main { rep() #code(i, w) { Swag.print(i) } }
            """
    let expected =
        """3:24 sema_err_unused_variable: unused variable 'w'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(stmt: #code(w: s32)) { #inject(stmt, w = 2) }
            #main { rep() #code(w) { Swag.print("a") } }
            """
    let expected =
        """3:21 sema_err_unused_variable: unused variable 'w'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct T { x: s32 }
            func ap(f: func(v: #move T), t: #move T) { f(#move t) }
            #main {
             ap(func(v) { Swag.print(v.x) }, T{3})
             ap(func(v: #move T) { Swag.print(v.x + 1) }, T{3}) }
            """
    expectOutput(source, "34")
}

#test
{
    let source =
        """
            struct T { x: s32 }
            #main {
             let f = func(v: #move T) { Swag.print(v.x) }
             Swag.print(#typeof(f).name)
             f(T{2}) }
            """
    expectOutput(source, "func(v: #move T)2")
}

#test
{
    let source =
        """
            struct T { x: s32 }
            struct S { cb: maybe func||(#move T) }
            #main {
             var s: S
             var k = 5
             s.cb = func|k|(v) { Swag.print(v.x + k) }
             let t = T{2}
             s.cb!(t) }
            """
    let expected =
        """8:2 sema_err_notnull_already_proven: '!' asserts a value of type 'func||(#move T)' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(p: s32)->s32
            {
                let cb = func|ref p|()->s32 { p += 2
                    return p }
                return cb()
            }
            #main { Swag.print(m(40))
             var k = 3
             Swag.print(m(k), k) }
            """
    expectOutput(source, "4253")
}

#test
{
    let source =
        """
            struct P { t: s32 }
            #[Swag.Macro]
            func m(p: P)->s32
            {
                let cb = func|ref p|()->s32 { return p.t }
                return cb()
            }
            #main { let u = P{4}
             Swag.print(m(P{40}), m(u))
             var v = P{5}
             Swag.print(m(v)) }
            """
    expectOutput(source, "4045")
}

#test
{
    let source =
        """
            struct P { t: s32 }
            func m(p: P)->s32
            {
                let cb = func|ref p|()->s32 { return p.t }
                return cb()
            }
            #main { let u = P{4}
             Swag.print(m(P{40}), m(u)) }
            """
    expectOutput(source, "404")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(n: s32, stmt: #code(index: s32, w: s32)) { for i in n {
             #inject(stmt, index = cast(s32, i), w = 2) } }
            #main { rep(4) #code(i, w) { Swag.print(w) } }
            """
    expectOutput(source, "2222")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(stmt: #code(index: s32, w: s32)) { let index = 4
             #inject(stmt, index = index, w = 2) }
            #main { rep() #code(i, w) { Swag.print(w) } }
            """
    let expected =
        """4:21 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func rep(n: s32, stmt: #code(index: s32, w: s32)) { if n == 4 {
             #inject(stmt, index = 3, w = 2) } }
            #main { rep(4) #code(i, w) { Swag.print(w) } }
            """
    let expected =
        """4:22 sema_err_unused_variable: unused variable 'i'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: s32 = 10)->s32 { let f = func|ref v|() => v + 1
             return f() }
            #main { Swag.print(m()) }
            """
    let expected =
        """
            2:45 sema_err_take_address_not_lvalue: cannot take the address of this expression because it is not addressable; [help] use a variable, field, or index expression that refers to storage
            4:20 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: s32 = 10)->s32 { let f = func|ref v|() => v + 1
             return f() }
            #main { Swag.print(m(3)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: s32 = 10)->s32 { let f = func|ref v|() => v + 1
             return f() }
            #main { let k = 3
             Swag.print(m(k)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: s32)->s32 { let f = func|ref v|() => v + 1
             return f() }
            #main { Swag.print(m(3)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: s32 = 10)->s32 { let f = func|ref v|()->s32 { return v }
             return f() }
            #main { Swag.print(m()) }
            """
    let expected =
        """
            2:45 sema_err_take_address_not_lvalue: cannot take the address of this expression because it is not addressable; [help] use a variable, field, or index expression that refers to storage
            4:20 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const K = 7
            #[Swag.Macro]
            func m(v: s32 = 10)->s32 { let f = func|ref v|() => v + 1
             return f() }
            #main { Swag.print(m(K)) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             #assert(#typeof(x!.n) == s32)
             Swag.print(x!.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             #assert(#typeof(x!.n) == s32)
             Swag.print(x.n)
            }
            #main { }
            """
    let expected =
        """8:13 sema_err_nullable_member_access: member access through 'maybe *D' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             Swag.print(#sizeof(x!.n), x!.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             Swag.print(#nameof(x), x!.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             let z = [x!.n, 2]
             Swag.print(z[0])
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             let z = [x!.n, x.n]
             Swag.print(z[0])
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             let z = [x!.n, x!.n]
             Swag.print(z[0])
            }
            #main { }
            """
    let expected =
        """7:17 sema_err_notnull_already_proven: '!' asserts a value of type '*D' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             Swag.assert(x!.n == 2)
             Swag.print(x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             Swag.assert(x!.n == 2)
             Swag.print(x!.n)
            }
            #main { }
            """
    let expected =
        """8:13 sema_err_notnull_already_proven: '!' asserts a value of type '*D' that cannot be null here; [help] remove '!'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             #static if #defined(x!.n) { Swag.print(x!.n) }
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func p!{T}(a, b: T) { discard a
             discard b }
            func t(x: maybe *D)
            {
             p(x!.n, x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func p!{T, N: u64}(a: [N] T, b: T) { discard a
             discard b }
            func t(x: maybe *D)
            {
             p([x!.n, 2], x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func o(a: s32) { discard a }
            func o(a: string) { discard a }
            func t(x: maybe *D)
            {
             o(x!.n)
             Swag.print(x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func o(a, b: s32) { discard a
             discard b }
            func o(a: string, b: s32) { discard a
             discard b }
            func t(x: maybe *D)
            {
             o(x!.n, x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             if (unwrap x).n == 1 and x.n == 2
             {
                 return
             }
             Swag.print(x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             Swag.print(1 + x!.n + x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             let z: s32 = true ? x!.n : 3
             Swag.print(z, x.n)
            }
            #main { }
            """
    let expected =
        """8:16 sema_err_nullable_member_access: member access through 'maybe *D' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             let q: maybe *D = x orelse (unwrap g())
             Swag.print(q.n)
            }
            #main { }
            """
    let expected =
        """8:13 sema_err_nullable_member_access: member access through 'maybe *D' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             var a = 3
             a += x!.n
             Swag.print(a, x.n)
            }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct D { n: s32 }
            #[Swag.NoInline]
            func g()->maybe *D { Swag.print("")
                return null }
            func t(x: maybe *D)
            {
             switch x!.n { case 1: Swag.print(x.n)
             default: break }
             Swag.print(x.n)
            }
            #main { }
            """
    let expected =
        """9:13 sema_err_nullable_member_access: member access through 'maybe *D' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T, N: u64}(a: [N] T, b: T) { Swag.print(a[0], b) }
            #main { p([f(1), 2], f(3)) }
            """
    expectOutput(source, "1;3;13")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            struct P { a, b: s32 }
            func p!{T}(a: P, b: T) { Swag.print(a.a, b) }
            #main { p({f(1), 2}, f(3)) }
            """
    expectOutput(source, "1;3;13")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            struct P { a, b: s32 }
            func p(a: P, b: s32) { Swag.print(a.a, b) }
            func p(a: P, b: string) { Swag.print(a.a, b) }
            #main { p({f(1), 2}, f(3)) }
            """
    expectOutput(source, "1;3;13")
}

#test
{
    let source =
        """
            func f(k: *s32)->s32 { deref k = 9
                return 1 }
            func p!{T}(a: func||()->s32, b: T) { Swag.print(a(), b) }
            #main { var k = 4
             p(func|k|()->s32 { return k }, f(ref k)) }
            """
    expectOutput(source, "41")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T, N: u64}(a: [N] T, b: [N] T, c: T) { Swag.print(a[0], b[1], c) }
            #main { p([f(1), 2], [f(2), f(3)], f(4)) }
            """
    expectOutput(source, "1;2;3;4;134")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            struct P { a, b: s32 }
            impl P { mtd m!{T}(a: P, b: T) { Swag.print(a.a, b, .a) } }
            #main { let q = P{7, 8}
             q.m({f(1), 2}, f(3)) }
            """
    expectOutput(source, "1;3;137")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            #[Swag.Macro]
            func p!{T, N: u64}(a: [N] T, b: T) { Swag.print(a[0], b) }
            #main { p([f(1), 2], f(3)) }
            """
    expectOutput(source, "1;3;13")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T}(a: T, b: s32) { Swag.print(a, b) }
            #main { let z = f(1) == 1
             p(z ? f(4) : 3, f(3)) }
            """
    expectOutput(source, "1;4;3;43")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T}(a: T, b: s32) { Swag.print(a, b) }
            #main { let z = f(1) == 1
             p(z ? 4 : f(5), f(3)) }
            """
    expectOutput(source, "1;3;43")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            struct M { v: s32 }
            impl M { mtd const opIndex(a: struct {x, y: s32}, b: s32)->s32 => a.x * 10 + b }
            #main { let m = M{1}
             Swag.print(m[{f(1), 2}, f(3)]) }
            """
    let expected =
        """
            4:20 sema_err_spec_op_signature: signature of operator overload 'opIndex' does not match its contract
            4:20 sema_note_expected_signature: expected signature: 'mtd opIndex(index: <type>[, index: <same type>...]) -> <type>'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T, N: u64}(a: [N] T, b: T...) { Swag.print(a[0], b[1]) }
            #main { p([f(1), 2], f(3), f(4)) }
            """
    expectOutput(source, "1;3;4;14")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T, N: u64}(a: [N] T, b: any...) { Swag.print(a[0], b.count) }
            #main { p([f(1), 2], f(3), "x", f(4)) }
            """
    expectOutput(source, "1;3;4;13")
}

#test
{
    let source =
        """
            struct T { x: s32 }
            impl T { mtd opDrop() { Swag.print("d", .x, ";") } }
            func mk(k: s32)->T { Swag.print("m", k, ";")
                return T{k} }
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{U, N: u64}(a: [N] U, b: #move T) { Swag.print(a[0], b.x, ";") }
            #main { p([f(1), 2], mk(3))
             var t = T{8}
             p([f(1), 2], #move t)
             Swag.print("end;") }
            """
    expectOutput(source, "1;m3;13;d3;1;18;end;d8;")
}

#test
{
    let source =
        """
            struct T { x: s32 }
            impl T { mtd opDrop() { Swag.print("d", .x, ";") } }
            func mk(k: s32)->T { Swag.print("m", k, ";")
                return T{k} }
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{U, N: u64}(a: [N] U, b: T) { Swag.print(a[0], b.x, ";") }
            #main { p([f(1), 2], mk(3))
             Swag.print("end;") }
            """
    expectOutput(source, "1;m3;13;d3;end;")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 fail { Swag.print(k, ";")
                return k }
            func p!{U, N: u64}(a: [N] U, b: s32) { Swag.print(a[0], b, ";") }
            func t() fail { try p([f(1), 2], f(3)) }
            #main { catch t()
             Swag.print("end;") }
            """
    expectOutput(source, "1;3;13;end;")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func q(a: func||(), b: s32) { a()
             Swag.print(b) }
            func q(a: func||(), b: string) { a()
             Swag.print(b) }
            #main { var n = 1
             q(func|ref n|() { n += 1 }, f(n))
             q(func|n|() { Swag.print(n) }, f(n)) }
            """
    expectOutput(source, "1;12;22")
}

#test
{
    let source =
        """
            func f(k: s32)->s32 { Swag.print(k, ";")
                return k }
            func p!{T, N: u64}(a: [N] T, b: T) { Swag.print(a[0], b) }
            #main { p(b: f(3), a: [f(1), 2]) }
            """
    expectOutput(source, "3;1;13")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            func q(v: S) { Swag.print(v.x) }
            #main { let a = 5_s8
             q(a) }
            """
    let expected =
        """
            4:4 sema_err_cannot_cast: argument 1 for call to 'q' has type 's8', but parameter 'v' needs 'S'
            2:8 sema_note_parameter_declared_here: parameter 'v' of 'q' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #main { let a = 5_s8
             let s: S = a
             Swag.print(s.x) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct St { v: s32 }
            impl St { mtd opSet(s: s32) { .v = s } }
            #main { var z = true
             let s = 5_s32
             let m = z ? s : St{7}
             Swag.print(#typeof(m).name, " ", m.v) }
            """
    expectOutput(source, "St 5")
}

#test
{
    let source =
        """
            struct St { v: s32 }
            impl St { mtd opSet(s: s32) { .v = s } }
            #main { var z = true
             let s = 5_s8
             let m = z ? s : St{7}
             Swag.print(#typeof(m).name, " ", m.v) }
            """
    expectOutput(source, "St 5")
}

#test
{
    let source =
        """
            struct Set { v: s32 }
            impl Set { mtd opSet(s: string) { .v = 1 }
             mtd opSet(s: s32) { .v = 2 } }
            #main { let a = 5_s8
             let q: Set = a
             Swag.print(q.v) }
            """
    let expected =
        """
            2:22 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'
            3:12 sema_err_unused_parameter: unused parameter 's'; [help] name it '_', or keep the name with 'discard s'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Button { on: bool }
            struct Options { follow: bool }
            struct Editor { link: maybe *Button, got: bool }
            impl Editor
            {
                mtd send!{T, V}(_: s32, v: V) { .got = v.follow }
                mtd follow(ed: *Editor) { ed.send!{Options}(1, {follow: ed.link!.on}) }
            }
            #main
            {
                var button = Button{on: true}
                var editor = Editor{link: ref button}
                var other: Editor
                other.follow(ref editor)
                Swag.print(other.got, " ", editor.got)
            }
            """
    expectOutput(source, "false true")
}

#test
{
    let source =
        """
            struct B { on: bool }
            func send!{V}(_: s32, v: V) { Swag.print(v.follow) }
            #main
            {
                var button = B{on: true}
                send(1, {follow: button.on})
                var l: maybe *B = ref button
                send(1, {follow: l!.on})
            }
            """
    let expected =
        """7:9 sema_err_nullable_local_contract: 'l' is declared nullable, but it can never hold null; [help] every value it receives is non-null: remove 'maybe'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            func q(z: bool, a: *S, b: S) { let m = z ? a : b
                Swag.print(#typeof(m).name, " ", m.x) }
            #main { var s = S{4}
                var t = S{5}
                q(true, ref t, s)
                q(false, ref t, s) }
            """
    expectOutput(source, "S 5S 4")
}

#test
{
    let source =
        """
            func q(z: bool, a: [2] s32, b: [..] s32) { let m = z ? a : b
                Swag.print(#typeof(m).name, " ", m[1], m.count) }
            #main { var s = [1, 2]
                var t = [1, 2, 3]
                q(true, s, t)
                q(false, s, t) }
            """
    expectOutput(source, "[..] s32 22[..] s32 23")
}

#test
{
    let source =
        """
            func q(z: bool, a: [2] s32, b: [..] s32) { let m = z ? b : a
                Swag.print(#typeof(m).name, " ", m[1], m.count) }
            #main { var s = [1, 2]
                var t = [1, 2, 3]
                q(true, s, t)
                q(false, s, t) }
            """
    expectOutput(source, "[..] s32 23[..] s32 22")
}

#test
{
    let source =
        """
            struct T { n: string }
            impl T { #[Swag.Implicit] mtd const opCast()->string => .n }
            #main { let t = T{"q"}
             let s: string = t
             Swag.print(s) }
            """
    expectOutput(source, "q")
}

#test
{
    let source =
        """
            struct T { n: string }
            impl T { #[Swag.Implicit] mtd const opCast()->string => .n }
            #main { let t = T{"q"}
             let s: string = "ab"
             let z = true
             let m: string = z ? t : s
             Swag.print(#typeof(m).name, m) }
            """
    expectOutput(source, "stringq")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd const opCast()->string => .n }
            func q(z: bool, t: T, s: string) { let c1: string = t
                discard c1
                let m = z ? t : s
                Swag.print(#typeof(m).name) }
            #main { q(true, T{3, "q"}, "ab") }
            """
    expectOutput(source, "string")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd const opCast()->string => .n }
            func q(z: bool, t: T, s: string) { let c1: string = t
                discard c1
                let m = z ? s : t
                Swag.print(#typeof(m).name) }
            #main { q(true, T{3, "q"}, "ab") }
            """
    expectOutput(source, "string")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .n = s orelse "none" } }
            func q(z: bool, t: T, s: string) { let c2: T = s
                discard c2
                let m = z ? s : t
                Swag.print(#typeof(m).name, m.n) }
            #main { q(true, T{3, "q"}, "ab")
                q(false, T{3, "q"}, "ab") }
            """
    expectOutput(source, "TabTq")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .n = s orelse "none" } }
            func q(z: bool, t: T, s: string) { let c2: T = s
                discard c2
                let m = z ? t : s
                Swag.print(#typeof(m).name, m.n) }
            #main { q(true, T{3, "q"}, "ab")
                q(false, T{3, "q"}, "ab") }
            """
    expectOutput(source, "TqTab")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .n = s orelse "none" }
             #[Swag.Implicit] mtd const opCast()->string => .n }
            func q(z: bool, t: T, s: string) { let c1: string = t
                discard c1
                let c2: T = s
                discard c2
                let m = z ? s : t
                Swag.print(#typeof(m).name, cast(string, m)) }
            #main { q(true, T{3, "q"}, "ab")
                q(false, T{3, "q"}, "ab") }
            """
    expectOutput(source, "TabTq")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .n = s orelse "none" }
             #[Swag.Implicit] mtd const opCast()->string => .n }
            func q(z: bool, t: T, s: string) { let c1: string = t
                discard c1
                let c2: T = s
                discard c2
                let m = z ? t : s
                Swag.print(#typeof(m).name, cast(string, m)) }
            #main { q(true, T{3, "q"}, "ab")
                q(false, T{3, "q"}, "ab") }
            """
    expectOutput(source, "stringqstringab")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .n = s orelse "none" } }
            func q(z: bool, t: T, s: string) { let c2: T = s
                discard c2
                let m = z ? s : t
                Swag.print(#typeof(m).name, m.n) }
            #main { q(true, T{3, "q"}, "ab")
                q(false, T{3, "q"}, "ab") }
            """
    expectOutput(source, "TabTq")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            func q(s: S) { let p: *const S = s
                Swag.print(p.x) }
            #main { q(S{4}) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #main { var s = S{4}
             let p: *S = s
             p.x = 5
             Swag.print(s.x) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct T { a: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: string) { .n = s }
             #[Swag.Implicit] mtd const opCast()->string => .n }
            func q(t: T, s: maybe string) { let c: T = "z"
                discard c
                let m = s orelse t
                Swag.print(#typeof(m).name, m) }
            #main { q(T{3, "q"}, "ab")
                q(T{3, "q"}, null) }
            """
    expectOutput(source, "stringabstringq")
}

#test
{
    let source =
        """
            func q(t: any, s: maybe string) { let m = s orelse t
                discard m }
            #main { q(1, "a") }
            """
    let expected =
        """1:52 sema_err_cannot_cast: cannot cast from 'any' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func q(t: maybe string, s: maybe string) { let m = s orelse t
                Swag.print(#typeof(m).name) }
            #main { q("a", "b") }
            """
    expectOutput(source, "maybe string")
}

#test
{
    let source =
        """
            func q(t: [2] s32, s: maybe [..] s32) { let m = s orelse t
                Swag.print(#typeof(m).name, m.count) }
            #main { q([1, 2], null) }
            """
    expectOutput(source, "[..] s322")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd visit(userPtr: maybe *void = null, stmt: #code(var pix, userData)) { let p = .w
             let opaque = userPtr
             #inject(stmt, pix = p, userData = opaque) } }
            #main { var i = I{3}
                var m = I{4}
                let mm = ref m
             i.visit(mm)
             { let k = cast(*I, unwrap userData)
                 Swag.print(pix, k.w) }
             }
            """
    let expected =
        """9:28 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*I' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd visit(userPtr: maybe *void = null, stmt: #code(var pix, userData)) { let p = .w
             let opaque = userPtr
             parallel for |opaque| i in 1 { discard i
             #inject(stmt, pix = p, userData = opaque) } } }
            #main { var i = I{3}
                var m = I{4}
                let mm = ref m
             i.visit(mm)
             { let k = cast(*I, userData)
                 Swag.print(pix, k.w) }
             }
            """
    let expected =
        """
            5:22 sema_err_closure_capture_missing: closure does not capture outer variable 'p'; [help] capture it by value with 'func|p| ...', or use 'ref p' when the closure needs to modify the outer variable
            9:2 sema_note_expansion_invoked_here: macro 'visit' was expanded from this call
            2:101 sema_note_capture_source_declared_here: outer-scope variable 'p' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #main { var s = S{4}
                var o = S{6}
                let p = ref o
             for k in 2 { let z = k == 0
             let m = z ? s : p
             m.x += 10 }
             Swag.print(s.x, " ", o.x) }
            """
    expectOutput(source, "14 16")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            #main { var s = S{4}
             let p: maybe *S = s
             Swag.print(p!.x) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: s64) { Swag.print(#typeof(a).fullname, a) }
            #main { var k = 5_s32
             m(k) }
            """
    expectOutput(source, "s645")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: s64) { Swag.print(#typeof(a).fullname, a) }
            #main { m(5) }
            """
    expectOutput(source, "s645")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe string) { let q = a orelse "none"
             Swag.print(q) }
            #main { var t = "z"
             t = "b"
             m(t) }
            """
    expectOutput(source, "b")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe string) { if a { Swag.print(a) } else { Swag.print("n") } }
            #main { var t = "z"
             t = "b"
             m(t)
             m(null) }
            """
    expectOutput(source, "bn")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: *const void) { Swag.print(#typeof(a).fullname) }
            #main { var t = 5
             let p = ref t
             m(ref t)
             m(p) }
            """
    expectOutput(source, "*const void*const void")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: any) { Swag.print(#typeof(a).fullname, a is s32) }
            #main { var t = 5
             m(t) }
            """
    expectOutput(source, "anytrue")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: [..] const s32) { Swag.print(#typeof(a).fullname, a.count) }
            #main { var t = [1, 2]
             m(t) }
            """
    expectOutput(source, "[..] const s322")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *void) { if a == null { Swag.print("null") } else { Swag.print("some") } }
            #main { var t = 5
             let p = ref t
             m(p)
             m(null) }
            """
    expectOutput(source, "somenull")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *void) { Swag.print(#typeof(a).fullname) }
            #main { var t = 5
             let p: maybe *s32 = Swag.runtimeFlags() == 77 ? null : ref t
             m(p)
             if p { m(p) } }
            """
    expectOutput(source, "maybe *void*void")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: string) { Swag.print(#typeof(a).fullname, a) }
            struct T { n: string }
            impl T { #[Swag.Implicit] mtd const opCast()->string => .n }
            #main { let t = T{"q"}
             m(t) }
            """
    expectOutput(source, "stringq")
}

#test
{
    let source =
        """
            struct B { x: s32 }
            struct D { using b: B, using y: s32 }
            #[Swag.Macro]
            func m(a: *B) { Swag.print(#typeof(a).name, a.x) }
            #main { var d = D{{1}, 2}
             let p = ref d
             m(p)
             m(ref d) }
            """
    let expected =
        """2:30 sema_err_using_member_type: 'using' needs a struct value or pointer-to-struct, found 's32'; [help] use a struct member, or a pointer to a struct"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void) { Swag.print(#typeof(a).name) }
            #main { var i = I{3}
                let p = ref i
             m(p)
             m(ref i)
             m(a: p) }
            """
    expectOutput(source, "maybe *voidmaybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void = null) { Swag.print(#typeof(a).name) }
            #main { var i = I{3}
                let p = ref i
             m(p)
             m(ref i)
             m(a: p)
             m() }
            """
    expectOutput(source, "maybe *voidmaybe *voidmaybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: maybe *void) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p)
             i.m(ref i) }
            """
    expectOutput(source, "maybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            struct J { w: s32 }
            impl J { #[Swag.Macro] mtd m(a: maybe *void) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
                var j = J{3}
                var k = 5
             j.m(p)
             j.m(ref i)
             j.m(ref k) }
            """
    expectOutput(source, "maybe *voidmaybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void, b: s64) { discard b
             Swag.print(#typeof(a).name) }
            #main { var i = I{3}
                let p = ref i
                let q = 4_s32
             m(p, 5)
             m(p, q) }
            """
    expectOutput(source, "maybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(b: *I, a: *void) { discard b
             Swag.print(#typeof(a).name) }
            #main { var i = I{3}
                let p = ref i
             m(p, p)
             m(ref i, ref i)
             i.m(p)
             i.m(ref i) }
            """
    expectOutput(source, "*void*void*void*void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: s64, b: *void, c: [..] const s32, d: any, e: maybe *I) { discard me
             Swag.print(#typeof(a).name, "|", #typeof(b).name, "|", #typeof(c).name, "|", #typeof(d).name, "|", #typeof(e).name) } }
            #main { var i = I{3}
                let p = ref i
                let q = 4_s32
                let r = [1, 2]
             i.m(q, p, r, q, p) }
            """
    expectOutput(source, "s64|*void|[..] const s32|any|*I")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Mixin] mtd m(a: maybe *void) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p) }
            """
    expectOutput(source, "maybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: maybe *void = null) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p)
             i.m(ref i)
             i.m() }
            """
    expectOutput(source, "*I*Imaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: maybe *void) { discard me
             let o = a
             Swag.print(#typeof(a).name, #typeof(o).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p)
             i.m(ref i) }
            """
    expectOutput(source, "maybe *voidmaybe *voidmaybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void = null) { let o = a
             Swag.print(#typeof(a).name, #typeof(o).name) }
            #main { var i = I{3}
                let p = ref i
             m(p)
             m(ref i)
             m() }
            """
    expectOutput(source, "maybe *voidmaybe *voidmaybe *voidmaybe *voidmaybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void) { let o = a
             Swag.print(#typeof(o).name) }
            #main { var i = I{3}
                let p = ref i
             m(p)
             m(ref i) }
            """
    expectOutput(source, "maybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: any, b: s64, c: *void, d: [..] const s32) { let o = a
                let p = b
                let q = c
                let r = d
             Swag.print(#typeof(o).name, "|", #typeof(p).name, "|", #typeof(q).name, "|", #typeof(r).name) }
            #main { var i = I{3}
                let p = ref i
                let k = 5_s32
                let ar = [1, 2]
             m(k, k, p, ar) }
            """
    expectOutput(source, "any|s64|*void|[..] const s32")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            #[Swag.Macro]
            func m(a: maybe *void) { let o = a
             if o { let k = cast(*I, o)
                 Swag.print(k.w) } }
            #main { var i = I{3}
                let p = ref i
             m(p) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: s64 = 0) { discard me
             Swag.print(#typeof(a).name, a + 0x7FFFFFFF) } }
            #main { var i = I{3}
                let k = 5_s32
             i.m(k) }
            """
    expectOutput(source, "s642147483652")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: any = null) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let k = 5_s32
             i.m(k) }
            """
    let expected =
        """2:39 sema_err_cannot_cast: cannot cast from 'null' to 'any'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: [..] const s32 = null) { discard me
             Swag.print(#typeof(a).name, a.count) } }
            #main { var i = I{3}
                let k = [1, 2]
             i.m(k) }
            """
    let expected =
        """2:50 sema_err_cannot_cast: cannot cast from 'null' to '[..] const s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: *const I, b: s32 = 1) { discard me
                discard b
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p) }
            """
    expectOutput(source, "*const I")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: maybe *void, b: s32 = 1) { discard me
                discard b
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p)
             i.m(p, 2) }
            """
    expectOutput(source, "maybe *voidmaybe *void")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: maybe string = null) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                var s = "a"
             s = "b"
             i.m(s) }
            """
    expectOutput(source, "string")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: f64 = 0) { discard me
             Swag.print(#typeof(a).name, a / 2) } }
            #main { var i = I{3}
                let k = 5_f32
             i.m(k) }
            """
    expectOutput(source, "f642.50000000")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Mixin] mtd m(a: maybe *void = null) { discard me
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p) }
            """
    expectOutput(source, "*I")
}

#test
{
    let source =
        """
            struct I { w: s32 }
            impl I { #[Swag.Macro] mtd m(a: *void, b: s32 = 1) { discard me
                discard b
             Swag.print(#typeof(a).name) } }
            #main { var i = I{3}
                let p = ref i
             i.m(p) }
            """
    expectOutput(source, "*void")
}

#test
{
    let source =
        """
            func m(a: any = null) { Swag.print(#typeof(a).name) }
            #main { m() }
            """
    let expected =
        """1:17 sema_err_cannot_cast: cannot cast from 'null' to 'any'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func m(a: string = null) { Swag.print(#typeof(a).name) }
            #main { m("a") }
            """
    let expected =
        """1:20 sema_err_cannot_cast: cannot cast from 'null' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func m(a: *s32 = null) { discard a }
            #main { }
            """
    let expected =
        """1:18 sema_err_cannot_cast: cannot cast from 'null' to '*s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: string = null) { discard a }
            #main { m("a") }
            """
    let expected =
        """2:20 sema_err_cannot_cast: cannot cast from 'null' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { mtd m(a: any = null) { discard a
             discard me } }
            #main { var s = S{1}
                s.m(5) }
            """
    let expected =
        """2:25 sema_err_cannot_cast: cannot cast from 'null' to 'any'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe string) { if a == null { Swag.print("n") } else { Swag.print("s") } }
            #main { var t = "z"
             t = "b"
             m(t) }
            """
    expectOutput(source, "s")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe string) { let k = unwrap a
             Swag.print(k) }
            #main { var t = "z"
             t = "b"
             m(t) }
            """
    expectOutput(source, "b")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *s32) { if a { Swag.print(deref a) } }
            #main { var t = 5
             let p = ref t
             m(p)
             m(ref t) }
            """
    expectOutput(source, "55")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *s32) { if not a
            {
                return
            }
             Swag.print(deref a) }
            #main { var t = 5
             let p = ref t
             m(p)
             m(ref t) }
            """
    expectOutput(source, "55")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *s32) { let k = unwrap a
             Swag.print(deref k) }
            #main { var t = 5
             let p = ref t
             m(p) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *s32) { if let k = a { Swag.print(deref k) } }
            #main { var t = 5
             let p = ref t
             m(p) }
            """
    let expected =
        """
            2:32 sema_err_conditional_binding_requires_where: a conditional binding of type '*s32' needs an explicit condition; [help] add 'where <condition>' after the declaration
            5:2 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *const s32) { Swag.print(#typeof(a).name) }
            #main { var t = 5
             let p = ref t
             m(p) }
            """
    expectOutput(source, "maybe *const s32")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: maybe *s32) { let k = a
             if k { Swag.print("k") }
             discard a }
            #main { var t = 5
             m(ref t) }
            """
    let expected =
        """
            3:5 sema_err_bool_test_not_nullable: a pointer in a condition tests whether it is null, but '*s32' can never be null; [help] test the pointed value with 'deref', or declare the pointer nullable with 'maybe' if absence is the question
            6:2 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m() { var t = 5
             let p = ref t
             if p { Swag.print("k") } }
            #main { m() }
            """
    let expected =
        """
            4:5 sema_err_bool_test_not_nullable: a pointer in a condition tests whether it is null, but '*s32' can never be null; [help] test the pointed value with 'deref', or declare the pointer nullable with 'maybe' if absence is the question
            5:9 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: string = null) { discard a }
            #main { }
            """
    let expected =
        """2:20 sema_err_cannot_cast: cannot cast from 'null' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func m(a: string = null) { discard a }
            #main { }
            """
    let expected =
        """2:20 sema_err_cannot_cast: cannot cast from 'null' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: string = null) { discard a }
            #main { m("a")
                m("b") }
            """
    let expected =
        """2:20 sema_err_cannot_cast: cannot cast from 'null' to 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { #[Swag.Macro] mtd m(a: any = null, b: s32 = 1) { discard me
             discard a
             discard b } }
            #main { var s = S{1}
             s.m(1) }
            """
    let expected =
        """2:39 sema_err_cannot_cast: cannot cast from 'null' to 'any'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func m(a: s32 = 5, b = #curlocation, stmt: #code = null) { discard b
             Swag.print(a) }
            #main { m() }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct T { v: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .v = cast(s32, (s orelse "none").count) + 7 }
             mtd opDrop() { Swag.print("d", .v, ";") }
             #[Swag.Implicit] mtd const opCast()->string => .n }
            func mk(k: s32)->T { return T{k, "m"} }
            func q(z: bool, s: string) { let c: T = s
                discard c
             let m = z ? s : mk(3)
             Swag.print(#typeof(m).name, m.v, m.n, ";") }
            #main { q(true, "ab")
                Swag.print("|")
                q(false, "ab") }
            """
    expectOutput(source, "T9;d9;d9;|T3m;d3;d9;")
}

#test
{
    let source =
        """
            struct T { v: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .v = cast(s32, (s orelse "none").count) + 7 }
             mtd opDrop() { Swag.print("d", .v, ";") } }
            func mk(k: s32)->T { return T{k, "m"} }
            func q(z: bool, s: string) { let c: T = s
                discard c
             let m = z ? s : mk(3)
             let n = z ? mk(4) : s
             Swag.print(m.v, n.v, ";")
             z ? s : mk(5)
             }
            #main { q(true, "ab")
                Swag.print("|")
                q(false, "ab") }
            """
    expectOutput(source, "94;d9;d4;d9;d9;|39;d5;d9;d3;d9;")
}

#test
{
    let source =
        """
            struct T { v: s32 = 0, n: string = "" }
            impl T { #[Swag.Implicit] mtd opSet(s: maybe string) { .v = cast(s32, (s orelse "none").count) + 7 }
             mtd opDrop() { Swag.print("d", .v, ";") } }
            func mk(k: s32)->T { return T{k, "m"} }
            func q(z: bool, s: string)->T { let c: T = s
                discard c
             return z ? s : mk(3) }
            #main { scope { let a = q(true, "ab")
                Swag.print(a.v) }
             scope { let a = q(false, "ab")
                 Swag.print(a.v) } }
            """
    expectOutput(source, "d9;9d9;d9;3d3;")
}
