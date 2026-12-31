#global #[Swag.StrictSafety]
// Numbers, booleans and operators.

#test
{
    let source =
        """
            func f(x: u32)->u32 => x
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
            }
            """
    expectOutput(source, "255 1.0 false 255")
}

#test
{
    let source =
        """
            #main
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
            }
            """
    expectOutput(source, "true[2] f32[2] u161[3] u8[2] f32")
}

#test
{
    let source =
        """
            #main
            {
                var a = 300
                Swag.print(cast #wrap (u8, a), " ", cast(f32, a), " ", cast(s32, 2.9), " ", cast(s32, -2.9), " ", cast(bool, a), cast #bit (u32, 1.0_f32))
            }
            """
    expectOutput(source, "44 300.0 2 -2 true1065353216")
}

#test
{
    let source =
        """
            #main
            {
                var a = 300
                Swag.print(cast(u8, a))
            }
            """
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """
            #main
            {
                var a = -1
                Swag.print(cast(u32, a))
            }
            """
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """
            #main
            {
                var a = 7
                var b = -3
                Swag.print(a / b, " ", a % b, " ", b >> 1, " ", 1 << 4, " ", a & 3, a | 8, a ^ 1, " ", ~a, " ", b / 2)
            }
            """
    expectOutput(source, "-2 1 -2 16 3156 -8 -1")
}

#test
{
    let source =
        """
            #main
            {
                var a = 200_u8
                var c = 0xFFFF_FFFF_FFFF_FFFF
                Swag.print(a >> 1, " ", ~a, " ", c, " ", c / 10, " ", c % 10, " ", cast(s32, a) - 201)
            }
            """
    expectOutput(source, "100 55 18446744073709551615 1844674407370955161 5 -1")
}

#test
{
    let source =
        """
            #main
            {
                var a = 1_u32
                a -= 2
                Swag.print(a)
            }
            """
    expectTrap(source, .Overflow, 4, 7)
}

#test
{
    let source =
        """
            #main
            {
                var a = 1_s64 << 62
                Swag.print(a * 2)
            }
            """
    expectTrap(source, .Overflow, 4, 18)
}

#test
{
    let source =
        """
            #main
            {
                var a = 1
                var s = 33_u32
                Swag.print(a << s)
            }
            """
    expectTrap(source, .BadShift, 5, 18)
}

#test
{
    let source =
        """
            #main
            {
                var x = 200_u8
                x <<= 1
                Swag.print(x)
            }
            """
    expectOutput(source, "144")
}

#test
{
    let source =
        """
            #main
            {
                var a = 1.5
                var b = 2_f64
                b = a * b / 3 - 0.25
                Swag.print(a, " ", b, " ", -a, " ", a > 1, a <= 1.5, " ", cast(s32, a * 10))
            }
            """
    expectOutput(source, "1.50000000 0.75000000 -1.50000000 truetrue 15")
}

#test
{
    let source =
        """
            #main
            {
                var z = 0.0
                let n = z / z
                Swag.print(n == n, n != n, n < 1, 1 / z > 1000)
            }
            """
    expectOutput(source, "falsetruefalsetrue")
}

#test
{
    let source =
        """
            #main
            {
                var a = 1e10_f64
                Swag.print(cast(s32, a))
            }
            """
    expectTrap(source, .Overflow, 4, 16)
}

#test
{
    let source =
        """
            #main
            {
                var a = -128_s8
                a = -a
                Swag.print(a)
            }
            """
    expectTrap(source, .Overflow, 4, 9)
}

#test
{
    let source =
        """
            #main
            {
                var a = Swag.S32.Min
                var b = -1
                Swag.print(a / b)
            }
            """
    expectTrap(source, .Overflow, 5, 18)
}

#test
{
    let source =
        """
            #main
            {
                var a = Swag.S32.Min
                var b = -1
                Swag.print(a % b)
            }
            """
    expectTrap(source, .Overflow, 5, 18)
}

