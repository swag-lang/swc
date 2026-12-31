#global #[Swag.StrictSafety]
// Declarations and calls.

#test
{
    let source =
        """
            struct B { x: s32 }

            struct D
            {
                using b: B
                y:       s32
            }

            impl B { mtd inc() { .x += 1 } }
            #main
            {
                var d: D
                d.x = 4
                d.inc()
                Swag.print(d.b.x)
            }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func g(x: s32)->s32 => x
            #main
            {
                var f: maybe func(s32)->s32
                Swag.print(f == null)
                f = ref g
                if f != null
                {
                    Swag.print(f(3))
                }
            }
            """
    expectOutput(source, "true3")
}

#test
{
    let source =
        """
            func t(x: s32)->s32
            {
                Swag.print(x)
                return x
            }

            func g(a, b, c: s32) { Swag.print(" ", a, b, c) }
            #main
            {
                g(c: t(1), a: t(2), b: t(3))
                let z = t(4) + t(5) * t(6)
                discard z
            }
            """
    expectOutput(source, "123 231456")
}

#test
{
    let source =
        """
            func wide(x: u8)->u64     => x
            func wideS(x: s8)->s64    => x
            func f64of(x: f32)->f64   => x
            func sl()->[..] const s32 => [1, 2, 3]
            func inferw(x: u8)        => x
            #main
            {
                var a = 200_u8
                Swag.print(wide(a), " ", wideS(-3), " ", f64of(1.5), sl().count, " ", inferw(a))
            }
            """
    expectOutput(source, "200 -3 1.500000003 200")
}

#test
{
    let source =
        """
            const K = 2
            func f(x = K)->s32 => x

            namespace N
            {
                const K = 5
                func g()->s32 => f()
            }

            #main
            {
                const K = 9
                Swag.print(f(), N.g(), K)
            }
            """
    expectOutput(source, "229")
}

#test
{
    let source =
        """
            func t(x: s32)->s32
            {
                Swag.print(x)
                return x
            }

            struct S { v: s32 }

            impl S
            {
                mtd const g(a, b: s32)->s32
                {
                    Swag.print("g")
                    return a + b + .v
                }
            }

            func mk()->S
            {
                Swag.print("m")
                return {1}
            }

            #main { Swag.print(mk().g(t(4), t(5))) }
            """
    expectOutput(source, "m45g10")
}

#test
{
    let source =
        """
            func fib(n: s32)->s32 { return n < 2 ? n : fib(n - 1) + fib(n - 2) }
            #main { Swag.print(fib(15)) }
            """
    expectOutput(source, "610")
}

#test
{
    let source =
        """
            #main { Swag.print(isEven(10), isOdd(7)) }

            func isEven(n: s32)->bool
            {
                if n == 0
                {
                    return true
                }

                return isOdd(n - 1)
            }

            func isOdd(n: s32)->bool
            {
                if n == 0
                {
                    return false
                }

                return isEven(n - 1)
            }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            func gcd(a, b: u32)->u32 => b == 0 ? a : gcd(b, a % b)
            #main { Swag.print(gcd(1071, 462)) }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            func f(n: u64)->u64
            {
                if n == 0
                {
                    return 0
                }

                var a: [8] u64
                a[n % 8] = n
                return f(n - 1) + a[n % 8]
            }

            #main { Swag.print(f(500)) }
            """
    expectOutput(source, "125250")
}

#test
{
    let source =
        """
            func f(a: u8, b: s16, c: u64, d: f32, e: f64, g: bool, h: string, i: s8)->f64 { return cast(f64, a) + b + d + e + (g ? 1 : 0) + h.count + i + c }
            #main { Swag.print(f(255, -300, 10, 1.5, 2.25, true, "abc", -8)) }
            """
    expectOutput(source, "-35.25000000")
}

#test
{
    let source =
        """
            func twice(x: s32)->s32 => x * 2
            func apply(f: func(s32)->s32, x: s32)->s32 => f(x)
            #main
            {
                Swag.print(apply(ref twice, 4))
                let g = ref twice
                Swag.print(g(5))
            }
            """
    expectOutput(source, "810")
}

