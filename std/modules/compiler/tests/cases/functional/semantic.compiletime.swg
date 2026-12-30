#global #[Swag.StrictSafety]
// Values computed while the program is compiled.

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x * 2 }
            const A = f(3)
            #main { Swag.print(A) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x * 2 }
            const A = #run f(3)
            #assert(f(2) == 4)
            var G = f(5)
            var T: [f(2)] u8
            #main { const B = f(4)
             let c = #run f(7)
             #assert(f(3) == 6)
             #static if f(1) == 2 { Swag.print(A, B, c, G, T.count) }
             switch c { case f(7): Swag.print("y") default: break }
             let v = 5
             var w = v
             w += 1
             Swag.print(#run { var s = 0
              for i in 10 { s += i }
              return s }) }
            """
    expectOutput(source, "6814104y45")
}

#test
{
    let source =
        """
            var G = 5
            const A = #run G
            #main { Swag.print(A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            var G = 5
            func g()->s32 => G
            const A = #run g()
            #main { Swag.print(A) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x * 2 }
            #main { var w = 1
             w += 2
             const A = f(w)
             const B = #run w + 1
             let c = #run { return w }
             Swag.print(A, B, c) }
            """
    let expected =
        """
            4:12 sema_err_expr_not_const: expression needs a compile-time value
            4:14 sema_note_not_constant: 'w' is not a compile-time constant (it is a variable)
            5:17 sema_err_expr_not_const: expression needs a compile-time value
            5:17 sema_note_not_constant: 'w' is not a compile-time constant (it is a variable)
            6:24 sema_err_unknown_symbol: unknown name 'w'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { Swag.assert(x > 3)
                return x * 2 }
            const A = f(1)
            #main { Swag.print(A) }
            """
    let expected =
        """1:28 sema_err_assert_failed: assertion does not hold: x > 3"""
    expectMessages(source, expected)
}

// A function with a large variable can come after a long loop.
#test
{
    let source =
        """
            func big(x: u64)->u64 { var buf: [1200000] u8
                buf[x % 1200000] = 3
                return buf[x % 1200000] }
            const A = #run { var s: u64
             for i in 1000000_u64 { s ^= i * #wrap 7 }
             return big(s) }
            #main { Swag.print(A) }
            """
    expectOutput(source, "3")
}

// A check that does not hold is an error, and the evaluation goes on.
#test
{
    let source =
        """
            func f()->s32 { var a = 0
                Swag.check(a == 1)
                a += 1
                Swag.check(a == 2, "again")
                return a + 1 }
            const A = #run f()
            #assert(A == 2)
            #main { Swag.print(A) }
            """
    let expected =
        """
            2:10 sema_err_check_failed: check does not hold: a == 1
            4:10 sema_err_check_failed: check does not hold: again
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { let y = 0 * x
                return 5 / y }
            const A = f(1)
            #main { Swag.print(A) }
            """
    let expected =
        """2:14 safety_err_runtime: division by zero"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32, s: string, l: [..] const s32 }
            func f(x: s32)->P { return {x, "abc", [1, 2, 3]} }
            const A = f(1)
            const T: [3] s32 = #run { var t: [3] s32
             for i in 3 { t[i] = cast(s32, i) * 2 }
             return t }
            func s()->string { return "hey" }
            const S = s()
            #main { Swag.print(A.x, A.s, A.l[1], T[2], S) }
            """
    expectOutput(source, "1abc24hey")
}

#test
{
    let source =
        """
            struct P { x: s32, s: string, l: [..] const s32 }
            func f(x: s32)->P { return {x, "abc", [1, 2, 3]} }
            const A = #run f(1)
            #main { Swag.print(A.x, A.s, A.l[1]) }
            """
    expectOutput(source, "1abc2")
}

#test
{
    let source =
        """
            func f()->string { var b: [3] u8 = [65, 66, 67]
             return Swag.makeString(ref b[0], 3) }
            const A = f()
            #main { Swag.print(A) }
            """
    let expected =
        """
            3:11 sema_err_constant_storage_not_static: cannot materialize this compile-time value because it points outside static storage; [help] copy the needed data into a fixed-size array in '#run'
            2:2 sanity_err_borrow_escape: borrowed data from local variable 'b' escapes through a return value; [help] copy the data or keep 'b' alive longer
            1:24 sema_note_borrow_source_declared_here: borrow source 'b' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 { Swag.print("ct\\n")
                return 1 }
            const A = f()
            #main { Swag.print(A) }
            """
    let expected =
        """
            3:11 sema_err_expr_not_const: expression needs a compile-time value
            1:28 sema_note_not_constant: this subexpression is not a compile-time constant
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 { Swag.print("ct\\n")
                return 1 }
            const A = #run f()
            #[Swag.ConstExpr]
            func g()->s32 { Swag.print("ct\\n")
                return 2 }
            const B = g()
            #main { Swag.print(A, B) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            func f()->s32 { return g() }
            func g()->s32 { return A }
            const A = f()
            #main { Swag.print(A) }
            """
    let expected =
        """
            3:7 sema_err_cyclic_dependency: cyclic dependency detected for symbol 'A': A -> f -> g -> A
            3:11 sema_note_cyclic_dependency_link: depends on 'f' here
            1:24 sema_note_cyclic_dependency_link: depends on 'g' here
            2:24 sema_note_cyclic_dependency_link: depends on 'A' here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x == 0 ? 0 : f(x + 1) + 1}
            const A = #run f(1)
            #main { Swag.print(A) }
            """
    let expected =
        """
            2:16 sema_err_compiler_error: compile-time error: its calls nest too deeply
            1:44 sema_note_not_constant: this subexpression is not a compile-time constant
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 { var i = 0
             for { i ^= 1 }
             return i }
            const A = f()
            #main { Swag.print(A) }
            """
    let expected =
        """
            4:11 sema_err_compiler_error: compile-time error: it does not end after 700 million instructions
            1:17 sema_note_not_constant: this subexpression is not a compile-time constant
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct K { name: string, id: u32, next: maybe *const K, f: func(s32)->s32 }
            func dbl(x: s32)->s32 => x * 2
            const T: [4] K = #run {
              var t: [4] K = [{"a", 0, null, ref dbl}, {"b", 0, null, ref dbl}, {"c", 0, null, ref dbl}, {"d", 0, null, ref dbl}]
              for i in 4 { t[i].id = cast(u32, i * i) }
              return t }
            #main { for ref k in T { Swag.print(k.name, k.id, k.f(4), k.next == null, " ") } }
            """
    expectOutput(source, "a08true b18true c48true d98true ")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x > 3 { fail "no" }
                return x * 2 }
            const A = try f(1)
            #main { Swag.print(A) }
            """
    let expected =
        """3:11 sema_err_try_outside_fallible_context: 'try' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here with 'catch' or 'expect'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x > 3 { fail "no" }
                return x * 2 }
            const A = catch f(9) orelse 4
            const B = expect f(2)
            #main { Swag.print(A, B) }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x > 3 { fail "no" }
                return x * 2 }
            const B = expect f(9)
            #main { Swag.print(B) }
            """
    let expected =
        """3:11 sema_err_compiler_panic: compiler panic: uncaught runtime error [[string]]"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 => #run { return 5 } + x
            const A = f(#run f(1))
            #main { let q = #run A + 1
             Swag.print(A, q)
             const B = A * 2
             let z = #run { const C = B
               var s: [B] u8
               return s.count + cast(u64, C) }
             Swag.print(z) }
            """
    expectOutput(source, "111244")
}

