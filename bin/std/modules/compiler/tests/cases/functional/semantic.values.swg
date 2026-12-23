// Numbers, booleans and operators.

#test
{
    let source =
        """func f(x: u32)->u32 => x
           func h(x: f32)->f32 => x
           func w(x: f64)->f64 => x
           #main
           {
               var a = 0x1FF_u32
               Swag.print(f(cast #wrap (u8, a)), " ")
               var b = 0x3F800000_u32
               Swag.print(h(cast #bit (f32, b)), " ")
               var c = 0.1_f64
               Swag.print(w(cast(f32, c)) == c, " ")
               var d: u64 = cast #wrap (u8, a)
               Swag.print(d)
           }"""
    expectOutput(source, "255 1.0 false 255")
}

#test
{
    let source =
        """#main
           {
               let a = [0.5_f32, 0.25]
               let b = [0.5_f32, 0.35]
               Swag.print(#typeof(a) == #typeof(b), #stringof(#typeof(b)))
               var f = true
               let c = f ? [0_u16, 1] : [0_u16, 2]
               Swag.print(#stringof(#typeof(c)), c[1])
               let d = [1, 2_u8, 3]
               Swag.print(#stringof(#typeof(d)))
               let e = [1, 2.5]
               Swag.print(#stringof(#typeof(e)))
           }"""
    expectOutput(source, "true[2] f32[2] u161[3] u8[2] f32")
}

#test
{
    let source =
        """#main
           {
               var a = 300
               Swag.print(cast #wrap (u8, a), " ", cast(f32, a), " ", cast(s32, 2.9), " ", cast(s32, -2.9), " ", cast(bool, a), cast #bit (u32, 1.0_f32))
           }"""
    expectOutput(source, "44 300.0 2 -2 true1065353216")
}

#test
{
    let source =
        """#main
           {
               var a = 300
               Swag.print(cast(u8, a))
           }"""
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """#main
           {
               var a = -1
               Swag.print(cast(u32, a))
           }"""
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """#main
           {
               var a = 7
               var b = -3
               Swag.print(a / b, " ", a % b, " ", b >> 1, " ", 1 << 4, " ", a & 3, a | 8, a ^ 1, " ", ~a, " ", b / 2)
           }"""
    expectOutput(source, "-2 1 -2 16 3156 -8 -1")
}

#test
{
    let source =
        """#main
           {
               var a = 200_u8
               var c = 0xFFFF_FFFF_FFFF_FFFF
               Swag.print(a >> 1, " ", ~a, " ", c, " ", c / 10, " ", c % 10, " ", cast(s32, a) - 201)
           }"""
    expectOutput(source, "100 55 18446744073709551615 1844674407370955161 5 -1")
}

#test
{
    let source =
        """#main
           {
               var a = 1_u32
               a -= 2
               Swag.print(a)
           }"""
    expectTrap(source, .Overflow, 4, 7)
}

#test
{
    let source =
        """#main
           {
               var a = 1_s64 << 62
               Swag.print(a * 2)
           }"""
    expectTrap(source, .Overflow, 4, 18)
}

#test
{
    let source =
        """#main
           {
               var a = 1
               var s = 33_u32
               Swag.print(a << s)
           }"""
    expectTrap(source, .Overflow, 5, 18)
}

#test
{
    let source =
        """#main
           {
               var x = 200_u8
               x <<= 1
               Swag.print(x)
           }"""
    expectOutput(source, "144")
}

#test
{
    let source =
        """#main
           {
               var a = 1.5
               var b = 2_f64
               b = a * b / 3 - 0.25
               Swag.print(a, " ", b, " ", -a, " ", a > 1, a <= 1.5, " ", cast(s32, a * 10))
           }"""
    expectOutput(source, "1.50000000 0.75000000 -1.50000000 truetrue 15")
}

#test
{
    let source =
        """#main
           {
               var z = 0.0
               let n = z / z
               Swag.print(n == n, n != n, n < 1, 1 / z > 1000)
           }"""
    expectOutput(source, "falsetruefalsetrue")
}

#test
{
    let source =
        """#main
           {
               var a = 1e10_f64
               Swag.print(cast(s32, a))
           }"""
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """#main
           {
               var a = -128_s8
               a = -a
               Swag.print(a)
           }"""
    expectTrap(source, .Overflow, 4, 9)
}

#test
{
    let source =
        """#main
           {
               var a = Swag.S32.Min
               var b = -1
               Swag.print(a / b)
           }"""
    expectTrap(source, .Overflow, 5, 18)
}

#test
{
    let source =
        """#main
           {
               var a = Swag.S32.Min
               var b = -1
               Swag.print(a % b)
           }"""
    expectTrap(source, .Overflow, 5, 18)
}

#test
{
    let source =
        """#main
           {
               var a = Swag.S32.Min
               var b = -1
               a /= b
               Swag.print(a)
           }"""
    expectTrap(source, .Overflow, 5, 7)
}

