#global #[Swag.StrictSafety]
// Attributes of declarations and statements.

#test
{
    let source =
        """
            #[Swag.Safety(.Overflow, false)]
            func f(x: u8)->u8 => x + 1
            #main { Swag.print(f(255)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            #[Swag.Safety(.Overflow, false)]
            func f(x: u8)->u8 { func g(y: u8)->u8 { return y + 1 }
             return g(x) }
            #main { Swag.print(f(255)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            struct S { x: u8 }
            #[Swag.Safety(.Overflow, false)]
            impl S { func f(x: u8)->u8 => x + 1 }
            #main { Swag.print(S.f(255)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            #[Swag.Safety(.Overflow, false)] {
            func f(x: u8)->u8 => x + 1
            func g(x: u8)->u8 => x + 2 }
            #main { Swag.print(f(255), g(255)) }
            """
    expectOutput(source, "01")
}

#test
{
    let source =
        """
            #global #[Swag.Safety(.Overflow, false)]
            func f(x: u8)->u8 => x + 1
            #main { Swag.print(f(255)) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            #main { var x = 255_u8
             #[Swag.Safety(.Overflow | .Math, false)]
             x += 1
             Swag.print(x)
             #[Swag.Safety(.Overflow, false)]
             let y = x - 1
             Swag.print(y) }
            """
    expectOutput(source, "0255")
}

#test
{
    let source =
        """
            #[Swag.Safety(.Overflow, false), Swag.Safety(.Overflow, true)]
            func f(x: u8)->u8 => x + 1
            #main { Swag.print(f(255)) }
            """
    expectTrap(source, .Overflow, 2, 24)
}

#test
{
    let source =
        """
            #[Swag.Pack(1)]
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
             Swag.print(s.x, s.y, s.z) }
            """
    expectOutput(source, "13 1 28 2173")
}

#test
{
    let source =
        """
            struct U { a: u32
             b: u16
             #[Swag.Offset("a")] c: u8
             #[Swag.Offset("b")] d: u64 }
            #main { var u: U
             u.a = 0x0102
             Swag.print(#sizeof(U), " ", u.c, " ", #offsetof(U.d))
             u.c = 7
             Swag.print(" ", u.a) }
            """
    expectOutput(source, "16 2 4 263")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var v: s32 = 3
             let a = cast(P, ref v)
             deref a = 5
             Swag.print(v, deref a) }
            """
    expectOutput(source, "55")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = *s32
            #main { var v: s32 = 3
             let a: P = ref v
             Swag.print(deref a) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias S = string
            #main { let s = cast(S, "abc")
             Swag.print(s.count, s == "abc", s == s)
             let t: S = "abc"
             Swag.print(t) }
            """
    expectOutput(source, "3truetrueabc")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias M = s32
            #main { Swag.print(#nameof(M), " ", #sizeof(M), #nameof(#typeof(cast(M, 3)))) }
            """
    expectOutput(source, "M 4M")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias P = maybe *s32
            #main { let p: P = null
             Swag.print(p == null)
             let q = p orelse null
             #assert(#typeof(q) == P) }
            """
    expectOutput(source, "true")
}

// Attributes that a program declares, and what the runtime makes of its own.

#test
{
    let source =
        """
            using Swag
            enum Level { Low
             High }
            namespace Tag
            {
                #[AttrUsage(AttributeUsage.Struct | AttributeUsage.StructVariable), AttrMulti]
                attr Label(text: string, level: Level = .High)
                attr Mark(ids: s32...)
            }
            #[Tag.Label("a"), Tag.Label(level: .Low, text: "b")]
            struct S
            {
                #[Tag.Mark(1, 2, 3)]
                x: s32
                y: s32
            }
            #main {
              let info = cast(*const TypeInfoStruct, #typeof(S))
              for item in info.attributes
              {
                Swag.print((unwrap item.type).name, ":")
                for param in item.params
                {
                  Swag.print(param.name, " ", param.value, ",")
                }
              }
              let list = unwrap info.fields
              for param in list[0].attributes()![0].params { Swag.print(param.name, param.value, " ") }
              Swag.print(list[1].attributes().count, list[0].attributes()![0].type == #typeof(Tag.Mark)) }
            """
    expectOutput(source, "Label:text a,level ?,Label:text b,level ?,ids1 ids2 ids3 0true")
}

