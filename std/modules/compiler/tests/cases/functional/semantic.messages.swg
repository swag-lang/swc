#global #[Swag.StrictSafety]
// Messages of programs that are wrong, or that use what is not supported yet.

#test
{
    let source =
        """
            #main
            {
                var a: [0] s32
                Swag.print(a.count)
            }
            """
    let expected =
        """3:13 sema_err_array_dim_zero: array dimension is zero"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return 1 }
            func f(x: f32)->s32 { return 2 }
            func f(x: string)->s32 { return 3 }
            #main { Swag.print(f(1_s32), f(1.5_f32), f("a")) }
            """
    let expected =
        """
            1:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
            2:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
            3:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32
                when #sizeof(s32) == 8 { return x }
            #main { Swag.print(f(1)) }
            """
    let expected =
        """
            3:20 sema_err_function_where_failed: cannot use function 'f' because its 'when' constraint evaluated to false; [help] choose arguments or generic parameters that satisfy the constraint
            2:5 sema_note_generic_where_declared_here: the constraint 'when #sizeof(s32) == 8' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I!{T} { mtd f()->T }
            struct S { x: s32 }
            #main {}
            """
    let expected =
        """1:1 sema_err_not_supported: a generic interface is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32...)->u64 => x.count
            #main { Swag.print(f(1, 2)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main
            {
                var p: maybe *P
                let z = p?.x
                discard z
            }
            """
    let expected =
        """5:13 sema_err_optional_access_result_type: the '?.' chain produces 's32', which cannot carry the null outcome; [help] provide a fallback with 'orelse', or end the chain in a nullable-capable or void result"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var a: #simd [5] f32
                discard a
            }
            """
    let expected =
        """3:12 sema_err_simd_shape: a '#simd' vector accepts one-dimensional 16-byte or 32-byte shapes, and 2 or 3 lanes of 32 bits, found '[5] f32'; [help] use a supported shape such as '#simd [3] f32', '#simd [4] f32' or '#simd [8] f32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Align(16)]
            struct S { x: s32 }
            #main { Swag.print(#sizeof(S), #alignof(S)) }
            """
    expectOutput(source, "1616")
}