#test
{
    let source =
        """
            #main
            {
                var a = Swag.S32.Min
                var b = -1
                a /= b
                Swag.print(a)
            }
            """
    expectTrap(source, .Overflow, 5, 7)
}

#test
{
    let source =
        """
            #main
            {
                var a = -5
                var f = -2.5
                Swag.print(Swag.abs(a), Swag.abs(f), Swag.min(a, 3), Swag.max(f, 1))
            }
            """
    expectOutput(source, "52.50000000-51.0")
}

#test
{
    let source =
        """
            #main
            {
                var a = 0xFFFF_FFFF_u32
                var b = cast(u64, a) * a
                Swag.print(b, " ", b >> 32, " ", cast #wrap (s32, a))
            }
            """
    expectOutput(source, "18446744065119617025 4294967294 -1")
}

#test
{
    let source =
        """
            #main
            {
                var a = 2147483647
                a = a + #wrap 1
                var b = 250_u8
                b += #wrap 10
                Swag.print(a, " ", b)
            }
            """
    expectOutput(source, "-2147483648 4")
}

#test
{
    let source =
        """
            #main
            {
                var a = 2147483647
                a += 1
                Swag.print(a)
            }
            """
    expectTrap(source, .Overflow, 4, 7)
}

#test
{
    let source =
        """
            #main
            {
                var a = 0
                Swag.print(5 / a)
            }
            """
    expectTrap(source, .DivideByZero, 4, 18)
}

#test
{
    let source =
        """
            #main
            {
                var a = -7
                Swag.print(a / 2, a % 2, a / -2, a % -2)
            }
            """
    expectOutput(source, "-3-13-1")
}

#test
{
    let source =
        """
            #main
            {
                var a = 0.1_f32
                var b = a * 3
                Swag.print(b == 0.3_f32, b, " ", cast(f64, a))
            }
            """
    expectOutput(source, "true0.30000001 0.10000000")
}

#test
{
    let source =
        """
            #main
            {
                var a: s64 = 5
                var b: s32 = 3
                let c      = a * b
                var d: f32 = 2
                let e      = d * b
                Swag.print(c, #stringof(#typeof(c)), e, #stringof(#typeof(e)))
            }
            """
    expectOutput(source, "15s646.0f32")
}

#test
{
    let source =
        """
            #main
            {
                var a = 5
                let b = -a + -3
                let c = -(a - 10)
                Swag.print(b, " ", c, " ", -1.5 * 2)
            }
            """
    expectOutput(source, "-8 5 -3.0")
}

#test
{
    let source =
        """
            #main
            {
                var a = 2
                var b = 3
                var c = 4
                Swag.print(a + b * c, " ", (a + b) * c, " ", a << (1 + 1), " ", a | b & c, " ", a * b % 4, " ", a - b - c, " ", a + 1 < b + 1)
            }
            """
    expectOutput(source, "14 20 8 2 2 -5 true")
}

#test
{
    let source =
        """
            #main
            {
                var x = 0b1010_1010_u8
                x &= 0x0F
                x |= 1
                x ^= 3
                x <<= 2
                Swag.print(x)
            }
            """
    expectOutput(source, "32")
}

#test
{
    let source =
        """
            #main
            {
                var a = true
                var b = false
                Swag.print(a and not b, a != b, a == true, not a or b)
            }
            """
    expectOutput(source, "truetruetruefalse")
}

#test
{
    let source =
        """
            func t(x: s32)->bool
            {
                Swag.print(x)
                return true
            }

            func f(x: s32)->bool
            {
                Swag.print(x)
                return false
            }

            #main { Swag.print(f(1) and t(2), t(3) or f(4), not (t(5) and f(6))) }
            """
    expectOutput(source, "1356falsetruetrue")
}

#test
{
    let source =
        """
            #main
            {
                let c = 'é'
                Swag.print(c, cast(u32, c))
                for r in "ab"
                {
                    Swag.print(r)
                }
            }
            """
    expectOutput(source, "2332339798")
}