#test
{
    let source =
        """
            func n()->u64 => 3
            var g: [n()] s32 = [1, 2, n2()]
            func n2()->s32 => 7
            #main { for x in g { Swag.print(x) }
             let k = cast([n()] s32, [1,2,3])
             Swag.print(k[2])
             for i in 2 { let v = i
               const Z = n() + 1
               Swag.print(Z + v) } }
            """
    expectOutput(source, "127345")
}

#test
{
    let source =
        """
            func h(x: s32)->s32 => x << 2
            enum E: s32 { A = h(1), B = h(2) }
            #main { Swag.print(cast(s32, E.B)) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            #main { let c = #run { var x = 1
              x += 1 }
             }
            """
    let expected =
        """1:17 sema_err_run_expr_void: a '#run' expression cannot have type 'void'; [help] use '#run' as a statement, or make it return a value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const M = #run { return Swag.sin(0.0_f64) + Swag.floor(2.5_f64) }
            const F = #run { return 1.5_f32 * 2 }
            const S = #run { var b: [2] f32 = [1, 2]
              return b }
            #main { Swag.print(M, " ", F, " ", S[1]) }
            """
    expectOutput(source, "2.0 3.0 2.0")
}

#test
{
    let source =
        """
            func bad()->s32 { return nope }
            const A = bad()
            const B = bad() + A
            #main { Swag.print(A, B) }
            """
    let expected =
        """1:26 sema_err_unknown_symbol: unknown name 'nope'"""
    expectMessages(source, expected)
}