#test
{
    let source =
        """
            struct S
            {
                x: s32
                #[Swag.Offset("x")]
                y: s32
            }

            #main { Swag.print(#sizeof(S)) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Safety(.Overflow, false)]
            func f(x: u8)->u8 => x + 200
            #main { Swag.print(f(100)) }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            namespace N { const A = 3 }
            using N
            #main { Swag.print(A) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f()->s32 => g()
            func g()->Foo => 1
            #main
            {
                let x = f()
                discard x
            }
            """
    let expected =
        """2:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = Foo + 1
            const B = A + 1

            struct S
            {
                x: Foo
                y: s32
            }

            #main
            {
                let s: S
                Swag.print(B, s.y, s.x)
                let z = B
                Swag.print(z + 1)
            }
            """
    let expected =
        """
            1:11 sema_err_unknown_symbol: unknown name 'Foo'
            6:8 sema_err_unknown_symbol: unknown name 'Foo'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: Foo, b: s32)->s32 => b
            #main
            {
                Swag.print(f(1, 2))
                f(3, "a")
            }
            """
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func n(x: s32)->u8 => x
            #main { Swag.print(n(3)) }
            """
    let expected =
        """
            1:23 sema_err_cannot_cast: return value has type 's32', but function 'n' returns 'u8'
            1:23 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let a = [1, 0xFFFF_FFFF]
                let b = [1, 300_u16]
                let c = [300, 1_u8]
                Swag.print(#stringof(#typeof(b)))
                discard a
                discard c
            }
            """
    expectOutput(source, "[2] u16")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            impl P { mtd const m()->s32 => .x }
            #main
            {
                let p = P{3}
                let f = p.m
                discard f
            }
            """
    let expected =
        """6:13 sema_err_not_value_expr: 'm' is not a value expression; it is a function; [help] pass 'ref m' to use the function as a value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            impl P { mtd const m()->s32 => .x }
            #main
            {
                let p = P{3}
                Swag.print(p.m)
            }
            """
    let expected =
        """6:16 sema_err_not_value_expr: 'm' is not a value expression; it is a function; [help] pass 'ref m' to use the function as a value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 => 3
            #main
            {
                Swag.print(f)
                let x: s32 = f
                discard x
            }
            """
    let expected =
        """
            4:16 sema_err_not_value_expr: 'f' is not a value expression; it is a function; [help] pass 'ref f' to use the function as a value
            5:18 sema_err_not_value_expr: 'f' is not a value expression; it is a function; [help] pass 'ref f' to use the function as a value
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: *[?] s32) { discard p }
            #main {}
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            namespace Swag { namespace U8 { const Min = 1 } }
            #main {}
            """
    let expected =
        """
            1:11 sema_err_reserved_swag_ns: namespace 'Swag' is reserved
            1:39 sema_err_already_defined: 'Min' is already defined in this scope
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B, C }
            #main
            {
                let e = E.A
                switch e
                {
                case .A: Swag.print("a")
                case .B: Swag.print("b")
                }
            }
            """
    let expected =
        """
            5:5 sema_err_switch_complete_enum_not_exhaustive: switch on enum 'E' is not exhaustive; [help] add the missing enum cases and give each its intended behavior
            5:5 sema_note_switch_missing_enum_value: missing enum value 'E.C'
            1:16 sema_note_switch_missing_enum_value_here: missing enum value is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let x = 3
                switch x
                {
                case 1: Swag.print("a")
                case 1: Swag.print("b")
                }
            }
            """
    let expected =
        """
            7:10 sema_err_switch_case_duplicate: duplicate constant case value '1'; [help] remove the duplicate case, or make one case conditional with 'where'
            6:10 sema_note_previous_case_value: previous case value is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var x = 250_u8
                x += 300
            }
            """
    let expected =
        """
            4:10 sema_err_literal_overflow: literal '300' overflows type 'u8'
            4:5 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var x = 5
                x += 1.5
            }
            """
    let expected =
        """
            4:10 sema_err_cannot_cast: cannot cast from 'float' to 's32'
            4:10 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            4:5 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let x = 5
                x = 6
            }
            """
    let expected =
        """
            4:5 sema_err_assign_to_let: cannot assign to 'let' variable 'x'; [help] declare it with 'var' if reassignment is needed
            3:9 sema_note_let_variable_declared_here: 'let' variable 'x' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const C = 3
            #main { C = 4 }
            """
    let expected =
        """
            2:9 sema_err_assign_to_const: cannot assign to constant 'C'; [help] declare it with 'var' if reassignment is needed
            1:7 sema_note_constant_declared_here: constant 'C' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { scope { break } }"""
    let expected =
        """
            1:17 sema_err_break_targets_scope: cannot leave a 'scope' with a bare 'break'; [help] name it 'scope(<name>)', then write 'break to <name>'
            1:9 sema_note_enclosing_scope_here: the enclosing 'scope' starts here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let x: s32
                Swag.print(x)
            }
            """
    let expected =
        """3:9 sema_err_let_missing_init: 'let' variable 'x' is missing an initializer; [help] initialize it at the declaration, or use 'var' instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 { return 1 }
            #main { f() }
            """
    let expected =
        """2:9 sema_err_return_value_must_be_used: unused return value from call to 'f'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                for i in -1
                {
                    Swag.print(i)
                }
            }
            """
    let expected =
        """3:14 sema_err_count_negative: count cannot be negative, found '-1'; [help] use zero or a positive count"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: maybe [..] s32)->s32 { return p[0] }
            #main { discard f(null) }
            """
    let expected =
        """1:41 sema_err_nullable_index: cannot index a 'maybe [..] s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: maybe *s32)->s32 { return deref p }
            #main { discard f(null) }
            """
    let expected =
        """1:43 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }

            func f(p: maybe *P)->s32
            {
                if p == null
                {
                    return 0
                }

                return p.x
            }

            func g(p: maybe *P)->s32
            {
                if p != null and p.x == 0
                {
                    return 1
                }

                return p.x
            }

            #main
            {
                var p: P
                Swag.print(f(ref p), g(ref p))
            }
            """
    let expected =
        """20:12 sema_err_nullable_member_access: member access through 'maybe *P' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x }
            func f(x: string)->s32 { return cast(s32, x.count) }
            #main { Swag.print(f(true)) }
            """
    let expected =
        """
            3:20 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            3:22 sema_note_overload_candidate_argument_type: candidate 'f' stops here: parameter 'x' needs 's32', but argument 1 has type 'bool'
            3:22 sema_note_overload_candidate_argument_type: candidate 'f' stops here: parameter 'x' needs 'string', but argument 1 has type 'bool'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32, y: s32)->s32 { return x + y }
            #main { Swag.print(f(1, 2, 3)) }
            """
    let expected =
        """2:28 sema_err_too_many_arguments: call to 'f' accepts 2 arguments, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x }
            #main { Swag.print(f(w: 3)) }
            """
    let expected =
        """
            2:22 sema_err_named_argument_unknown: unknown named argument 'w' in call to 'f'
            2:22 sema_note_available_named_arguments: available named arguments: 'x'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 { return x }
            #main { Swag.print(f("a")) }
            """
    let expected =
        """
            2:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 'x' needs 's32'
            1:8 sema_note_parameter_declared_here: parameter 'x' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: Foo) {}
            #main {}
            """
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func bump(p: *const P) { p.x += 10 }
            #main
            {
                var p: P
                bump(ref p)
            }
            """
    let expected =
        """2:26 sema_err_assign_to_const: cannot assign to read-only storage"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(p: P) { p.x = 3 }
            #main { f({x: 1}) }
            """
    let expected =
        """2:16 sema_err_assign_to_const: cannot modify read-only parameter 'p' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32
            {
                if x > 0
                {
                    return 1
                }
            }

            #main { Swag.print(f(1)) }
            """
    let expected =
        """
            1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown
            3:8 sema_note_condition_false_continues: when this condition is false, the function can reach its end
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f()->s32 { return "a" }
            #main { discard f() }
            """
    let expected =
        """1:24 sema_err_cannot_cast: return value has type 'string', but function 'f' returns 's32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let x = 3
                if x
                {
                    Swag.print(1)
                }

                if "a"
                {
                    Swag.print(2)
                }
            }
            """
    let expected =
        """9:8 sema_err_bool_test_not_nullable_emptiness: a string in a condition tests whether its data is null, but 'string' can never be null; [help] compare '.count' against 0 for emptiness, or declare it nullable with 'maybe' if absence is the question"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main
            {
                let p: P = {1}
                if p
                {
                    Swag.print(1)
                }
            }
            """
    let expected =
        """5:8 sema_err_cannot_cast: cannot cast from 'P' to 'bool'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A
            {
                x: s32
                a: A
            }

            #main {}
            """
    let expected =
        """4:8 sema_err_struct_circular_reference: field 'a' cannot have type 'A' because struct 'A' would contain itself by value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = 1
            const A = 2
            #main {}
            """
    let expected =
        """
            2:7 sema_err_already_defined: 'A' is already defined in this scope
            1:7 sema_note_other_definition: previous definition of 'A' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A: u8 = 300
            #main {}
            """
    let expected =
        """1:15 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = 5 / 0
            #main {}
            """
    let expected =
        """
            1:13 safety_err_division_zero: division by zero
            1:15 sema_note_zero_divisor_here: zero divisor is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: u8) { discard a }
            #main { f(300) }
            """
    let expected =
        """2:11 sema_err_literal_overflow: argument 1 for call to 'f' has value '300', which overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main
            {
                var p: P
                p.y = 3
                let q = P{x: 1, z: 2}
                discard q
                Swag.print(foo, p.x.y)
            }
            """
    let expected =
        """
            5:7 sema_err_unknown_symbol: struct 'P' has no member 'y'
            6:21 sema_err_missing_struct_member: struct 'P' has no field 'z'
            6:21 sema_note_available_struct_fields: available fields: 'x'
            8:16 sema_err_unknown_symbol: unknown name 'foo'
            8:25 sema_err_unknown_symbol: type 's32' has no member 'y'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                let f: mtd||(s32)->s32
                Swag.print(f(2))
            }
            """
    let expected =
        """3:12 sema_err_not_supported: this function type is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var a: [2] [3] s32
                a[1, 2] = 5
                Swag.print(a.count)
            }
            """
    let expected =
        """4:10 sema_err_index_nested_one_bracket: one bracket provides 2 indices, but the array has 1; [help] index each nested array or slice in its own bracket, as in 'a[i][j]'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var a: [2, 3] s32
                a[1, 2, 1] = 5
                Swag.print(a.count)
            }
            """
    let expected =
        """4:13 sema_err_array_num_dims: array access provides 3 indices, but the array needs 2"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = 0
             Swag.print(a orelse 4) }
            """
    let expected =
        """2:13 sema_err_orelse_not_nullable_type: 'orelse' substitutes a missing value, but 's32' can never be null; [help] write an explicit condition for the fallback, for example 'value != 0 ? value : fallback' for a number"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            func f(a: P) { a.x = 5 }
            #main { var b = P{1}
             f(b)
             Swag.print(b.x) }
            """
    let expected =
        """2:16 sema_err_assign_to_const: cannot modify read-only parameter 'a' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: *u8) { discard a }
            #main { var a: s32 = 1
             f(ref a) }
            """
    let expected =
        """
            3:4 sema_err_cannot_cast: argument 1 for call to 'f' has type '*s32', but parameter 'a' needs '*u8'
            1:8 sema_note_parameter_declared_here: parameter 'a' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: s32)->s32 => a
            #main { var a = 3
             let p = ref a
             Swag.print(f(p)) }
            """
    let expected =
        """
            4:15 sema_err_cannot_cast: argument 1 for call to 'f' has type '*s32', but parameter 'a' needs 's32'
            1:8 sema_note_parameter_declared_here: parameter 'a' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { var a = P{3}
             let p = ref a
             var b: P
             b = p
             Swag.print(b.x, b == p) }
            """
    let expected =
        """
            6:20 sema_err_compare_operand_type: cannot compare 'P' with '*P' using '=='
            1:8 sema_help_missing_spec_op: operator overload 'opEquals' is not implemented for current-module type 'P'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a = [1, 2]
             let p = ref a
             Swag.print(p.count, (deref p)[1], #stringof(#typeof(deref p))) }
            """
    let expected =
        """3:15 sema_err_unknown_symbol: type '[*] [2] s32' has no member 'count'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a = [1, 2]
             let p = ref a[0]
             Swag.print(p[1]) }
            """
    let expected =
        """3:13 sema_err_pointer_arithmetic_value_ptr: pointer arithmetic needs an arithmetic pointer, found value pointer '*s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a = [1, 2]
             let p = ref a[0]
             let q = p + 1
             Swag.print(deref q) }
            """
    let expected =
        """
            3:12 sema_err_pointer_arithmetic_value_ptr: pointer arithmetic needs an arithmetic pointer, found value pointer '*s32'
            3:10 sema_note_pointer_operand_has_type: pointer operand has type '*s32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g(x: s32) => x < 0 ? -1.5 : 1.5
            func h(x: s32) => x < 0 ? 1.5 : 1
            func k(x: s32) => 0.35
            #main { let x = 1
             let y = x < 0 ? -1.5 : 1.5
             Swag.print(#stringof(#typeof(g(1))), #stringof(#typeof(h(1))), #stringof(#typeof(k(1))), #stringof(#typeof(y))) }
            """
    let expected =
        """3:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A = 4
             B }
            #main { let e = E.A
             var x = 4
             var y = 4_u64
             Swag.print(e == x, x == e, e < 5, e == y) }
            """
    let expected =
        """
            6:31 sema_err_compare_operand_type: cannot compare 'E' with 'integer' using '<'
            6:29 sema_note_operand_has_type: operand has type 'E'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A = 4
             B }
            func f(x: s32)->s32 => x
            #main { let e = E.A
             Swag.print(f(e)) }
            """
    let expected =
        """
            5:15 sema_err_cannot_cast: argument 1 for call to 'f' has type 'E', but parameter 'x' needs 's32'
            3:8 sema_note_parameter_declared_here: parameter 'x' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { y: s32
             using a: A }
            func f(p: A)->s32 => p.x
            func g(p: *A)->s32 => p.x
            #main { let b = B{y: 1, a: {4}}
             var c = b
             Swag.print(g(ref c), g(c)) }
            """
    let expected =
        """
            8:25 sema_err_cannot_cast: argument 1 for call to 'g' has type 'B', but parameter 'p' needs '*A'
            5:8 sema_note_parameter_declared_here: parameter 'p' of 'g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { y: s32
             using a: *A }
            func g(p: *A)->s32 => p.x
            #main { var a: A = {4}
             var b = B{y: 1, a: ref a}
             Swag.print(g(ref b)) }
            """
    let expected =
        """
            7:15 sema_err_cannot_cast: argument 1 for call to 'g' has type '*B', but parameter 'p' needs '*A'
            4:8 sema_note_parameter_declared_here: parameter 'p' of 'g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: [3] s32) { p = [4, 5, 6] }
            #main { var a: [3] s32
             f(a)
             Swag.print(a[0]) }
            """
    let expected =
        """1:22 sema_err_assign_to_const: cannot modify read-only parameter 'p' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: [3] const s32) { p[0] = 1 }
            #main { var a: [3] s32
             f(a)
             Swag.print(a[0]) }
            """
    let expected =
        """1:28 sema_err_assign_to_const: cannot assign to read-only storage"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { for i in 3 { switch i { case 0: defer Swag.print("d")
             if i == 0 { fallthrough }
             case 1: Swag.print("b")
             default: if i == 2 { fallthrough }
             Swag.print("c") } } }
            """
    let expected =
        """4:23 sema_err_fallthrough_not_last_stmt: 'fallthrough' is not the last statement of a switch case; [help] move 'fallthrough' to the end of the case"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let i = 0
             switch i { case 0: for j in 3 { if j == 1 { fallthrough }
             Swag.print(j) }
             case 1: Swag.print("b")
             default: Swag.print("c") } }
            """
    let expected =
        """2:46 sema_err_fallthrough_outside_switch_case: 'fallthrough' is used outside a switch case; [help] use 'fallthrough' only as the last statement of a switch case"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let i = 0
             switch i { case 0: fallthrough
             Swag.print("x")
             case 1: Swag.print("b")
             default: Swag.print("c") } }
            """
    let expected =
        """2:21 sema_err_fallthrough_not_last_stmt: 'fallthrough' is not the last statement of a switch case; [help] move 'fallthrough' to the end of the case"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct N { p: maybe *N
             v: s32 }
            func g(n: *N) { n.p = null }
            #main { var a: N
             var b: N
             b.p = ref a
             g(ref b)
             Swag.print(b.p.v) }
            """
    let expected =
        """8:13 sema_err_nullable_member_access: member access through 'maybe *N' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct N { p: maybe *N
             v: s32 }
            impl N { mtd f()->s32 => .p ? .p.v : 3
             mtd g()->s32 { if not .p { return 1 }
             return .p.v }
             mtd h()->s32 { unwrap .p
             return 1 }
             mtd k()->s32 { let q = .p!.v
             return .p.v } }
            #main { var a: N
             var b: N
             b.p = ref a
             Swag.print(b.f(), a.f(), a.g(), b.g(), b.k()) }
            """
    let expected =
        """8:21 sema_err_unused_variable: unused variable 'q'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct N { p: maybe *N
             v: s32 }
            impl N { mtd f()->s32 { if .p { for i in 3 { if i == 1 { .p = null }
             return .p.v } }
             return 1 } }
            #main { var a: N
             Swag.print(a.f()) }

            """
    let expected =
        """4:9 sema_err_nullable_member_access: member access through 'maybe *N' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: *s32
             var v = 99
             Swag.print(deref a, v) }
            """
    let expected =
        """3:19 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: *s32
             var v = 99
             if v == 99 { a = ref v }
             Swag.print(deref a) }
            """
    let expected =
        """4:19 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: *s32
             var v = 99
             for i in 3 { if i == 0 { a = ref v }
             deref a += 1 }
             Swag.print(v) }
            """
    let expected =
        """4:8 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: string
             Swag.print(a.count) }
            """
    let expected =
        """2:13 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: **s32) { discard p }
            #main { var a: *s32
             f(ref a) }
            """
    let expected =
        """3:8 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: *s32
             var v = 1
             for { a = ref v
             break }
             Swag.print(deref a) }
            """
    let expected =
        """5:19 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: func()
             var v = 1
             for i in 3 { a = ref g
             v += cast(s32, i) }
             a()
             Swag.print(v) }
            func g() { Swag.print("g") }
            """
    let expected =
        """5:2 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { p: *s32
             q: s32 }
            #main { var a: S
             Swag.print(a.q) }
            """
    let expected =
        """4:13 sema_err_definite_init_field_use: field 'q' of 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var g: string
            #main { Swag.print(g.count) }
            """
    let expected =
        """1:5 sema_err_type_requires_init: type 'string' needs complete initialization because it has no valid implicit default; [help] initialize every required value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var g: *s32
            #main { Swag.print(1) }
            """
    let expected =
        """1:5 sema_err_type_requires_init: type '*s32' needs complete initialization because it has no valid implicit default; [help] initialize every required value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { p: string }
            var g: S
            #main { Swag.print(g.p.count) }
            """
    let expected =
        """
            2:5 sema_err_type_requires_init: type 'S' needs complete initialization because it has no valid implicit default; [help] initialize every required value
            1:12 sema_note_required_struct_field_declared_here: required field 'p' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { p: string
             q: maybe *s32 }
            #main { var a: S
             a.p = "ab"
             Swag.print(a.p)
             let b = a
             Swag.print(b.p) }
            """
    let expected =
        """6:10 sema_err_definite_init_use: 'a' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { p: string }
            #main { var s: S = undefined
             s.p = "x"
             Swag.print(s.p) }
            """
    let expected =
        """2:20 sema_err_unknown_symbol: unknown name 'undefined'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var s: *s32
             discard s }
            """
    let expected =
        """2:10 sema_err_definite_init_use: 's' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: u8, b: bool) { let x = (b ? 1 : 0) + v
             Swag.print(x)
             #assert(#typeof(x) == u8) }
            #main { f(4, true) }
            """
    let expected =
        """3:2 sema_err_compiler_assert: compile-time assertion evaluated to false"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: u8, b: bool) { let x = v + (b ? 1 : 300)
             Swag.print(x)
             }
            #main { f(4, true) }
            """
    let expected =
        """1:47 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: u8, b: bool) => v == (b ? 1 : 300)
            #main { Swag.print(f(1, true)) }
            """
    let expected =
        """1:41 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = [1, 2]
             a[0] = 5
             Swag.print(a[0]) }
            """
    let expected =
        """2:2 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #main { let a: [2] P = [{1}, {2}]
             let p: *s32 = ref a[1].x
             Swag.print(deref p) }
            """
    let expected =
        """3:16 sema_err_cannot_cast_const: cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const A = [1, 2]
            #main { let p: *s32 = ref A[1]
             Swag.print(deref p) }
            """
    let expected =
        """2:23 sema_err_cannot_cast_const: cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: *s32)->s32 => deref p
            #main { let a = [1, 2]
             Swag.print(f(ref a[1])) }
            """
    let expected =
        """3:15 sema_err_cannot_cast_const: argument 1 for call to 'f' cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: *s32)->s32 => deref p
            #main { let a: [2] s32 = [1, 2]
             Swag.print(f(ref a[1])) }
            """
    let expected =
        """3:15 sema_err_cannot_cast_const: argument 1 for call to 'f' cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(p: *s32)->s32 => deref p
            #main { let a = 4
             Swag.print(f(ref a)) }
            """
    let expected =
        """3:15 sema_err_cannot_cast_const: argument 1 for call to 'f' cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let a = [1, 2]
             var p: *s32 = ref a[0]
             for i in 2 { p = ref a[i]
             Swag.print(deref p) } }
            """
    let expected =
        """2:16 sema_err_cannot_cast_const: cannot cast from '*const s32' to '*s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let r = (1, 2)
             let s = cast(S, r)
             Swag.print(s.a, s.b) }
            """
    let expected =
        """3:10 sema_err_cannot_cast: cannot cast from '(s32, s32)' to 'S'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a, b: s32 }
            #main { let r: S = {1, 2}
             let s: (s32, s32) = r
             Swag.print(s.item0, s.item1) }
            """
    let expected =
        """3:22 sema_err_cannot_cast: 's' needs '(s32, s32)', but its initial value has type 'S'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(a: [2] s32)->s32 => a[1]
            #main { Swag.print(f(5)) }
            """
    let expected =
        """
            2:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'integer', but parameter 'a' needs '[2] s32'
            1:8 sema_note_parameter_declared_here: parameter 'a' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var a: [2] s32
             a = 4
             Swag.print(a[1]) }
            """
    let expected =
        """2:6 sema_err_cannot_cast: cannot cast from 'integer' to '[2] s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 2.5
             #assert(#typeof(a) == f64) }
            #main { f(true) }
            """
    let expected =
        """2:2 sema_err_compiler_assert: compile-time assertion evaluated to false"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 1
             #assert(#typeof(a) == f64) }
            #main { f(true) }
            """
    let expected =
        """2:2 sema_err_compiler_assert: compile-time assertion evaluated to false"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const D = null orelse "d"
            #assert(D == "d")
            const C: maybe string = null
            #assert((C orelse "d") == "d")
            const E: string = "e"
            #assert((E orelse "f") == "e")
            #main {}
            """
    let expected =
        """1:11 sema_err_orelse_not_nullable_type: 'orelse' substitutes a missing value, but 'null' can never be null; [help] write an explicit condition for the fallback, for example 'value != 0 ? value : fallback' for a number"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x: string }
            func f(s: S)->u64 => s.x.count
            #main { Swag.print(f("abc")) }
            """
    let expected =
        """
            3:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 's' needs 'S'
            2:8 sema_note_parameter_declared_here: parameter 's' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { x, y: s32 }
            #main { let s: S = 5
             Swag.print(s.x) }
            """
    let expected =
        """2:20 sema_err_cannot_cast: 's' needs 'S', but its initial value has type 'integer'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let c = [1_u8, 200_u16]
             #assert(#typeof(c) == #type [2] u16)
             let d = [1_u8, 200_s8]
             #assert(#typeof(d) == #type [2] s16) }
            """
    let expected =
        """3:17 sema_err_literal_overflow: literal '200' overflows type 's8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(b: bool) { let a = b ? 1.5 : 2.5
             #assert(#typeof(a) == f64)
             Swag.print(a) }
            #main { f(true) }
            """
    let expected =
        """2:2 sema_err_compiler_assert: compile-time assertion evaluated to false"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(b: bool) => b ? 1.5 : 1
            #main { #assert(#typeof(f(true)) == f32) }
            """
    let expected =
        """2:9 sema_err_compiler_assert: compile-time assertion evaluated to false"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var s: string
             Swag.print(s == null) }

            """
    let expected =
        """2:13 sema_err_definite_init_use: 's' may be observed before it is definitely initialized; [help] assign it on every path before this use"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E: u8 { A, B }
            #main { var x = 1_u32
             let e = cast(E, x)
             Swag.print(e == .B) }
            """
    let expected =
        """3:10 sema_err_cannot_cast: cannot cast from 'u32' to 'E'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Toto]
            func f() {}
            #main { f() }
            """
    let expected =
        """1:8 sema_err_unknown_symbol: namespace 'Swag' has no member 'Toto'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            func f() {}
            #main { f() }
            """
    let expected =
        """
            1:3 sema_err_attribute_usage: 'Swag.EnumFlags' does not accept a function; [help] move the attribute onto a declaration it accepts, or widen its 'Swag.AttrUsage'
            attributes.swg sema_note_attribute_declared_usage: the attribute declares what it accepts here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Align(16)]
            struct S { x: u8 }
            struct T { a: u8
             #[Swag.Align(8)] b: u8
             c: S }
            #main { Swag.print(#sizeof(S), " ", #alignof(S), " ", #offsetof(T.b), " ", #offsetof(T.c), " ", #sizeof(T))
             #[Swag.Align(64)] var x: u8
             Swag.print(cast(u64, ref x) % 64) }
            """
    let expected =
        """
            7:4 sema_err_attribute_usage: 'Swag.Align' does not accept a local variable; [help] move the attribute onto a declaration it accepts, or widen its 'Swag.AttrUsage'
            attributes.swg sema_note_attribute_declared_usage: the attribute declares what it accepts here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Offset("a")]
            struct U { a: u32 }
            #main {}
            """
    let expected =
        """
            1:3 sema_err_attribute_usage: 'Swag.Offset' does not accept a struct; [help] move the attribute onto a declaration it accepts, or widen its 'Swag.AttrUsage'
            attributes.swg sema_note_attribute_declared_usage: the attribute declares what it accepts here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let a: M = 5
             Swag.print(a)
             let b: s32 = a }
            """
    let expected =
        """
            3:20 sema_err_cannot_cast: 'a' needs 'M', but its initial value has type 'integer'
            3:20 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let a = cast(M, 5)
             let c = a + 1_s32 }
            """
    let expected =
        """4:6 sema_err_unused_variable: unused variable 'c'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let a = cast(M, 5)
             let c = a == 1_s32 }
            """
    let expected =
        """4:6 sema_err_unused_variable: unused variable 'c'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let a: M = 1_s32 }
            """
    let expected =
        """3:13 sema_err_unused_variable: unused variable 'a'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let v: s32 = 3
             let a: M = v }
            """
    let expected =
        """4:6 sema_err_unused_variable: unused variable 'a'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var v: s32 = 3
             let a: P = ref v }
            """
    let expected =
        """4:6 sema_err_unused_variable: unused variable 'a'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            func f(x: M) { Swag.print(x) }
            #main { f(4) }
            """
    let expected =
        """
            4:11 sema_err_cannot_cast: argument 1 for call to 'f' has type 'integer', but parameter 'x' needs 'M'
            3:8 sema_note_parameter_declared_here: parameter 'x' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            func f(x: s32) { Swag.print("s", x) }
            #main { f(cast(M, 4)) }
            """
    let expected =
        """
            4:11 sema_err_cannot_cast: argument 1 for call to 'f' has type 'M', but parameter 'x' needs 's32'
            3:8 sema_note_parameter_declared_here: parameter 'x' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { let a = cast(M, 5)
             let b: s32 = a
             Swag.print(b) }
            """
    let expected =
        """
            4:15 sema_err_cannot_cast: 'b' needs 's32', but its initial value has type 'M'
            4:15 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { print(3) }"""
    let expected =
        """1:9 sema_err_unknown_symbol: unknown name 'print'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            namespace N { const A = 5 }
            namespace M { const A = 6 }
            using N, M
            #main { Swag.print(A) }
            """
    let expected =
        """
            4:20 sema_err_ambiguous_symbol: ambiguous constant name 'A'
            2:21 sema_note_could_be: could refer to a constant 'A'
            1:21 sema_note_could_be: could refer to a constant 'A'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            using Z
            #main {}
            """
    let expected =
        """1:7 sema_err_unknown_symbol: unknown name 'Z'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            const Z = 5
            using Z
            #main {}
            """
    let expected =
        """2:7 sema_err_using_not_scope: 'using' needs a namespace, struct, or enum, but 'Z' is neither; [help] name a namespace, struct, or enum, or declare 'using' on a struct field"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { Swag.print(A)
             using N }
            namespace N { const A = 5 }
            """
    let expected =
        """1:20 sema_err_unknown_symbol: unknown name 'A'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum E { A, B }
            enum F { A, C }
            #main { using E, F
             Swag.print(B == .B)
             Swag.print(A == E.A) }
            """
    let expected =
        """5:13 sema_err_ambiguous_symbol: ambiguous enum value name 'A'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            using Swag
            func abs(x: s32)->s32 => 99
            #main { print(abs(-1)) }
            """
    let expected =
        """
            2:10 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
            3:9 sema_err_unknown_symbol: unknown name 'print'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { Swag.print(f(1)) }
            """
    let expected =
        """
            3:20 sema_err_fallible_call_requires_handler: call to fallible function 'f' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            1:6 sema_note_function_declared_here: function 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g()->s32 => try f(1)
            #main { Swag.print(g()) }
            """
    let expected =
        """
            3:18 sema_err_try_outside_fallible_context: 'try' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here with 'catch' or 'expect'
            3:6 sema_note_function_declared_here: function 'g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { let a = catch f(1)
             Swag.print(a) }
            """
    let expected =
        """3:17 sema_err_catch_value_needs_fallback: value-producing 'catch' needs an explicit fallback for its 's32' result; [help] add 'orelse <value>' or a handler that leaves the surrounding flow, or write 'discard catch' to ignore the result"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { let a = catch f(1) { Swag.print("x") }
             Swag.print(a) }
            """
    let expected =
        """3:28 sema_err_catch_handler_needs_exit: 'catch' handler can finish without a result; [help] leave the handler with 'return', 'fail', 'break', or 'continue', or use 'orelse <value>'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32) fail { if x < 0 { fail x } }
            #main { let a = catch f(1) orelse 1
             Swag.print(a) }
            """
    let expected =
        """2:35 sema_err_catch_fallback_without_result: the 'catch' operand has no result for 'orelse' to replace; [help] remove the 'orelse' value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 => x
            #main { let a = catch f(1) orelse 1
             Swag.print(a) }
            """
    let expected =
        """2:17 sema_err_error_mgmt_operand_not_fallible: 'catch' needs a fallible expression or block; [help] apply it to a call to a function declared with 'fail', or to a block that contains one"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { catch { let a = f(1)
              Swag.print(a) } }
            """
    let expected =
        """
            3:25 sema_err_fallible_call_requires_handler: call to fallible function 'f' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            1:6 sema_note_function_declared_here: function 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g() { fail 3 }
            #main { g() }
            """
    let expected =
        """
            1:12 sema_err_fail_outside_fallible_context: 'fail' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here
            1:6 sema_note_function_declared_here: function 'g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g(x: s32)->s32 fail { catch f(x) as e { Swag.print("r")
              fail e }
             return 1 }
            #main { let r = catch g(-3) as e orelse assume cast(s32, e)
             Swag.print(r) }
            """
    let expected =
        """3:34 sema_err_return_value_must_be_used: unused return value from call to 'f'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var err: Swag.Error
             catch { discard try f(-7) } into err
             catch err.raise() as e { Swag.print(assume cast(s32, e)) }
             err.reset()
             catch err.raise() as e { Swag.print("no") }
             Swag.print(err.isEmpty()) }
            """
    let expected =
        """7:23 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Propagate]
            func g(x: s32)->s32 => x
            #main { Swag.print(g(2)) }
            """
    let expected =
        """2:6 sema_err_propagate_needs_fail: 'Swag.Propagate' needs a function that can fail; [help] declare 'g' with 'fail', or remove the attribute"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { var e = 3
             let a = catch f(1) as e orelse 2
             Swag.print(a, e) }
            """
    let expected =
        """
            4:24 sema_err_catch_as_names_variable: 'as' gives the error a new name, but 'e' already names a variable; [help] write 'into e' to retain the error in it, or choose another name
            3:13 sema_note_other_definition: previous definition of 'e' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { let a = catch f(1) as e orelse 2
             Swag.print(a) }
            """
    let expected =
        """3:31 sema_err_unused_variable: unused variable 'e'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { let a = catch f(-1) into 3 orelse 2
             Swag.print(a) }
            """
    let expected =
        """3:34 sema_err_catch_owner_not_error_variable: 'catch ... into' needs a 'Swag.Error' variable to store the error, found 'integer'; [help] declare 'var saved: Swag.Error' and write 'into saved'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            func g()->s32 fail { defer { catch f(-1) as e { Swag.print("i", assume cast(s32, e)) } }
             return try f(-9) }
            #main { Swag.print(catch g() as e orelse assume cast(s32, e)) }
            """
    let expected =
        """3:36 sema_err_return_value_must_be_used: unused return value from call to 'f'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(x: s32)->s32 fail { if x < 0 { fail x }
             return x }
            #main { catch f(1) }
            """
    let expected =
        """3:15 sema_err_return_value_must_be_used: unused return value from call to 'f'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { catch { fail 3_u8 } as e { let a = catch cast(s32, e) orelse 9
              Swag.print(a, cast(s32, e)) } }
            """
    let expected =
        """2:17 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var h = 0_u32
             let l = Swag.mulWide(3, 4, ref h)
             Swag.print(l, h) }
            """
    let expected =
        """
            2:29 sema_err_cannot_cast: cannot cast from '*u32' to '*u64'
            2:29 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