// Functions, parameters, enums and their values.
#test
{
    let source =
        """
            using Swag
            attr Note(value: s32)
            attr Note(value: string)
            #[Note(1)]
            enum E { #[Note("two")] A
             B }
            #[Note(3)]
            func f(x: s32, #[Note(4)] y: s32) { discard x + y }
            func g(x, y: s32) { discard x + y }
            #main {
              let e = cast(*const TypeInfoEnum, #typeof(E))
              Swag.print(e.attributes![0].params![0].value, " ", e.values[0].attributes![0].params![0].value, " ", e.values[1].attributes.count, " ")
              let t = cast(*const TypeInfoFunc, #typeof(f))
              Swag.print(t.attributes![0].params![0].value, " ", t.parameters[1].attributes![0].params![0].value, " ", t.parameters[0].attributes.count, " ")
              let u = cast(*const TypeInfoFunc, #typeof(g))
              Swag.print(u.attributes.count) }
            """
    expectOutput(source, "1 two 0 3 4 0 0")
}

// `Swag.Using` lends the attributes of a type.
#test
{
    let source =
        """
            using Swag
            struct Kit {}
            impl Kit { attr Size(value: s32) }
            #[Swag.Using(Kit)]
            struct S { #[Size(12)] x: s32 }
            #main {
              let info = cast(*const TypeInfoStruct, #typeof(S))
              Swag.print(info.fields![0].attributes()![0].params![0].value) }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            #[Swag.AttrUsage(Swag.AttributeUsage.Struct)]
            attr OnStruct()
            attr Once(x: s32)
            #[OnStruct]
            func a() {}
            #[Once(1), Once(2)]
            func b() {}
            #[a]
            func c() {}
            #[Once("no")]
            func d() {}
            attr Wrong(x: *s32)
            #[Swag.Inline, Swag.NoInline]
            func e() {}
            #[Swag.Discardable, Swag.Discardable]
            func f()->s32 => 0
            """
    let expected =
        """
            13:16 sema_err_attribute_inline_noinline_conflict: 'Swag.Inline' and 'Swag.NoInline' cannot be used together
            15:21 sema_err_attribute_repeated: attribute 'Swag.Discardable' is already applied here; [help] remove the repeated attribute
            12:12 sema_err_invalid_attribute_parameter_type: parameter type '*s32' is not allowed in an attribute; [help] use bool, char, string, integer, float, rune, enum, typeinfo, type, or a typed variadic of one of those
            4:3 sema_err_attribute_usage: 'OnStruct' does not accept a function; [help] move the attribute onto a declaration it accepts, or widen its 'Swag.AttrUsage'
            2:6 sema_note_attribute_declared_usage: the attribute declares what it accepts here
            6:12 sema_err_attribute_repeated: attribute 'Once' is already applied here; [help] remove the repeated attribute
            8:3 sema_err_not_attribute: 'a' cannot be used as an attribute; it is a function
            10:8 sema_err_cannot_cast: argument 1 for call to 'Once' has type 'string', but parameter 'x' needs 's32'
            """
    expectMessages(source, expected)
}

// What owns a value is a pointer, that the struct releases.
#test
{
    let source =
        """
            struct A { #[Swag.Owns] x: s32 }
            struct B { #[Swag.Owns] y: maybe *s32 }
            struct C { #[Swag.Owns] z: maybe *s32 }
            impl C { mtd opDrop() {} }
            struct List { block: maybe [*] *s32 }
            struct D { #[Swag.Owns] w: List }
            impl D { mtd opDrop() {} }
            struct E { #[Swag.Owns] v: [4] *s32 }
            impl E { mtd opDrop() {} }
            struct Bytes { block: maybe [*] u8 }
            struct F { #[Swag.Owns] u: Bytes }
            impl F { mtd opDrop() {} }
            """
    let expected =
        """
            1:25 sema_err_owns_needs_pointer: 'Swag.Owns' needs a pointer, or a list of pointers, but 'x' has type 's32'; [help] remove the attribute: a value field already lives and dies with its struct
            2:25 sema_err_owns_needs_drop: 'Swag.Owns' on 'y' needs an 'opDrop' in 'B' to release what the field owns; [help] declare 'opDrop' and release the pointee there, or remove the attribute
            11:25 sema_err_owns_needs_pointer: 'Swag.Owns' needs a pointer, or a list of pointers, but 'u' has type 'Bytes'; [help] remove the attribute: a value field already lives and dies with its struct
            """
    expectMessages(source, expected)
}