// `#callerlocation` is the place of the call, whose function has a name even in a macro or a `#run`.
#test
{
    let source =
        """
            func at(loc = #callerlocation) { Swag.print(loc.funcName, " ", loc.lineStart, ":", loc.colStart, "-", loc.colEnd, " ") }
            func pass(a, b: s32, loc = #callerlocation) { discard a
                discard b
                at(loc) }
            namespace N { struct S { x: s32 }
            impl S { mtd g() { at() } } }
            #[Swag.Macro] func mac() { at() }
            func outer() { func inner() { at() }
              inner()
              mac()
            }
            #main {
              pass(1,
                   2)
              var s: N.S
              s.g()
              outer()
              var own: Swag.SourceCodeLocation
              own.funcName = "own"
              at(own)
            }
            """
    let expected = "#main 13:3-8 N.S.g 6:20-23 inner 8:31-34 mac 7:28-31 own 0:0-0 "
    expectOutput(source, expected)
}

#test
{
    let source =
        """
            const A = #curlocation
            enum E { X
             Y }
            func f() {}
            #assert(#curlocation.funcName == null or #curlocation.funcName == "")
            #main { var v = 1
             v += 1
             const Here = #curlocation
             let words = [#location(v).lineStart, #location(A).lineStart, #location(f).lineStart, #location(E).lineStart, #location(E.Y).lineStart, Here.lineStart]
             for word in words { Swag.print(word, " ") }
             Swag.print(A.colStart, " ", A.fileName, " ", #location(f).funcName) }
            """
    expectOutput(source, "6 1 4 2 3 8 11 test.swg f")
}

#test
{
    let source =
        """
            const A = #callerlocation
            func f(x: s32 = #callerlocation) { discard x }
            const B = #location(1 + 2)
            """
    let expected =
        """
            1:11 sema_err_caller_location_default_only: '#callerlocation' can only be used as the direct default value of a function parameter
            3:21 sema_err_invalid_location: '#location' cannot be applied to this expression because it does not name a symbol; [help] pass a variable, function, type, namespace, or enum value name
            2:17 sema_err_cannot_cast: cannot cast from 'SourceCodeLocation' to 's32'
            """
    expectMessages(source, expected)
}

// A `#run` inside a function only sees what is known.
#test
{
    let source =
        """
            #main { var v = 1
             v += 1
             #run { Swag.assert(v == 2) } }
            """
    let expected =
        """
            3:21 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'v'; [help] use a closure expression if you need to capture outer locals
            1:13 sema_note_capture_source_declared_here: outer-scope variable 'v' is declared here
            """
    expectMessages(source, expected)
}

// A tag gives its value, and a missing one the default, both of the type that is asked.
#test
{
    let source =
        """
            const Order = #gettag("Swag.Endian", string, "big")
            const Missing = #gettag("Swag.Missing", u8, 42)
            #assert(#typeof(Missing) == u8)
            #main { Swag.print(Order, " ", Missing, " ", #gettag("Swag.None", bool, false)) }
            """
    expectOutput(source, "little 42 false")
}

// The compiler tells its version, and `#include` gives the bytes of a file.
#test
{
    let source =
        """
            const Version = #swcversion + #swcrevision + #swcbuildnum
            #assert(Version > 0)
            const Missing = #include("no/such/file")
            #main { discard Missing.count }
            """
    let expected =
        """3:26 sema_err_compiler_error: compile-time error: cannot read file 'no/such/file'"""
    expectMessages(source, expected)
}

#test
{
    // Constant data can name functions that an evaluation calls, copies or compares.
    expectOutput("""

        func twice(n: s32)->s32 => n * 2
        func triple(n: s32)->s32 => n * 3
        struct Row { name: string, run: func(s32)->s32 }
        const Rows: [2] Row = [{"twice", ref twice}, {"triple", ref triple}]
        func apply(at: u64, n: s32)->s32 { let row = Rows[at]
            return row.run(n) }
        func pick(at: u64)->Row { let row = Rows[at]
            return row }
        const Applied = #run apply(1, 5)
        const Named   = #run pick(0)
        const IsSame  = #run Rows[0].run == Rows[1].run
        #main { Swag.print(Applied, " ", Named.name, " ", Named.run(21), " ", IsSame) }

        """, "15 twice 42 false")
}