#test
{
    let source =
        """
            func f(x: s32, y = 5, z: s32 = 7)->s32 { return x * 100 + y * 10 + z }
            #main { Swag.print(f(1), " ", f(1, 2), " ", f(1, z: 3), " ", f(z: 1, x: 2)) }
            """
    expectOutput(source, "157 127 153 251")
}

#test
{
    let source =
        """
            func inc(p: *s32)->s32
            {
                deref p += 1
                return deref p
            }

            func g(a, b, c: s32) { Swag.print(a, b, c) }
            #main
            {
                var x = 1
                g(x, inc(ref x), x)
            }
            """
    expectOutput(source, "122")
}

#test
{
    let source =
        """
            #main
            {
                const K = 3
                let z = 4
                func f(x: s32)->s32 => x * K
                Swag.print(f(2), z)
            }
            """
    expectOutput(source, "64")
}

#test
{
    let source =
        """
            #main
            {
                func sq(x: s32)->s32 { return x * x }
                func sqq(x: s32)->s32 { return sq(sq(x)) }
                Swag.print(sqq(3))
            }
            """
    expectOutput(source, "81")
}

#test
{
    let source =
        """
            func f(x: s32) => x * 2.5
            #main { Swag.print(f(2)) }
            """
    expectOutput(source, "5.0")
}

#test
{
    let source =
        """
            namespace A.B
            {
                const K = 3
                func f()->s32 { return K }
            }

            namespace A { func g()->s32 { return B.f() + 1 } }
            #main { Swag.print(A.g(), A.B.K) }
            """
    expectOutput(source, "43")
}

#test
{
    let source =
        """
            const N = 4 * 2
            const M = N > 3 ? 10 : 20
            const S = "ab"

            struct X
            {
                a: u8
                b: u32
            }

            #assert(#sizeof(X) == 8)
            #assert(S.count == 2)
            var t: [N] s32
            #main { Swag.print(t.count, M, S) }
            """
    expectOutput(source, "810ab")
}

#test
{
    let source =
        """
            alias Int = s32
            struct P { x: Int }
            alias Q = P
            #main
            {
                var p: Q
                p.x = 3
                let z: Int = p.x
                Swag.print(z)
            }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            impl P { func two()->s32 => 2 }
            #main
            {
                Swag.print(P.two())
            }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct P { x: s32 = 3 }
            #main
            {
                let p: P
                Swag.print(p.x)
            }
            """
    expectOutput(source, "3")
}

// The parameters that take their default value do not choose between two functions.
#test
{
    let source =
        """
            func pick(x: s32, y: s32 = 10)->s32 => x + y
            func pick(x: f64, y: s32 = 20)->s32 => cast(s32, x) + y
            #main { Swag.print(pick(1_s32), " ", pick(2.0_f64)) }
            """
    expectOutput(source, "11 22")
}

// A large result is built where the caller wants it, which is never something the function can read.
#test
{
    let source =
        """
            struct Row { cells: [20] s64, count: s64 }
            struct Pair { first, second: Row }
            func start()->Row
            {
                var row: Row
                for i in 20 { row.cells[i] = i }
                row.count = 20
                return row
            }

            func turn(from: Row)->Row
            {
                var row: Row
                for i in 20 { row.cells[i] = from.cells[19 - i] * 2 }
                row.count = from.count + 1
                return row
            }

            #[Swag.Inline]
            func cellOf(row: Row, i: u32)->s64
            {
                Swag.assert(i < 20)
                return row.cells[i]
            }

            #main
            {
                var row = start()
                for _ in 3 { row = turn(row) }
                Swag.print(row.cells[0], " ", row.cells[19], " ", row.count)
                var pair: Pair
                pair.second = row
                pair.second = turn(pair.second)
                pair.first  = turn(pair.second)
                pair = {pair.second, pair.first}
                Swag.print(" ", cellOf(pair.first, 1), " ", cellOf(pair.second, 1), " ", pair.first.count)
            }
            """
    expectOutput(source, "152 0 23 16 576 24")
}