#test
{
    let source =
        """
            #main
            {
                let y: s32 = Swag.S32.Min
                Swag.print(y, " ", -5, " ", Swag.S64.Min)
            }
            """
    expectOutput(source, "-2147483648 -5 -9223372036854775808")
}

#test
{
    let source =
        """
            #main
            {
                var a             = 3
                let b: f32        = a > 2 ? 1 : 2
                let s             = a > 2 ? "x" : "yy"
                let p: maybe *s32 = a > 2 ? null : ref a
                Swag.print(b, s, s.count, p == null)
            }
            """
    expectOutput(source, "1.0x1true")
}

#test
{
    let source =
        """
            func idx()->u64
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
            }
            """
    expectOutput(source, "ii14")
}

#test
{
    let source =
        """
            #main
            {
                var x = 5_f32
                x += 1
                x *= 2.5
                var y = 7_u64
                y -= 2
                y <<= 3
                Swag.print(x, y)
            }
            """
    expectOutput(source, "15.040")
}

#test
{
    let source =
        """
            #main
            {
                var x = -2.5_f64
                Swag.print(Swag.floor(x), Swag.ceil(x), Swag.trunc(x), Swag.sqrt(-x * 3.6), " ", Swag.pow(-x, 2_f64))
            }
            """
    expectOutput(source, "-3.0-2.0-2.03.0 6.25000000")
}

#test
{
    let source =
        """
            #main
            {
                Swag.print(Swag.countOnes(7_u32), " ", Swag.trailingZeros(8_u32), " ", Swag.leadingZeros(1_u32), " ", Swag.byteSwap(1_u16), " ", Swag.rol(0x81_u8, 1), " ", Swag.ror(0x81_u8, 1))
                Swag.print(#stringof(#typeof(Swag.countOnes(7_u8))))
            }
            """
    expectOutput(source, "3 3 31 256 3 192u8")
}

#test
{
    let source =
        """
            #main
            {
                var x = 7_u8
                Swag.print(Swag.countOnes(x), Swag.trailingZeros(x << 2), Swag.byteSwap(0x1234_u16), " ", Swag.rol(x, 7), Swag.leadingZeros(x))
            }
            """
    expectOutput(source, "3213330 1315")
}

#test
{
    let source =
        """
            #main
            {
                var a = 5_u8
                var b = 3_s32
                a += 1
                b += 1
                Swag.print(#stringof(#typeof(Swag.min(a, b))))
            }
            """
    expectOutput(source, "s32")
}

#test
{
    let source =
        """
            #main
            {
                let x: u8  = Swag.U8.Max
                let y: s32 = Swag.S32.Min
                Swag.print(x, y)
            }
            """
    expectOutput(source, "255-2147483648")
}

#test
{
    let source =
        """
            #main { var h = 0_u64
             let l = Swag.mulWide(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, ref h)
             Swag.print(l, " ", h)
             let m = Swag.mulWide(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, ref h)
             Swag.print(" ", m, " ", h)
             let n = Swag.mulWide(0x123456789ABCDEF1, 0xFEDCBA9876543210, 5, 0xFFFFFFFFFFFFFFF0, ref h)
             Swag.print(" ", n, " ", h) }
            """
    expectOutput(source, "1 18446744073709551614 18446744073709551615 18446744073709551615 2470861660519989509 1305938385386173476")
}

#test
{
    let source =
        """
            #[Swag.StrictFloat]
            func f(a, b: f64)->f64 => a * b + a
            #main { Swag.print(f(1.5, 2.0)) }
            """
    expectOutput(source, "4.50000000")
}