// What an evaluation allocates for its result is copied to the program, with what it refers to.
#test
{
    let source =
        """
            struct Named
            {
                n: s32
                text: string
            }
            func reserve(count: u64)->[*] void
            {
                var request = Swag.AllocatorRequest{size: count}
                let allocator = unwrap Swag.getContext().allocator
                allocator.alloc(ref request)
                return cast([*] void, unwrap request.address)
            }
            func next(source: [..] const u8)->string
            {
                let text = cast([*] u8, reserve(source.count))
                for i in source.count
                {
                    text[i] = source[i] + 1
                }

                return Swag.makeString(text, source.count)
            }
            func many(count: u64)->[..] const Named
            {
                let items = cast([*] Named, reserve(count * #sizeof(Named)))
                for i in count
                {
                    items[i] = {cast(s32, i), next("x")}
                }

                return Swag.makeSlice(items, count)
            }
            const Text = #run next("abc")
            const Items = #run many(3)
            #main { Swag.print(Text, Items.count, Items[2].n, Items[1].text, "\\n") }
            """
    expectOutput(source, "bcd32y\n")
}

// An evaluation can have variables of several megabytes.
#test
{
    let source =
        """
            struct Large
            {
                bytes: [3000000] u8
            }
            func last(value: u8)->u8
            {
                var large: Large
                large.bytes[2999999] = value
                return large.bytes[2999999] + large.bytes[5]
            }
            const Known = #run last(7)
            #main { Swag.print(Known, "\\n") }
            """
    expectOutput(source, "7\n")
}

// Long evaluations share the functions that the first one optimized, whatever they give to them.
#test
{
    expectOutput("""

        func mix(value, by: u64)->u64 => (value ^ by) * 31 % 1000003
        func fold(seed, count: u64)->u64
        {
        var result = seed
        for i in count
        {
        result = mix(result, i)
        }
        return result
        }
        func depth(level: u64)->u64 => level == 0 ? fold(1, 3) : depth(level - 1) + level
        func isSame(value: u64, seed, count: u64)->bool => value == fold(seed, count)
        const First  = #run fold(7, 200000)
        const Second = #run fold(9, 200001)
        const Third  = #run fold(7, 200000) + depth(300)
        #main { Swag.print(isSame(First, 7, 200000), isSame(Second, 9, 200001), Third - First == depth(300)) }

        """, "truetruetrue")
}

// The fields of a packed struct hold addresses that are not aligned.
#test
{
    expectOutput("""

        #[Swag.Pack(1)]
        struct Tight { kind: u8, name: string, link: maybe *const s32 }
        var g_Value = 42
        const Rows: [2] Tight = [{1, "first", null}, {2, "second", null}]
        var g_Tight = Tight{3, "third", null}
        #main
        {
        g_Tight.link = ref g_Value
        let row   = Rows[1]
        let tight = g_Tight
        Swag.print(row.name, " ", tight.name)
        }

        """, "second third")
}