// Checks overloads by argument count and by type.
#test
{
    let source =
        """
            func f(a: s32) { discard a }
            func f(a, b: s32) { discard a + b }
            struct S { x: s32 }
            #main { f()
             f(1, 2, 3)
             f("a")
             f(S{1}, 2) }
            """
    let expected =
        """
            4:9 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            4:9 sema_note_overload_candidate_too_few_arguments: candidate 'func(a: s32)' stops here: parameter 'a' has no argument; needs 1 argument, found 0
            4:9 sema_note_overload_candidate_too_few_arguments: candidate 'func(a: s32, b: s32)' stops here: parameter 'a' has no argument; needs 2 arguments, found 0
            5:2 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            5:10 sema_note_overload_candidate_too_many_arguments: candidate 'func(a: s32, b: s32)' stops here: accepts 2 arguments, found 3
            5:7 sema_note_overload_candidate_too_many_arguments: candidate 'func(a: s32)' stops here: accepts 1 argument, found 3
            6:2 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            6:4 sema_note_overload_candidate_argument_type: candidate 'f' stops here: parameter 'a' needs 's32', but argument 1 has type 'string'
            6:2 sema_note_overload_candidate_too_few_arguments: candidate 'func(a: s32, b: s32)' stops here: parameter 'b' has no argument; needs 2 arguments, found 1
            7:2 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
            7:4 sema_note_overload_candidate_argument_type: candidate 'f' stops here: parameter 'a' needs 's32', but argument 1 has type 'S'
            7:10 sema_note_overload_candidate_too_many_arguments: candidate 'func(a: s32)' stops here: accepts 1 argument, found 2
            """
    expectMessages(source, expected)
}