// Operators that the compiler writes.
#test
{
    let source =
        """
            #[Swag.Operators(opEquals, opCompare)]
            struct Point { x, y: s32 = 0 }
            #[Swag.Operators(opEquals, opCompare)]
            struct Box!{T} { value: T
             #[Swag.OperatorIgnore]
             cache: s32 = 0 }
            struct Loose { value: s32 }
            impl Loose { mtd const opEquals(other: Loose)->bool => .value % 10 == other.value % 10 }
            #[Swag.Operators(opEquals)]
            struct Name { text: string
             loose: Loose }
            #[Swag.Operators(opEquals, opCompare)]
            struct Empty {}
            #main {
              let a = Point{1, 2}
              let b = Point{1, 3}
              Swag.print(a == a, a == b, a < b, a > b, a <=> b, b <=> a, " ")
              let c = Box!{Point}{a, 1}
              let d = Box!{Point}{a, 2}
              Swag.print(c == d, c <=> d, c < Box!{Point}{b, 0}, " ")
              Swag.print(Name{"a", {1}} == Name{"a", {11}}, Name{"a", {1}} == Name{"b", {1}}, a.opEquals(a), " ")
              var e, f: Empty
              Swag.print(e == f, e <=> f)
            }
            """
    expectOutput(source, "truefalsetruefalse-11 true0true truefalsetrue true0")
}

#test
{
    let source =
        """
            struct Plain { x: s32 }
            #[Swag.Operators(opEquals)]
            struct A { plain: Plain }
            #[Swag.Operators(opCompare)]
            struct B { text: string }
            #[Swag.Operators(opEquals)]
            struct C { x: s32 }
            impl C { mtd const opEquals(other: C)->bool => .x == other.x }
            #[Swag.Operators(opBinary)]
            struct D { x: s32 }
            """
    let expected =
        """
            9:18 sema_err_operator_attribute_invalid_operator: 'Swag.Operators' cannot generate operator overload 'opBinary'; [help] generated operators are limited to 'opEquals' and 'opCompare'
            3:12 sema_err_operator_generation_field_unsupported: cannot generate operator overload 'opEquals' for type 'A' because field 'plain' does not support it
            1:8 sema_help_missing_spec_op: operator overload 'opEquals' is not implemented for current-module type 'Plain'
            5:12 sema_err_operator_generation_field_unsupported: cannot generate operator overload 'opCompare' for type 'B' because field 'text' does not support it
            6:18 sema_err_operator_generation_duplicate: cannot generate operator overload 'opEquals' for type 'C' because an overload is already declared
            8:20 sema_note_other_definition: previous definition of 'opEquals' is here
            """
    expectMessages(source, expected)
}

// An argument that must be named.
#test
{
    let source =
        """
            func move(from: s32, #[Swag.Named] into: s32)->s32 => from * 10 + into
            const A = move(1, into: 2)
            const B = move(1, 2)
            """
    let expected =
        """3:19 sema_err_argument_needs_name: parameter 'into' of 'move' needs a named argument; [help] write 'into: <value>'"""
    expectMessages(source, expected)
}

// A value that may be missing comes out of an `any`.
#test
{
    let source =
        """
            func f(value: maybe any)->string => (catch cast(maybe string, value) orelse "wrong") orelse "none"
            #main {
              let none: maybe string = null
              Swag.print(f("a"), " ", f(none), " ", f(3), " ", f(null)) }
            """
    expectOutput(source, "a none wrong wrong")
}

// What the compiler says about the program it compiles.
#test
{
    let source =
        """
            struct Pair
            {
                a: u32
                #static if #hastag("Swag.Endian")
                {
                    b: u32 = 5
                }
                else
                {
                    c: u64
                }
            }

            #main
            {
                #static if #command == Swag.CompilerCommand.Test { Swag.print("test ") } else { Swag.print("build ") }
                let pair: Pair
                Swag.print(#gettag("Swag.Endian", string, "none"), #gettag("Other", u32, 7), pair.b, #sizeof(Pair))
            }
            """
    expectOutput(source, "test little758")
}

#test
{
    // The tag of the checks of the allocator is there for the configuration that looks for mistakes.
    let source =
        """
            #[Swag.Safety(.Overflow, #hastag("Swag.AllocatorSafety"))]
            func add(a, b: u8)->u8 => a + b
            #main { Swag.print(#hastag("Swag.AllocatorSafety"), add(1, 2)) }
            """
    expectOutput(source, "false3")
    expectOutput(source, "true3", {isDevmode: true})
}

// An attribute without parentheses can lack an argument.
#test
{
    let source =
        """
            attr Named(v: s32)
            #[Named]
            struct S { n: s32 = 1 }
            #main { Swag.print(#typeof(S).attributes.count) }
            """
    let expected =
        """
            2:3 sema_err_too_few_arguments: call to 'Named' is missing required parameter 'v'; it needs 1 argument, found 0
            1:12 sema_note_parameter_declared_here: parameter 'v' of 'Named' is declared here
            """
    expectMessages(source, expected)
}
