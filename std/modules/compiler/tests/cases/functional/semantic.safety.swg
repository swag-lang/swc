#global #[Swag.StrictSafety]
// Checks that stop a program, and the identities that some of them look at.

#global private

using Core

// A pointer to a base finds the whole that it is part of.
#test
{
    let source =
        """
            #[Swag.DynCast]
            struct Base { k: s32 }
            #[Swag.DynCast]
            struct Mid { using base: Base, m: s32 }
            #[Swag.DynCast]
            struct Child { using mid: Mid, c: s32 }
            #[Swag.DynCast]
            struct Other { using base: Base, o: s32 }
            func tell(b: *Base)
            {
                let c: maybe *Child = catch cast(maybe *Child, b) orelse null
                let m: maybe *Mid = catch cast(maybe *Mid, b) orelse null
                let o: maybe *Other = catch cast(maybe *Other, b) orelse null
                Swag.print(c != null ? "c" : "-", m != null ? "m" : "-", o != null ? "o" : "-", " ")
            }
            #main { var b: Base
                var m: Mid
                var c: Child
                var x: Other
                tell(ref b)
                tell(ref m.base)
                tell(ref c.mid.base)
                tell(ref x.base) }
            """
    expectOutput(source, "--- -m- cm- --o ")
}

// A copy, an assignment and the elements of an array keep their own identity.
#test
{
    let source =
        """
            #[Swag.DynCast]
            struct Base { k: s32 }
            #[Swag.DynCast]
            struct Mid { using base: Base, m: s32 }
            #[Swag.DynCast]
            struct Child { using mid: Mid, c: s32 }
            #[Swag.DynCast]
            struct Other { using base: Base, o: s32 }
            func tell(b: *Base)
            {
                let c: maybe *Child = catch cast(maybe *Child, b) orelse null
                let m: maybe *Mid = catch cast(maybe *Mid, b) orelse null
                let o: maybe *Other = catch cast(maybe *Other, b) orelse null
                Swag.print(c != null ? "c" : "-", m != null ? "m" : "-", o != null ? "o" : "-", " ")
            }
            #main { var c: Child
                var x: Other
                var b = c.mid.base
                tell(ref b)
                b = x.base
                tell(ref b)
                c.mid.base = x.base
                tell(ref c.mid.base)
                var list: [2] Child
                list[1] = c
                tell(ref list[1].mid.base)
                var other = c
                tell(ref other.mid.base) }
            """
    expectOutput(source, "--- --- cm- cm- cm- ")
}

// Each instance of a generic struct has its own identity.
#test
{
    let source =
        """
            #[Swag.DynCast]
            struct Base { k: s32 }
            #[Swag.DynCast]
            struct Box!{T} { using base: Base, v: T }
            func has!{T}(b: *Base)->bool { let p: maybe *Box!{T} = catch cast(maybe *Box!{T}, b) orelse null
                return p != null }
            #main { var a: Box!{s32}
                var b: Box!{f32}
                Swag.print(has!{s32}(ref a.base), has!{f32}(ref a.base), has!{s32}(ref b.base), has!{f32}(ref b.base)) }
            """
    expectOutput(source, "truefalsefalsetrue")
}

// The ranges that fit in a fixed array pass.
#test
{
    let source =
        """
            #main { var a: [4] s32 = [1, 2, 3, 4]
                var b: [4] s32
                Swag.memcpy(ref b[1], ref a[0], 3 * #sizeof(s32))
                Swag.memset(ref a[2], 0, 2 * #sizeof(s32))
                let s = Swag.makeSlice(ref b[1], 3)
                Swag.print(s[0], s[2], a[1], a[3]) }
            """
    expectOutput(source, "1320")
}