// Checks the function a macro declares cannot use a variable of the caller.
#test
{
    let source =
        """
            #[Swag.Macro]
            func m(stmt: #code)
            {
             func run() { #inject(stmt) }
             run()
            }
            #main { var a, b = 1
             m()
            { a = b } }
            """
    let expected =
        """
            9:3 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'a'; [help] use a closure expression if you need to capture outer locals
            8:2 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            4:7 sema_note_function_declared_here: function 'run' is declared here
            7:13 sema_note_capture_source_declared_here: outer-scope variable 'a' is declared here
            """
    expectMessages(source, expected)
}

// Checks constants that do not fit.
#test
{
    let source =
        """
            const A = 0xFFFFFFFF_FFFFFFFF_F
            const B: u32 = 0xFFFFFFFF_FFFFFFFF_F
            const C: s32 = 300
            const D: u8 = C
            const E: u8 = -1
            """
    let expected =
        """
            1:11 sema_err_literal_too_big: literal '295147905179352825855' overflows all native types
            2:16 sema_err_literal_overflow: literal '295147905179352825855' overflows type 'u32'
            4:15 sema_err_literal_overflow: 'C' has value '300', which overflows type 'u8'
            5:15 sema_err_signed_unsigned: cannot cast '-1' to 'u8'; value is out of the target type's range
            5:15 sema_note_signed_unsigned: value is negative, but the target type is unsigned
            """
    expectMessages(source, expected)
}