// A function without a receiver keeps the order of its arguments when a leading dot names it.
#test
{
    let source =
        """
            struct S { n: u64 }
            impl S
            {
                func join(a, b, c: u64)->u64 => a * 100 + b * 10 + c
                mtd both()->u64 => .join(1, 2, 3) + .n
            }
            #main { var s = S{1000}
                Swag.print(s.both(), " ", S.join(4, 5, 6)) }
            """
    expectOutput(source, "1123 456")
}

// A function declared in a method can take the same receiver, named or not.
#test
{
    let source =
        """
            struct S { n: s32 }
            impl S
            {
                mtd run(k: s32)->s32
                {
                    mtd one(a: s32)->s32 => .n + a
                    mtd const two(a: s32)->s32 => .n * a
                    mtd rec(a: s32)->s32 { if a == 0 { return 0 }
             .n += 1
             return rec(me, a - 1) + .two(a) }
                    return one(me, k) + two(me, k) + .one(1) + .two(5) + .rec(2)
                }
            }
            #main { var s = S{3}
                Swag.print(s.run(2)) }
            """
    expectOutput(source, "45")
}

// A method declared in a function with the receiver works on any value of the type.
#test
{
    let source =
        """
            struct S { n: s32 }
            struct T { n: s32 }
            impl S
            {
                mtd run() { mtd two()->s32 => .n
                    let t = S{1}
                    Swag.print(t.two(), .two()) }
            }
            #main { var s = S{3}
                s.run() }
            """
    expectOutput(source, "13")
}

// A local function can ask for the type of a variable of the one around.
#test
{
    let source =
        """
            struct S { p: s32 }
            impl S
            {
                #[Swag.Macro]
                mtd each(user: maybe *void = null, stmt: #code(var pix, data: maybe *void)) { var q = .p
                    #inject(stmt, pix = q, data = user) }
            }
            #main
            {
                let values = {g: 5}
                let show = func(u: *const void)
                {
                    let q = deref cast(*const #decltype(values), u)
                    Swag.print(q.g, #sizeof(values))
                }
                show(ref values)
                var s = S{4}
                var given = {fixed: 1.5, flag: true}
                s.each(ref given)
                {
                    let p = deref cast(*const #decltype(given), unwrap data)
                    pix += 1
                    Swag.print(p.fixed, p.flag, pix)
                }
            }
            """
    expectOutput(source, "541.50000000true5")
}

// The type of a pointer that a function returns says where a short name is.
#test
{
    let source =
        """
            struct Button
            {
                n: s32
            }
            var g_Button: Button
            impl Button
            {
                func createAt(n: s32)->*Button
                {
                    g_Button.n = n
                    return ref g_Button
                }

                func create()->*Button
                {
                    return .createAt(4)
                }
            }
            #main { Swag.print(Button.create().n, "\\n") }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            func next()->s32 { global var n = 10
             n += 1
             return n }
            func each!{T}()->s32 { global var n: s32
             n += 1
             return n }
            #main { discard next()
             Swag.print(next(), " ", next(), " ")
             Swag.print(each!{s32}(), each!{s32}(), each!{u8}(), " ")
             scope { global var a, b: s32 = 2
              a += b
              Swag.print(a, b) } }
            """
    expectOutput(source, "12 13 121 42")
}

#test
{
    let source =
        """
            func f()->s32
            {
                global var c = 1
                func g()->s32 { c += 1
                    return c }
                let h = func()->s32 => c * 10
                return g() + h()
            }
            #main { Swag.print(f(), " ", f()) }
            """
    expectOutput(source, "22 33")
}

#test
{
    let source =
        """
            func f() { global let c = 3
             c = 4 }
            #main { f() }
            """
    let expected =
        """
            2:2 sema_err_assign_to_let: cannot assign to 'let' variable 'c'; [help] declare it with 'var' if reassignment is needed
            1:23 sema_note_let_variable_declared_here: 'let' variable 'c' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct T { x: s32 }
            func twice(a: s32)->s32 => a * 2
            impl T { mtd g()->s32 => twice(3) }
            #main { var t: T
             Swag.print(t.g(), twice(4)) }
            """
    expectOutput(source, "68")
}