// The address of an element, cast to the one of smaller or larger parts, gives the whole rest of the array.
#test
{
    let source =
        """
            #main { var a: [3] u64 = [1, 2, 3]
                var b: [4] u16 = [1, 2, 3, 4]
                var i = 1
                let whole = Swag.makeSlice(cast([*] u8, ref a[0]), #sizeof(a))
                let rest = Swag.makeSlice(cast([*] u8, ref a[1]), 2 * #sizeof(u64))
                let moving = Swag.makeSlice(cast([*] u8, ref a[i]), 2 * #sizeof(u64))
                let wide = Swag.makeSlice(cast([*] u32, ref b[0]), 2)
                Swag.print(whole[16], rest[0], rest[8], moving[8], wide.count) }
            """
    expectOutput(source, "32332")
    expectTrap("#main { var a: [3] u64\n    let s = Swag.makeSlice(cast([*] u8, ref a[0]), 25)\n    discard s }", .Bounds, 2, 18)
    expectTrap("#main { var a: [3] u64\n    let s = Swag.makeSlice(cast([*] u8, ref a[1]), 17)\n    discard s }", .Bounds, 2, 18)
    expectTrap("#main { var a: [3] u64\n    var i = 1\n    let s = Swag.makeSlice(cast([*] u8, ref a[i]), 17)\n    discard s }", .Bounds, 3, 18)
}

// An array of one element that ends a struct does not bound what follows it, as with the structures of a system.
#test
{
    let source =
        """
            struct Entry { size: u32, name: [1] u16 }
            #main { var room: [4] u32 = [0, 0, 0x0008_0007, 9]
                let entry = cast(*const Entry, ref room[1])
                let all = Swag.makeSlice(cast([*] const u16, ref entry.name[0]), 3)
                Swag.print(all.count, all[2]) }
            """
    expectOutput(source, "39")
    expectTrap("struct S { name: [1] u16, size: u32 }\n#main { var a: S\n    let s = Swag.makeSlice(cast([*] u16, ref a.name[0]), 2)\n    discard s }",
               .Bounds,
               3,
               18)
}

// A strict alias of an interface hides it, except when it can be null.
#test
{
    let source =
        """
            interface I { mtd answer()->s32 }
            #[Swag.Strict]
            alias A = I
            struct M { x: s32 }
            impl I for M { mtd impl answer()->s32 => 42 }
            #[Swag.Strict]
            alias N = M
            var g: M
            func get()->maybe I => g
            func tell(b: any) { Swag.print(b is A, b is I, b is N, b is M, " ") }
            #main { var v = cast(maybe A, get())
                tell(Swag.makeAny(ref v, #typeof(v)))
                var n = cast(N, g)
                tell(Swag.makeAny(ref n, #typeof(n)))
                tell(g) }
            """
    expectOutput(source, "truetruefalsetrue falsefalsetruefalse truetruefalsetrue ")
}

// A range that leaves a fixed array stops the program, and so does an `assume` that finds another whole.
#test
{
    expectTrap("#main { var a: [4] s32\n    var n = 5_u64\n    Swag.memset(ref a[0], 0, n * #sizeof(s32)) }", .Bounds, 3, 10)
    expectTrap("#main { var a: [4] s32\n    var b: [4] s32\n    var n = 3_u64\n    Swag.memcpy(ref a[2], ref b[0], n * #sizeof(s32)) }", .Bounds, 4, 10)
    expectTrap("#main { var a: [4] s32\n    var n = 3_u64\n    let s = Swag.makeSlice(ref a[2], n)\n    discard s }", .Bounds, 3, 18)
    expectTrap("#[Swag.DynCast]\nstruct Base { k: s32 }\n#[Swag.DynCast]\nstruct Mid { using base: Base, m: s32 }\n#[Swag.DynCast]\nstruct Child { using mid: Mid, c: s32 }\n#[Swag.DynCast]\nstruct Other { using base: Base, o: s32 }\nfunc tell(b: *Base)\n{\n    let c: maybe *Child = catch cast(maybe *Child, b) orelse null\n    let m: maybe *Mid = catch cast(maybe *Mid, b) orelse null\n    let o: maybe *Other = catch cast(maybe *Other, b) orelse null\n    Swag.print(c != null ? \"c\" : \"-\", m != null ? \"m\" : \"-\", o != null ? \"o\" : \"-\", \" \")\n}\n#main { var x: Other\n    let p = assume cast(*Child, ref x.base)\n    discard p }", .InvalidCast, 17, 20)
}

