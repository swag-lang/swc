// Values, attributes and assertions that the tests of the standard library rely on.

#test
{
    let source =
        """
            #main { var a: u32 = 3
             var w: u32 = 4
             var r: u32 = 0
             r += (a == 3 ? 1 : 2) * w
             let z = (a == 3 ? 1 : 2) * w
             Swag.print(r, z, #typeof(z).name) }
            """
    expectOutput(source, "44s64")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { private #[Swag.Inline]
             mtd rb!{B: bool}(x: s32)->s32 => B ? x : .a
             mtd go()->s32 => .rb!{true}(4) + .rb!{false}(4) }
            #main { var s = S{1}
             Swag.print(s.go(), s.rb!{true}(7)) }
            """
    expectOutput(source, "57")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd rb!{B: bool}(x: s32)->s32 fail { return B ? x : .a }
             mtd go()->s32 fail { let c = try .rb!{true}(4)
             return c } }
            #main { var s = S{1}
             Swag.print(expect s.go()) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { var a: u32 = 3
             var w: u32 = 4
             let r: u32 = (a == 3 ? 1 : 2) * w
             Swag.print(r) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { var a: u32 = 3
             var w: u32 = 4
             var r: u8
             r += (a == 3 ? 1 : 2) * w
             Swag.print(r) }
            """
    let expected =
        """
            4:7 sema_err_cannot_cast: cannot cast from 'u32' to 'u8'
            4:7 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            4:2 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: u32 = 3
             var w: u32 = 4
             var r: u32 = 1
             r *= (a == 3 ? 1 : 2) + (a == 3 ? 1 : 2) * w
             r = (a == 3 ? 1 : 2) * w
             Swag.print(r) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { var a: u32 = 3
             var w: u32 = 4
             var x: s64 = 4
             var r: u32 = 1
             r += x * w
             Swag.print(r) }
            """
    let expected =
        """
            5:7 sema_err_cannot_cast: cannot cast from 's64' to 'u32'
            5:7 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            5:2 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: u32)->u32 => x
            #main { var a: u32 = 3
             var w: u32 = 4
             Swag.print(f((a == 3 ? 1 : 2) * w)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            func f(a: [..] const u8)->s64 { var r: s64
             for v in a { r = r * 1000 + v }
             return r }
            #main { let k: u32 = 5
             let w = cast(u8, k)
             Swag.print(f([1_u8]), " ", f([w, 0_u8, 0xFF_u8]), " ", f([0_u8, 0xFF, 0x80])) }
            """
    expectOutput(source, "1 5000255 255128")
}

#test
{
    let source =
        """
            func eq!{T}(a, b: [..] const T)->bool { if a.count != b.count { return false }
             for i in a.count { if a[i] != b[i] { return false } }
             return true }
            struct A { v: [3] u8 }
            impl A { mtd s()->[..] const u8 fail { return .v } }
            #main { let w = cast(u8, 9)
             var a = A{[9, 0, 255]}
             Swag.print(eq(expect a.s(), [w, 0_u8, 0xFF_u8])) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            struct D { v: s32 }
            impl D { mtd opDrop() { Swag.print("d", .v, " ") }
             mtd const s()->s32 => .v }
            func mk(v: s32)->D => D{v}
            #main { let a = mk(1).s()
             Swag.print("A ")
             var b = mk(2).s() + 1
             Swag.print("B", b, a, " ")
             discard mk(3).s()
             Swag.print("C ") }
            """
    expectOutput(source, "d1 A d2 B31 d3 C ")
}

#test
{
    let source =
        """
            struct D { v: s32 }
            impl D { mtd opDrop() { Swag.print("d", .v, " ") }
             mtd const p()->*const s32 => ref .v }
            func mf(v: s32)->D fail => D{v}
            func go(k: s32) fail { switch k
             {
             case 1:
              let b = deref (try mf(2).p())
              Swag.print("B", b, " ")
             default: Swag.print("x")
             }
             Swag.print("E ") }
            #main { expect go(1) }
            """
    expectOutput(source, "d2 B2 E ")
}

#test
{
    let source =
        """
            struct D { v: s32, n: u64 }
            impl D { mtd opDrop() { Swag.print("d", .v, " ") }
             mtd const p()->[..] const s32 => Swag.makeSlice(ref .v, 1) }
            func mf(v: s32)->D fail { return D{v, 1} }
            #main { let b = (expect mf(2).p())[0]
             Swag.print("B", b, " ") }
            """
    expectOutput(source, "d2 B2 ")
}

#test
{
    let source =
        """
            func c(count: *s32)->bool { deref count += 1
             return true }
            func m(count: *s32)->string { deref count += 10
             return "x" }
            #[Swag.Safety(.Assert, true)]
            func t() { var count = 0
             Swag.assert(c(ref count), m(ref count))
             Swag.print(count, " ")
             #[Swag.Safety(.Assert, false)]
             {
              Swag.assert(c(ref count), m(ref count))
             }
             Swag.print(count, " ") }
            #main { t() }
            """
    expectOutput(source, "1 1 ")
}

#test
{
    let source =
        """
            func before(value: f32)->f32 { let bits = cast #bit (u32, value)
             return cast #bit (f32, value > 0 ? bits - 1 : bits + 1) }
            func r()->u32 => Swag.U32.Max
            #[Swag.Inline]
            func n()->f32 => cast(f32, (r() >> 8)) * (1_f32 / 16777216_f32)
            func next(min, max: f32)->f32 { let value = n()
             var result: f32
             result = min + value * (max - min)
             return result < max ? result : before(max) }
            #main { let min32 = 1_f32
             let max32 = cast #bit (f32, 0x3F800001_u32)
             let v = next(min32, max32)
             Swag.print(cast #bit(u32, v), " ", cast #bit(u32, n()), " ", cast #bit(u32, max32 - min32), " ", v == min32) }
            """
    expectOutput(source, "1065353216 1065353215 872415232 true")
}