#test
{
    let source =
        """#main
           {
               var a = -5
               var f = -2.5
               Swag.print(Swag.abs(a), Swag.abs(f), Swag.min(a, 3), Swag.max(f, 1))
           }"""
    expectOutput(source, "52.50000000-51.0")
}

#test
{
    let source =
        """#main
           {
               var a = 0xFFFF_FFFF_u32
               var b = cast(u64, a) * a
               Swag.print(b, " ", b >> 32, " ", cast #wrap (s32, a))
           }"""
    expectOutput(source, "18446744065119617025 4294967294 -1")
}

#test
{
    let source =
        """#main
           {
               var a = 2147483647
               a = a + #wrap 1
               var b = 250_u8
               b += #wrap 10
               Swag.print(a, " ", b)
           }"""
    expectOutput(source, "-2147483648 4")
}

#test
{
    let source =
        """#main
           {
               var a = 2147483647
               a += 1
               Swag.print(a)
           }"""
    expectTrap(source, .Overflow, 4, 7)
}

#test
{
    let source =
        """#main
           {
               var a = 0
               Swag.print(5 / a)
           }"""
    expectTrap(source, .DivideByZero, 4, 18)
}

#test
{
    let source =
        """#main
           {
               var a = -7
               Swag.print(a / 2, a % 2, a / -2, a % -2)
           }"""
    expectOutput(source, "-3-13-1")
}

#test
{
    let source =
        """#main
           {
               var a = 0.1_f32
               var b = a * 3
               Swag.print(b == 0.3_f32, b, " ", cast(f64, a))
           }"""
    expectOutput(source, "true0.30000001 0.10000000")
}

#test
{
    let source =
        """#main
           {
               var a: s64 = 5
               var b: s32 = 3
               let c      = a * b
               var d: f32 = 2
               let e      = d * b
               Swag.print(c, #stringof(#typeof(c)), e, #stringof(#typeof(e)))
           }"""
    expectOutput(source, "15s646.0f32")
}

#test
{
    let source =
        """#main
           {
               var a = 5
               let b = -a + -3
               let c = -(a - 10)
               Swag.print(b, " ", c, " ", -1.5 * 2)
           }"""
    expectOutput(source, "-8 5 -3.0")
}

#test
{
    let source =
        """#main
           {
               var a = 2
               var b = 3
               var c = 4
               Swag.print(a + b * c, " ", (a + b) * c, " ", a << 1 + 1, " ", a | b & c, " ", a * b % 4, " ", a - b - c, " ", a + 1 < b + 1)
           }"""
    expectOutput(source, "14 20 8 2 2 -5 true")
}

#test
{
    let source =
        """#main
           {
               var x = 0b1010_1010_u8
               x &= 0x0F
               x |= 1
               x ^= 3
               x <<= 2
               Swag.print(x)
           }"""
    expectOutput(source, "32")
}

#test
{
    let source =
        """#main
           {
               var a = true
               var b = false
               Swag.print(a and not b, a != b, a == true, not a or b)
           }"""
    expectOutput(source, "truetruetruefalse")
}

#test
{
    let source =
        """func t(x: s32)->bool
           {
               Swag.print(x)
               return true
           }

           func f(x: s32)->bool
           {
               Swag.print(x)
               return false
           }

           #main { Swag.print(f(1) and t(2), t(3) or f(4), not (t(5) and f(6))) }"""
    expectOutput(source, "1356falsetruetrue")
}

#test
{
    let source =
        """#main
           {
               let c = 'é'
               Swag.print(c, cast(u32, c))
               for r in "ab"
               {
                   Swag.print(r)
               }
           }"""
    expectOutput(source, "2332339798")
}

#test
{
    let source =
        """#main
           {
               let y: s32 = Swag.S32.Min
               Swag.print(y, " ", -5, " ", Swag.S64.Min)
           }"""
    expectOutput(source, "-2147483648 -5 -9223372036854775808")
}

#test
{
    let source =
        """#main
           {
               var a             = 3
               let b: f32        = a > 2 ? 1 : 2
               let s             = a > 2 ? "x" : "yy"
               let p: maybe *s32 = a > 2 ? null : ref a
               Swag.print(b, s, s.count, p == null)
           }"""
    expectOutput(source, "1.0x1true")
}

#test
{
    let source =
        """func idx()->u64
           {
               Swag.print("i")
               return 1
           }

           #main
           {
               var a = [1, 2, 3]
               a[idx()] += 5
               a[idx()] *= 2
               Swag.print(a[1])
           }"""
    expectOutput(source, "ii14")
}

#test
{
    let source =
        """#main
           {
               var x = 5_f32
               x += 1
               x *= 2.5
               var y = 7_u64
               y -= 2
               y <<= 3
               Swag.print(x, y)
           }"""
    expectOutput(source, "15.040")
}

#test
{
    let source =
        """#main
           {
               var x = -2.5_f64
               Swag.print(Swag.floor(x), Swag.ceil(x), Swag.trunc(x), Swag.sqrt(-x * 3.6), " ", Swag.pow(-x, 2_f64))
           }"""
    expectOutput(source, "-3.0-2.0-2.03.0 6.25000000")
}

