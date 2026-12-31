#global #[Swag.StrictSafety]
// Overloads chosen by a literal, conversions shared by several targets, and values that leave a function.

#test
{
    let source =
        """
            struct R { x: s32 }
            impl R {
                mtd meet(o: R) { .x = o.x }
                func meet(a, b: R)->R => {a.x + b.x}
            }
            #main { var a = R{1}
             a.meet(R{5})
             let c = R.meet(a, a)
             Swag.print(a.x, c.x, "\\n") }
            """
    expectOutput(source, "510\n")
}

#test
{
    let source =
        """
            func idx(s: [..] const u8, w: [..] const u8)->u64 => 1 + s.count + w.count
            func idx(s: [..] const u8, w: [..] const rune)->u64 => 2 + s.count + w.count
            #main { let w: rune = 'a'
             let u = 4_u8
             let s = cast([..] const u8, "abc")
             Swag.print(idx(s, [w]), idx(s, [u]), idx(s, [w, 'b']), "\\n") }
            """
    expectOutput(source, "657\n")
}

#test
{
    let source =
        """
            struct Bas { m: string }
            struct Err { using base: Bas
             k: s32 = 4 }
            func mk()->Err => {Bas{"a"}}
            func mk2()->Err { return {Bas{"b"}} }
            #main { Swag.print(mk().m, mk2().m, mk2().k, "\\n") }
            """
    expectOutput(source, "ab4\n")
}

#test
{
    let source =
        """
            struct Bas { m: string }
            struct Err { using base: Bas
             k: s32 = 4 }
            func s2(x: string)->string => x
            func mk()->Err { return {s2("abc")} }
            #main { Swag.print(mk().m, "\\n") }
            """
    expectOutput(source, "abc\n")
}

#test
{
    let source =
        """
            struct F { a: s32
             b: [2] u64
             c: [*] u8 }
            #main { var x: [2] u8
             with var f: F { .a = 5
              .b = [0_u64, 0]
              .c = ref x[0] }
             Swag.print(f.a, "\\n") }
            """
    expectOutput(source, "5\n")
}

#test
{
    let source =
        """
            struct D { a, b: s32 }
            struct E { d: D }
            #main { var e: E
             let n = 7
             e.d = {n, 5}
             Swag.print(e.d.a, "\\n") }
            """
    expectOutput(source, "7\n")
}

#test
{
    let source =
        """
            const M = #run
            {
              var r: [4] u8
              for i in 4 { r[i] = cast(u8, i * 2) }
              return r
            }
            #main { Swag.print(M[3], "\\n") }
            """
    expectOutput(source, "6\n")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func inner!{w: u32}(e: #code->bool, m: maybe string = null)
            {
                if not #inject(e) { Swag.print("no ", m orelse "x") }
            }
            #[Swag.Macro]
            func outer(ex: #code->bool, m: maybe string = null)
            {
                inner!{3}(ex, m)
            }
            #main { let k = 4
             outer(k == 5, "hey")
             outer(k == 4)
             Swag.print("\\n") }
            """
    expectOutput(source, "no hey\n")
}

#test
{
    let source =
        """
            #[Swag.Tls]
            var g: u64
            #main { g = 5
             Swag.print(g, "\\n") }
            """
    let expected =
        """1:8 sema_err_unknown_symbol: namespace 'Swag' has no member 'Tls'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { n: s32 }
            impl V { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64)) {
              for i in .n { #inject(stmt, item = cast(s32, i) * 5, index = i) } } }
            #main { var v = V{3}
             for index in v { Swag.print(index, " ") }
             for index, item in v { Swag.print(index, item, " ") }
             for x in v { Swag.print(x, index, " ") }
             Swag.print("\\n") }
            """
    let expected =
        """8:29 sema_err_unknown_symbol: unknown name 'index'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func idx(w: [..] const u16)->u64 => 1 + w.count
            func idx(w: [..] const u32)->u64 => 2 + w.count
            #main { let a = 1_u16
             let b = 2_u8
             Swag.print(idx([a]), idx([b, a]), idx([a, 5_u32]), "\\n") }
            """
    expectOutput(source, "234\n")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd opSet(v: s32) { Swag.print("set")
                .a = v } }
            func f()->s32 { Swag.print("f")
                return 4 }
            #main { var a, b: S
             a, b = f()
             Swag.print(a.a, b.a, "\\n") }
            """
    expectOutput(source, "fset44\n")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd opSet(v: s32) { Swag.print("set")
                .a = v } }
            #main { var a: S
             var b: s32
             b, a = 5
             Swag.print(a.a, b, "\\n") }
            """
    expectOutput(source, "set55\n")
}

#test
{
    let source =
        """
            enum E: s32 { A, B, C }
            struct V { a: [3] s32 }
            impl V { mtd const opIndex(i: E)->s32 => .a[cast(s32, i)] }
            #main { let v = V{[1, 2, 3]}
             Swag.print(v[.B], v[E.C], "\\n") }
            """
    expectOutput(source, "23\n")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd opSet(v: s32) { .a = v }
             mtd opDrop() { Swag.print("d") }
             mtd opPostCopy() { Swag.print("c") }
             mtd opPostMove() { Swag.print("m") } }
            #main { var a, b, c: S
             a, b, c = 5
             Swag.print(a.a, b.a, c.a, "\\n") }
            """
    expectOutput(source, "dcdcdcd555\nddd")
}