// Checks a constant made of a function of a variable.
#test
{
    let source =
        """
            var G: s32
            struct P { p: *const s32 }
            const A = P{ref G}
            """
    let expected =
        """3:17 sema_err_expr_not_const: expression needs a compile-time value"""
    expectMessages(source, expected)
}

// Checks an array with too few elements and a struct without its field.
#test
{
    let source =
        """
            struct P { p: *s32 }
            #main { var a: [3] string = ["a"]
             discard a
             let b = P{}
             discard b
             var c: P
             discard c }
            """
    let expected =
        """
            2:29 sema_err_type_requires_init: type '[3] string' needs complete initialization because it has no valid implicit default; [help] initialize every required value
            4:10 sema_err_struct_cast_missing_field_no_default: struct literal for 'P' is missing required field 'p'; [help] initialize 'p', or give it a default value in the struct declaration
            1:12 sema_note_required_struct_field_declared_here: required field 'p' is declared here
            """
    expectMessages(source, expected)
}

// Checks a conversion that gives no value to a field.
#test
{
    let source =
        """
            struct P { p: *s32 }
            impl P { mtd opSet(v: s32) { discard v } }
            #main { let a = cast(P, 1)
             discard a }
            """
    let expected =
        """
            3:17 sema_err_type_requires_init: type 'P' needs complete initialization because it has no valid implicit default; [help] initialize every required value
            1:12 sema_note_required_struct_field_declared_here: required field 'p' is declared here
            """
    expectMessages(source, expected)
}

