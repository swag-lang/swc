// Messages of programs that are wrong, or that use what is not supported yet.

#test
{
    let source =
        """#main
           {
               var a: [0] s32
               Swag.print(a.count)
           }"""
    let expected =
        """3:13 sema_err_array_dim_zero: array dimension is zero"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32 { return 1 }
           func f(x: f32)->s32 { return 2 }
           func f(x: string)->s32 { return 3 }
           #main { Swag.print(f(1), f(1.5), f("a")) }"""
    let expected =
        """1:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
           2:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'
           3:8 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32
               where #sizeof(s32) == 8 { return x }
           #main { Swag.print(f(1)) }"""
    let expected =
        """2:11 sema_err_not_supported: this constraint is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """union U
           {
               a: s32
               b: f32
           }

           #main
           {
               var u: U
               u.a = 1
           }"""
    let expected =
        """1:1 sema_err_not_supported: a union is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """interface I { mtd f() }
           struct S { x: s32 }
           impl I for S { mtd impl f() {} }
           #main {}"""
    let expected =
        """1:1 sema_err_not_supported: an interface is not supported yet by this compiler
           3:6 sema_err_not_supported: an interface is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32...)->u64 => x.count
           #main { Swag.print(f(1, 2)) }"""
    let expected =
        """1:11 sema_err_not_supported: this type is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#[Swag.Macro]
           func f(x: s32) { discard x }
           #main { f(1) }"""
    let expected =
        """1:3 sema_err_not_supported: this attribute is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct S!{T} { x: T }
           #main
           {
               var s: S!{s32}
               s.x = 1
           }"""
    let expected =
        """1:8 sema_err_not_supported: a generic struct is not supported yet by this compiler
           4:12 sema_err_not_supported: this type is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func sq(x: s32)->s32 => x * x
           const A = sq(4)
           #main { Swag.print(A) }"""
    let expected =
        """2:11 sema_err_expr_not_const: expression needs a compile-time value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct S { x: s32 }
           impl S { mtd opSet(v: s32) { .x = v } }
           #main
           {
               var s: S = 4
               Swag.print(s.x)
           }"""
    let expected =
        """2:14 sema_err_not_supported: the special function 'opSet' is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct S { x: s32 }
           impl S { mtd const opCount()->u64 => 3 }
           #main
           {
               let s = S{1}
               for i in s
               {
                   discard i
               }

               Swag.print(s.count)
           }"""
    let expected =
        """2:20 sema_err_not_supported: the special function 'opCount' is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           #main
           {
               var p: maybe *P
               let z = p?.x
               discard z
           }"""
    let expected =
        """5:13 sema_err_not_supported: this expression is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var a: #simd [4] f32
               discard a
           }"""
    let expected =
        """3:12 sema_err_not_supported: this type is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var a = 1
               discard Swag.atomicAdd(ref a, 1)
           }"""
    let expected =
        """4:18 sema_err_not_supported: this intrinsic is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#[Swag.Align(16)]
           struct S { x: s32 }
           #main { Swag.print(#sizeof(S), #alignof(S)) }"""
    let expected =
        """1:3 sema_err_not_supported: this attribute is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct S
           {
               x: s32
               #[Swag.Offset("x")]
               y: s32
           }

           #main { Swag.print(#sizeof(S)) }"""
    let expected =
        """4:5 sema_err_not_supported: this struct member is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#[Swag.Safety(.Overflow, false)]
           func f(x: u8)->u8 => x + 200
           #main { Swag.print(f(100)) }"""
    let expected =
        """1:3 sema_err_not_supported: this attribute is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           func f(p: #move P)->s32 => p.x
           #main
           {
               var p = P{1}
               Swag.print(f(#move p))
           }"""
    let expected =
        """2:11 sema_err_not_supported: this type is not supported yet by this compiler
           6:18 sema_err_not_supported: this operator is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """namespace N { const A = 3 }
           using N
           #main { Swag.print(A) }"""
    let expected =
        """2:1 sema_err_not_supported: this declaration is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { parallel for i in 3 { discard i } }"""
    let expected =
        """1:9 sema_err_not_supported: this statement is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct B { v: s32 }
           struct A { b: maybe *B }
           #main
           {
               var b = B{3}
               var a = A{ref b}
               if a.b != null
               {
                   Swag.print(a.b.v)
               }
           }"""
    let expected =
        """9:20 sema_err_nullable_member_access: member access through 'maybe *B' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f()->s32 => g()
           func g()->Foo => 1
           #main
           {
               let x = f()
               discard x
           }"""
    let expected =
        """2:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const A = Foo + 1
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
           }"""
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Foo'
           6:8 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(a: Foo, b: s32)->s32 => b
           #main
           {
               Swag.print(f(1, 2))
               f(3, "a")
           }"""
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func n(x: s32)->u8 => x
           #main { Swag.print(n(3)) }"""
    let expected =
        """1:23 sema_err_cannot_cast: return value has type 's32', but function 'n' returns 'u8'
           1:23 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               let a = [1, 0xFFFF_FFFF]
               let b = [1, 300_u16]
               let c = [300, 1_u8]
               Swag.print(#stringof(#typeof(b)))
               discard a
               discard c
           }"""
    let expected =
        """5:14 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           impl P { mtd const m()->s32 => .x }
           #main
           {
               let p = P{3}
               let f = p.m
               discard f
           }"""
    let expected =
        """6:13 sema_err_function_not_called: 'm' is a function, and only a call gives its value; [help] call it, as in 'm()'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           impl P { mtd const m()->s32 => .x }
           #main
           {
               let p = P{3}
               Swag.print(p.m)
           }"""
    let expected =
        """6:16 sema_err_function_not_called: 'm' is a function, and only a call gives its value; [help] call it, as in 'm()'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f()->s32 => 3
           #main
           {
               Swag.print(f)
               let x: s32 = f
               discard x
           }"""
    let expected =
        """4:16 sema_err_function_not_called: 'f' is a function, and only a call gives its value; [help] call it, as in 'f()'
           5:18 sema_err_function_not_called: 'f' is a function, and only a call gives its value; [help] call it, as in 'f()'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct R { x: s32 }
           impl R { mtd opDrop() { Swag.print("drop") } }
           #main
           {
               let r = R{1}
               discard r
           }"""
    let expected =
        """2:14 sema_err_not_supported: the special function 'opDrop' is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct R { x: s32 }
           impl R { mtd opPostCopy() { .x += 1 } }
           struct Q { r: R }
           #main
           {
               var r = Q{R{1}}
               var q = r
               Swag.print(q.r.x)
           }"""
    let expected =
        """2:14 sema_err_not_supported: the special function 'opPostCopy' is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(p: *[?] s32) { discard p }
           #main {}"""
    let expected =
        """1:13 sema_err_not_supported: an array without a size here is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """namespace Swag { namespace U8 { const Min = 1 } }
           #main {}"""
    let expected =
        """1:39 sema_err_already_defined: 'Min' is already defined in this scope"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """enum E { A, B, C }
           #main
           {
               let e = E.A
               switch e
               {
               case .A: Swag.print("a")
               case .B: Swag.print("b")
               }
           }"""
    let expected =
        """5:5 sema_err_switch_complete_enum_not_exhaustive: switch on enum 'E' is not exhaustive; [help] add the missing enum cases and give each its intended behavior
           5:5 sema_note_switch_missing_enum_value: missing enum value 'E.C'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               let x = 3
               switch x
               {
               case 1: Swag.print("a")
               case 1: Swag.print("b")
               }
           }"""
    let expected =
        """7:10 sema_err_switch_case_duplicate: duplicate constant case value '1'; [help] remove the duplicate case, or make one case conditional with 'where'
           6:10 sema_note_previous_case_value: previous case value is here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var x = 250_u8
               x += 300
           }"""
    let expected =
        """4:10 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var x = 5
               x += 1.5
           }"""
    let expected =
        """4:10 sema_err_cannot_cast: cannot cast from 'float' to 's32'
           4:10 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               let x = 5
               x = 6
           }"""
    let expected =
        """4:5 sema_err_assign_to_let: cannot assign to 'let' variable 'x'; [help] declare it with 'var' if reassignment is needed
           3:9 sema_note_let_variable_declared_here: 'let' variable 'x' is declared here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const C = 3
           #main { C = 4 }"""
    let expected =
        """2:9 sema_err_assign_to_const: cannot assign to constant 'C'; [help] declare it with 'var' if reassignment is needed
           1:7 sema_note_constant_declared_here: constant 'C' is declared here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main { scope { break } }"""
    let expected =
        """1:17 sema_err_break_targets_scope: cannot leave a 'scope' with a bare 'break'; [help] name it 'scope(<name>)', then write 'break to <name>'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               let x: s32
               Swag.print(x)
           }"""
    let expected =
        """3:9 sema_err_let_missing_init: 'let' variable 'x' is missing an initializer; [help] initialize it at the declaration, or use 'var' instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f()->s32 { return 1 }
           #main { f() }"""
    let expected =
        """2:9 sema_err_return_value_must_be_used: unused return value from call to 'f'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               for i in -1
               {
                   Swag.print(i)
               }
           }"""
    let expected =
        """3:14 sema_err_count_negative: count cannot be negative, found '-1'; [help] use zero or a positive count"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(p: maybe [..] s32)->s32 { return p[0] }
           #main { discard f(null) }"""
    let expected =
        """1:41 sema_err_nullable_index: cannot index a 'maybe [..] s32' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(p: maybe *s32)->s32 { return deref p }
           #main { discard f(null) }"""
    let expected =
        """1:43 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }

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
           }"""
    let expected =
        """20:12 sema_err_nullable_member_access: member access through 'maybe *P' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32 { return x }
           func f(x: string)->s32 { return cast(s32, x.count) }
           #main { Swag.print(f(true)) }"""
    let expected =
        """3:20 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
           1:6 sema_note_overload_candidate_failed: candidate 'f' stops here: its parameters do not accept 1 argument
           2:6 sema_note_overload_candidate_failed: candidate 'f' stops here: its parameters do not accept 1 argument"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32, y: s32)->s32 { return x + y }
           #main { Swag.print(f(1, 2, 3)) }"""
    let expected =
        """2:28 sema_err_too_many_arguments: call to 'f' accepts 2 arguments, found 3"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32 { return x }
           #main { Swag.print(f(w: 3)) }"""
    let expected =
        """2:22 sema_err_named_argument_unknown: unknown named argument 'w' in call to 'f'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32 { return x }
           #main { Swag.print(f("a")) }"""
    let expected =
        """2:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 'x' needs 's32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: Foo) {}
           #main {}"""
    let expected =
        """1:11 sema_err_unknown_symbol: unknown name 'Foo'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           func bump(p: *const P) { p.x += 10 }
           #main
           {
               var p: P
               bump(ref p)
           }"""
    let expected =
        """2:26 sema_err_assign_to_const: cannot assign to read-only storage"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           func f(p: P) { p.x = 3 }
           #main { f({x: 1}) }"""
    let expected =
        """2:16 sema_err_assign_to_const: cannot modify read-only parameter 'p' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: s32)->s32
           {
               if x > 0
               {
                   return 1
               }
           }

           #main { Swag.print(f(1)) }"""
    let expected =
        """1:17 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f()->s32 { return "a" }
           #main { discard f() }"""
    let expected =
        """1:24 sema_err_cannot_cast: return value has type 'string', but function 'f' returns 's32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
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
           }"""
    let expected =
        """9:8 sema_err_bool_test_not_nullable_emptiness: a string in a condition tests whether its data is null, but 'string' can never be null; [help] compare '.count' against 0 for emptiness, or declare it nullable with 'maybe' if absence is the question"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           #main
           {
               let p: P = {1}
               if p
               {
                   Swag.print(1)
               }
           }"""
    let expected =
        """5:8 sema_err_cannot_cast: cannot cast from 'P' to 'bool'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct A
           {
               x: s32
               a: A
           }

           #main {}"""
    let expected =
        """4:8 sema_err_struct_circular_reference: field 'a' cannot have type 'A' because struct 'A' would contain itself by value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const A = 1
           const A = 2
           #main {}"""
    let expected =
        """2:7 sema_err_already_defined: 'A' is already defined in this scope
           1:7 sema_note_other_definition: previous definition of 'A' is here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const A: u8 = 300
           #main {}"""
    let expected =
        """1:15 sema_err_literal_overflow: literal '300' overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """const A = 5 / 0
           #main {}"""
    let expected =
        """1:13 safety_err_division_zero: division by zero
           1:15 sema_note_zero_divisor_here: zero divisor is here"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(a: u8) { discard a }
           #main { f(300) }"""
    let expected =
        """2:11 sema_err_literal_overflow: argument 1 for call to 'f' has value '300', which overflows type 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct P { x: s32 }
           #main
           {
               var p: P
               p.y = 3
               let q = P{x: 1, z: 2}
               discard q
               Swag.print(foo, p.x.y)
           }"""
    let expected =
        """5:7 sema_err_unknown_symbol: struct 'P' has no member 'y'
           6:13 sema_err_struct_cast_field_count: struct literal for 'P' provides 2 fields, but the destination needs 1
           8:16 sema_err_unknown_symbol: unknown name 'foo'
           8:25 sema_err_unknown_symbol: type 's32' has no member 'y'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f!{T}(x: T)->T => x
           #main { Swag.print(f(2)) }"""
    let expected =
        """1:6 sema_err_not_supported: a generic function is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               let f = func(x: s32)->s32 => x + 1
               Swag.print(f(2))
           }"""
    let expected =
        """3:13 sema_err_not_supported: a function value is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """func f(x: any) { discard x }
           #main { f(3) }"""
    let expected =
        """1:11 sema_err_not_supported: this type is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var a: [2] [3] s32
               a[1, 2] = 5
               Swag.print(a.count)
           }"""
    let expected =
        """4:10 sema_err_index_nested_one_bracket: one bracket provides 2 indices, but the array has 1; [help] index each nested array or slice in its own bracket, as in 'a[i][j]'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """#main
           {
               var a: [2, 3] s32
               a[1, 2, 1] = 5
               Swag.print(a.count)
           }"""
    let expected =
        """4:13 sema_err_array_num_dims: array access provides 3 indices, but the array needs 2"""
    expectMessages(source, expected)
}
