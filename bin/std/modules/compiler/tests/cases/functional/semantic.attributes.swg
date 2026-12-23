// Attributes of declarations and statements.

#test
{
    let source =
        """#[Swag.Safety(.Overflow, false)]
           func f(x: u8)->u8 => x + 1
           #main { Swag.print(f(255)) }"""
    expectOutput(source, "0")
}

#test
{
    let source =
        """#[Swag.Safety(.Overflow, false)]
           func f(x: u8)->u8 { func g(y: u8)->u8 { return y + 1 }
            return g(x) }
           #main { Swag.print(f(255)) }"""
    expectOutput(source, "0")
}

#test
{
    let source =
        """struct S { x: u8 }
           #[Swag.Safety(.Overflow, false)]
           impl S { func f(x: u8)->u8 => x + 1 }
           #main { Swag.print(S.f(255)) }"""
    expectOutput(source, "0")
}

#test
{
    let source =
        """#[Swag.Safety(.Overflow, false)] {
           func f(x: u8)->u8 => x + 1
           func g(x: u8)->u8 => x + 2 }
           #main { Swag.print(f(255), g(255)) }"""
    expectOutput(source, "01")
}

#test
{
    let source =
        """#global #[Swag.Safety(.Overflow, false)]
           func f(x: u8)->u8 => x + 1
           #main { Swag.print(f(255)) }"""
    expectOutput(source, "0")
}

#test
{
    let source =
        """#main { var x = 255_u8
            #[Swag.Safety(.Overflow | .Math, false)]
            x += 1
            Swag.print(x)
            #[Swag.Safety(.Overflow, false)]
            let y = x - 1
            Swag.print(y) }"""
    expectOutput(source, "0255")
}

#test
{
    let source =
        """#[Swag.Safety(.Overflow, false), Swag.Safety(.Overflow, true)]
           func f(x: u8)->u8 => x + 1
           #main { Swag.print(f(255)) }"""
    expectTrap(source, .Overflow, 2, 24)
}

#test
{
    let source =
        """#[Swag.Pack(1)]
           struct S { x: u8
            y: u32
            z: u64 }
           #[Swag.Pack(2)]
           struct T { x: u8
            y: u32
            z: S
            w: u64 }
           #main { Swag.print(#sizeof(S), " ", #alignof(S), " ", #sizeof(T), " ", #alignof(T))
            var s = S{1, 2, 3}
            s.y += 5
            Swag.print(s.x, s.y, s.z) }"""
    expectOutput(source, "13 1 28 2173")
}

#test
{
    let source =
        """struct U { a: u32
            b: u16
            #[Swag.Offset("a")] c: u8
            #[Swag.Offset("b")] d: u64 }
           #main { var u: U
            u.a = 0x0102
            Swag.print(#sizeof(U), " ", u.c, " ", #offsetof(U.d))
            u.c = 7
            Swag.print(" ", u.a) }"""
    expectOutput(source, "16 2 4 263")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias P = *s32
           #main { var v: s32 = 3
            let a = cast(P, ref v)
            deref a = 5
            Swag.print(v, deref a) }"""
    expectOutput(source, "55")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias P = *s32
           #main { var v: s32 = 3
            let a: P = ref v
            Swag.print(deref a) }"""
    expectOutput(source, "3")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias S = string
           #main { let s = cast(S, "abc")
            Swag.print(s.count, s == "abc", s == s)
            let t: S = "abc"
            Swag.print(t) }"""
    expectOutput(source, "3truetrueabc")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias M = s32
           #main { Swag.print(#nameof(M), " ", #sizeof(M), #nameof(#typeof(cast(M, 3)))) }"""
    expectOutput(source, "M 4M")
}

#test
{
    let source =
        """#[Swag.Strict]
           alias P = maybe *s32
           #main { let p: P = null
            Swag.print(p == null)
            let q = p orelse null
            #assert(#typeof(q) == P) }"""
    expectOutput(source, "true")
}