// Checks values taken by a part of a struct.
#test
{
    let source =
        """
            struct O { v: s32 }
            impl O { mtd opDrop() {} }
            struct B { o: O }
            func f(o: #move O) { let b = B{o}
             discard b }
            func g(o: #move O) { discard o.v }
            #main { let o = O{1}
             let b = B{#move o}
             discard b
             let p = O{1}
             g(#move p) }
            """
    let expected =
        """
            4:32 sema_err_move_ref_type_context: move type '#move O' is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site
            8:12 sema_err_cannot_cast: cannot cast from '#move const O' to 'O'
            11:4 sema_err_cannot_cast: argument 1 for call to 'g' has type '#move const O', but parameter 'o' needs '#move O'
            6:8 sema_note_parameter_declared_here: parameter 'o' of 'g' is declared here
            """
    expectMessages(source, expected)
}

// Checks the parameter of a macro cannot be written.
#test
{
    let source =
        """
            #[Swag.Macro]
            func m(v: [2] s32) { v[1] += 1 }
            #[Swag.Mixin]
            func n(v: s32) { v = 1 }
            #main { var a: [2] s32 = [1, 2]
             m(a)
             var b = 1
             n(b) }
            """
    let expected =
        """
            2:22 sema_err_assign_to_const: cannot modify read-only parameter 'v' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            6:2 sema_note_expansion_invoked_here: macro 'm' was expanded from this call
            4:18 sema_err_assign_to_const: cannot modify read-only parameter 'v' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            8:2 sema_note_expansion_invoked_here: mixin 'n' was expanded from this call
            """
    expectMessages(source, expected)
}

