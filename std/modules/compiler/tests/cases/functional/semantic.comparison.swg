#global #[Swag.StrictSafety]
// Comparisons of pointers, and the values that conditions accept.

#global private

// Any two pointers can be compared, and three-way comparisons give the order of their addresses.
#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { y: u8 }
            func order(a, b: *const s32)->s32 => a <=> b
            func same!{T, U}(a: *T, b: *U)->bool => a == b
            #main { var v: [3] s32
                var a: A
                var b: B
                let first = ref v[0]
                let last = ref v[2]
                Swag.print(order(first, last), order(last, first), order(first, first), " ")
                Swag.print((first <=> last) == -1, first < last, first >= last, " ")
                Swag.print(same(ref a, ref b), same(ref a, cast(*B, cast(u64, ref a))), ref a != ref b) }
            """
    expectOutput(source, "-110 truetruefalse falsetruetrue")
}

// Known addresses are compared when the code is compiled.
#test
{
    let source =
        """
            const P: *s32 = cast(*s32, 16_u64)
            const Q: *u8 = cast(*u8, 32_u64)
            #assert((P <=> Q) == -1)
            #assert((Q <=> P) == 1)
            #assert(P < Q and Q > P and P != Q and P <= P)
            #main { Swag.print(P <=> P) }
            """
    expectOutput(source, "0")
}

// The sides of `and` and `or` are reported together, and a value that is always present by its family.
#test
{
    expectMessages("struct S { x: s32 }\nfunc f(a: S, b: bool) { discard a and b }\n#main {}",
                   "2:35 sema_err_binary_operand_type: binary operator 'and' cannot be applied to types 'S' and 'bool'")
    expectMessages("func f(a: [2] s32, b: bool) { discard b or not a and b }\n#main {}",
                   "1:44 sema_err_unary_operand_type: unary operator 'not' cannot be applied to type '[2] s32'")
    expectMessages("struct S { x: s32 }\nfunc f(a: S, b: bool) { if not (b or a) {} }\n#main {}",
                   "2:35 sema_err_binary_operand_type: binary operator 'or' cannot be applied to types 'bool' and 'S'")
    expectMessages("func f(a: func()) { if a {} }\n#main {}",
                   "1:24 sema_err_bool_test_not_nullable_absence: a function in a condition tests whether it is null, but 'func()' can never be null; [help] declare it nullable with 'maybe' if absence is the question")
    expectMessages("func f(a: cstring) { if a {} }\n#main {}",
                   "1:25 sema_err_bool_test_not_nullable_absence: a cstring in a condition tests whether it is null, but 'cstring' can never be null; [help] declare it nullable with 'maybe' if absence is the question")
    expectMessages("interface I { mtd f() }\nfunc f(a: I, b: bool) { discard b and a }\n#main {}",
                   "2:39 sema_err_bool_test_not_nullable_absence: an interface in a condition tests whether it is null, but 'I' can never be null; [help] declare it nullable with 'maybe' if absence is the question")
    expectMessages("func f(a: func(), b: func(s32)) { discard a == b }\n#main {}",
                   "1:45 sema_err_compare_operand_type: cannot compare 'func()' with 'func(s32)' using '=='\n1:43 sema_note_operand_has_type: operand has type 'func()'")
}

// A slice is compared with an array as with a view of it.
#test
{
    let source =
        """
            #main
            {
                let a = [1_u8, 2, 3]
                var b = [1_u8, 2, 3]
                let s: [..] const u8 = b
                var m: [..] u8 = b
                Swag.print(s == a, a == s, m == a, a != m, m == [1_u8, 2, 3], m == [1_u8, 2], "\\n")
            }
            """
    expectOutput(source, "truetruetruefalsetruefalse\n")
}
