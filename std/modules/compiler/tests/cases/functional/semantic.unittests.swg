#global #[Swag.StrictSafety]
// Checks what programs of `tests` need, and what the compiler does with it.

#test
{
    let source =
        """
            enum RuneOk: rune
            {
                A = 'A',
                #assert(A == 'A')
                B = 'B',
                #assert(B == 'B')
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
            alias Al = [2] s32
            enum SA: Al
            {
                A = cast(Al, [3, 4])
                B = [5, 6]
            }
            #assert(#typeof(SA).rawType == #type [2] const s32)
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct R { count: u64 }
            impl R { mtd opCount() => me.count }
            func f(value: R)->u64 => value.count
            #main { let spec = R{count: 11}
             let r: *const R = ref spec
             #assert((deref r).count == 11)
             #assert(#typeof(f(deref r)) == u64)
             #assert((deref r).count == 11) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main { let number    = 73_u32
                let numberPtr = ref number
                #assert(deref numberPtr == 73)
                let e = true
                let ep = ref e
                #assert(deref ep)
             Swag.print(deref numberPtr) }
            """
    expectOutput(source, "73")
}

#test
{
    let source =
        """
            const Shared: [3] u8 = [1, 2, 3]
            #main { let element = ref Shared[1]
                Swag.print(ref deref element == element) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            enum E { A, B }
            impl E { mtd f()->u32 => cast(u32, me) }
            #assert(E.B.f() == 1)
            #main { let e = E.B
             Swag.print(e.f()) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Strict] alias SP = *s32
            struct B { value: s32 }
            impl B { #[Swag.Implicit] mtd opCast()->SP { return cast(SP, ref .value) } }
            func f(v: maybe SP)->s32 => v == null ? 0 : 1
            #main { var b = B{9}
                Swag.print(f(b)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Strict] alias SP = *const s32
            struct B { value: s32 }
            impl B { #[Swag.Implicit] mtd const opCast()->SP { return cast(SP, ref .value) } }
            func f(v: maybe SP)->s32 => v == null ? 0 : 1
            #main { var b = B{9}
                Swag.print(f(b)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Strict] alias SP = *s32
            struct B { value: s32 }
            impl B { #[Swag.Implicit] mtd opCast()->SP { return cast(SP, ref .value) } }
            func f(v: maybe *s32)->s32 => v == null ? 0 : 1
            #main { var b = B{9}
                Swag.print(f(b)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            const T = "target"
            union P { whole: u64, low: u32, pointer: [*] const u8 = T.buffer }
            #[Swag.NoInline] func adr()->u64 => cast(u64, T.buffer)
            #main { let p = P{low: 61}
             Swag.print(p.low, p.whole == ((adr() & 0xFFFFFFFF00000000) | 61)) }
            """
    expectOutput(source, "61true")
}

#test
{
    let source =
        """
            func p(a: s32)->s32 { Swag.print("x")
                return a }
            func r(a: s32)->s32 { return a * 2 }
            #main { let v = 3
                var w = 4
             Swag.print(#isconstexpr(p(1)), #isconstexpr(r(1)), #isconstexpr(r(v)), #isconstexpr(r(w)), #isconstexpr(r(r(2)))) }
            """
    expectOutput(source, "falsetruetruefalsetrue")
}

// A variable that every `return` of its block gives is built in the result.
#test
{
    let source =
        """
            struct T { value: s64, pad: [4] u64 }
            var Moves: s32
            impl T { mtd opPostMove() { Moves += 1 }
             mtd opDrop() {} }
            func either(first: bool)->T
            {
                if first
                {
                    var a: T
                    a.value = 1
                    return a
                }

                var b: T
                b.value = 2
                return b
            }
            func looped(count: s64)->T
            {
                var result: T
                for _ in count { defer result.value += 1 }
                return result
            }
            #main { let a = either(true)
             let b = either(false)
             let c = looped(5)
             Swag.print(a.value, b.value, c.value, Moves) }
            """
    expectOutput(source, "1250")
}

// A number that becomes an address is not checked, whatever the type of the address.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func f(a: u64)->bool { let p = cast([*] void, a)
                return cast(u64, p) == 0 }
            #main { var z = 0_u64
                Swag.print(f(z)) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            enum E { R, B }
            const R = 5
            impl E { mtd isR()->bool => me == R }
            #main { Swag.print(E.isR(E.R)) }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            const N = 3
            var T: [N] u8
            #assert(T.count == 3)
            #main { const C = T.count
                Swag.print(C, #typeof(T.count))
             var l: [4] u8
             const D = l.count
             Swag.print(D) }
            """
    expectOutput(source, "3s324")
}

#test
{
    let source =
        """
            enum E { R, B }
            impl E { mtd isR() => me == R
             mtd isB()->bool => me == B
             const D = R
             func other(x: E)->bool { let e: E = B
                 return e == x or x == R } }
            #main { Swag.print(E.isR(E.R), E.isB(E.R), E.other(.B)) }
            """
    expectOutput(source, "truefalsetrue")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { mtd opBinary!{op: Swag.Operator}(o: s32)->S => S{me.x + o} }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { mtd opUnary!{op: Swag.Operator}()->s32 => me.x }
            #main { }
            """
    expectOutput(source, "")
}

// The members of a union without a name have default values.
#test
{
    let source =
        """
            struct S { using n: union { a: u32 = 7, b: f32 }, c: u8 = 2 }
            #main { let s: S
                Swag.print(s.a, " ", s.c) }
            """
    expectOutput(source, "7 2")
}

// The code can assert again in the body of a loop what its `where` proves.
#test
{
    let source =
        """
            struct Node { value: s32, next: maybe *Node }
            #main
            {
                var last = Node{value: 1}
                var first = Node{value: 2, next: ref last}
                for _ in 2 where first.next
                {
                    Swag.print((unwrap first.next).value)
                }
            }
            """
    expectOutput(source, "11")
}

// Nothing writes in an array literal, so a slice that can be written comes last.
#test
{
    let source =
        """
            func f(_: [..] s32)->s32 => 1
            func f(_: [..] const s32)->s32 => 2
            func h!{T}(_: [..] T)->s32 => 1
            func h!{T}(_: [..] const T)->s32 => 2
            func i!{T}(_: T)->s32 => 1
            func i!{T}(_: [..] T)->s32 => 2
            #main { Swag.print(f([1, 2]), h([1, 2]), i([1, 2])) }
            """
    expectOutput(source, "221")
}

// An array gives the slice that keeps what it allows. The one of a `let` is read-only, even when it is explicit.
#test
{
    let source =
        """
            func f(_: [..] s32)->s32 => 1
            func f(_: [..] const s32)->s32 => 2
            #main
            {
                var a = [1, 2]
                let b = [1, 2]
                Swag.print(f(a), f(b), f(a[to]), f(b[to]))
                a[0] = 3
            }
            """
    expectOutput(source, "1212")
}
