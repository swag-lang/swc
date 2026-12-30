// Programs reduced from the files of the standard module.

#test
{
    let source =
        """
            struct B!{T} { buffer: maybe [*] T
             count: u64 }
            impl B { mtd s()->[..] T => Swag.makeSlice(.buffer, .count)
             mtd const c()->[..] const T => Swag.makeSlice(.buffer, .count) }
            #main { var b: B!{s32}
             Swag.assert(b.s().count == 0)
             Swag.assert(b.c().count == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct B { buffer: maybe [*] u8
             count: u64 }
            impl B { mtd const s()->string => Swag.makeString(.buffer, .count) }
            #main { var b: B
             Swag.assert(b.s().count == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->s32
            {
                var n = 0
                for x in v where x != 3 { n += x }
                for i in v.count { n += v[i] }
                return n
            }
            #main { let a = [1, 2, 3]
             Swag.assert(f(a) == 9)
             Swag.assert(f(null) == 0) }
            """
    let expected =
        """5:29 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { count: u64 }
            struct C { cur: maybe *B }
            impl C { mtd add() { let b = unwrap .cur
             b.count += 1 } }
            #main { var b: B
             var c = C{ref b}
             c.add()
             Swag.assert(b.count == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a, b = 1
             a, b += 3
             Swag.assert(a == 4 and b == 4)
             var p = [1, 2, 3]
             p[0], p[2] *= 2
             Swag.assert(p[0] == 2 and p[2] == 6) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            #main { var a: [4] u8 = [1, 2, 3, 4]
             clear(a)
             Swag.assert(a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let m: rune = 0x7F
             let lo: rune = 0xFFF
             Swag.assert((lo & ~m) == 0xF80) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var x = 3
             Swag.drop(ref x)
             Swag.assert(true) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { b: maybe [*] u8 }
            impl S { mtd f(p: [*] u8) { .b = p
             .b[0] = 7 } }
            #main { var a: [2] u8
             var s: S
             s.f(a)
             Swag.assert(a[0] == 7) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct P { x: s32
             y: s32 }
            func f()->P => {1, 2}
            func g()->P { return {3, 4} }
            #main { Swag.assert(f().y == 2 and g().x == 3)
             var p: P
             p = {5, 6}
             Swag.assert(p.x == 5) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct H { state: [4] u32 }
            impl H { mtd f()->u32 { var a = .state[0]
             a += 1
             return a } }
            #main { var h: H
             Swag.assert(h.f() == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func min!{T}(a, b: T)->T => a < b ? a : b
            const K = 65535
            const Q = 65535_u64
            #main { let x = 10_u64
             Swag.assert(min(x - 1, Q) == 9)
             Swag.assert(min(x, 1) == 1)
             let y: u8 = 5
             Swag.assert(min(y, cast(u8, 3)) == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd close() { .x = 0 }
             mtd opDrop() => .close() }
            #main { var a = A{1}
             Swag.assert(a.x == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u32 { A
             B
             C }
            const T: [2] F = [.A, .B | .C]
            func g(c: u8) => cast(bool, (T[c] & (.A | .B)))
            struct Q { flags: F }
            #main { Swag.assert(g(0))
             let q = Q{.B}
             Swag.assert(not (q.flags & .A))
             let w = q.flags & .B
             Swag.assert(w == .B) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [1, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [1, 2, 3, 4]
             return r }
            #main { var a = make()
             let s: [..] u8 = a
             s[1] = 9
             Swag.assert(a[1] == 9) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { a: [4] u8 }
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->S { var r: S
             return r }
            #main { var a = make()
             clear(a.a)
             Swag.assert(a.a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { a: [4] u8 }
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func go(s: *const S) { clear(s.a) }
            #main { var a: S
             go(ref a)
             Swag.assert(a.a[1] == 1) }
            """
    let expected =
        """3:30 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[4] u8' to '[..] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func go(s: [4] u8) { clear(s) }
            #main { var a: [4] u8
             go(a)
             Swag.assert(a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            const C: [4] u8 = [1, 2, 3, 4]
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            #main { clear(C)
             Swag.assert(C[1] == 2) }
            """
    let expected =
        """3:15 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[4] u8' to '[..] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: [*] u8) { b[0] = 1 }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[0] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->s32
            {
                var n = 0
                for x in v where x != 3 { n += x }
                return n
            }
            #main { let a = [1, 2, 3]
             Swag.assert(f(a) == 3)
             Swag.assert(f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [*] u8, n: u64)->u64 => Swag.makeSlice(v, n).count
            #main { Swag.assert(f(null, 3) == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let m: rune = 0x7F
             let r = ~m
             let s: string = #typeof(r).name
             Swag.assert(s == "rune")
             Swag.assert(cast(u32, r) == 0xFFFF_FF80)
             Swag.print(s) }
            """
    expectOutput(source, "rune")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            struct P { x, y: s32 }
            #main { var a, b = 1
             a, b += i()
             Swag.assert(n == 1 and a == 2 and b == 2)
             var c: u8 = 1
             var d: f32 = 1
             c, d += 2
             Swag.assert(c == 3 and d == 3)
             var p: P
             p.x, p.y -= 1
             Swag.assert(p.y == -1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 5 or p[2] == 4 or p[1] == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd close()->s32 { .x = 0
             return 1 }
             mtd opDrop() => .close() }
            #main { var a = A{1}
             Swag.assert(a.x == 1) }
            """
    let expected =
        """
            4:6 sema_err_spec_op_signature: signature of operator overload 'opDrop' does not match its contract
            4:6 sema_note_expected_signature: expected signature: 'mtd opDrop()'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func a() {}
            func b() => a()
            #main { b() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            #main { var a, b = 1
             a, b += i()
             Swag.assert(n == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            #main { var a, b = 1
             a, b = i()
             Swag.assert(n == 1 and a == 1 and b == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var c: u8 = 1
             var d: f32 = 1
             c, d += 2
             Swag.assert(c == 3 and d == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 5) }
            """
    expectTrap(source, .Assert, 5, 7)
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 4) }
            """
    expectTrap(source, .Assert, 5, 7)
}

