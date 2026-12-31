#global #[Swag.StrictSafety]
#global private

// Checks what an error tells beside its place: the chain of a dependency, the names of the types as the source writes
// them, and the declaration that explains it.

#test
{
    let source =
        """
            const first:  s32 = second + 1
            const second: s32 = third
            const third:  s32 = first
            #main {}
            """
    let expected =
        """
            1:7 sema_err_cyclic_dependency: cyclic dependency detected for symbol 'first': first -> second -> third -> first
            1:21 sema_note_cyclic_dependency_link: depends on 'second' here
            2:21 sema_note_cyclic_dependency_link: depends on 'third' here
            3:21 sema_note_cyclic_dependency_link: depends on 'first' here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { b: B }
            struct B { a: A }
            #main {}
            """
    let expected =
        """
            1:8 sema_err_cyclic_dependency: cyclic dependency detected for symbol 'A': A -> B -> A
            1:15 sema_note_cyclic_dependency_link: depends on 'B' here
            2:15 sema_note_cyclic_dependency_link: depends on 'A' here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func same(value: any)->bool => value == s32
            #main { discard same(1) }
            """
    let expected =
        """
            1:38 sema_err_compare_operand_type: cannot compare 'any' with 'typeinfo(s32)' using '=='
            1:32 sema_note_operand_has_type: operand has type 'any'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.CallingConvention(.C)]
            alias Callback = func(s32)->s32
            func plain(value: s32)->s32 => value
            #main { let f = cast(Callback, ref plain)
                discard f }
            """
    let expected =
        """4:17 sema_err_cannot_cast: cannot cast from 'func(value: s32)->s32' to '#[Swag.CallingConvention(.C)] func(s32)->s32'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func size(_: int)->usize => 0
            #main { discard size(0) }
            """
    let expected =
        """
            1:14 sema_err_unknown_symbol: unknown name 'int'; [help] use 's32' instead
            1:20 sema_err_unknown_symbol: unknown name 'usize'; [help] use 'size' instead
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let (a, b) = 42
                discard a
                discard b }
            """
    let expected =
        """1:13 sema_err_decomposition_not_struct: cannot decompose value of type 'integer' because it is not a struct; [help] decompose a struct value instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { let (a, b, c) = (1, 2)
                discard a
                discard b
                discard c }
            """
    let expected =
        """1:20 sema_err_decomposition_too_many_names: too many bindings in decomposition; struct has 2 fields; [help] remove the extra binding names"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum Mode { Off, On }
            #main { var x: Mode.On }
            """
    let expected =
        """2:16 sema_err_not_type: 'On' cannot be used as a type; it is an enum value"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var small = 1_s8
                small += 255_u8
            }
            """
    let expected =
        """
            4:14 sema_err_signed_unsigned: cannot cast '255' to 's8'; value is out of the target type's range
            4:14 sema_note_unsigned_signed: value exceeds the maximum of the signed target type
            4:5 sema_note_assignment_target_here: while checking this assignment target
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum Kind: u32 { First }
            #main
            {
                var storage: [4] u8
                let p = storage.buffer
                let kind = cast(Kind, p)
                discard kind
            }
            """
    let expected =
        """
            6:16 sema_err_cannot_cast_pointer_narrowing: cannot cast from '[*] u8' to 'Kind', because 'Kind' is too small to hold an address; [help] keep the address as a pointer or cast it to 'u64' when an integer representation is needed
            6:16 sema_note_enum_underlying_cast: the enum's underlying type is 'u32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Total { value: s32 }
            impl Total { mtd const opBinary!{op: Swag.Operator}(other: Total)->Total when op == .Add => {.value + other.value} }
            #main
            {
                var a, b: Total
                a += ref b
                discard a
            }
            """
    let expected =
        """
            6:7 sema_err_binary_operand_type: binary operator '+=' cannot be applied to types 'Total' and '*Total'
            6:10 sema_note_operand_has_type: operand has type '*Total'
            6:7 sema_help_dereference_pointer_operand: the operand points to a 'Total': write 'deref' before it to use the value it points to
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.NoCopy]
            struct Handle { id: s32 }
            #main
            {
                let source = {handle: Handle{7}, count: 2}
                var target: struct {count: s32, handle: Handle} = source
                discard target.count
            }
            """
    let expected =
        """6:55 sema_err_cannot_copy_nocopy: cannot copy a value of type '{handle: Handle, count: s32}', because its member type 'Handle' is marked '#[Swag.NoCopy]'; [help] transfer ownership with '#move'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func take(code: #code->s32) { discard 1 }
            #main {}
            """
    let expected =
        """1:17 sema_err_code_type_restricted: type '#code->s32' can only be used as a parameter of a #[Swag.Macro] or #[Swag.Mixin] function; [help] move it to a macro or mixin parameter"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var g_Bias = 2
            func add(value: s32)->s32 => value + g_Bias
            func twice(value: s32)->s32 => add(add(value))
            #main { const Y = twice(4)
                Swag.print(Y) }
            """
    let expected =
        """
            4:19 sema_err_expr_not_const: expression needs a compile-time value
            1:5 sema_note_not_constant: 'g_Bias' is not a compile-time constant (it is a variable)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func give(first: s32, second: s32 = first + 1)->s32 => first + second
            #main { discard give(1) }
            """
    let expected =
        """
            1:37 sema_err_expr_not_const: expression needs a compile-time value
            1:37 sema_note_not_constant: 'first' is not a compile-time constant (it is a parameter)
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                const Data: [2] u8 = [1, 2]
                let p = cast([*] u8, Data)
                discard p
            }
            """
    let expected =
        """4:13 sema_err_cannot_cast_const: cannot cast from '[2] const u8' to '[*] u8', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            attr Once()
            #[Once, Once]
            func f() {}
            #main { f() }
            """
    let expected =
        """2:9 sema_err_attribute_repeated: attribute 'Once' is already applied here; [help] remove the repeated attribute"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var x = 1
                var a = #wrap x
                discard a
            }
            """
    let expected =
        """4:13 sema_err_modifier_unsupported: modifier '#wrap' is not supported on '='"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var p: [*] const void = "abc".buffer
                discard p + 1
            }
            """
    let expected =
        """
            4:15 sema_err_pointer_arithmetic_void_ptr: pointer arithmetic is not allowed on a pointer to void of type '[*] const void'
            4:13 sema_note_pointer_operand_has_type: pointer operand has type '[*] const void'
            """
    expectMessages(source, expected)
}