#test
{
    let source =
        """
            namespace Lib { const A = 3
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
    expectOutput("#main { let s = \"a\\tb\\x41\"\n    Swag.print(s.count, s) }", "4a\tbA")
}

// Without the checks, the arithmetic wraps and nothing stops the program.
#test
{
    let source =
        """
            #main
            {
                var a = 2147483647
                var b = 200_u8
                a += 1
                Swag.assert(a > 0)
                Swag.print(a, " ", b * 2_u8, " ", cast(u8, a - 1))
            }
            """
    expectTrap(source, .Overflow, 5, 7)
    expectOutput(source, "-2147483648 144 255", {safety: {overflow: false, asserts: false}})
}

// The limits of the conversions between integers and floats, computed while the program runs.
#test
{
    let source =
        """
            #[Swag.NoInline] func whole(x: f64)->s64 => cast(s64, x)
            #[Swag.NoInline] func half(x: u64)->f32 => cast(f32, x)
            #main
            {
                let low = -9223372036854775808.0_f64
                Swag.print(whole(low) == Swag.S64.Min, " ", cast #bit(u32, half(0x8000_0080_0000_0001_u64)))
            }
            """
    expectOutput(source, "true 1593835520")
}

// The mathematical functions of the runtime are part of the program, with the same bits in every mode and in a
// constant.
#test
{
    let source =
        """
            func bits(x: f64)->u64 => cast #bit (u64, x)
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
            }
            """
    expectOutput(source, "truetruetruetruetrue2.0")
}

// A `cstring` counts its bytes when something asks for them, up to the one that is zero.
#test
{
    let source =
        """
            func opt(v: maybe const cstring)->u64 { return v.count }
            struct Holder { text: maybe cstring
             need: const cstring }
            const Empty: const cstring = cast(const cstring, ("").buffer)
            const Known = cast(string, cast(const cstring, ("hello").buffer))
            #assert(cast([..] const u8, Empty).count == 0)
            #assert(Known == "hello" and Known.count == 5)
            #main {
              var bytes: [4] u8 = ['a'_u8, 'b'_u8, 'c'_u8, 0]
              var c = cast(cstring, ref bytes[0])
              let place = ref c
              Swag.print(c.count, (deref place).count, opt(c), opt(null), " ", cast(string, c), " ", c[1], " ")
              for b in c { Swag.print(b, ",") }
              c[1] = 'z'
              Swag.print(c[1 until 3].count, cast([..] u8, c).count, Swag.makeSlice(c, 2).count, " ")
              let h = Holder{null, ("zz").buffer}
              Swag.print(h.text == null, h.need != null, cast(string, h.need), " ")
              bytes[2] = 0
              Swag.print(cast(string, cast(cstring, bytes)), " ", #typeof(c).name, " ", #typeof(h.need).name, " ")
              if h.text { Swag.print("no") }
              var other = h.text
              other = c
              if other { Swag.print(cast(u64, other) == cast(u64, ref bytes[0]), #sizeof(cstring)) }
              let boxed: any = c
              Swag.print(" ", boxed, c.buffer == ref bytes[0], c[0 to 1] == "az", c[0 to 1] == "ab")
            }
            """
    expectOutput(source, "3330 abc 98 97,98,99,232 truetruezz az cstring const cstring true8 aztruetruefalse")
}

#test
{
    expectTrap("#main { let c = cast(const cstring, (\"ab\").buffer)\n var i = 2\n i += 0\n Swag.print(c[i]) }", .Bounds, 4, 15)
}

#test
{
    let source =
        """
            var A: [2] s32
            var B: cstring = null
            func f(a: const cstring, b: maybe const cstring, c: cstring) {
              let d: cstring = a
              let e: string = a
              let g: [*] const u8 = a
              let h = cast([..] u8, a)
              discard b[0]
              discard cast(string, b)
              discard cast(cstring, ref A[0])
              c = a
              discard a[5 to 6]
              a[0] = 1
            }
            #assert(cast(const cstring, ("abc").buffer)[3] == 0)
            """
    let expected =
        """
            15:45 sema_err_index_out_of_range: index 3 is out of range for a sequence of size 3
            2:18 sema_err_cannot_cast: 'B' needs 'cstring', but its initial value has type 'null'
            4:20 sema_err_cannot_cast_const: cannot cast from 'const cstring' to 'cstring', because it would remove the 'const' qualifier
            5:19 sema_err_cannot_cast: 'e' needs 'string', but its initial value has type 'const cstring'
            5:19 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            6:25 sema_err_cannot_cast: 'g' needs '[*] const u8', but its initial value has type 'const cstring'
            7:11 sema_err_cannot_cast_const: cannot cast from 'const cstring' to '[..] u8', because it would remove the 'const' qualifier
            8:11 sema_err_nullable_index: cannot index a 'maybe const cstring' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant
            9:11 sema_err_cannot_cast: cannot cast from 'maybe const cstring' to 'string'
            10:11 sema_err_cannot_cast: cannot cast from '*s32' to 'cstring'
            11:3 sema_err_assign_to_const: cannot modify read-only parameter 'c' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            13:3 sema_err_assign_to_const: cannot assign to read-only storage
            """
    expectMessages(source, expected)
}

// ------------------------------------------------------------------------------------------------
// Late values

#test
{
    let source =
        """
            struct Item { value: s32 }
            struct Box
            {
            late item: *Item
            late name: string
            late list: [..] const s32
            late call: func(x: s32)->s32
            count: s32 = 3
            }
            impl Box
            {
            mtd const total()->s32 => .item.value + .count
            mtd set(it: *Item) { .item = it }
            }
            struct Outer { box: Box, late inner: *Box }
            var it = Item{value: 4}
            late var g: *Item
            late var gs: string
            namespace N { late var n: *Item }
            func twice(x: s32)->s32 => x * 2
            func make()->Box { var b = Box{count: 9}
                return b }
            #main
            {
            var b: Box
            Swag.print(b.item == null ? "unset " : "set ")
            b.item = ref it
            Swag.print(b.item == null ? "unset " : "set ")
            b.item.value += 1
            Swag.print(b.total(), " ")
            b.name = "abc"
            Swag.print(b.name, b.name.count, " ")
            let nums = [1, 2, 3]
            b.list = nums
            for x in b.list { Swag.print(x) }
            Swag.print(" ", b.call == null, "\\n")
            var o: Outer
            o.box.set(ref it)
            o.inner = ref b
            Swag.print(o.inner.item.value, o.box.item.value, o.inner.total(), "\\n")
            let p = ref b.item
            deref p = ref it
            let {item, count} = b
            Swag.print(item.value, count, "\\n")
            Swag.print(g == null, gs == null, N.n == null, "\\n")
            g = ref it
            N.n = g
            gs = "xyz"
            Swag.print(g.value, gs, N.n.value, "\\n")
            b.item = null
            Swag.print(b.item != null, null == b.item, "\\n")
            var c = make()
            Swag.print(c.item == null, c.count, "\\n")
            with c { .item = ref it
                Swag.print(.item.value, "\\n") }
            var arr: [2] Box
            arr[1].item = ref it
            Swag.print(arr[0].item == null, arr[1].item.value, "\\n")
            }
            """
    let expected = "unset set 8 abc3 123 true\n558\n53\ntruetruetrue\n5xyz5\nfalsetrue\ntrue9\n5\ntrue5\n"
    expectOutput(source, expected)
}

#test
{
    // A field of the current value is looked at in the same way.
    let source =
        """
            struct Box { late item: *s32 }
            impl Box
            {
              mtd isSet()->bool => .item != null
              mtd isBig()->bool { if .item != null and deref .item > 3 { return true }
                  return false }
            }
            #main
            {
              var it = 4
              var b: Box
              Swag.print(b.isSet(), b.isBig())
              b.item = ref it
              Swag.print(b.isSet(), b.isBig())
            }
            """
    expectOutput(source, "falsefalsetruetrue")
}

// A slice of values that are never null is read as one of values that can be, and not written so.
#test
{
    let source =
        """
            struct Item { value: s32 }
            func count(items: [..] const maybe *Item)->s32
            {
              var sum = 0
              for item in items { if item { sum += item.value } }
              return sum
            }
            #main
            {
              var a = Item{value: 2}
              var b = Item{value: 3}
              var both: [2] *Item = [ref a, ref b]
              Swag.print(count(both), count(both[1 to]))
            }
            """
    expectOutput(source, "53")
    let refused =
        """
            func fill(items: [..] maybe *s32) { items[0] = null }
            func pass(items: [..] *s32) { fill(items) }
            #main {}
            """
    let expected =
        """
            2:36 sema_err_cannot_cast: argument 1 for call to 'fill' has type '[..] *s32', but parameter 'items' needs '[..] maybe *s32'
            1:11 sema_note_parameter_declared_here: parameter 'items' of 'fill' is declared here
            """
    expectMessages(refused, expected)
}

// The arguments of an assertion can be named.
#test
{
    expectOutput("#main { let ok = 1\n    Swag.assert(ok == 1, message: \"never\")\n    Swag.print(ok) }", "1")
}

#test
{
    // A type names its fields for what does not read them.
    let source =
        """
            struct Q { deep: s16 }
            struct P { plain: s32, q: Q, free = 2.5 }
            alias A = P
            #main
            {
              Swag.print(#nameof(P.plain), #nameof(P.q.deep), #nameof(A.q), #nameof(P.free), " ")
              Swag.print(#nameof(#typeof(P.free)), #sizeof(P.q), #defined(P.plain), #defined(P.none))
            }
            """
    expectOutput(source, "plaindeepqfree f322truefalse")
    expectMessages("struct P { x: s32 }\n#main { let a = P.x\n    Swag.print(a) }", "2:19 sema_err_unknown_symbol: struct 'P' has no member 'x'")
}

#test
{
    let source =
        """
            struct Box { late item: *s32 }
            func read(ok: bool)->s32
            {
              var it = 4
              var b: Box
              if ok { b.item = ref it }
              return deref b.item
            }
            #main { Swag.print(read(true), read(false)) }
            """
    expectTrap(source, .NullAddress, 7, 17)
    expectTrap("late var name: string\n#main { Swag.print(name) }", .NullAddress, 2, 20)
}

#test
{
    let source =
        """
            struct Item { value: s32 }
            struct Box { late item: *Item, next: *Item, late bad: s32, late soft: maybe *Item, late text: string = "a" }
            struct Slot { late item: *Item }
            late var G: *Item
            func f(late p: *Item) { discard p }
            func g(cond: bool)->s32
            {
              var it = Item{value: 1}
              let b = Box{bad: 1}
              late var local: *Item
              discard local
              var s: Slot
              if s.item { return 0 }
              if G { return 1 }
              discard s.item == null
              var t: Slot
              discard t.item.value
              for _ in 3 { if cond { discard t.item } \n t.item = ref it }
              return t.item.value
            }
            """
    let expected =
        """
            2:55 sema_err_late_bad_type: 'late' needs a non-null nullable-capable type, not 's32'; [help] use a pointer, slice, string, interface or function type without 'maybe'
            2:71 sema_err_late_bad_type: 'late' needs a non-null nullable-capable type, not 'maybe *Item'; [help] use a pointer, slice, string, interface or function type without 'maybe'
            2:104 sema_err_late_with_initializer: a 'late' field cannot have an initializer; [help] 'late' means the field starts unset and receives its value later: remove the initializer or the modifier
            5:16 sema_err_late_not_field: 'late' can only qualify a struct field or a global variable; [help] give a local or parameter a safe initial value instead
            9:11 sema_err_struct_cast_missing_field_no_default: struct literal for 'Box' is missing required field 'next'; [help] initialize 'next', or give it a default value in the struct declaration
            2:32 sema_note_required_struct_field_declared_here: required field 'next' is declared here
            10:19 sema_err_late_not_field: 'late' can only qualify a struct field or a global variable; [help] give a local or parameter a safe initial value instead
            13:6 sema_err_late_read_never_set: 'late' field 'item' of 's' is read here, but no path assigns it first; [help] assign the field before this read, or compare it with null
            14:6 sema_err_bool_test_late_slot: a 'late' slot has type '*Item', which can never be null, so this condition does not ask whether the slot was set; [help] compare the slot with null
            17:11 sema_err_late_read_never_set: 'late' field 'item' of 't' is read here, but no path assigns it first; [help] assign the field before this read, or compare it with null
            """
    expectMessages(source, expected)
}

// In `?:`, an integer literal takes the type of the other arm.
#test
{
    let source =
        """
            func test(w: bool, k: u8)
            {
                let a = w ? 0x80_u8 : 0
                let b = w ? 1 : 2_s16
                let c = w ? k : 7
                let d = w ? 0 : not w ? 2 : 1
                Swag.print(#stringof(#typeof(a)), #stringof(#typeof(b)), #stringof(#typeof(c)), " ", a, " ", b, " ", c, " ", d, " ")
            }
            #main { test(true, 3)
                test(false, 3) }
            """
    expectOutput(source, "u8s16u8 128 1 3 0 u8s16u8 0 2 7 2 ")
}

// A literal that a variable shifts takes the type of what is around.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func test(k: u8, n: u64)
            {
                let a: u64 = 1 << (k * 33)
                let b     = n + (1 << (k * 33))
                let c     = (1 << (k + 40)) - 1 + n
                let d     = 1 << k
                let e     = k | (1 << k)
                Swag.print(a, " ", b, " ", c, " ", #stringof(#typeof(d)), #stringof(#typeof(e)), " ")
                Swag.print(n > (1 << k), (1 << k) < n, " ", cast #wrap (u8, 1 << (k * 9)))
            }
            #main { test(1, 5) }
            """
    expectOutput(source, "8589934592 8589934597 2199023255556 s32u8 truetrue 0")
}

// A named constant adapts to the sign of what is beside it when its value allows.
#test
{
    let source =
        """
            const A: s32 = 5
            const B: u64 = 7
            #[Swag.NoInline]
            func test(n: u64) { Swag.print(n < Swag.S32.Max, n + Swag.S8.Max, " ", A < B, A + B, #stringof(#typeof(A + B))) }
            #main { test(1) }
            """
    expectOutput(source, "true128 true12s64")
}

// A cast makes a struct from another one with the same types at the same places, whatever their names.
#test
{
    let source =
        """
            struct A { x, y: f32 }
            struct B { x, y: f32 }
            struct D { a, b: f32 }
            func f(b: B)->f32 => b.x
            #main { let a = A{1, 2}
                Swag.print(f(cast(B, a)))
                let d = cast(D, a)
                Swag.print(d.b) }
            """
    expectOutput(source, "1.02.0")
}

// A constant without a type has the one that a variable of the same value would have.
#test
{
    let source =
        """
            const Mark = 9.0
            const Precise = 0.45
            const Side = 32
            func width()->u32 => 4
            #main
            {
                const Local = 9.0
                var single = 2_f32
                var wide = 5_u64
                let small: u8 = Side
                Swag.print(#stringof(#typeof(Mark)), #stringof(#typeof(Precise)), #stringof(#typeof(Side)), #stringof(#typeof(Local * single)), " ")
                Swag.print(#stringof(#typeof(Mark * 0.45)), #stringof(#typeof(Side * width())), #stringof(#typeof(Side * wide)), small, " ")
                for x in Side
                {
                    Swag.print(-x, #stringof(#typeof(x)), " ")
                    break
                }

                for x in 0_u64 until Side
                {
                    Swag.print(#stringof(#typeof(x)), "\\n")
                    break
                }
            }
            """
    expectOutput(source, "f32f64s32f32 f32u32u6432 0s32 u64\n")
}

// `#cfg` names the configuration of the program.
#test
{
    let source =
        """
            #main
            {
                #static if #cfg == "release"
                {
                    Swag.print("release\\n")
                }
                else if #cfg == "devmode"
                {
                    Swag.print("other\\n")
                }
            }
            """
    expectOutput(source, "other\n")
}

// The buffer of an array of arrays points to the innermost elements.
#test
{
    let source =
        """
            const Pairs: [2, 3] s32 = [[1, 2, 3], [4, 5, 6]]
            #main
            {
                var copy = Pairs
                let last = copy.buffer + 3
                last[0] = 9
                Swag.print((Pairs.buffer + 3)[1], copy[1, 0], #stringof(#typeof(last)), "\\n")
            }
            """
    expectOutput(source, "59[*] s32\n")
}

// A character that a number moves is a character, and no longer a literal that adapts.
#test
{
    let source =
        """
            func digit(value: u8)->u8 => value < 10 ? '0' + value : 'a' + (value - 10)
            func point(value: u8)->u32 => '0' + value
            #main { Swag.print(digit(3), point(3), cast(u8, '0' + digit(1)), '0'_u8 + digit(1)) }
            """
    let expected =
        """
            1:30 sema_err_cannot_cast: return value has type 'rune', but function 'digit' returns 'u8'
            1:30 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func a(x: maybe *maybe *const u8)->bool => deref unwrap x == null
            func b(x: maybe **void)->bool => deref unwrap x == null
            #main { var p: maybe [*] u8 = null
             var q: maybe *void = null
             Swag.print(b(ref q), a(ref p)) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            func a(x: **s32) { discard x }
            #main { var n = 1
             let p: *const s32 = ref n
             a(ref p) }
            """
    let expected =
        """
            4:4 sema_err_cannot_cast: argument 1 for call to 'a' has type '*const (*const s32)', but parameter 'x' needs '**s32'
            1:8 sema_note_parameter_declared_here: parameter 'x' of 'a' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}()->T { const O = cast(T, #sizeof(T) == 1 ? 255 : (#sizeof(T) == 2 ? 65535 : 1))
             return O }
            const K: u8 = 1 == 1 ? 255 : 65535
            #main { Swag.print(f!{u8}(), " ", f!{u16}(), " ", f!{f32}(), " ", K) }
            """
    expectOutput(source, "255 65535 1.0 255")
}

#test
{
    let source =
        """
            const K: u8 = 1 == 2 ? 255 : 65535
            #main { discard K }
            """
    let expected =
        """1:30 sema_err_literal_overflow: literal '65535' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { const N = 3
             const M = 4_u64
             for i in N { let q = i * M
              #assert(#typeof(q) == s32)
              Swag.print(q) } }
            """
    expectOutput(source, "048")
}

// A negative number that has a type gives its bits to a cast without a sign.
#test
{
    let source =
        """
            #main
            {
                const N = -3_s32
                Swag.print(cast(u16, -120_s16), " ", cast(u64, -1_s32), " ", cast(u32, N + 1), "\\n")
            }
            """
    expectOutput(source, "65416 18446744073709551615 4294967294\n")
}

// A bound of a range without a type takes that of the other one.
#test
{
    let source =
        """
            #main
            {
                const Last = 7
                for x in 1_u8 to 7 { Swag.print(#nameof(#typeof(x)), " ")
                    break }
                for x in 1 to 7_u8 { Swag.print(#nameof(#typeof(x)), " ")
                    break }
                for x in 1_u8 to Last { Swag.print(#nameof(#typeof(x)), " ")
                    break }
                for x in 1_u8 to 7_u16 { Swag.print(#nameof(#typeof(x)), " ")
                    break }
                for x in 1_u8 to 7_s32 { Swag.print(#nameof(#typeof(x)), "\\n")
                    break }
            }
            """
    expectOutput(source, "u8 u8 u8 u16 s32\n")
}

// The numbers of a literal array take the type of those before them.
#test
{
    let source =
        """
            #main
            {
                let first  = [[1_u32, 0xF000_0000], [0xF000_0000, 2]]
                let second = [[1_u8, 2], [3, 4]]
                let third  = [[1_u8, 2], [3, 400]]
                Swag.print(#nameof(#typeof(first[0][0])), " ", #nameof(#typeof(second[0][0])), " ", #nameof(#typeof(third[0][0])), "\\n")
            }
            """
    expectOutput(source, "u32 u8 s32\n")
}