#test
{
    let source =
        """
            func next(a, b: f32)->bool => a < b
            #main { let x = 16777216_f32
             let y = x + 1_f32
             Swag.print(y == x, " ", next(x, y), " ", x + 1_f32 == x, " ", (x + 1_f32) - x) }
            """
    expectOutput(source, "true false true 0.0")
}

#test
{
    let source =
        """
            var N: s32
            func b(v: bool)->bool { N += 1
             return v }
            func m()->string { N += 10
             return "x" }
            #main { Swag.require(b(true), m())
             Swag.print(N, " ")
             N = 0
             Swag.assert(b(true), m())
             Swag.print(N, " ")
             N = 0
             Swag.assert(true, m())
             Swag.print(N, " ") }
            """
    expectOutput(source, "1 1 0 ")
}

#test
{
    let source =
        """
            var N: s32
            func b(v: bool)->bool { N += 1
             return v }
            func m()->string { N += 10
             return "x" }
            #test { Swag.require(b(true), m())
             Swag.print(N, " ")
             N = 0
             Swag.check(b(true), m())
             Swag.print(N, " ") }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct B!{T} { n: u64
             s: T }
            impl B { mtd opSet(a: [..] const T) { .n = a.count
             .s = a[0] }
             mtd opCast()->[..] T => Swag.makeSlice(ref .s, 1) }
            #main { var bytes: B!{u8} = [1, 6, 24, 90]
             Swag.print(bytes.n, bytes.s)
             let t: B!{f32} = [1, 2]
             Swag.print(t.n, t.s) }
            """
    expectOutput(source, "4121.0")
}

#test
{
    let source =
        """
            struct B { n: s32 }
            impl B { mtd opSet(a: [..] const u8) { .n = a[0] }
             mtd opSet(a: [..] const f32) { .n = 9 } }
            #main { let x: u8 = 3
             var b: B = [x, x]
             b = [x, 2]
             Swag.print(b.n) }
            """
    let expected =
        """3:12 sema_err_unused_parameter: unused parameter 'a'; [help] name it '_', or keep the name with 'discard a'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Align(64)]
            struct A { v: s32 }
            struct H { c: s32, a: A }
            func f(a: A)->A { var b = a
             b.v += 1
             Swag.print(cast(u64, ref b) % 64, " ")
             return b }
            #main { var x = A{3}
             var pad: u8 = 1
             var y = f(x)
             var h: H
             h.a = y
             Swag.print(cast(u64, ref x) % 64, cast(u64, ref h.a) % 64, cast(u64, ref y) % 64, " ", h.a.v, pad) }
            """
    expectOutput(source, "0 000 41")
}

#test
{
    let source =
        """
            #[Swag.Align(32)]
            struct A { v: s32 }
            impl A { mtd opDrop() { Swag.print("d", .v, " ") } }
            func m(v: s32)->A => A{v}
            var G: A
            #main { let k = 3
             let z = k == 3 ? m(1).v : m(2).v
             for i in 2 { if m(i).v == 1 or m(i + 5).v == 5 { Swag.print("y ") } }
             Swag.print(z, cast(u64, ref G) % 32) }
            """
    expectOutput(source, "d1 d0 d5 y d1 y 10")
}

#test
{
    let source =
        """
            namespace Z { #[Swag.AttrUsage(Swag.AttributeUsage.Struct | Swag.AttributeUsage.StructVariable)]
             attr C()
             #[Swag.AttrUsage(Swag.AttributeUsage.Struct)]
             attr D(x: string) }
            #[Z.C]
            #[Z.D("a")]
            struct S { v: s32 }
            #[Z.D("a")]
            #[Z.C]
            struct S2 { v: s32 }
            #[Z.C, Z.D("a")]
            struct S3 { v: s32 }
            #[Z.C]
            struct S4 { v: s32 }
            func n(t: typeinfo) { let s = assume cast(*const Swag.TypeInfoStruct, t)
             for a in s.attributes { Swag.print(a.type == Z.C, a.type == Z.D, " ") }
             Swag.print("; ") }
            #main { n(S)
             n(S2)
             n(S3)
             n(S4) }
            """
    expectOutput(source, "truefalse falsetrue ; falsetrue truefalse ; truefalse falsetrue ; truefalse ; ")
}

#test
{
    let source =
        """
            struct D { v: s32 }
            impl D { mtd opDrop() {}
             mtd opPostCopy() {}
             mtd opPostMove() {} }
            struct H { d: D }
            struct I { d: s32 = 5 }
            struct Z { d: s32 }
            func p(t: typeinfo) { let s = assume cast(*const Swag.TypeInfoStruct, t)
             Swag.print(s.opInit != null, s.opDrop != null, s.opPostCopy != null, s.opPostMove != null, "|", t.flags & .HasDrop != .Zero, " ") }
            #main { p(D)
             p(H)
             p(I)
             p(Z)
             p(#typeof({a: D{1}, b: D{2}}))
             p(#typeof((D{1}, 2)))
             p(#typeof({a: 1})) }
            """
    expectOutput(source, "truetruetruetrue|true truetruetruetrue|true truefalsefalsefalse|false truefalsefalsefalse|false falsefalsefalsefalse|true falsefalsefalsefalse|true falsefalsefalsefalse|false ")
}