// A cast between structs that are not parts of each other needs an identity.
#test
{
    expectMessages("struct A { k: s32 }\nstruct B { k: s32 }\n#main { var a: A\n    let p = cast(*B, ref a)\n    discard p }",
                   "4:13 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant")
    expectMessages("struct A { k: s32 }\nstruct B { k: s32 }\n#main { var a: A\n    let p = assume cast(*B, ref a)\n    discard p }",
                   "4:29 sema_err_downcast_dynamic: cannot downcast a pointer to 'A' because it has no dynamic identity; [help] mark that struct or a by-value 'using' parent with '#[Swag.DynCast]'")
    expectMessages("struct A { k: s32 }\nstruct B { k: s32 }\n#main { var a: A\n    let p = cast([*] B, ref a)\n    discard p }",
                   "4:13 sema_err_cast_unrelated_structs: cannot cast from '*A' to '[*] B'; neither struct composes the other with 'using'; [help] cast through '*void' when the reinterpretation is intended")
}

// A union cannot hold a value that has an identity.
#test
{
    expectMessages("#[Swag.DynCast]\nstruct A { k: s32 }\nunion U { a: A, b: s32 }\n#main {}",
                   "3:11 sema_err_dynamic_layout: cannot overlap storage containing a '#[Swag.DynCast]' struct; [help] keep those fields in separate storage")
}

// The address of a value is not the value to move.
#test
{
    expectMessages("struct V { k: s32 }\nimpl V { mtd opDrop() {} }\nfunc take(v: #move V) { discard v }\n#main { var v: V\n    take(ref v) }",
                   "5:10 sema_err_cannot_cast: argument 1 for call to 'take' has type '*V', but parameter 'v' needs '#move V'\n3:11 sema_note_parameter_declared_here: parameter 'v' of 'take' is declared here")
}

// A missing `return` tells which way leaves without one.
#test
{
    expectMessages("func f(a: bool)->s32\n{\n    if a\n    {\n        return 1\n    }\n}\n#main { discard f(true) }",
                   "1:18 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n3:8 sema_note_condition_false_continues: when this condition is false, the function can reach its end")
    expectMessages("func f(a: bool)->s32\n{\n    if a\n    {\n        return 1\n    }\n    else\n    {\n        discard a\n    }\n}\n#main { discard f(true) }",
                   "1:18 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n3:8 sema_note_condition_false_continues: when this condition is false, the function can reach its end")
    expectMessages("func f(a: s32)->s32\n{\n    switch a\n    {\n    case 1: return 1\n    case 2: discard a\n    default: return 2\n    }\n}\n#main { discard f(1) }",
                   "1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n6:5 sema_note_switch_case_continues: this case can leave the switch and reach the end of the function")
    expectMessages("func f(a: s32)->s32\n{\n    for i in a\n    {\n        return i\n    }\n}\n#main { discard f(1) }",
                   "1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n3:14 sema_note_loop_finishes_continues: when this loop finishes, control can reach the end of the function")
    expectMessages("func f(a: s32)->s32\n{\n    for\n    {\n        if a == 1 { break }\n    }\n}\n#main { discard f(1) }",
                   "1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n5:21 sema_note_loop_break_continues: taking this 'break' leaves the loop and can reach the end of the function")
    expectMessages("func f(a: maybe *s32)->s32\n{\n    if let b = a\n    {\n        return deref b\n    }\n}\n#main { discard f(null) }",
                   "1:24 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n3:12 sema_note_binding_miss_continues: when this binding or its guard does not match, the function can reach its end")
}