#test
{
    let source =
        """
            #main { var a = 1
             var b = 5
             a, b -= a
             Swag.assert(b == 4) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe string)->u64 { var n = 0_u64
             for c in v { n += cast(u64, c) }
             return n }
            #main { Swag.assert(f("a") == 97 and f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->u64 => v.count
            #main { Swag.assert(f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->[..] const s32 => v[0 to]
            #main { Swag.assert(f(null).count == 0) }
            """
    let expected =
        """1:52 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let m: rune = 0x7F
             let r = ~m
             Swag.assert(cast(u32, r) == 0xFFFF_FF80) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let m: rune = 'a'
             let r = m | 1
             let q = m ^ m
             Swag.assert(q == 0 and r == 'a') }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8)->[..] const u8 => Swag.makeSlice(p, 0)
            func g(p: maybe [*] const u8)->maybe string => Swag.makeString(p, 0)
            #main { Swag.assert(f(null).count == 0 and g(null) == null) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8) { let s: s32 = Swag.makeSlice(p, 0) }
            #main { f(null) }
            """
    let expected =
        """1:51 sema_err_cannot_cast: 's' needs 's32', but its initial value has type '[..] const u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8) { let s: s32 = Swag.makeString(p, 0) }
            #main { f(null) }
            """
    let expected =
        """1:51 sema_err_cannot_cast: 's' needs 's32', but its initial value has type 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: *[4] u8) { deref b = [1, 1, 1, 1] }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { let a = make()
             clear(ref a) }
            """
    let expected =
        """5:8 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[*] const ([4] u8)' to '*[4] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear!{T}(b: [..] T) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[1] == 2) }
            """
    expectTrap(source, .Assert, 6, 7)
}