#test
{
    let source =
        """
            struct Value { first, second, third: u64 }
            #[Swag.Inline]
            func readValue(value: Value, original: *const Value)->u64
            {
                Swag.assert(ref value == original)
                return value.first
            }
            #main {
                var value: Value = Value{first: 41}
                let observed = readValue(value: value, original: ref value)
                Swag.print(observed, "\\n")
            }
            """
    expectOutput(source, "41\n")
}

#test
{
    let source =
        """
            struct Value { first, second, third: u64 }
            #[Swag.Inline]
            func readValue(value: Value, original: *const Value)->u64
            {
                if ref value != original { return 5 }
                return value.first
            }
            #main {
                var value: Value = Value{first: 41}
                let observed = readValue(value: value, original: ref value)
                Swag.print(observed, "\\n")
            }
            """
    expectOutput(source, "41\n")
}

#test
{
    let source =
        """
            struct Value { first, second, third: u64 }
            func rd(value: *const Value, original: *const Value)->u64 { return value == original ? 1 : 0 }
            #[Swag.Inline]
            func ri(value: Value, original: *const Value)->u64 { return ref value == original ? 1 : 0 }
            func rn(value: Value, original: *const Value)->u64 { return ref value == original ? 1 : 0 }
            #[Swag.Inline]
            func rj(value: Value, original: *const Value)->u64 {
             if ref value == original { return 1 }
             return 0 }
            #main {
                var value: Value
                value.first = 41
                Swag.print(rd(ref value, ref value), rn(value, ref value), ri(value, ref value), rj(value, ref value))
                Swag.print(rn(value: value, original: ref value), ri(value: value, original: ref value), rj(value: value, original: ref value), "\\n")
            }
            """
    expectOutput(source, "1111111\n")
}

#test
{
    let source =
        """
            struct Value { first, second, third: u64 }
            #[Swag.Inline]
            func rj(value: Value, original: *const Value)->u64 {
             if ref value == original { return 1 }
             return 0 }
            #main {
                var value: Value
                value.first = 41
                Swag.print(rj(value, ref value))
            }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func f(a: [*] const u8)->[*] const u8 {
             var b = a
             b += 1
             return assume b
            }
            #main { let s = [1_u8, 2, 3]
             let p = f(ref s[0])
             Swag.print(deref p, "\\n") }
            """
    let expected =
        """4:9 sema_err_error_mgmt_operand_not_fallible: 'assume' needs a fallible expression or block; [help] apply it to a call to a function declared with 'fail', or to a block that contains one"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: [*] const u8)->[*] const u8 {
             var b = a
             b += 1
             return assume cast([*] const u8, b)
            }
            #main { let s = [1_u8, 2, 3]
             let p = f(cast([*] const u8, ref s[0]))
             Swag.print(deref p, "\\n") }
            """
    expectOutput(source, "2\n")
}

