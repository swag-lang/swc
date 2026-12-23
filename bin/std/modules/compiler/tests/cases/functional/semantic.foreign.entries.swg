#global private

using Core

// C calls a Swag function that takes or returns a structure through an entry, which receives it in registers. These
// functions are called by their address, from each engine and while the compiler runs.
#test
{
    expectOutput("""
        struct Small { a, b, c: u8 }
        struct Point { x, y: f32 }
        struct Real { value: f64 }
        struct Pair { a, b: s64 }
        struct Mixed { a: s64, b: f64 }
        struct Turned { a: f64, b: s32 }
        struct Large { a, b, c: s32, d: f64 }
        #[Swag.CallingConvention(.C)]
        {
            func small(k: s32, v: Small)->s32 => cast(s32, v.a) * 100 + cast(s32, v.b) * 10 + cast(s32, v.c) + k * 1000
            func makeSmall(k: s32)->Small => {cast(u8, k), cast(u8, k + 1), cast(u8, k + 2)}
            func point(v: Point, k: f32, w: Point)->Point => {v.x * k + w.x, v.y * k + w.y}
            func real(a: f64, v: Real)->Real => {a * v.value}
            func pair(v: Pair, k: s64)->Pair => {v.b + k, v.a - k}
            func mixed(v: Mixed, w: Turned)->Mixed => {v.a + cast(s64, w.b), v.b + w.a}
            func turned(v: Mixed, w: Turned)->Turned => {v.b, cast(s32, v.a) + w.b}
            func text(a: s32, s: string, b: s32)->string => a + b == 3 ? s[1 until s.count] : s
            func many(a, b, c, d, e: s64, p: Pair, f, g: s64, m: Mixed)->s64 => a + b * 2 + c * 3 + d * 4 + e * 5 + p.a * 6 + p.b * 7 + f * 8 + g * 9 + m.a + cast(s64, m.b)
            func large(a, b: s8, v: Large, c: u16, d: Point, e: Large)->Large
            {
                return {v.a + cast(s32, a), v.b + cast(s32, b), v.c + cast(s32, c) + e.c, v.d + cast(f64, d.x) + e.d}
            }
        }
        #[Swag.CallingConvention(.C)]
        {
            alias SmallCall = func(s32, Small)->s32
            alias SmallMake = func(s32)->Small
            alias PointCall = func(Point, f32, Point)->Point
            alias RealCall  = func(f64, Real)->Real
            alias PairCall  = func(Pair, s64)->Pair
            alias MixedCall = func(Mixed, Turned)->Mixed
            alias TurnedCall = func(Mixed, Turned)->Turned
            alias TextCall = func(s32, string, s32)->string
            alias ManyCall = func(s64, s64, s64, s64, s64, Pair, s64, s64, Mixed)->s64
            alias LargeCall = func(s8, s8, Large, u16, Point, Large)->Large
        }
        struct Calls { small: SmallCall, make: SmallMake, point: PointCall, real: RealCall, pair: PairCall, mixed: MixedCall, turned: TurnedCall, text: TextCall, many: ManyCall, large: LargeCall }
        #[Swag.NoInline]
        func check(c: *const Calls)
        {
            let made = c.make(7)
            Swag.print(made.a, made.b, made.c, " ", c.small(4, {1, 2, 3}), " ")
            let p = c.point({1.5, 2}, 2, {0.5, 1})
            Swag.print(cast(f64, p.x), ",", cast(f64, p.y), " ", c.real(1.5, {5}).value, " ")
            let q = c.pair(c.pair({3, 10}, 2), 100)
            Swag.print(q.a, ",", q.b, " ")
            let m = c.mixed({5, 1.5}, {2.25, 7})
            let t = c.turned({5, 1.5}, {2.25, 7})
            Swag.print(m.a, ",", m.b, " ", t.a, ",", t.b, " ", c.text(1, "xhello", 2), " ", c.many(1, 2, 3, 4, 5, {6, 7}, 8, 9, {10, 0.5}), " ")
            let v = Large{1, 2, 3, 4.5}
            let w = c.large(-1, 2, v, 65535, {0.25, 9}, {5, 6, 7, 1})
            Swag.print(w.a, ",", w.b, ",", w.c, ",", w.d, " ", v.a, v.b, v.c, " ")
        }
        func one(f: PairCall)->Pair => f({1, 2}, 3)
        #main
        {
            let c = Calls{ref small, ref makeSmall, ref point, ref real, ref pair, ref mixed, ref turned, ref text, ref many, ref large}
            check(ref c)
            let direct: PairCall = ref pair
            let r = direct({1, 2}, 3)
            const K = #run one(ref pair)
            Swag.print(r.a, r.b, " ", K.a, K.b)
        }
        """,
                 "789 4123 3.50000000,5.0 7.50000000 101,-88 12,3.75000000 1.50000000,12 hello 295 0,4,65545,5.75000000 123 5-2 5-2")
}

// A caller widens a small integer, whose other bits say nothing.
#test
{
    expectOutput("""
        #[Swag.CallingConvention(.C)]
        {
            func add(a: s8, b: u16, c: bool)->s32 => cast(s32, a) + cast(s32, b) + (c ? 1 : 0)
            alias Add = func(s8, u16, bool)->s32
        }

        #[Swag.NoInline]
        func run(call: Add, a: s8)->s32 => call(a, 65535, true)

        #main
        {
            Swag.print(run(ref add, -100))
        }
        """,
                 "65436")
}

// A function with the C convention receives a copy of a structure, even when it is called by its name.
#test
{
    expectOutput("""
        struct Value { a, b, c: u64 }

        #[Swag.CallingConvention(.C), Swag.NoInline]
        func change(value: Value, target: *Value)->u64
        {
            target.a = 13
            return value.a
        }

        #main
        {
            var value = Value{1, 2, 3}
            Swag.print(change(value, ref value), " ", value.a)
        }
        """,
                 "1 13")
}

// The convention of Windows holds in a program for another system, past the registers and for the ones that it keeps.
#test
{
    expectOutput("""
        struct Pair { a, b: s64 }
        struct Small { a, b, c: u8 }

        #[Swag.CallingConvention(.WindowsX64)]
        {
            func many(a: s64, b: f64, c: s8, d: f32, e: s16, f: Pair, g: f64, h: Small, i: f32)->Pair
            {
                return {a + cast(s64, c) + cast(s64, e) + f.a + cast(s64, h.b), f.b + cast(s64, b + d + g + i)}
            }

            alias Many = func(s64, f64, s8, f32, s16, Pair, f64, Small, f32)->Pair
        }

        #[Swag.NoInline]
        func run(call: Many, k: s64)->s64
        {
            var total = 0_s64
            var kept  = 0.5
            for i in 3_s64
            {
                let r = call(i, 1.5, -2, 2.5, -300, {k, 7}, 4, {1, 2, 3}, 8)
                total += r.a * 100 + r.b + k
                kept  *= 2
            }

            return total + cast(s64, kept)
        }

        #main
        {
            Swag.print(run(ref many, 1000))
        }
        """,
                 "213373")
}