#test
{
    let source =
        """#main
           {
               Swag.print(Swag.countOnes(7_u32), " ", Swag.trailingZeros(8_u32), " ", Swag.leadingZeros(1_u32), " ", Swag.byteSwap(1_u16), " ", Swag.rol(0x81_u8, 1), " ", Swag.ror(0x81_u8, 1))
               Swag.print(#stringof(#typeof(Swag.countOnes(7_u8))))
           }"""
    expectOutput(source, "3 3 31 256 3 192u8")
}

#test
{
    let source =
        """#main
           {
               var x = 7_u8
               Swag.print(Swag.countOnes(x), Swag.trailingZeros(x << 2), Swag.byteSwap(0x1234_u16), " ", Swag.rol(x, 7), Swag.leadingZeros(x))
           }"""
    expectOutput(source, "3213330 1315")
}

#test
{
    let source =
        """#main
           {
               var a = 5_u8
               var b = 3_s32
               a += 1
               b += 1
               Swag.print(#stringof(#typeof(Swag.min(a, b))))
           }"""
    expectOutput(source, "s32")
}

#test
{
    let source =
        """#main
           {
               let x: u8  = Swag.U8.Max
               let y: s32 = Swag.S32.Min
               Swag.print(x, y)
           }"""
    expectOutput(source, "255-2147483648")
}

#test
{
    let source =
        """#main { var h = 0_u64
            let l = Swag.mulWide(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, ref h)
            Swag.print(l, " ", h)
            let m = Swag.mulWide(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, ref h)
            Swag.print(" ", m, " ", h)
            let n = Swag.mulWide(0x123456789ABCDEF1, 0xFEDCBA9876543210, 5, 0xFFFFFFFFFFFFFFF0, ref h)
            Swag.print(" ", n, " ", h) }"""
    expectOutput(source, "1 18446744073709551614 18446744073709551615 18446744073709551615 2470861660519989509 1305938385386173476")
}

#test
{
    let source =
        """#[Swag.StrictFloat]
           func f(a, b: f64)->f64 => a * b + a
           #main { Swag.print(f(1.5, 2.0)) }"""
    expectOutput(source, "4.50000000")
}

#test
{
    let source =
        """namespace Lib { const A = 3
            func g()->s32 => 4 }
           func f()->s32 { using Lib
            return A + g() }
           #main { Swag.print(f()) }
    """
    expectOutput(source, "7")
}

// Text literals decode their escape sequences.
#test
{
    expectOutput("#main { let s = \"a\\tb\\x41\"; Swag.print(s.count, s) }", "4a\tbA")
}

// Without the checks, the arithmetic wraps and nothing stops the program.
#test
{
    let source =
        """#main
           {
               var a = 2147483647
               var b = 200_u8
               a += 1
               Swag.assert(a > 0)
               Swag.print(a, " ", b * 2_u8, " ", cast(u8, a - 1))
           }"""
    expectTrap(source, .Overflow, 5, 7)
    expectOutput(source, "-2147483648 144 255", {safety: {overflow: false, asserts: false}})
}

// The limits of the conversions between integers and floats, computed while the program runs.
#test
{
    let source =
        """#[Swag.NoInline] func whole(x: f64)->s64 => cast(s64, x)
           #[Swag.NoInline] func half(x: u64)->f32 => cast(f32, x)
           #main
           {
               let low = -9223372036854775808.0_f64
               Swag.print(whole(low) == Swag.S64.Min, " ", cast #bit(u32, half(0x8000_0080_0000_0001_u64)))
           }"""
    expectOutput(source, "true 1593835520")
}

// The mathematical functions of the runtime are part of the program, with the same bits in every mode and in a
// constant.
#test
{
    let source =
        """func bits(x: f64)->u64 => cast #bit (u64, x)
           func bits32(x: f32)->u32 => cast #bit (u32, x)
           func wave(x: f64)->f64 => Swag.sin(x) * Swag.exp(x) + Swag.atan2(x, 2.0_f64)
           const Known = wave(0.75)
           func sin(x: f64)->f64 => x
           #main
           {
               var x = 5.319e255_f64
               var y = 0.75_f64
               var z = 1.5_f32
               var n = 1e6_f32
               Swag.print(bits(Swag.cos(x)) == bits(Swag.cos(5.319e255_f64)))
               Swag.print(bits(Swag.pow(y, 2.5)) == bits(Swag.pow(0.75_f64, 2.5_f64)))
               Swag.print(bits32(Swag.pow(z, 2.5)) == bits32(Swag.pow(1.5_f32, 2.5_f32)))
               Swag.print(bits32(Swag.tan(n)) == bits32(Swag.tan(1e6_f32)))
               Swag.print(bits(wave(y)) == bits(Known), sin(2))
           }"""
    expectOutput(source, "truetruetruetruetrue2.0")
}