#test
{
    let source =
        """
            #main { Swag.print("a")
             { let a = 2
              Swag.print(a) } }
            """
    let expected =
        """2:2 sema_err_block_after_call_not_code: cannot pass this block to the preceding call, because the call takes no trailing code block; [help] write 'scope { ... }' to open a scope"""
    expectMessages(source, expected)
}

// A value that no variable holds takes any method, and a function without a receiver calls the others of its type.
#test
{
    let source =
        #raw """
            struct C { n: s32 }
            struct P { n: s32 }
            impl P
            {
            mtd read()->s32 => .n
            mtd twice()->s32 => .read() * 2
            func from(n: s32)->P => {n}
            func one()->C { return .make(1) }
            func make(n: s32)->C => {n}
            }
            #main { Swag.print(P.from(4).read(), P.from(3).twice(), P.one().n, "\n") }
            """
    expectOutput(source, "461\n")
}

// A function that takes a slice it can write fills an array without a value, and a nested function hides a field.
#test
{
    let source =
        #raw """
            struct P { n: string }
            func fill(p: [..] P)->u64 { for i in p.count { p[i].n = "a" }
                return p.count }
            struct S { inset: s32 }
            impl S
            {
            func make()->S
            {
               var result: S
               func inset(a: s32)->s32 => a + 1
               result.inset = inset(3)
               return result
            }
            }
            #main
            {
            var one: [4] P
            let count = fill(one)
            Swag.print(count, one[3].n, S.make().inset, "\n")
            }
            """
    expectOutput(source, "4a4\n")
}

// A generic function answers for a value when the method of that name of the type around takes something else.
#test
{
    let source =
        #raw """
            using Tools
            #[Swag.EnumFlags]
            enum F { A, B, C }
            struct L { f: F, n: s32 }
            namespace Tools
            {
            func add!{T}(flags: *T, value: T) { deref flags = deref flags | value }
            }
            impl L
            {
            mtd add(_, _, _: string) { .n += 1 }
            mtd go()->F { var s: L
                s.f.add(F.B)
                s.f.add(F.C)
                return s.f }
            }
            #main { var l: L
                Swag.print(cast(u32, l.go()), "\n") }
            """
    expectOutput(source, "6\n")
}

// A mixin without arguments declares what it holds in the `impl` that calls it.
#test
{
    let source =
        #raw """
            interface I { mtd accept(n: s32)->bool }
            #[Swag.Mixin]
            func acceptOwn()
            {
            mtd impl accept(n: s32)->bool => n == Id
            }
            struct A {}
            impl I for A
            {
            const Id = 3
            acceptOwn()
            }
            #main { var a: A
                let i = cast(I, a)
                Swag.print(i.accept(3), i.accept(4), "\n") }
            """
    expectOutput(source, "truefalse\n")
}

// The signature of a function and an alias inside another function can name the type of a variable of this one.
#test
{
    let source =
        """
            func map(n: s32)->s32 => n
            #main
            {
                var map: [3] s32 = [1, 2, 3]

                alias T = #decltype(map)
                func first(all: *T)->s32 => (deref all)[0]
                Swag.print(first(ref map))
            }
            """
    expectOutput(source, "1")
}

// A call through a type finds the functions of the scopes around the type.
#test
{
    let source =
        #raw """
            namespace Lib { namespace Tool { func make()->s32 => 1
                const K = 5 }
                struct T { n: s32 = 2, }
                func free(a: s32)->s32 => a * 2
                private func hid()->s32 => 9
                const C = 7
                var G = 4
                struct Q { a: s32 = 3 }
                impl T { func own()->s32 => free(1) + T.free(3) } }
            using Lib
            func top()->s32 => 11
            #main { Swag.print(T.own(), " ", T.free(4), " ", Lib.T.free(4), "\n") }
            """
    expectOutput(source, "8 8 8\n")
    expectMessages("namespace N { struct T { n: s32 }\n    const C = 1 }\n#main { Swag.print(N.T.C) }", "3:24 sema_err_unknown_symbol: struct 'T' has no member 'C'")
}
