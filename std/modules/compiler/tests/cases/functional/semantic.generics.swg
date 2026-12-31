#global #[Swag.StrictSafety]
// Generic functions and structs, constraints and the errors inside instances.

#test
{
    let source =
        """
            func same!{T}(value: T)->T => value
            #main { Swag.print(same(3), same(2.5), same("x"), same(true), same!{u8}(7))
             #assert(#typeof(same(1)) == s32)
             #assert(#typeof(same!{u8}(1)) == u8)
             #assert(#typeof(same(1_u16)) == u16) }
            """
    expectOutput(source, "32.50000000xtrue7")
}

#test
{
    let source =
        """
            func first!{T}(list: [..] const T)->T => list[0]
            func second!{T, N: s32}(list: [N] T)->T => list[1]
            func load!{T}(p: *const T)->T => deref p
            func size!{T, N: s32}(_: [N] T)->s32 => N
            #main { let a: [3] u16 = [7, 8, 9]
             var x = 5_s64
             Swag.print(first(a), " ", second(a), " ", load(ref x), " ", size(a), " ", first("az"), " ", first([1.5, 2])) }
            """
    expectOutput(source, "7 8 5 3 97 1.50000000")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let b = 200_u8
             let x = add(b, 5)
             let y = add(5, b)
             let z = add(1, 2.5)
             #assert(#typeof(x) == u8)
             #assert(#typeof(y) == u8)
             #assert(#typeof(z) == f32)
             Swag.print(x, " ", y, " ", z) }
            """
    expectOutput(source, "205 205 3.50000000")
}

#test
{
    let source =
        """
            func make!{T = s32, N: s32 = 3}()->s32 => N * cast(s32, #sizeof(T))
            #main { Swag.print(make(), " ", make!{u8}(), " ", make!{u8, 7}()) }
            """
    expectOutput(source, "12 3 7")
}

#test
{
    let source =
        """
            struct Pair!{A, B = A} { a: A
             b: B }
            #main { var p: Pair!{u8} = {1, 2}
             var q: Pair!{u8, string} = {1, "x"}
             #assert(#typeof(p.b) == u8)
             Swag.print(p.a, p.b, q.b, " ", #sizeof(Pair!{u8}), " ", #sizeof(Pair!{u32, u8})) }
            """
    expectOutput(source, "12x 2 8")
}

#test
{
    let source =
        """
            struct Stack!{T, Count: u32}
            {
                items: [Count] T
                size:  u32
            }
            impl Stack
            {
                const Room = Count
                mtd push(value: T) { .items[.size] = value
                    .size += 1 }
                mtd pop()->T { .size -= 1
                    return .items[.size] }
                mtd const isFull()->bool => .size == Count
                func new()->Stack => {}
                mtd swapped!{U}(other: U)->U { discard .size
                    return other }
            }
            #main
            {
                var a: Stack!{s32, 2}
                a.push(4)
                a.push(5)
                let full = a.isFull()
                var b = Stack!{string, 3}.new()
                b.push("hey")
                Swag.print(a.pop(), " ", a.pop(), " ", full, " ", b.pop(), " ", Stack!{u8, 9}.Room, " ", a.swapped(2.5))
            }
            """
    let expected =
        """
            14:26 sema_err_struct_cast_missing_field_no_default: struct literal for 'Stack!{string, 3}' is missing required field 'items'; [help] initialize 'items', or give it a default value in the struct declaration
            1:8 sema_note_generic_context: while checking generic struct 'Stack' with T = string, Count = 3
            24:13 sema_note_generic_requested_here: this specialization originates here
            3:5 sema_note_required_struct_field_declared_here: required field 'items' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Tag!{T} { x: T }
            impl Tag { func name()->string => #stringof(T) }
            #main { Swag.print(Tag!{u8}.name(), " ", Tag!{f32}.name(), " ", #nameof(Tag!{u8})) }
            """
    expectOutput(source, "u8 f32 Tag!{u8}")
}

#test
{
    let source =
        """
            func fact!{N: u64}()->u64
            {
                #static if N <= 1 { return 1 }
                else { return N * fact!{N - 1}() }
            }
            func down!{T}(value: T, n: s32)->T => n == 0 ? value : down(value, n - 1)
            #main { Swag.print(fact!{10}(), " ", down("z", 5)) }
            """
    expectOutput(source, "3628800 z")
}

#test
{
    let source =
        """
            func pick!{T}(_: T)->s32 => 1
            func pick(_: s32)->s32 => 2
            #main { Swag.print(pick(1), pick("a"), pick(1.5)) }
            """
    expectOutput(source, "211")
}

#test
{
    let source =
        """
            func kind!{T}(_: T)->string when T == f32 or T == f64 => "float"
            func kind!{T}(_: T)->string when T == s32 => "int"
            func kind!{T}(_: T)->string when { return #sizeof(T) == 1 } => "byte"
            #main { Swag.print(kind(1.5), " ", kind(1), " ", kind(1_u8)) }
            """
    expectOutput(source, "float int byte")
}

#test
{
    let source =
        """
            func at!{I: u32, N: u32}(list: [N] s32)->s32 when I < N => list[I]
            #main { Swag.print(at!{1}([4, 5, 6])) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct Node!{T} { value: T
             next: maybe *Node!{T} }
            #main { var a: Node!{s32} = {value: 1}
             var b: Node!{s32} = {value: 2, next: ref a}
             Swag.print(b.next!.value + b.value) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            func open!{T}(box: Box!{Box!{T}})->T => box.v.v
            #main { var b: Box!{Box!{s32}}
             b.v.v = 9
             Swag.print(open(b)) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            #main { struct P { x: s32 }
             func get!{T}(value: T)->T => value
             let p = get(P{x: 6})
             Swag.print(p.x) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            alias Any2 = Box
            alias Ints = Box!{s32}
            #main { var a: Any2!{u8} = {3}
             var b: Ints = {4}
             let c: Box!{u8} = a
             Swag.print(a.v, b.v, c.v) }
            """
    expectOutput(source, "343")
}

#test
{
    let source =
        """
            func say!{Text: string}()->string => Text
            #main { Swag.print(say!{"hi"}(), say!{"ho"}()) }
            """
    expectOutput(source, "hiho")
}

#test
{
    let source =
        """
            enum Color { Red
             Green }
            func isGreen!{C: Color}()->bool => C == .Green
            #main { Swag.print(isGreen!{.Green}(), isGreen!{Color.Red}()) }
            """
    expectOutput(source, "truefalse")
}

#test
{
    let source =
        """
            func sum!{T}(list: [..] const T)->T { var r = cast(T, 0)
             for x in list { r += x }
             return r }
            const Total = #run sum([1, 2, 3])
            #main { Swag.print(Total) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            func total!{T}(items: T...)->T { var r = cast(T, 0)
             for x in items { r += x }
             return r }
            #main { Swag.print(total(1_u8, 2_u8, 3_u8), total(1.5_f32, 2)) }
            """
    expectOutput(source, "63.50000000")
}

#test
{
    let source =
        """
            func text!{T}(value: T)->string { #static if T == string { return value }
             else { discard value
             return "other" } }
            #main { Swag.print(text("a"), text(1)) }
            """
    expectOutput(source, "aother")
}

#test
{
    let source =
        """
            struct R!{T} { a: T }
            impl R { mtd const get()->T when T == s32 => .a
             mtd const get()->s32 when T == string => 7 }
            #main { let x: R!{s32} = {3}
             let y: R!{string} = {"a"}
             Swag.print(x.get(), y.get()) }
            """
    expectOutput(source, "37")
}

#test
{
    let source =
        """
            struct Pair!{T} { a, b: T }
            func sum!{T}(p: Pair!{T})->T => p.a + p.b
            #main { Swag.print(sum({a: 1_u8, b: 2})) }
            """
    let expected =
        """3:20 sema_err_generic_parameter_not_deduced: cannot deduce generic parameter 'T' from the provided arguments; [help] specify 'T' explicitly, or pass an argument that determines it"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var n = 0
            func next()->s32 { n += 1
             return n }
            func two!{T}(a, b: T)->T => a * 10 + b
            #main { let x = two(next(), next())
             Swag.print(x, n) }
            """
    expectOutput(source, "122")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let b = 200_u8
             let y = add(5, b)
             Swag.print(y) }
            """
    expectOutput(source, "205")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let y = add(5, 2.5_f64)
             #assert(#typeof(y) == f64)
             Swag.print(y) }
            """
    expectOutput(source, "7.50000000")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let y = add(2.5_f64, 5)
             #assert(#typeof(y) == f64)
             Swag.print(y) }
            """
    expectOutput(source, "7.50000000")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let y = add(5, 2.5)
             #assert(#typeof(y) == f32)
             Swag.print(y) }
            """
    expectOutput(source, "7.50000000")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let x = 5_u64
             let y = add(x, 5)
             #assert(#typeof(y) == u64)
             Swag.print(y) }
            """
    expectOutput(source, "10")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let x = 5_s64
             let y = add(x, 5)
             #assert(#typeof(y) == s64)
             Swag.print(y) }
            """
    expectOutput(source, "10")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let x = 5_s16
             let y = add(x, 5_s64)
             #assert(#typeof(y) == s64)
             Swag.print(y) }
            """
    let expected =
        """
            3:17 sema_err_generic_type_deduction_conflict: cannot deduce generic parameter 'T': argument 2 has type 's64', but argument 1 previously deduced 's16'; [help] make the argument types agree, or specify 'T' explicitly
            3:14 sema_note_generic_previous_deduction: generic parameter 'T' was previously deduced from argument 1 here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let x = 5_s64
             let y = add(x, 5_s16)
             Swag.print(y) }
            """
    expectOutput(source, "10")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let x = 2.5_f32
             let y = add(x, 0.1)
             #assert(#typeof(y) == f32)
             Swag.print(y) }
            """
    expectOutput(source, "2.59999990")
}

#test
{
    let source =
        """
            func add!{T}(a, b: T)->T => a + b
            #main { let y = add(0.1, 2.5_f32)
             #assert(#typeof(y) == f32)
             Swag.print(y) }
            """
    expectOutput(source, "2.59999990")
}

#test
{
    let source =
        """
            struct S!{T, N: u64} when N > 2 { v: [N] T }
            #main { var s: S!{u8, 1}
             discard s }
            """
    let expected =
        """
            2:16 sema_err_generic_struct_where_failed: cannot instantiate generic struct 'S' because its 'when' constraint evaluated to false; [help] choose generic arguments that satisfy the constraint
            2:16 sema_note_generic_instantiated_with: generic arguments: T = u8, N = 1
            1:22 sema_note_generic_where_declared_here: the constraint 'when N > 2' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            #main { var b: Box
             discard b }
            """
    let expected =
        """2:16 sema_err_generic_struct_needs_args: generic struct 'Box' needs generic arguments to be the type of a value; [help] specialize it with its generic arguments"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            #main { var b: Box!{u8, u8}
             discard b }
            """
    let expected =
        """2:25 sema_err_generic_struct_too_many_args: generic struct 'Box' accepts 1 generic argument, found 2; [help] remove the extra generic arguments"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S!{T, N: u64} { v: [N] T }
            #main { var b: S!{u8}
             discard b }
            """
    let expected =
        """2:16 sema_err_generic_struct_missing_arg: generic struct 'S' needs a generic argument for 'N'; [help] add it to the specialization, or give 'N' a default in the struct"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            #main { var b: Box!{3}
             discard b }
            """
    let expected =
        """2:21 sema_err_not_type: this expression cannot be used as a type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S!{T, N: u64} { v: [N] T }
            #main { var b: S!{u8, s32}
             discard b }
            """
    let expected =
        """
            2:23 sema_err_cannot_cast: cannot cast from '*const TypeInfoNative' to 'u64'
            2:23 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S!{T, N: u64} { v: [N] T }
            #main { var b: S!{u8, -1}
             discard b }
            """
    let expected =
        """
            2:23 sema_err_signed_unsigned: cannot cast '-1' to 'u64'; value is out of the target type's range
            2:23 sema_note_signed_unsigned: value is negative, but the target type is unsigned
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S!{T, N: u64} { v: [N] T }
            #main { var b: S!{u8, "a"}
             discard b }
            """
    let expected =
        """2:23 sema_err_cannot_cast: cannot cast from 'string' to 'u64'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->T => x
            #main { discard f!{s32, s32}(1) }
            """
    let expected =
        """2:17 sema_err_generic_function_instantiation_failed: cannot instantiate generic function 'f': it accepts 1 generic argument, found 2"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->T => x
            #main { discard f!{s32}("a") }
            """
    let expected =
        """
            2:25 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 'x' needs 's32'
            1:12 sema_note_parameter_declared_here: parameter 'x' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->T when T == f32 => x
            #main { discard f(1) }
            """
    let expected =
        """
            2:17 sema_err_function_where_failed: cannot use function 'f' because its 'when' constraint evaluated to false; [help] choose arguments or generic parameters that satisfy the constraint
            2:17 sema_note_generic_instantiated_with: generic arguments: T = s32
            1:21 sema_note_generic_where_declared_here: the constraint 'when T == f32' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->T when #sizeof(T) => x
            #main { discard f(1) }
            """
    let expected =
        """
            2:17 sema_err_function_where_not_bool: 'when' constraint for function 'f' produces 'u64', not 'bool'; [help] return 'bool' from the constraint expression
            2:17 sema_note_generic_instantiated_with: generic arguments: T = s32
            1:21 sema_note_generic_where_declared_here: the constraint 'when #sizeof(T)' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}()->u64 => #sizeof(T)
            #main { discard f() }
            """
    let expected =
        """2:17 sema_err_generic_parameter_not_deduced: cannot deduce generic parameter 'T' from the provided arguments; [help] specify 'T' explicitly, or pass an argument that determines it"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(a, b: T)->T { discard b
             return a }
            #main { discard f(1, "a") }
            """
    let expected =
        """
            3:22 sema_err_generic_type_deduction_conflict: cannot deduce generic parameter 'T': argument 2 has type 'string', but argument 1 previously deduced 's32'; [help] make the argument types agree, or specify 'T' explicitly
            3:19 sema_note_generic_previous_deduction: generic parameter 'T' was previously deduced from argument 1 here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{N: u64}(a, b: [N] s32)->u64 { discard a
             discard b
             return N }
            #main { let p: [2] s32 = [1, 2]
             let q: [3] s32 = [1, 2, 3]
             discard f(p, q) }
            """
    let expected =
        """
            6:15 sema_err_generic_value_deduction_conflict: cannot deduce generic parameter 'N': argument 2 implies value 3, but argument 1 previously deduced 2; [help] make the argument values agree, or specify 'N' explicitly
            6:12 sema_note_generic_previous_deduction: generic parameter 'N' was previously deduced from argument 1 here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->s32 => x.nope
            #main { discard f(1) }
            """
    let expected =
        """
            1:28 sema_err_unknown_symbol: type 's32' has no member 'nope'
            1:6 sema_note_generic_context: while checking generic function 'f' with T = s32
            2:17 sema_note_generic_requested_here: this specialization originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            impl Box { mtd const f()->s32 => .v.nope }
            #main { let b: Box!{u8} = {1}
             discard b.f() }
            """
    let expected =
        """
            2:37 sema_err_unknown_symbol: type 'u8' has no member 'nope'
            1:8 sema_note_generic_context: while checking generic struct 'Box' with T = u8
            3:16 sema_note_generic_requested_here: this specialization originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func g!{T}(x: T)->T => x + x
            func f!{T}(x: T)->T => g(x)
            #main { discard f("a")
             Swag.print(f(1)) }
            """
    let expected =
        """
            1:26 sema_err_binary_operand_type: binary operator '+' cannot be applied to types 'string' and 'string'
            1:6 sema_note_generic_context: while checking generic function 'g' with T = string
            2:24 sema_note_generic_requested_here: this specialization originates here
            2:6 sema_note_generic_context: while checking generic function 'f' with T = string
            3:17 sema_note_generic_requested_here: this specialization originates here
            1:24 sema_note_operand_has_type: operand has type 'string'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(_: T)->s32 when T == f32 => 1
            func f!{T}(_: T)->s32 when T == f64 => 2
            #main { discard f(1) }
            """
    let expected =
        """
            3:17 sema_err_generic_function_instantiation_failed: cannot instantiate generic function 'f': its constraint 'when T == f32' evaluated to false for generic arguments 'T = s32'
            3:17 sema_note_generic_instantiated_with: generic arguments: T = s32
            1:23 sema_note_generic_where_declared_here: the constraint 'when T == f32' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            #main { var a: Box!{u8} = {1}
             var b: Box!{s8} = {1}
             a = b }
            """
    let expected =
        """4:6 sema_err_struct_cast_field_type: cannot cast from 'Box!{s8}' to 'Box!{u8}'; field 'v' has type 's8', but 'Box!{u8}' needs 'u8'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T, T}(x: T)->T => x
            #main { discard f(1) }
            """
    let expected =
        """
            1:12 sema_err_already_defined: 'T' is already defined in this scope
            2:17 sema_err_generic_parameter_not_deduced: cannot deduce generic parameter 'T' from the provided arguments; [help] specify 'T' explicitly, or pass an argument that determines it
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f!{T}(x: T)->s32 => f(cast(*const T, ref x))
            #main { let a = 1_s32
             discard f(a) }
            """
    let expected =
        """
            1:26 sema_err_not_supported: a generic instance that needs so many others is not supported yet by this compiler
            1:6 sema_note_generic_context: while checking generic function 'f' with T = ...
            1:26 sema_note_generic_requested_here: this specialization originates here
            1:6 sema_note_generic_context: while checking generic function 'f' with T = ...
            1:26 sema_note_generic_requested_here: this specialization originates here
            1:6 sema_note_generic_context: while checking generic function 'f' with T = ...
            1:26 sema_note_generic_requested_here: this specialization originates here
            1:6 sema_note_generic_context: while checking generic function 'f' with T = ...
            1:26 sema_note_generic_requested_here: this specialization originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A!{T} { x: maybe *A!{*T}
             v: T }
            #main { var a: A!{s32} = {v: 1}
             Swag.print(a.v) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct Two!{T} { a, b: T }
            struct A!{T} { x: maybe *A!{Two!{T}}
             v: T }
            #main { var a: A!{s32} = {v: 1}
             Swag.print(a.v) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct Two!{T} { a, b: T }
            struct D { x = 1 }
            struct A!{T} { x: maybe *A!{Two!{T}}
             v: T }
            #main { var a: A!{D}
             Swag.print(a.v.x) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct S!{T} when #sizeof(S!{T}) > 0 { v: T }
            #main { var s: S!{u8} = {1}
             Swag.print(s.v) }
            """
    let expected =
        """
            1:27 sema_err_cyclic_dependency: cyclic dependency detected for symbol 'S'
            1:8 sema_note_generic_context: while checking generic struct 'S' with T = u8
            2:16 sema_note_generic_requested_here: this specialization originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var g: bool
            func f!{T}(x: T)->T when g => x
            #main { discard f(1) }
            """
    let expected =
        """
            3:17 sema_err_function_where_not_const: function 'f' has a 'when' constraint that is not a compile-time constant; [help] make the constraint depend only on generic parameters and other compile-time values
            3:17 sema_note_generic_instantiated_with: generic arguments: T = s32
            2:21 sema_note_generic_where_declared_here: the constraint 'when g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            var g: bool
            struct S!{T} when g { v: T }
            #main { var s: S!{u8} = {1}
             discard s }
            """
    let expected =
        """
            3:16 sema_err_generic_struct_where_not_const: generic struct 'S' has a 'when' constraint that is not a compile-time constant; [help] make the constraint depend only on generic parameters and other compile-time values
            3:16 sema_note_generic_instantiated_with: generic arguments: T = u8
            2:14 sema_note_generic_where_declared_here: the constraint 'when g' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            func wrap!{U}(value: U)->U { var b: Box
             b.v = value
             return b.v }
            #main { Swag.print(wrap(3_u8)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func from!{T}(v: s32)->T => cast(T, v)
            func relay!{T}(v: s32)->T => from(v)
            #main { Swag.print(relay!{f32}(2)) }
            """
    expectOutput(source, "2.0")
}

#test
{
    let source =
        """
            func f(x: s32)->s32 when #sizeof(s32) == 8 { return x }
            func f(x: s64)->s64 when #sizeof(s32) == 4 { return x + 1 }
            #main { Swag.print(f(1)) }
            """
    expectOutput(source, "2")
}

#test
{
    let source =
        """
            struct Box!{T} { v: T }
            impl Box { mtd const never()->s32 => .v.nope }
            #main { let b: Box!{u8} = {1}
             Swag.print(b.v) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            impl S { mtd pick()->s32 { .n += 1
               return 1 }
             mtd const pick()->s32 => 2 }
            #main { var a = S{}
             let b = S{}
             Swag.print(a.pick(), b.pick()) }
            """
    expectOutput(source, "12")
}

// A generic struct can be named through its namespace.
#test
{
    let source =
        """
            namespace Store
            {
                namespace Kind { struct Json { a: s32 } }
                struct Encoder!{T, N: u32 = 3} { value: T, count: u32 = N }
            }
            struct Server { first: Store.Encoder!{Store.Kind.Json}, second: Store.Encoder!{s32, 5} }
            #main { var s: Server
                Swag.print(s.first.count, " ", s.second.count, " ", #typeof(s.second).name) }
            """
    expectOutput(source, "3 5 Encoder!{s32, 5}")
}

// A function of a scope that lends its names is found when the type arguments of the closest one are not.
#test
{
    let source =
        """
            struct List!{T} { count: u64 }
            func swap!{T}(a, b: *List!{T}) { let t = a.count
                a.count = b.count
                b.count = t }
            namespace Lib { func swap!{T}(a, b: *T) { let t = deref a
                deref a = deref b
                deref b = t } }
            using Lib
            #main
            {
                var a, b = 1_u32
                a = 5
                swap(ref a, ref b)
                var f, g: List!{s32}
                f.count = 7
                swap(ref f, ref g)
                Swag.print(a, b, f.count, g.count)
            }
            """
    expectOutput(source, "1507")
}

// Inside a `switch` on an enum, a generic argument names a member without a dot.
#test
{
    let source =
        """
            enum PF { A, B }
            struct S { p: PF }
            impl S
            {
                mtd go!{K: PF}() { Swag.print(cast(s32, K)) }
                mtd run()
                {
                    #[Swag.Mixin]
                    mtd inner!{K: PF}() { Swag.print(K == .A ? 1 : 2) }
                    switch .p { case .A: .inner!{A}()
                        .go!{B}()
                        default: .inner!{B}()
                        .go!{.A}() }
                }
            }
            #main { var s: S
                s.run()
                s.p = .B
                s.run() }
            """
    expectOutput(source, "1120")
}

#test
{
    // An alias of a function can hold its first generic arguments. The call gives or lets deduce the other ones.
    let source =
        """
            func fill!{T, Count: s32}(value: T)->[Count] T { var r: [Count] T
             for i in Count { r[i] = value }
             return r }
            func convert!{T, U}(value: U)->T => cast(T, value)
            func sizes!{T, U, V}()->u64 => #sizeof(T) * 100 + #sizeof(U) * 10 + #sizeof(V)
            func three!{V}(value: V)->[3] V { alias Inner = fill!{V, 3}
             return Inner(value) }
            alias Four  = fill!{u8, 4}
            alias Again = Four
            alias ToF32 = convert!{f32}
            alias One   = sizes!{u8}
            alias Two   = One!{u16}
            #main { #assert(#typeof(Four(5)) == #type [4] u8)
             #assert(#typeof(Again(5)) == #type [4] u8)
             #assert(#typeof(ToF32(5_u8)) == #type f32)
             #assert(#typeof(three(5_u8)) == #type [3] u8)
             Swag.print(Again(5)[3], " ", ToF32(3_u8) == 3 and ToF32(4_s32) == 4, " ", Two!{u32}(), " ", One!{u8, u8}(), " ", three(7_u8)[2]) }
            """
    expectOutput(source, "5 true 124 111 7")
    expectMessages("""
        func same!{T}(value: T)->T => value
        alias Bad = same!{f32, s32}
        #main { discard Bad(3) }
        """,
                   "2:13 sema_err_generic_function_instantiation_failed: cannot instantiate generic function 'same': it accepts 1 generic argument, found 2")
}

#test
{
    // The alias can be declared before its function is used, in a function or in a namespace.
    let source =
        """
            func rep!{T, N: s32}(v: T)->[N] T { var r: [N] T
                for i in N { r[i] = v }
                return r }
            alias R4 = rep!{u8, 4}
            alias R5 = rep!{s32}
            #main { let b = R4(5)
                Swag.print(b[3], b.count, #typeof(b)) }
            """
    expectOutput(source, "54[4] u8")
}

#test
{
    let source =
        """
            func two!{T, U}(v: T, u: U)->T { discard u
                return v }
            alias R5 = two!{u8}
            #main { let b = R5(5, "a")
                Swag.print(b, #typeof(b)) }
            """
    expectOutput(source, "5u8")
}

#test
{
    let source =
        """
            func rep!{T}(v: T)->T => v
            #main { alias R4 = rep!{u8}
             Swag.print(#typeof(R4(3))) }
            """
    expectOutput(source, "u8")
}

#test
{
    let source =
        """
            namespace A { func rep!{T}(v: T)->T => v
             alias My = u8
             alias R4 = rep!{My} }
            #main { Swag.print(#typeof(A.R4(3))) }
            """
    expectOutput(source, "u8")
}