#test
{
    let source =
        """
            func f(a: maybe const any) {
             Swag.assert(Swag.kindOf(a).flags & .Integer != 0)
             Swag.print(Swag.kindOf(a).sizeof, "\\n")
            }
            #main { f(5) }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            func f(a: maybe const any) {
             let t = Swag.kindOf(a)
             Swag.print(t.sizeof, "\\n")
            }
            #main { f(5) }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { x: s32 }
            impl B { func compute()->s32 => 7
             mtd go()->s32 => 8
             enum E { P, Q } }
            namespace N { const Z = 1 }
            func f!{T}()->s32 {
             #static if #defined(T.compute) { return T.compute() }
             return 1
            }
            #main {
             Swag.print(f!{A}(), f!{B}(), "\\n")
             Swag.print(#defined(A.x), #defined(A.compute), #defined(B.compute), #defined(B.go), "\\n")
             Swag.print(#defined(B.E.P), #defined(Zork), #defined(Zork.a.b), "\\n")
             Swag.print(#defined(N.Z), #defined(N.Y), #defined(N.Y.Z), "\\n")
             var v: A = {1}
             Swag.print(#defined(v), #defined(v.x), #defined(v.y), #defined(v.x.z), "\\n")
            }
            """
    expectOutput(source, "17\ntruefalsetruetrue\ntruefalsefalse\ntruefalsefalse\ntruetruefalsefalse\n")
}

#test
{
    let source =
        """#main { Swag.print(#defined(Zork.a.b), "\\n") }"""
    expectOutput(source, "false\n")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            #main { Swag.print(#defined(A.x.y), "\\n") }
            """
    expectOutput(source, "false\n")
}

#test
{
    let source =
        """
            #main { let v = 5
             Swag.print(#defined(v.y), "\\n") }
            """
    expectOutput(source, "false\n")
}

#test
{
    let source =
        """
            func f(a: maybe const any)->bool => Swag.kindOf(a) == null
            #main { Swag.print(f(null), "\\n") }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            #[Swag.NoCopy]
            struct W { h: s32 }
            impl W { mtd close() fail { Swag.print("close") }
             mtd size(n: s32) fail { .h += n }
             mtd opDrop() { Swag.print("d") } }
            func nat(w: *W, n: s32) fail { w.h = n }
            func mk(n: s32)->W fail
            {
                var result: #returntype
                defer #fail catch result.close()
                try nat(ref result, n)
                try result.size(1)
                return result
            }
            #main { let w = expect mk(4)
             Swag.print(w.h, "\\n") }
            """
    expectOutput(source, "5\nd")
}

#test
{
    let source =
        """
            using Swag
            #assert(#sizeof(Str) == 8)
            struct Str { allocator: maybe *TypeInfo }
            #main { Swag.print(#sizeof(Str), "\\n") }
            """
    expectOutput(source, "8\n")
}

#test
{
    let source =
        """
            #assert(#sizeof(Str) == 40)
            struct Str { a: maybe I
             b: [16] u8
             c: u64 }
            interface I { mtd alloc(r: *R), }
            struct R { a: maybe I
             s: [3] maybe I }
            #main { Swag.print(#sizeof(Str), "\\n") }
            """
    expectOutput(source, "40\n")
}

#test
{
    let source =
        """
            struct W { h: s32 }
            impl W { mtd opPostCopy() { Swag.print("c") }
             mtd opPostMove() { Swag.print("m") }
             mtd opDrop() { Swag.print("d", .h) } }
            func mk(n: s32)->W
            {
                var r: W
                r.h = n
                defer Swag.print("[", r.h, "]")
                return r
            }
            #main { let w = mk(4)
             Swag.print(w.h, "\\n") }
            """
    expectOutput(source, "c[4]d44\nd4")
}

#test
{
    let source =
        """
            #[Swag.NoCopy]
            struct W { h: s32 }
            impl W {
             mtd opPostMove() { Swag.print("m") }
             mtd opDrop() { Swag.print("d", .h) } }
            func mk(n: s32)->W
            {
                var r: W
                r.h = n
                defer { r.h += 1
             Swag.print("[", r.h, "]") }
                return r
            }
            #main { let w = mk(4)
             Swag.print(w.h, "\\n") }
            """
    expectOutput(source, "m[1]d14\nd4")
}

#test
{
    let source =
        """
            enum M { Off, Fast }
            struct B { x: u8 }
            impl B { mtd add(v: M) { Swag.print("x") }
             mtd add(v: [..] const M) { Swag.print(v.count) } }
            #main { var b: B
             b.add([.Off, .Fast]) }
            """
    let expected =
        """
            6:9 sema_err_cannot_compute_auto_scope: cannot resolve an auto scope in this context; [help] qualify the name with its type or scope
            3:18 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum M { Off, Fast }
            func add(v: M) { Swag.print(v)
                Swag.print("a") }
            func add(v: [..] const M) { Swag.print(v.count) }
            #main {
             add([.Off, .Fast])
             add([M.Off, .Fast])
             add([.Fast, M.Off]) }
            """
    let expected =
        """
            6:7 sema_err_cannot_compute_auto_scope: cannot resolve an auto scope in this context; [help] qualify the name with its type or scope
            8:7 sema_err_cannot_compute_auto_scope: cannot resolve an auto scope in this context; [help] qualify the name with its type or scope
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum M { Off, Fast }
            func add(v: M) { Swag.print(v)
                Swag.print("a") }
            func add(v: [..] const M) { Swag.print(v.count) }
            #main {
             add([M.Off, .Fast]) }
            """
    expectOutput(source, "2")
}

// The arms of a choice keep their type under a cast, whose modifiers then apply to the chosen value.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func pick(b: bool, x: s16, y: u8, z: s16)
            {
                let wrapped = cast #wrap(u64, b ? x : y)
                let nested = cast #wrap(u64, b ? (b ? x : 3) : z)
                let least = cast #wrap(u64, Swag.min(b ? x : 3, z))
                let signed = cast #wrap(u64, -(b ? x : 4)) + #wrap cast #wrap(u64, ~(b ? x : 4))
                let literal = cast(f64, b ? 1.5 : 2) + cast(f64, cast(u64, b ? 1 : 4000000000))
                Swag.print(wrapped, " ", nested, " ", least, " ", signed, " ", literal, "\\n")
            }
            #main {
                pick(true, -3, 5, -9)
                pick(false, -3, 5, -9)
            }
            """
    expectOutput(source,
                 "18446744073709551613 18446744073709551613 18446744073709551607 5 2.50000000\n5 18446744073709551607 18446744073709551607 18446744073709551607 4000000002.0\n")
}

