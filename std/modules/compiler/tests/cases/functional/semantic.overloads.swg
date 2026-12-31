#global #[Swag.StrictSafety]
// Which of several functions a call chooses when more than two of them accept its arguments.

#test
{
    let source =
        """
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            #main { Swag.print(g(1.0, 2.0)) }
            """
    let expected =
        """
            4:20 sema_err_ambiguous_symbol: ambiguous function name 'g'
            2:6 sema_note_could_be: could refer to a function 'g'
            3:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            #main { Swag.print(g(1.0, 2.0)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'g'
            1:6 sema_note_could_be: could refer to a function 'g'
            2:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            #main { Swag.print(g(1.0, 2.0)) }
            """
    let expected =
        """
            4:20 sema_err_ambiguous_symbol: ambiguous function name 'g'
            1:6 sema_note_could_be: could refer to a function 'g'
            2:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            #main { Swag.print(g(1.0, 2.0)) }
            """
    expectOutput(source, "103")
}

#test
{
    let source =
        """
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f64)->s32 => cast(s32, a + b) + 100
            #main { Swag.print(g(1.0, 2.0)) }
            """
    expectOutput(source, "103")
}

#test
{
    let source =
        """
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            #main { let x = 2_f32
             Swag.print(g(1.0, x)) }
            """
    expectOutput(source, "103")
}

#test
{
    let source =
        """
            func g!{T}(a, b: T)->s32 => cast(s32, a + b)
            func g(a, b: f32)->s32 => cast(s32, a + b) + 100
            func g(a, b: f64)->s32 => cast(s32, a + b) + 200
            #main { let x: f64 = 2
             Swag.print(g(1, x), " ", g(x, 1.0), " ", g(1, 2)) }
            """
    expectOutput(source, "203 203 3")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: s32)->s32 => cast(s32, a) + 100
            func g(a: s64)->s32 => cast(s32, a) + 200
            #main { let x: s8 = 2
             Swag.print(g(1), " ", g(x)) }
            """
    expectOutput(source, "101 2")
}

#test
{
    let source =
        """
            func g(a: s16)->s32 => cast(s32, a) + 100
            func g(a: s64)->s32 => cast(s32, a) + 200
            #main { let x: s8 = 2
             Swag.print(g(x)) }
            """
    let expected =
        """
            4:13 sema_err_ambiguous_symbol: ambiguous function name 'g'
            1:6 sema_note_could_be: could refer to a function 'g'
            2:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(a: s16)->s32 => cast(s32, a) + 100
            func g(a: s64)->s32 => cast(s32, a) + 200
            #main { Swag.print(g(1)) }
            """
    let expected =
        """
            3:20 sema_err_ambiguous_symbol: ambiguous function name 'g'
            1:6 sema_note_could_be: could refer to a function 'g'
            2:6 sema_note_could_be: could refer to a function 'g'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: s64)->s32 => cast(s32, a) + 200
            #main { Swag.print(g(1)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: s16)->s32 => cast(s32, a) + 100
            func g(a: s64)->s32 => cast(s32, a) + 200
            #main { Swag.print(g(1)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: u32)->s32 => cast(s32, a) + 100
            #main { Swag.print(g(1)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: f32)->s32 => cast(s32, a) + 100
            #main { Swag.print(g(1)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 => cast(s32, a)
            func g(a: s32)->s32 => cast(s32, a) + 100
            #main { Swag.print(g(1)) }
            """
    expectOutput(source, "101")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 { discard a
                return 1 }
            func g(a: u32)->s32 { discard a
                return 2 }
            #main { Swag.print(g('a')) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 { discard a
                return 1 }
            func g(a: u8)->s32 { discard a
                return 2 }
            #main { Swag.print(g('a')) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 { discard a
                return 1 }
            func g(a: rune)->s32 { discard a
                return 2 }
            #main { Swag.print(g('a')) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 { discard a
                return 1 }
            func g(a: s32)->s32 { discard a
                return 2 }
            #main { Swag.print(g('a')) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            func g!{T}(a: T)->s32 { discard a
                return 1 }
            func g(a: rune)->s32 { discard a
                return 2 }
            #main { let c: rune = 'a'
             Swag.print(g(c)) }
            """
    expectOutput(source, "2")
}

#test
{
    // Only a pointer to the struct was seen before the call, and its fields decide.
    expectOutput("""

        struct Base { a: s32 }
        struct Derived!{T} { using base: Base, b: T }
        struct Holder { inner: maybe *Derived!{s32} }
        func take(p: *Base, n: s32)->s32 => p.a + n
        func take(p: *Base, s: string)->s32 => p.a + cast(s32, s.count)
        func use(h: *Holder)->s32 { let p = h.inner
            return p ? take(p, 4) + take(p, "x") : 7 }
        #main { var h: Holder
            Swag.print(use(ref h)) }

        """, "7")
}

// An array written in the call goes to the function that only reads it.
#test
{
    let source =
        #raw """
            func one(v: [..] s32)->u64 => v.count
            func one(v: [..] const s32)->u64 => v.count + 10
            func each!{T}(v: [..] T)->u64 => v.count
            func each!{T}(v: [..] const T)->u64 => v.count + 10
            #main
            {
            var x = 3
            const Known = [3, 4, 5]
            Swag.print(one([1, 2]), " ", one([x, 2]), " ", one(Known), " ")
            Swag.print(each([1, 2]), " ", each([x, 2]), " ", each(Known), "\n")
            }
            """
    expectOutput(source, "12 12 13 12 12 13\n")
}