// Checks a name after a dot that the subject does not have.
#test
{
    let source =
        """
            struct S { x: s32 }
            impl S { mtd g()->s32 => .miss() }
            #main { var s: S
             with s { .x = 1
              .y = 2
              .run() } }
            """
    let expected =
        """
            5:4 sema_err_auto_scope_missing_struct_member: struct 'S' has no field 'y'
            5:4 sema_note_available_struct_fields: available fields: 'x'
            6:4 sema_err_auto_scope_missing_struct_member: struct 'S' has no field 'run'
            6:4 sema_note_available_struct_fields: available fields: 'x'
            2:27 sema_err_auto_scope_missing_struct_member: struct 'S' has no field 'miss'
            2:27 sema_note_available_struct_fields: available fields: 'x'
            """
    expectMessages(source, expected)
}

// Checks the elements of an argument without a type.
#test
{
    let source =
        """
            enum E { A, B }
            func f!{T}(x: T) { discard x }
            #main { f((.A, 1)) }
            """
    let expected =
        """3:12 sema_err_cannot_infer_aggregate_field_type: cannot infer the type of this value in the aggregate literal; [help] provide explicit type context, for example qualify an enum value as '<Type>.value'"""
    expectMessages(source, expected)
}

// Checks a namespace taken from a variable.
#test
{
    let source =
        """
            struct S { x: s32 }
            #main { var s: S
             using s
             s.x = 1 }
            """
    let expected =
        """3:8 sema_err_using_not_scope: 'using' needs a namespace, struct, or enum, but 's' is neither; [help] name a namespace, struct, or enum, or declare 'using' on a struct field"""
    expectMessages(source, expected)
}