// The other arm gives a type to one that has none of its own.
#test
{
    let source =
        """
            struct Point
            {
                x, y: f32
            }
            enum Rule
            {
                Even
                Odd
            }
            func rule(isOdd: bool)->bool => isOdd
            #main
            {
                var isGiven = rule(true)
                let point = Point{1, 2}
                let first = isGiven ? {} : point
                let second = isGiven ? point : {}
                let third = isGiven ? .Odd : Rule.Even
                let number = 3_f32
                let step = isGiven ? (number > 4 ? -1e-7 : 1e-7) : number
                Swag.print(first.y, second.y, third == .Odd, #stringof(#typeof(step)), "\\n")
            }
            """
    expectOutput(source, "0.02.0truef32\n")
}

// What takes `?:` as an argument gives a type to the literals and to the names between which it chooses.
#test
{
    let source =
        """
            enum Rule
            {
                Even
                Odd
            }
            func scale!{N: s32}(weight: s16)->s16 => weight * cast(s16, N)
            func fill(size: s32, rule: Rule)->s32 => rule == .Odd ? size : -size
            func fill(text: string, rule: Rule)->u64 => rule == .Odd ? text.count : 0
            func plain!{T}(value: T)->string => #stringof(T)
            func isHeavy()->bool => true
            #main
            {
                Swag.print(scale!{2}(isHeavy() ? 3 : 4), fill(7, isHeavy() ? .Odd : .Even), fill("abc", isHeavy() ? .Even : .Odd), plain(isHeavy() ? 1 : 2), "\\n")
            }
            """
    expectOutput(source, "670s32\n")
}

