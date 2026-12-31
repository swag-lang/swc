#global #[Swag.StrictSafety]
#global private

// Vectors of the language.

// Builds vectors, reads and writes their lanes, and moves them as any other value.
#test
{
    let source =
        #raw """
            alias Four = #simd [4] s32
            struct Pair { tag: u8, wide: #simd [8] f32, four: Four }
            func bump(value: Four, amount: s32)->Four => value + amount
            func swap(pair: *Pair, value: Four)->Four
            {
            pair.four = [9, 9, 9, 9]
            return value
            }
            const Known: Four = [5, 6, 7, 8]
            #main
            {
            var pair: Pair
            pair.four = [1, 2, 3, 4]
            pair.wide[7] = 2.5
            let copy = pair.four
            pair.four[2] = 30
            let held = swap(ref pair, pair.four)
            Swag.print(#sizeof(Pair), #alignof(Four), #sizeof(Four), " ", copy[2], held[2], pair.four[0], pair.wide[7], "\n")
            let next = bump(Known, 10)
            var sum = 0
            for i in 4 { sum = sum * 100 + next[i] }
            Swag.print(sum, " ", (Swag.vecSplat(3_s32) * Known)[3], " ", #typeof(Four).name, "\n")
            let list = cast([4] s32, next)
            let bits = cast #bit (#simd [2] u64, cast(Four, [1, 0, 2, 0]))
            Swag.print(list[1], " ", bits[1], "\n")
            }
            """
    expectOutput(source, "641616 33092.50000000\n15161718 24 #simd [4] s32\n16 2\n")
}

// Gives each variable lanes of its own, when one constant fills them.
#test
{
    let source =
        #raw """
            alias Four = #simd [4] s32
            #[Swag.NoInline] func change(lanes: *Four) { deref lanes += 1_s32 }
            #[Swag.NoInline]
            func fresh()->s32
            {
            var lanes = Swag.vecSplat(5_s32)
            let first = lanes[0]
            change(ref lanes)
            lanes[1] = 9
            return first * 100 + lanes[0] * 10 + lanes[1]
            }
            #main
            {
            Swag.print(fresh(), " ", fresh(), "\n")
            var wide = Swag.vecSplatWide(-511_s16)
            let kept = Swag.vecSplatWide(-511_s16)
            wide /= -255_s16
            wide /= 2_s16
            Swag.print(wide[0], " ", wide[15], " ", kept[0], "\n")
            }
            """
    expectOutput(source, "569 569\n1 1 -511\n")
}

// Fills the lanes with a float that the program computes.
#test
{
    let source =
        #raw """
            alias Eight = #simd [8] f32
            alias Two   = #simd [2] f64
            #[Swag.NoInline] func scaled(lanes: Eight, by: f32)->Eight => lanes * Swag.vecSplatWide(by)
            #[Swag.NoInline] func filled(by: f32)->Eight => Swag.vecSplatWide(by)
            #[Swag.NoInline] func same(value: f64)->Two => Swag.vecSplat(value * 2)
            #main
            {
            let list = cast([8] f32, scaled(filled(1.5), 2))
            let two  = cast([2] f64, same(0.25))
            Swag.print(list[0] == 3, list[7] == 3, two[0] == 0.5, two[1] == 0.5, "\n")
            }
            """
    expectOutput(source, "truetruetruetrue\n")
}

// Applies every operator, on lanes that wrap.
#test
{
    let source =
        #raw """
            func show(value: #simd [4] s32) { for i in 4 { Swag.print(value[i], i == 3 ? "\n" : " ") } }
            func twist(a: #simd [16] u8, count: u32)->u32 => Swag.vecMask((a << count) == (a * cast(u8, 1 << count)))
            #main
            {
            let a: #simd [4] s32 = [7, -8, 2_147_483_647, 0]
            let b: #simd [4] s32 = [2, 3, 1, -5]
            show(a + b)
            show(a * b)
            show(a / 3)
            show(a % b[0])
            show(-a)
            show(~a & 15)
            show(a >> 1)
            let below = a < b
            Swag.print(below[1], " ", below[2], " ", Swag.vecMask(a >= b), "\n")
            let bytes = Swag.vecSplat(cast(u8, a[0])) + cast(#simd [16] u8, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 255])
            Swag.print(twist(bytes, 3) == 0xFFFF, twist(bytes, 1) == 0xFFFF, "\n")
            let long: #simd [2] s64 = [-5_000_000_000, 7]
            let next = (long * long) >> 3
            Swag.print(next[0], " ", next[1], "\n")
            let real: #simd [4] f32 = [1, 2.5, -3, 0]
            let half = 1.0 / (real + 1)
            Swag.print(half[0], " ", half[2], " ", Swag.vecMask(half > real), "\n")
            }
            """
    expectOutput(source, """
        9 -5 -2147483648 -5
        14 -24 2147483647 0
        2 -2 715827882 0
        1 0 1 0
        -7 8 -2147483647 0
        8 7 0 15
        3 -4 1073741823 0
        4294967295 0 13
        truetrue
        819156990786306048 6
        0.50000000 -0.50000000 12

        """)
}

// A shared power of two rounds signed quotients toward zero. A remainder keeps the dividend's sign.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [8] s16, b: #simd [8] s32, c: #simd [4] s64, d: #simd [2] u64)
            {
            let qa = a / -8
            let ra = a % 8
            let qb = b / 4
            let rb = b % -4
            let qc = c / -8
            let rc = c % -8
            let qd = d / 0x8000_0000_0000_0000_u64
            let rd = d % 0x8000_0000_0000_0000_u64
            var bad = 0
            for i in 8
            {
                if qa[i] != a[i] / -8 or ra[i] != a[i] % 8 { bad += 1 }
                if qb[i] != b[i] / 4 or rb[i] != b[i] % -4 { bad += 1 }
            }
            for i in 4
            {
                if qc[i] != c[i] / -8 or rc[i] != c[i] % -8 { bad += 1 }
            }
            for i in 2
            {
                if qd[i] != d[i] >> 63 or rd[i] != (d[i] & 0x7FFF_FFFF_FFFF_FFFF) { bad += 1 }
            }

            let e: #simd [4] s32 = [-33, -1, 0, 17]
            const Uniform: #simd [4] s32 = [8, 8, 8, 8]
            const Mixed: #simd [4] s32 = [2, 4, -8, 16]
            let equal = e / Uniform
            let other = e / Mixed
            for i in 4
            {
                if equal[i] != e[i] / 8 or other[i] != e[i] / Mixed[i] { bad += 1 }
            }
            Swag.print(bad)
            }
            #main
            {
            check([-32768, -17, -8, -1, 0, 7, 8, 32767], [-2147483648, -7, -4, -1, 0, 3, 4, 2147483647],
                  [-9223372036854775808, -7, 8, 9223372036854775807], [0, 0xFFFF_FFFF_FFFF_FFFF])
            }
            """
    expectOutput(source, "0")
}

// Exercise a shared non-power divisor with negative factors and the unsigned extra bit.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [8] s16, b: #simd [8] s32, c: #simd [8] u16, d: #simd [8] u32)
            {
            let qa = a / -7
            let ra = a % 7
            let qb = b / 3
            let rb = b % -7
            let qc = c / 7
            let rc = c % 5
            let qd = d / 7
            let rd = d % 3
            var bad = 0
            for i in 8
            {
                if qa[i] != a[i] / -7 or ra[i] != a[i] % 7 { bad += 1 }
                if qb[i] != b[i] / 3 or rb[i] != b[i] % -7 { bad += 1 }
                if qc[i] != c[i] / 7 or rc[i] != c[i] % 5 { bad += 1 }
                if qd[i] != d[i] / 7 or rd[i] != d[i] % 3 { bad += 1 }
            }
            Swag.print(bad)
            }
            #main
            {
            check([-32768, -17, -7, -1, 0, 7, 8, 32767], [-2147483648, -7, -4, -1, 0, 3, 4, 2147483647],
                  [0, 3, 6, 7, 8, 32768, 65534, 65535], [0, 3, 6, 7, 8, 2147483648, 4294967294, 4294967295])
            }
            """
    expectOutput(source, "0")
}

// A dynamic divisor shares the factor. The correction includes exact multiples and the least signed number.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [8] s16, b: #simd [4] u32, x: s16, y: u32)
            {
            let qa = a / x
            let ra = a % x
            let qb = b / y
            let rb = b % y
            var bad = 0
            for i in 8
            {
                let v = cast(s32, a[i])
                let q = v / cast(s32, x)
                if qa[i] != cast(s16, q == 32768 ? -32768 : q) or ra[i] != v % cast(s32, x) { bad += 1 }
            }
            for i in 4
            {
                if qb[i] != b[i] / y or rb[i] != b[i] % y { bad += 1 }
            }
            Swag.print(bad)
            }
            #main
            {
            let a: #simd [8] s16 = [-32768, -21, -7, -1, 0, 7, 8, 32767]
            let b: #simd [4] u32 = [7, 2147483648, 4294967292, 4294967295]
            check(a, b, -7, 7)
            check(a, b, -1, 1)
            check(a, b, -32768, 0xFFFF_FFFF)
            check(a, b, 32767, 0x8000_0001)
            }
            """
    expectOutput(source, "0000")
}

// A dynamic zero still traps at the vector division.
#test
{
    let source =
        #raw """
            #main
            {
                let a: #simd [4] s32 = [1, 2, 3, 4]
                var d = 0
                let q = a / d
                Swag.print(q[0])
            }
            """
    expectTrap(source, .DivideByZero, 5, 15)
}

// Each divisor supplies its own factor and sign. Odd dwords need the odd factor.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [8] s32, b: #simd [8] u16)
            {
            const X: #simd [8] s32 = [-1, 3, -7, 9, -15, 2, -63, 255]
            const Y: #simd [8] u16 = [1, 7, 3, 5, 65535, 32768, 32769, 2]
            let qa = a / X
            let ra = a % X
            let qb = b / Y
            let rb = b % Y
            var bad = 0
            for i in 8
            {
                if qa[i] != a[i] / X[i] or ra[i] != a[i] % X[i] { bad += 1 }
                if qb[i] != b[i] / Y[i] or rb[i] != b[i] % Y[i] { bad += 1 }
            }
            Swag.print(bad)
            }
            #main
            {
            check([-1, -2147483648, -14, 8, 15, 11, -127, 2147483647], [0, 7, 5, 9, 65535, 32767, 32770, 65534])
            }
            """
    expectOutput(source, "0")
}

// Each signed qword has its own direction and count, including zero and the highest bit.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [4] s64)
            {
            const X: #simd [4] s64 = [-1, 8, -9223372036854775808, -32]
            let q = a / X
            let r = a % X
            Swag.print(q[0], " ", q[1], " ", q[2], " ", q[3], " ", r[0], " ", r[1], " ", r[2], " ", r[3])
            }
            #main
            {
            check([-9223372036854775808, -17, -9223372036854775808, 95])
            }
            """
    expectOutput(source, "-9223372036854775808 -2 1 -2 0 -1 0 31")
}

// A word divided by one needs its original bits, including the high bit.
#test
{
    let source =
        #raw """
            #[Swag.NoInline]
            func check(a: #simd [8] s16, b: #simd [8] u16)
            {
            const X: #simd [8] s16 = [-1, 1, 2, -4, 8, 16, -32, -32768]
            const Y: #simd [8] u16 = [1, 8, 32768, 2, 4, 256, 1, 16384]
            let qa = a / X
            let qb = b / Y
            var bad = 0
            for i in 8
            {
                let x = cast(s32, a[i]) / cast(s32, X[i])
                if qa[i] != cast(s16, x == 32768 ? -32768 : x) or qb[i] != b[i] / Y[i] { bad += 1 }
            }
            Swag.print(bad)
            }
            #main
            {
            check([-32768, -1, 31, -8, -15, 7, 64, -32768], [65535, 32768, 65535, 7, 5, 771, 32769, 32768])
            }
            """
    expectOutput(source, "0")
}

// Runs the intrinsics on constants and on numbers only known when the program runs.
#test
{
    let source =
        #raw """
            func number(value: u32)->u32 => value
            #main
            {
            let a: #simd [4] u32 = [number(1), number(20), 3, 40]
            let b = Swag.vecSplat(number(10))
            let least = Swag.min(a, b)
            Swag.print(Swag.vecReduceAdd(a), " ", Swag.vecReduceMax(least), " ", Swag.vecReduceXor(a), "\n")
            let mixed = Swag.vecShuffle2(a, b, [3, 4, 0, 1])
            let turned = Swag.vecShuffle(a, [number(3), 2, 1, 0])
            Swag.print(mixed[0], " ", mixed[1], " ", mixed[3], " ", turned[0], " ", turned[3], "\n")
            let both = Swag.vecJoin(a, b)
            Swag.print(Swag.vecHalfHi(both)[0], " ", Swag.vecReduceAdd(Swag.vecWidenLo(both)), "\n")
            let picked = Swag.vecSelect(a > b, a, b)
            Swag.print(picked[0], " ", picked[1], " ", Swag.vecAny(a == b), Swag.vecAll(a != b), "\n")
            let ones = Swag.countOnes(a)
            let zeros = Swag.leadingZeros(a)
            Swag.print(ones[2], " ", zeros[2], " ", Swag.rol(a, 31)[0], " ", Swag.byteSwap(a)[0], "\n")
            let product = Swag.vecCarrylessMul(cast(#simd [2] u64, [5, 0]), [0, 3], 0x10)
            Swag.print(product[0], " ", Swag.vecMulHigh(a << 30, b)[1], "\n")
            }
            """
    expectOutput(source, "64 10 62\n40 10 20 40 1\n10 41\n10 20 falsetrue\n2 30 2147483648 16777216\n15 0\n")
}

// Refuses what a vector does not do.
#test
{
    let source =
        #raw """
            func f(a, b: #simd [4] s32, c: #simd [4] u32, d: #simd [4] f32)
            {
            discard a / b
            discard a + c
            discard d & d
            discard -c
            discard a == c
            let e: #simd [4] s32 = [1, 2, 3]
            let g = cast(#simd [4] s32, true)
            let h: #simd [2] bool = [true, false]
            }
            #main { }
            """
    let expected =
        """
            3:11 sema_err_simd_operator: '#simd [4] s32' does not support operator '/' on its lanes
            4:11 sema_err_binary_operand_type: binary operator '+' cannot be applied to types '#simd [4] s32' and '#simd [4] u32'
            4:9 sema_note_operand_has_type: operand has type '#simd [4] s32'
            5:11 sema_err_simd_operator: '#simd [4] f32' does not support operator '&' on its lanes
            6:9 sema_err_negate_unsigned: cannot negate an unsigned type '#simd [4] u32'
            7:11 sema_err_compare_operand_type: cannot compare '#simd [4] s32' with '#simd [4] u32' using '=='
            7:9 sema_note_operand_has_type: operand has type '#simd [4] s32'
            8:24 sema_err_simd_lane_count: '#simd [4] s32' needs 4 lane values, found 3
            9:9 sema_err_cannot_cast: cannot cast from 'bool' to '#simd [4] s32'
            10:8 sema_err_simd_element_type: a '#simd' vector accepts u8, s8, u16, s16, u32, s32, u64, s64, f32 or f64 lanes, found 'bool'
            """
    expectMessages(source, expected)
}

// Refuses a vector where the C convention has no rule for it.
#test
{
    let source =
        """
            #[Swag.Foreign("c", callconv: Swag.CallConv.C)]
            func take(count: s32, v: #simd [4] s32)
            #[Swag.Foreign("c", callconv: Swag.CallConv.C)]
            func give()->#simd [4] f32
            #main { }
            """
    let expected =
        """
            2:6 sema_err_foreign_simd_type: a foreign function with a C calling convention does not accept the simd type '#simd [4] s32'; [help] simd values only cross a foreign boundary with 'callconv: Swag.CallConv.Swag'
            4:6 sema_err_foreign_simd_type: a foreign function with a C calling convention does not accept the simd type '#simd [4] f32'; [help] simd values only cross a foreign boundary with 'callconv: Swag.CallConv.Swag'
            """
    expectMessages(source, expected)
}

// Refuses to write in the vector that one constant fills, which no variable holds.
#test
{
    expectMessages("#main { Swag.vecSplat(1_s32) = Swag.vecSplat(2_s32) }",
                   "1:14 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first")
}

// A variable has its own copy of the vector that it starts with, a constant or another variable.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func divide()->s16
            {
                var v = Swag.vecSplat(-511_s16)
                v /= -255_s16
                return cast([8] s16, v)[7]
            }
            #[Swag.NoInline]
            func set()->s16
            {
                var v = Swag.vecSplat(-511_s16)
                let old = cast([8] s16, v)[7]
                v = Swag.vecSplat(5_s16)
                return old + cast([8] s16, v)[7]
            }
            #[Swag.NoInline]
            func share(a: #simd [4] s32)->s32
            {
                var v = a << 0
                v += 1
                var w = v >> 0
                w /= 3
                return cast([4] s32, a)[1] * 100 + cast([4] s32, v)[1] * 10 + cast([4] s32, w)[1]
            }
            #main
            {
                Swag.print(divide(), " ", divide(), " ", divide(), " ")
                Swag.print(set(), " ", set(), " ", share(Swag.vecSplat(8_s32)))
            }
            """
    expectOutput(source, "2 2 2 -506 -506 893")
}

// A number fills the lanes of a vector where one is expected, and an array literal beside a vector has the type of it.
#test
{
    let source =
        """
            alias F32x2 = #simd [2] f32
            alias F32x3 = #simd [3] f32
            alias F32x4 = #simd [4] f32
            alias U8x32 = #simd [32] u8
            struct Light
            {
             color: F32x3, power: F32x4 = 2, }
            func clamp!{T}(x, low, high: T)->T => Swag.min(Swag.max(x, low), high)
            func gray(x: f32)->F32x3 => x
            func one(v: F32x3)->f32 => v.x + v.y + v.z
            func pick(_: F32x3)->string => "vector"
            func pick(_: f32)->string => "number"
            func show(v: F32x3) { Swag.print(v.x, " ", v.y, " ", v.z, "\\n") }
            #main
            {
                let a: F32x3 = [1, 2, 2]
                var x = 3_f32
                let half: F32x3 = 0.5
                let run: F32x4 = x
                let bytes: U8x32 = 7
                const K: F32x4 = 0.25
                show(half)
                Swag.print(run.w, bytes[31], K.w, "\\n")
                show(a + [1, 1, 1])
                show([x, 1, 1] - a)
                show(a * [x, x + 1, 0.5])
                show([1, 1, 1] - a * 2)
                var b = a
                b = 0
                show(b)
                b = x
                show(b)
                b *= [1, 2, 3]
                show(b)
                let v: F32x3 = [1, 2, 3] + 2_f32
                show(v)
                show(clamp(a, 0, 1.5))
                show(clamp(1.5, a, 2))
                show(gray(x))
                Swag.print(one(2), pick(1), pick(a), "\\n")
                let l = Light{color: 1}
                show(l.color)
                Swag.print(l.power.z, "\\n")
                let both: [2] F32x3 = [0, 1]
                show(both[1])
                let many: [3] F32x2 = 4
                Swag.print(many[2].y, "\\n")
                show(x > 2 ? a : 0)
                show(x > 2 ? [1, 2, 3] : a)
                show(cast(F32x3, x))
                show((a + [1, 1, 1]) * [2, 2, 2])
            }
            """
    let expected =
        """
            0.50000000 0.50000000 0.50000000
            3.070.25000000
            2.0 3.0 3.0
            2.0 -1.0 -1.0
            3.0 8.0 1.0
            -1.0 -3.0 -3.0
            0.0 0.0 0.0
            3.0 3.0 3.0
            3.0 6.0 9.0
            3.0 4.0 5.0
            1.0 1.50000000 1.50000000
            1.50000000 2.0 2.0
            3.0 3.0 3.0
            6.0numbervector
            1.0 1.0 1.0
            2.0
            1.0 1.0 1.0
            4.0
            1.0 2.0 2.0
            1.0 2.0 3.0
            3.0 3.0 3.0
            4.0 6.0 6.0

            """
    expectOutput(source, expected)
}

// A number only fills the lanes of a parameter when no function takes the arguments as they are.
#test
{
    let source =
        """
            alias F32x3 = #simd [3] f32
            alias F32x4 = #simd [4] f32
            func max!{T}(x, y: T)->T => Swag.max(x, y)
            func max(x, y: f32)->f32 => Swag.max(x, y)
            func max!{T}(x, y, z: T)->T => Swag.max(Swag.max(x, y), z)
            func lerp(x, y, factor: f32)->f32 => x + (y - x) * factor
            func lerp(x, y: F32x3, factor: f32)->F32x3 => x + (y - x) * factor
            func lerp(x, y, factor: F32x4)->F32x4 => x + (y - x) * factor
            func show(v: F32x3) { Swag.print(v.x, " ", v.y, " ", v.z, "\\n") }
            #main
            {
                let a: F32x3 = [1, -2, 2]
                let q: F32x4 = [1, -2, 2, 0]
                show(max(a, 0))
                show(max(1.5, a))
                Swag.print(max(1, 2), max(1_f32, 2.5), "\\n")
                show(max(a, 0, 1))
                show(lerp(a, 0, 0.5))
                show(lerp(a, [1, 1, 1], 0.5))
                Swag.print(lerp(q, 0, 0.5).z, lerp(1, 2, 0.5), "\\n")
            }
            """
    let expected =
        """
            1.0 0.0 2.0
            1.50000000 1.50000000 2.0
            22.50000000
            1.0 1.0 2.0
            0.50000000 -1.0 1.0
            1.0 -0.50000000 1.50000000
            1.01.50000000

            """
    expectOutput(source, expected)
}

// What a literal beside a vector holds is checked as what a vector is made from.
#test
{
    let source =
        """
            alias F32x3 = #simd [3] f32
            #main
            {
                let a: F32x3 = [1, 2, 2]
                discard a + [1, 1]
                discard a + [1, "x", 1]
                let b: F32x3 = 1_f64
                let c: #simd [4] s32 = 0.5
                discard (b, c)
            }
            """
    let expected =
        """
            5:17 sema_err_simd_lane_count: '#simd [3] f32' needs 3 lane values, found 2
            6:21 sema_err_cannot_cast: cannot cast from 'string' to 'f32'
            7:20 sema_err_cannot_cast: 'b' needs '#simd [3] f32', but its initial value has type 'f64'
            7:20 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            8:28 sema_err_cannot_cast: 'c' needs '#simd [4] s32', but its initial value has type 'float'
            8:28 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

// The number of elements of a literal tells apart two functions that take vectors.
#test
{
    let source =
        """
            func lanes(_: #simd [2] f32)->s32 => 2
            func lanes(_: #simd [3] f32)->s32 => 3
            #main { Swag.print(lanes([1, 2]), " ", lanes([1, 2, 3]), "\\n") }
            """
    let expected =
        """
            2 3

            """
    expectOutput(source, expected)
}