// A block that runs at compile time gives the address of its constants and of its values, and shows its own memory as a result.
#test
{
    let source =
        #raw """
            struct Pair { name: string, count: u64 }
            struct Found { all: [2] Pair, more: [..] u8 }
            func swap(n: u32)->u32 => n
            func seen(p: *const u32)->u32 => deref p
            func fill(text: string, pairs: [..] Pair, bytes: [..] u8)
            {
            for i in pairs.count
            {
               pairs[i] = {name: text[i until i + 2], count: i}
               bytes[i] = 7
            }
            }
            const Called = #run { let b = swap(7)
                return seen(ref b) }
            const Known  = #run { let b = 7_u32
                return seen(ref b) }
            const All = #run
            {
            var pairs: [2] Pair
            var bytes: [8] u8
            fill("abcd", pairs, bytes)
            return Found{pairs, bytes[until 3]}
            }
            #main { Swag.print(Called, Known, All.all[0].name, All.all[1].name, All.more.count, All.more[1], All.more[2], "\n") }
            """
    expectOutput(source, "77abbc370\n")
}

// Constant vectors are read at compile time too.
#test
{
    let source =
        #raw """
            alias Four = #simd [4] s32
            const Known: Four = [5, 6, 7, 8]
            const Table: [2] Four = [[1, 2, 3, 4], [9, 8, 7, 6]]
            func sum(n: s32)->s32
            {
            var total = Known
            for i in n { total += Table[i & 1] * Known }
            return total[0] + total[3]
            }
            const Sum = #run sum(100)
            #main { Swag.print(Sum, " ", sum(100), "\n") }
            """
    expectOutput(source, "6513 6513\n")
}

#test
{
    // The type of a variable gives the number of elements of its array.
    let source =
        """
            struct Holder { list: [5] s32 }
            var A: [6] u8
            var B: Holder
            var C: [A.count + 1] u8
            #assert(A.count == 6)
            #assert(B.list.count == 5)
            #main { const Count = C.count
             Swag.print(Count, B.list.count) }
            """
    expectOutput(source, "75")
}

// A long evaluation starts again with the functions that it reached before. It can call others afterwards.
#test
{
    let source =
        #raw """
            interface IShape { mtd area()->u64, }
            struct Square { side: u64 }
            struct Disk { radius: u64 }
            impl IShape for Square { mtd impl area()->u64 => .side * .side }
            func twice(n: u64)->u64 => n * 2
            impl IShape for Disk { mtd impl area()->u64 => twice(.radius) + 1 }
            func sum(first, last: IShape)->u64
            {
            var total = 0_u64
            for i in 200_000_u64 { total += i & 3 }
            total += first.area()
            for i in 200_000_u64 { total += i & 1 }
            return total + last.area()
            }
            const Sum = #run { var a = Square{5}
                var b = Disk{7}
                return sum(a, b) }
            #main { Swag.print(Sum, "\n") }
            """
    expectOutput(source, "400040\n")
}

// A type that is met between two long evaluations changes the code that looks for one.
#test
{
    let source =
        #raw """
            struct First { value: u64 }
            struct Second { using base: First
            more: u64 }
            func count(value: const any)->u64
            {
            var total = 0_u64
            for _ in 100_000 { switch value { case First as found: total += found.value
                default: break } }
            return total
            }
            func first()->u64 { return count(First{1}) }
            func second()->u64 { return count(Second{{2}, 5}) }
            const A = #run first()
            const B = #run second()
            const C = #run first()
            #main { Swag.print(A, " ", B, " ", C, "\n") }
            """
    expectOutput(source, "100000 200000 100000\n")
}

// Each function that only the data leads to is found by the evaluation that calls it, and it can lead to others.
#test
{
    let source =
        #raw """
            interface IShape { mtd area()->u64, mtd inner()->u64, }
            struct Square { side: u64 }
            struct Frame { side: u64 }
            impl IShape for Square { mtd impl area()->u64 => .side * .side
            mtd impl inner()->u64 => .side }
            impl IShape for Frame { mtd impl area()->u64 { var a = Square{.side}
                let i: IShape = a
                return i.area() - i.inner() }
            mtd impl inner()->u64 => 0 }
            func area(shape: IShape)->u64 => shape.area()
            const Area = #run { var a = Frame{5}
                return area(a) }
            func sideOf(value: const any)->u64 { switch value { case Square as found: return found.side
                case Frame as found: return found.side + 100
                default: return 0 } }
            const Sides = #run { return sideOf(Square{2}) + sideOf(Frame{3}) }
            #main { Swag.print(Area, " ", Sides, "\n") }
            """
    expectOutput(source, "20 105\n")
}

// An evaluation that calls more of them than it can ask for one by one has them all.
#test
{
    let source =
        #raw """
            interface IMany { mtd m0()->u64, mtd m1()->u64, mtd m2()->u64, mtd m3()->u64, mtd m4()->u64, mtd m5()->u64, mtd m6()->u64, mtd m7()->u64, mtd m8()->u64, mtd m9()->u64,
            mtd m10()->u64, mtd m11()->u64, mtd m12()->u64, mtd m13()->u64, mtd m14()->u64, mtd m15()->u64, mtd m16()->u64, mtd m17()->u64, mtd m18()->u64, mtd m19()->u64, }
            struct Many { base: u64 }
            impl IMany for Many {
            mtd impl m0()->u64 => .base + 0
            mtd impl m1()->u64 => .base + 1
            mtd impl m2()->u64 => .base + 2
            mtd impl m3()->u64 => .base + 3
            mtd impl m4()->u64 => .base + 4
            mtd impl m5()->u64 => .base + 5
            mtd impl m6()->u64 => .base + 6
            mtd impl m7()->u64 => .base + 7
            mtd impl m8()->u64 => .base + 8
            mtd impl m9()->u64 => .base + 9
            mtd impl m10()->u64 => .base + 10
            mtd impl m11()->u64 => .base + 11
            mtd impl m12()->u64 => .base + 12
            mtd impl m13()->u64 => .base + 13
            mtd impl m14()->u64 => .base + 14
            mtd impl m15()->u64 => .base + 15
            mtd impl m16()->u64 => .base + 16
            mtd impl m17()->u64 => .base + 17
            mtd impl m18()->u64 => .base + 18
            mtd impl m19()->u64 => .base + 19
            }
            func sum(many: IMany)->u64 => many.m0() + many.m1() + many.m2() + many.m3() + many.m4() + many.m5() + many.m6() + many.m7() + many.m8() + many.m9() +
            many.m10() + many.m11() + many.m12() + many.m13() + many.m14() + many.m15() + many.m16() + many.m17() + many.m18() + many.m19()
            const Sum = #run { var a = Many{1000}
                return sum(a) }
            #main { Swag.print(Sum, "\n") }
            """
    expectOutput(source, "20190\n")
}

// A long evaluation that lacks a function gets those of the types that it names, then all of them.
#test
{
    let source =
        #raw """
            interface IStep { mtd step(n: u64)->u64, }
            struct First { a: u64 = 3 }
            struct Second { a: u64 = 5 }
            struct Third { a: u64 = 7 }
            impl IStep for First { mtd impl step(n: u64)->u64 => .a + n }
            impl IStep for Second { mtd impl step(n: u64)->u64 => .a * n }
            impl IStep for Third { mtd impl step(n: u64)->u64 => .a - n }
            func waste()->u64
            {
            var total = 0_u64
            for i in 200_000_u64 { total += i & 1 }
            return total
            }
            func all()->u64
            {
            var one: First
            var two: Second
            var three: Third
            let steps: [3] IStep = [one, two, three]
            var total = 0_u64
            for item in steps { total += waste() + item.step(2) }
            return total
            }
            func make!{T}()->u64
            {
            var zone: [8] u64
            let info = assume cast(*const Swag.TypeInfoStruct, #typeof(T))
            info.opInit!(ref zone)
            return waste() + zone[0]
            }
            const Total = #run all()
            const Made = #run make!{First}() + make!{Second}() + make!{Third}()
            #main { Swag.print(Total, " ", Made, "\n") }
            """
    expectOutput(source, "300020 300015\n")
}

// The elements that nothing can write are constants, whose equal ones become one in a program, and its bytes are once from the start.
#test
{
    let parsed  = ParsedSources.from(["""
            struct Pack
            {
                bytes: [..] const u8
                words: [..] const u16
                own: [..] u16
            }
            func fill!{T}()->[..] T
            {
                var request: Swag.AllocatorRequest = {size: 40 * #sizeof(T)}
                let allocator = unwrap Swag.getContext().allocator
                allocator.alloc(ref request)
                let all = cast([*] T, unwrap request.address)
                for i in 40 { all[i] = cast(T, i + 77) }
                return Swag.makeSlice(all, 40)
            }
            func make()->Pack => {fill!{u8}(), fill!{u16}(), fill!{u16}()}
            const A = #run make()
            const B = #run make()
            #main { Swag.print(A.bytes[3], B.words[3], A.own[1], B.own[2]) }
            """])
    let lowered = lowerSources(parsed.sources.toSlice())
    Swag.require(not lowered.errorCount)
    var bytes = 0_u32
    var fixed = 0_u32
    var free  = 0_u32
    for ref it in lowered.module.variables where it.size == 41 or it.size == 42 or it.size == 81
    {
        let data = lowered.module.data.toSlice()[it.offset until it.offset + it.size]
        if data[0] == 77 and data[1] == 78
        {
            bytes += 1
            Swag.require(it.isConstant)
        }
        else if data[0] == 77 and data[1] == 0 and data[2] == 78
        {
            fixed += cast(u32, it.isConstant)
            free  += cast(u32, not it.isConstant)
        }
    }

    Swag.require(bytes == 1 and fixed == 2 and free == 2)
}