#test
{
    let source =
        """
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             let b = cast([..] u8, a)
             b[0] = 3
             Swag.assert(a[0] == 7) }
            """
    expectTrap(source, .Assert, 6, 7)
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] = 7
             Swag.assert(p[1] == 7) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] = 2
             Swag.assert(p[1] == 2 and p[2] == 2) }
            """
    expectTrap(source, .Assert, 4, 7)
}

#test
{
    let source =
        """
            func pair!{T}(first: T, second: T)->T => first + second
            #main { var r2 = pair(1_s32, first: 2)
             discard r2 }
            """
    let expected =
        """
            2:30 sema_err_named_argument_duplicate: argument 'first' is already specified in call to 'pair'
            2:23 sema_note_previous_named_argument: previous argument for 'first' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func pair(first: s32, second: s32)->s32 => first + second
            #main { var r2 = pair(1_s32, first: 2)
             discard r2 }
            """
    let expected =
        """
            2:30 sema_err_named_argument_duplicate: argument 'first' is already specified in call to 'pair'
            2:23 sema_note_previous_named_argument: previous argument for 'first' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func repair(value: maybe *Item)
            {
                if value
                {
                    Swag.postCopy(value)
                }
            }
            func initialValue()->s64
            {
                repair(null)
                return 17
            }
            struct Item
            {
                value: s64 = #run initialValue()
            }
            impl Item
            {
                mtd opPostCopy()
                {
                    .value += 1
                }
            }
            #main {}
            """
    let expected =
        """
            13:8 sema_err_cyclic_dependency: cyclic dependency detected for symbol 'Item': Item -> initialValue -> repair -> Item
            15:23 sema_note_cyclic_dependency_link: depends on 'initialValue' here
            10:5 sema_note_cyclic_dependency_link: depends on 'repair' here
            1:27 sema_note_cyclic_dependency_link: depends on 'Item' here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum M { Off, Fast }
            func f(v: [..] const M)->u64 => v.count
            #main { Swag.print(f([.Off, .Fast])) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            enum M { Off, Fast }
            func f(v: [..] const M)->u64 => v.count
            func f(v: s32)->u64 => 2
            #main { Swag.print(f([.Off, .Fast])) }
            """
    let expected =
        """
            3:8 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'
            4:23 sema_err_cannot_compute_auto_scope: cannot resolve an auto scope in this context; [help] qualify the name with its type or scope
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [1, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [1, 2, 3, 4]
             return r }
            #main { var a = make()
             let s: [..] u8 = a
             s[1] = 9
             Swag.assert(a[1] == 9) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { a: [4] u8 }
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func make()->S { var r: S
             return r }
            #main { var a = make()
             clear(a.a)
             Swag.assert(a.a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { a: [4] u8 }
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func go(s: *const S) { clear(s.a) }
            #main { var a: S
             go(ref a)
             Swag.assert(a.a[1] == 1) }
            """
    let expected =
        """3:30 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[4] u8' to '[..] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            func go(s: [4] u8) { clear(s) }
            #main { var a: [4] u8
             go(a)
             Swag.assert(a[1] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            const C: [4] u8 = [1, 2, 3, 4]
            func clear(b: [..] u8) { for i in b.count { b[i] = 1 } }
            #main { clear(C)
             Swag.assert(C[1] == 2) }
            """
    let expected =
        """3:15 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[4] u8' to '[..] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: [*] u8) { b[0] = 1 }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[0] == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->s32
            {
                var n = 0
                for x in v where x != 3 { n += x }
                return n
            }
            #main { let a = [1, 2, 3]
             Swag.assert(f(a) == 3)
             Swag.assert(f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [*] u8, n: u64)->u64 => Swag.makeSlice(v, n).count
            #main { Swag.assert(f(null, 3) == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let m: rune = 0x7F
             let r = ~m
             let s: string = #typeof(r).name
             Swag.assert(s == "rune")
             Swag.assert(cast(u32, r) == 0xFFFF_FF80)
             Swag.print(s) }
            """
    expectOutput(source, "rune")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            struct P { x, y: s32 }
            #main { var a, b = 1
             a, b += i()
             Swag.assert(n == 1 and a == 2 and b == 2)
             var c: u8 = 1
             var d: f32 = 1
             c, d += 2
             Swag.assert(c == 3 and d == 3)
             var p: P
             p.x, p.y -= 1
             Swag.assert(p.y == -1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 5 or p[2] == 4 or p[1] == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd close()->s32 { .x = 0
             return 1 }
             mtd opDrop() => .close() }
            #main { var a = A{1}
             Swag.assert(a.x == 1) }
            """
    let expected =
        """
            4:6 sema_err_spec_op_signature: signature of operator overload 'opDrop' does not match its contract
            4:6 sema_note_expected_signature: expected signature: 'mtd opDrop()'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func a() {}
            func b() => a()
            #main { b() }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            #main { var a, b = 1
             a, b += i()
             Swag.assert(n == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            #main { var a, b = 1
             a, b = i()
             Swag.assert(n == 1 and a == 1 and b == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var c: u8 = 1
             var d: f32 = 1
             c, d += 2
             Swag.assert(c == 3 and d == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 5) }
            """
    expectTrap(source, .Assert, 5, 7)
}