// Two arms of different integer types have the type of the second one when the first one converts to it.
#test
{
    let source =
        """
            func one()->u32 => 1
            #main
            {
                var a = one()
                var b = 1_s32
                var c = 1_u8
                var d = 1_s64
                let isOne = one() == 1
                Swag.print(#stringof(#typeof(isOne ? a : b)), #stringof(#typeof(isOne ? b : a)), #stringof(#typeof(isOne ? c : b)), #stringof(#typeof(isOne ? b : c)), " ")
                Swag.print(#stringof(#typeof(isOne ? a : d)), #stringof(#typeof(isOne ? d : a)), "\\n")
            }
            """
    expectOutput(source, "s32u32s32s32 s64s64\n")
}

// The arm that never runs does not have to fit.
#test
{
    let source =
        """
            func limit!{T}()->T
            {
                const Last = cast(T, #sizeof(T) == 1 ? 255 : (#sizeof(T) == 2 ? 65535 : 1))
                return Last
            }
            #main { Swag.print(limit!{u8}(), " ", limit!{u16}(), " ", limit!{u32}(), "\\n") }
            """
    expectOutput(source, "255 65535 1\n")
}

// A literal shifted at run time is converted in its own arm.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func f(z: u8)->u32 { let s: u32 = z > 5 ? 1 << (z & 15) : 0
                return s }
            #[Swag.NoInline]
            func g(z: u32)->u32 { let s: u32 = z > 5 ? 1 << z : 1 << 2
                return s }
            #main { Swag.print(f(8), " ", g(8), " ", g(1), "\\n") }
            """
    expectOutput(source, "256 256 4\n")
}

// A number that still adapts and is computed at run time takes its type in its own arm.
#test
{
    let source =
        #raw """
            struct Table { size: s32 }
            func show(flags: u8, count: s32, other: u64)
            {
            var table: Table
            table.size = flags & 0x80 ? 1 << count : 0
            let a = flags == 1 ? 1 << count : other
            let b = flags == 1 ? -1 << count : -1 << (count + 1)
            let c = flags == 1 ? (1 << count) + 1 : flags == 2 ? 1 << (count + 2) : 9
            let d: s64 = flags == 1 ? 1 << count : 5
            let e = flags == 1 ? 7 : 1 << count
            Swag.print(table.size, " ", a, " ", b, " ", c, " ", d, " ", e, "\n")
            }
            #main { show(0xF7, 8, 77)
                show(1, 8, 77)
                show(2, 5, 78)
                show(3, 4, 79) }
            """
    expectOutput(source, "256 77 -512 9 5 256\n0 256 -256 257 256 7\n0 78 -64 128 5 32\n0 79 -32 9 5 16\n")
}

// A literal without fields takes the type of the other choice, which converts to the expected type.
#test
{
    let source =
        #raw """
            struct Rich { text: string = "x", count: s32 }
            impl Rich { mtd opSet(v: string) { .text = v } }
            struct Word { text: string = "w" }
            impl Word
            {
            #[Swag.Implicit]
            mtd const opCast()->string => .text
            }
            func say(s: string)->string => s
            func made(n: string)->Word => {n}
            #main
            {
            let w: Word
            let k = w.text == "w"
            Swag.print(say(k ? made("a") : {}), say(not k ? {} : made("b")), say(k ? {} : made("c")), " ")
            var r: Rich = made("rich")
            Swag.print(r.text, "\n")
            }
            """
    expectOutput(source, "abw rich\n")
}

// A text beside a choice that makes an owner takes the type of the owner, at any depth.
#test
{
    let source =
        #raw """
            struct Word { text: string }
            impl Word
            {
            #[Swag.Implicit]
            mtd const opCast()->string => .text
            #[Swag.Implicit]
            mtd opSet(v: string) { .text = v }
            }
            func made()->Word => {"made"}
            #main
            {
            let no   = made().text == ""
            let one  = no ? "x" : made()
            let two  = no ? "x" : no ? "y" : made()
            let last = no ? "x" : not no ? "y" : made()
            Swag.print(#typeof(one).name, #typeof(two).name, #typeof(last).name, " ")
            Swag.print(one.text, two.text, last.text, "\n")
            }
            """
    expectOutput(source, "WordWordWord mademadey\n")
}