// Checks a function that is only announced.
#test
{
    let source =
        """
            func f(a: s32)
            #main { f(1)
             discard #nameof(f) }
            """
    let expected =
        """2:9 sema_err_unknown_symbol: unknown name 'f'"""
    expectMessages(source, expected)
}

// Checks one declared field and one overload that is ambiguous.
#test
{
    let source =
        """
            func f()
            func f(a: s32)
            #main { discard #nameof(f) }
            """
    let expected =
        """
            3:25 sema_err_ambiguous_symbol: ambiguous function name 'f'
            1:6 sema_note_could_be: could refer to a function 'f'
            2:6 sema_note_could_be: could refer to a function 'f'
            """
    expectMessages(source, expected)
}

// Checks a record without a name whose fields, one of which has a hook, get their values one by one.
#test
{
    let source =
        """
            struct H { n: u64 }
            impl H { mtd opDrop() { Swag.print(.n) } }
            func make(l: [..] const u8)->struct {levels: [..] const u8, parts: H, count: u64}
            {
                var result: #returntype
                result.levels = l
                result.parts  = H{n: 7}
                result.count  = l.count
                return result
            }
            #main
            {
                let bytes: [3] u8 = [1, 2, 3]
                let made = make(bytes)
                Swag.print(made.parts.n + made.count, " ")
            }
            """
    expectOutput(source, "10 7")
}

// Checks that a parameter that takes both forms accepts the moved value of a `let`, and a `#move` one does not.
#test
{
    let source =
        """
            struct H { n: u64 }
            func both(x: #fwd H) { discard x.n }
            func one(x: #move H) { discard x.n }
            func make()->H => {n: 1}
            #main
            {
                let a = make()
                both(#move a)
                let b = make()
                one(#move b)
            }
            """
    let expected =
        """
            10:9 sema_err_cannot_cast: argument 1 for call to 'one' has type '#move const H', but parameter 'x' needs '#move H'
            3:10 sema_note_parameter_declared_here: parameter 'x' of 'one' is declared here
            """
    expectMessages(source, expected)
}