#test
{
    let source =
        """
            #main { var a = 1
             var p = [1, 2, 3]
             a, p[a] += a
             Swag.assert(a == 2)
             Swag.assert(p[2] == 4) }
            """
    expectTrap(source, .Assert, 5, 7)
}

#test
{
    let source =
        """
            #main { var a = 1
             var b = 5
             a, b -= a
             Swag.assert(b == 4) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe string)->u64 { var n = 0_u64
             for c in v { n += cast(u64, c) }
             return n }
            #main { Swag.assert(f("a") == 97 and f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->u64 => v.count
            #main { Swag.assert(f(null) == 0) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(v: maybe [..] const s32)->[..] const s32 => v[0 to]
            #main { Swag.assert(f(null).count == 0) }
            """
    let expected =
        """1:52 sema_err_nullable_index: cannot index a 'maybe [..] const s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let m: rune = 0x7F
             let r = ~m
             Swag.assert(cast(u32, r) == 0xFFFF_FF80) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let m: rune = 'a'
             let r = m | 1
             let q = m ^ m
             Swag.assert(q == 0 and r == 'a') }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8)->[..] const u8 => Swag.makeSlice(p, 0)
            func g(p: maybe [*] const u8)->maybe string => Swag.makeString(p, 0)
            #main { Swag.assert(f(null).count == 0 and g(null) == null) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8) { let s: s32 = Swag.makeSlice(p, 0) }
            #main { f(null) }
            """
    let expected =
        """1:51 sema_err_cannot_cast: 's' needs 's32', but its initial value has type '[..] const u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: maybe [*] const u8) { let s: s32 = Swag.makeString(p, 0) }
            #main { f(null) }
            """
    let expected =
        """1:51 sema_err_cannot_cast: 's' needs 's32', but its initial value has type 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear(b: *[4] u8) { deref b = [1, 1, 1, 1] }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { let a = make()
             clear(ref a) }
            """
    let expected =
        """5:8 sema_err_cannot_cast_const: argument 1 for call to 'clear' cannot cast from '[*] const ([4] u8)' to '*[4] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func clear!{T}(b: [..] T) { for i in b.count { b[i] = 1 } }
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             clear(a)
             Swag.assert(a[1] == 2) }
            """
    expectTrap(source, .Assert, 6, 7)
}

