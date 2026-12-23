// Checks what programs of `bin/unittests` need, and what the C++ compiler does with it.

#test
{
    let source =
        """enum RuneOk: rune
           {
               A = 'A',
               #assert(A == 'A')
               B = 'B',
               #assert(B == 'B')
           }
           #main {}"""
    expectOutput(source, "")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias Al = [2] s32
           enum SA: Al
           {
               A = cast(Al, [3, 4])
               B = [5, 6]
           }
           #assert(#typeof(SA).rawType == [2] const s32)
           #main { }"""
    expectOutput(source, "")
}

#test
{
    let source =
        """struct R { count: u64 }
           impl R { mtd opCount() => me.count }
           func f(value: R)->u64 => value.count
           #main { let spec = R{count: 11}
            let r: *const R = ref spec
            #assert((deref r).count == 11)
            #assert(#typeof(f(deref r)) == u64)
            #assert((deref r).count == 11) }"""
    expectOutput(source, "")
}

#test
{
    let source =
        """#main { let number    = 73_u32
               let numberPtr = ref number
               #assert(deref numberPtr == 73)
               let e = true
               let ep = ref e
               #assert(deref ep)
            Swag.print(deref numberPtr) }"""
    expectOutput(source, "73")
}

#test
{
    let source =
        """const Shared: [3] u8 = [1, 2, 3]
           #main { let element = ref Shared[1]
               Swag.print(ref deref element == element) }"""
    expectOutput(source, "true")
}

#test
{
    let source =
        """enum E { A, B }
           impl E { mtd f()->u32 => cast(u32, me) }
           #assert(E.B.f() == 1)
           #main { let e = E.B
            Swag.print(e.f()) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """#[Swag.Strict] alias SP = *s32
           struct B { value: s32 }
           impl B { #[Swag.Implicit] mtd opCast()->SP { return cast(SP, ref .value) } }
           func f(v: maybe SP)->s32 => v == null ? 0 : 1
           #main { var b = B{9}; Swag.print(f(b)) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """#[Swag.Strict] alias SP = *const s32
           struct B { value: s32 }
           impl B { #[Swag.Implicit] mtd const opCast()->SP { return cast(SP, ref .value) } }
           func f(v: maybe SP)->s32 => v == null ? 0 : 1
           #main { var b = B{9}; Swag.print(f(b)) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """#[Swag.Strict] alias SP = *s32
           struct B { value: s32 }
           impl B { #[Swag.Implicit] mtd opCast()->SP { return cast(SP, ref .value) } }
           func f(v: maybe *s32)->s32 => v == null ? 0 : 1
           #main { var b = B{9}; Swag.print(f(b)) }"""
    expectOutput(source, "1")
}

#test
{
    let source =
        """const T = "target"
           union P { whole: u64; low: u32; pointer: [*] const u8 = T.buffer }
           #[Swag.NoInline] func adr()->u64 => cast(u64, T.buffer)
           #main { let p = P{low: 61}
            Swag.print(p.low, p.whole == ((adr() & 0xFFFFFFFF00000000) | 61)) }"""
    expectOutput(source, "61true")
}

#test
{
    let source =
        """func p(a: s32)->s32 { Swag.print("x"); return a; }
           func r(a: s32)->s32 { return a * 2 }
           #main { let v = 3; var w = 4
            Swag.print(#isconstexpr(p(1)), #isconstexpr(r(1)), #isconstexpr(r(v)), #isconstexpr(r(w)), #isconstexpr(r(r(2)))) }"""
    expectOutput(source, "falsetruetruefalsetrue")
}

// A variable that every `return` of its block gives is built in the result.
#test
{
    let source =
        """struct T { value: s64; pad: [4] u64 }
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
               for _ in count { defer result.value += 1; }
               return result
           }
           #main { let a = either(true)
            let b = either(false)
            let c = looped(5)
            Swag.print(a.value, b.value, c.value, Moves) }"""
    expectOutput(source, "1250")
}

// A number that becomes an address is not checked, whatever the type of the address.
#test
{
    let source =
        """#[Swag.NoInline]
           func f(a: u64)->bool { let p = cast([*] void, a); return cast(u64, p) == 0 }
           #main { var z = 0_u64; Swag.print(f(z)) }"""
    expectOutput(source, "true")
}