// The configuration of the build tells the checks of the program.
#test
{
    let source =
        """
            func guards()->Swag.SafetyWhat
            {
                let cfg = unwrap Swag.compiler().getBuildCfg()
                return cfg.safetyGuards
            }
            const Guards = #run guards()
            #main { Swag.print(cast(u16, Guards & .Null) != 0, cast(u16, Guards & .Overflow) != 0) }
            """
    expectOutput(source, "truetrue")
}

// A function without the guard can end where nothing should.
#test
{
    let source =
        """
            #[Swag.Safety(.Unreachable, false)]
            func f(a: s32)->s32
            {
                switch a
                {
                case 1: return 3
                default: unreachable
                }
            }
            #main { Swag.print(f(1)) }
            """
    expectOutput(source, "3")
}

// The code of an inline function leaves out the checks that its caller leaves out.
#test
{
    let source =
        """
            #[Swag.Inline]
            func low(v: u64)->u32 { return cast(u32, v) }
            #[Swag.NoInline, Swag.Safety(.Overflow, false)]
            func quiet(v: u64)->u32 { return low(v) }
            #[Swag.Inline, Swag.Safety(.Overflow, false)]
            func own(v: u64)->u32 { return cast(u32, v) }
            #[Swag.NoInline]
            func loud(v: u64)->u32 { return own(v) }
            #main
            {
                var v = 0x1_0000_0005_u64
                v += 1
                Swag.print(quiet(v), loud(v), "\\n")
            }
            """
    expectOutput(source, "66\n")
}

// The code of an inline function keeps the checks that its own attributes ask for.
#test
{
    let source =
        """
            #[Swag.Inline, Swag.Safety(.Lifecycle, true), Swag.Sanity(.Lifecycle, false)]
            func take(v: *V) { let t = #move deref v
                discard t }
            #[Swag.NoInline, Swag.Safety(.Lifecycle, false), Swag.Sanity(.Lifecycle, false)]
            func quiet(v: *V) { take(v) }
            struct V { x: s32 }
            #main { var v = V{5}
                quiet(ref v)
                Swag.print(v.x == 5) }
            """
    expectOutput(source, "false")
}

// A range that includes the largest number, and a loop that would run a negative number of times.
#test
{
    func ofRange(low, high: string)->String
    {
        return Format.toString("func pick(low, high: u64)->u64 { var a: [4] s32\n    return a[low to high].count }\n#main { Swag.print(pick(%, %)) }", low, high)
    }

    func ofCount(count: string)->String
    {
        return Format.toString("func run(count: s8)->s32 { var n = 0\n    for _ in count { n += 1 }\n    return n }\n#main { Swag.print(run(%)) }", count)
    }

    expectOutput(ofRange("0", "3"), "4")
    expectOutput(ofCount("3"), "3")
    expectOutput(ofCount("0"), "0")
    expectTrap(ofRange("0", "Swag.U64.Max"), .Bounds, 2, 14)
    expectTrap(ofCount("-2"), .BadCount, 2, 14)

    // A range whose first number is after its last one is empty.
    expectOutput("func run(low, high: s32)->s32 { var n = 0\n    for _ in low until high { n += 1 }\n    return n }\n#main { Swag.print(run(0, -2)) }", "0")
}

// A slice without an end stops at the length of what it takes, which can be zero.
#test
{
    func rest(text: string, first: u64)->String
    {
        return Format.toString("func rest(text: string, first: u64)->u64 { return text[first to].count }\n#main { Swag.print(rest(\"%\", %)) }", text, first)
    }

    expectOutput(rest("abc", 1), "2")
    expectOutput(rest("abc", 3), "0")
    expectOutput(rest("", 0), "0")
    expectTrap(rest("abc", 4), .Bounds, 1, 56)
    expectTrap(rest("", 1), .Bounds, 1, 56)
}