#test
{
    let source =
        """
            func make()->[4] u8 { var r: [4] u8 = [7, 2, 3, 4]
             return r }
            #main { var a = make()
             let b = cast([..] u8, a)
             b[0] = 3
             Swag.assert(a[0] == 7) }
            """
    expectTrap(source, .Assert, 6, 7)
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            #main { var p: P
             p.x, p.y -= 1
             Swag.assert(p.x == -1)
             Swag.assert(p.y == -1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct R { private { id: u64 }
             y: s32 }
            #main { var r: R
             r.id = 3
             Swag.assert(r.id == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct R { private
             {
              id: u64
             }
             y: s32
            }
            func f(r: *R) { r.id = 1 }
            #main { var r: R
             f(ref r)
             Swag.assert(r.id == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct H { state: [4] u32
             other: u32 }
            func rounds(a: *[4] u32) { a[0] = 1 }
            impl H { mtd f(k: u32)->u32 { var a = .state[0]
             var b = .state[1]
             a += k + b
             .state[0] += a
             .state[1], .state[2] += b
             return a }
             mtd g() { with me
             { .state[0] = 4 } } }
            #main { var h: H
             let n = h.f(1)
             Swag.assert(n == 1)
             h.g()
             Swag.assert(h.state[0] == 4) }
            """
    let expected =
        """3:28 sema_err_pointer_arithmetic_value_ptr: pointer arithmetic needs an arithmetic pointer, found value pointer '*[4] u32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func min!{T}(a, b: T)->T => a < b ? a : b
            const Q = 65535_u64
            #main { let x = 10_u64
             let y: u32 = 3
             Swag.assert(min(x - 1, Q) == 9)
             Swag.assert(min(x, y) == 3) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A!{T} { n: u64 }
            impl A { mtd add(v: T) { .n += 1
             discard v }
             mtd add(v: #fwd T) { .n += 10
             discard v }
             mtd add(v: [..] const T) { .n += v.count * 100 } }
            #main { var a: A!{u8}
             a.add(0)
             Swag.assert(a.n == 1 or a.n == 10)
             let s = "abc"
             a.add(cast([..] const u8, s))
             let q: maybe [..] const u8 = null
             discard q
             var b: A!{*s32}
             var z = 1
             b.add(ref z)
             Swag.assert(b.n == 1 or b.n == 10) }
            """
    let expected =
        """
            4:6 sema_err_already_defined: 'add' is already defined in this scope
            1:8 sema_note_generic_context: while checking generic struct 'A' with T = u8
            7:16 sema_note_generic_requested_here: this specialization originates here
            2:14 sema_note_other_definition: previous definition of 'add' is here
            8:2 sema_err_ambiguous_symbol: ambiguous function name 'add'
            2:14 sema_note_could_be: could refer to a function 'add'
            4:6 sema_note_could_be: could refer to a function 'add'
            16:2 sema_err_ambiguous_symbol: ambiguous function name 'add'
            2:14 sema_note_could_be: could refer to a function 'add'
            4:6 sema_note_could_be: could refer to a function 'add'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct E { m: string }
            func a(x: s32) fail { if x == 3 { fail E{"x"} } }
            func b()->s32 fail { try a(1)
             return 2 }
            func c()->s32 fail { try { a(1)
             a(2) }
             return 2 }
            func d() fail { try a(2) }
            func e() fail => try a(2)
            #main { Swag.assert((catch b() orelse 1) == 2)
             let k = catch c() orelse 5
             Swag.assert(k == 2)
             catch d()
             catch e() }
            """
    let expected =
        """
            5:28 sema_err_fallible_call_requires_handler: call to fallible function 'a' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            2:6 sema_note_function_declared_here: function 'a' is declared here
            6:2 sema_err_fallible_call_requires_handler: call to fallible function 'a' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            2:6 sema_note_function_declared_here: function 'a' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct E { m: string }
            #[Swag.Overload]
            func a(x: s32) fail { if x == 3 { fail E{"x"} } }
            func a(x: s64) fail { if x == 3 { fail E{"x"} } }
            func b()->s32 fail { try a(1_s32)
             return 2 }
            #main { Swag.assert((catch b() orelse 1) == 2) }
            """
    let expected =
        """2:8 sema_err_unknown_symbol: namespace 'Swag' has no member 'Overload'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            namespace Math {
             func isN(x: f32)->bool => x != x
             func isN(x: f64)->bool => x != x
             func min(x, y: s32) => x < y ? x : y
             func min(x, y: u64) => x < y ? x : y
             func min(x, y: u32) => x < y ? x : y
             func min(x, y: f32) => x < y ? x : y
             func min!{T}(x, y: T)->T => x < y ? x : y
             func round(x: f32)->f32 => x
             func round(x: f64)->f64 => x
            }
            struct V { x: f32 }
            impl V { mtd n()->bool { .x = Math.round(.x)
             return Math.isN(.x) } }
            const K = 65535
            const L = 65535_u64
            const M: u32 = 3
            #main { var v: V
             let isNan = v.n()
             Swag.assert(not isNan)
             let s: string = "abc"
             let o = 1_u64
             Swag.assert(Math.min(s.count - o, L) == 2)
             Swag.assert(Math.min(s.count - (o - 1), cast(u64, K)) == 3)
             Swag.assert(Math.min(s.count - 2, 3) == 1)
             let l: u32 = 7
             Swag.assert(Math.min(l - 2, 3) == 3)
             Swag.assert(Math.min(l, M) == 3)
             Swag.assert(Math.min(l, cast(u32, o)) == 1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A!{T} { n: u64 }
            impl A { mtd add(value: #fwd T) { .n += 10
             discard value }
             mtd add(values: maybe [..] const T) { .n += values.count * 100 } }
            struct P { x: s32 }
            #main { var a: A!{u8}
             a.add(0)
             Swag.assert(a.n == 10)
             let s = "abc"
             a.add(cast([..] const u8, s))
             Swag.assert(a.n == 310)
             let arr = [1_u8, 2]
             a.add(arr)
             Swag.assert(a.n == 510)
             let b0: [..] const u8 = arr
             a.add(b0[0 until 1])
             var p: P
             var c: A!{P}
             c.add(p)
             c.add({4})
             c.add(#move p)
             let b1: A!{*s32}
             discard b1
             var q: A!{*P}
             q.add(ref p)
             Swag.assert(q.n == 10)
             Swag.assert(c.n == 30) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A!{T} { n: u64 }
            impl A { mtd add(value: #fwd T) { .n += 10
             discard value }
             mtd add(values: [..] const T) { .n += values.count * 100 }
             mtd new()->*T { return cast(*T, 8_u64) }
             mtd k() { let ptr = .new()
              .n = cast(u64, ptr) }  }
            struct P { x: s32 }
            impl A { mtd all(o: [..] T) { .add(o)
             .add(Swag.makeSlice(o.buffer, 1))
             for v in o { .add(v) } } }
            #main { var a: A!{P}
             var o: [2] P
             a.all(o)
             a.k()
             Swag.assert(a.n == 8) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func f(x: Nope) fail { if x { fail 1 } }
            func g() fail { try f(2) }
            func h() fail { try { f(2) } }
            func k() { catch f(3) }
            #main { catch g()
             catch h()
             k() }
            """
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Nope'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: s32, b: s32 = 1)->s32 => a + b
            func f(a: string, b: s32 = 1)->s32 => 7
            #main { Swag.assert(f(1) == 2 and f("a") == 7) }
            """
    let expected =
        """
            2:8 sema_err_unused_parameter: unused parameter 'a'; [help] name it '_', or keep the name with 'discard a'
            2:19 sema_err_unused_parameter: unused parameter 'b'; [help] name it '_', or keep the name with 'discard b'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { mtd opPostCopy() { Swag.postCopy!{S}(me) } }
            struct L { l: L }
            impl L { mtd opDrop() {} }
            func f(p: *L) { Swag.drop(p) }
            """
    let expected =
        """
            3:15 sema_err_struct_circular_reference: field 'l' cannot have type 'L' because struct 'L' would contain itself by value
            2:34 sema_err_unknown_symbol: namespace 'Swag' has no member 'postCopy'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             clear(a)
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             let s: [..] u8 = a
             clear(s)
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear(b: [*] u8) { b[1] = 0 }
            func k(n: u8)->u8 { var a = make(n)
             clear(a)
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             a.clear()
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { a: [4] u8 }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func make(n: u8)->S { var r: S
             r.a[1] = n
             return r }
            func k(n: u8)->u8 { var a = make(n)
             clear(a.a)
             return a.a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[2, 4] u8 { var r: [2, 4] u8
             r[1, 1] = n
             return r }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             clear(a[1])
             return a[1, 1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func k(n: u8)->u8 { var a = make(n)
             let s = a[0 until 2]
             s[1] = 0
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             clear(a[0 until 3])
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func make(n: u8)->[4] u8 { var r: [4] u8
             for i in 4 { r[i] = n + cast(u8, i) }
             return r }
            func clear!{T}(b: [..] T) { for i in b.count { b[i] = 0 } }
            func k(n: u8)->u8 { var a = make(n)
             clear(a)
             return a[1] }
            #main { Swag.print(k(5)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func clear(b: [..] u8) { for i in b.count { b[i] = 0 } }
            func k()->u8 { var a: [4] u8 = [1, 2, 3, 4]
             clear(a)
             return a[1] }
            #main { Swag.print(k()) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func w(a: [2] s32) { let s: [..] s32 = a
             s[0] = 5 }
            func k(n: s32)->s32 { let a = [n, 2]
             w(a)
             return a[0] }
            #main { Swag.print(k(1)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func w(a: [2] s32) { let s: [..] s32 = a
             s[0] = 5 }
            #main { let a = [1, 2]
             w(a)
             Swag.print(a[0]) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func w(a: [2] s32) { let s: [..] s32 = a
             s[0] = 5 }
            #main { var a = [1, 2]
             w(a)
             Swag.print(a[0]) }
            """
    expectOutput(source, "5")
}
