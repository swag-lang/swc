#global #[Swag.StrictSafety]
using Core

// Checks the values that describe types, those of type `any`, and the functions with any number of arguments.

// The descriptions hold what the runtime declares.
#test
{
    let source =
        """
            struct Point { x: s32
             y: f64
             name: string }
            enum Color: u8 { Red
             Green = 5 }
            #[Swag.Strict] alias Id = u32
            #main {
                let point = cast(*const Swag.TypeInfoStruct, #typeof(Point))
                Swag.print(point.name, " ", point.sizeof, " ", point.kind == .Struct, " ", point.fields.count, "\\n")
                for i in point.fields.count {
                    Swag.print(point.fields[i].name(), ":", point.fields[i].pointedType()!.name, "@", point.fields[i].offset, " ")
                }
                let color = cast(*const Swag.TypeInfoEnum, #typeof(Color))
                Swag.print("\\n", color.rawType.name, " ", color.values[1].name, " ", deref cast(*const u8, unwrap color.values[1].value), "\\n")
                let table = cast(*const Swag.TypeInfoArray, #typeof([1, 2, 3]))
                Swag.print(table.pointedType.name, " ", table.count, " ", table.totalCount, "\\n")
                let list = cast(*const Swag.TypeInfoSlice, #typeof(#type [..] string))
                let place = cast(*const Swag.TypeInfoPointer, #typeof(#type *const Point))
                Swag.print(list.pointedType.name, " ", place.pointedType.name, " ", place.flags & Swag.TypeInfoFlags.Const != .Zero, "\\n")
                let id = cast(*const Swag.TypeInfoAlias, #typeof(#type Id))
                Swag.print(id.name, " ", id.rawType.name, " ", (assume cast(*const Swag.TypeInfoNative, id.rawType)).nativeKind == .U32, "\\n")
            }
            """
    expectOutput(source, "Point 32 true 3\nx:s32@0 y:f64@8 name:string@16 \nu8 Green 5\ns32 3 3\nstring Point true\nId u32 true\n")
}

// Types are values that can be kept, passed, returned and compared.
#test
{
    let source =
        """
            struct S { a: s32 }
            struct B!{T} { value: T }
            func same(a, b: typeinfo)->bool => a == b
            func pick(first: bool)->typeinfo => first ? s32 : string
            func short() => #typeof([1_u16, 2])
            #[Swag.NoInline] func hide(type: typeinfo)->typeinfo => type
            const Known: typeinfo = S
            #main {
                let types: [3] typeinfo = [s32, S, B!{u8}]
                for type in types { Swag.print(type.name, " ") }
                Swag.print("\\n", same(s32, s32), same(s32, u32), same(S, Known), same(B!{u8}, B!{u8}), same(B!{u8}, B!{s8}), "\\n")
                Swag.print(pick(true).name, " ", pick(false).name, " ", short().name, "\\n")
                Swag.print(hide(S) == S, hide(S) != Known, hide(*S) == *const S, "\\n")
                switch hide(string) { case s32: Swag.print("s32\\n")
                 case string: Swag.print("string\\n")
                 default: Swag.print("other\\n") }
                #assert(#typeof(S) == Known)
                #assert(Known.kind == .Struct and Known.sizeof == 4)
            }
            """
    expectOutput(source, "s32 S B!{u8} \ntruefalsetruetruefalse\ns32 string [2] const u16\ntruefalsefalse\nstring\n")
}

// An `any` refers to a value and tells its type.
#test
{
    let source =
        """
            struct S { a: s32
             b: string }
            func show(value: const any) {
                if value is s32 as n { Swag.print("s32 ", deref n, " ") }
                else if value is string as t { Swag.print("string ", deref t, " ") }
                else if value is S as s { Swag.print("S ", s.a, s.b, " ") }
                else { Swag.print("? ", Swag.kindOf(value).name, " ") }
            }
            #main {
                show(5)
                show("five")
                show(S{1, "one"})
                show(2.5)
                show([1, 2])
                var x = 10
                let a: any = x
                Swag.print("\\n", assume cast(s32, a), " ")
                if a is s32 as p { deref p += 1 }
                Swag.print(x, " ", a is s32, a is u32, "\\n")
                x = 20
                Swag.print(assume cast(s32, a), " ")
                let w = catch cast(string, a) { Swag.print("no string\\n")
                 return
                 }
                Swag.print(w)
            }
            """
    expectOutput(source, "s32 5 string five S 1one ? f32 ? [2] const s32 \n10 11 truefalse\n20 no string\n")
}

// A `switch` chooses by the type of an `any`.
#test
{
    let source =
        """
            func name(value: const any)->string {
                switch value {
                case s32: return "s32"
                case string: return "string"
                case #type [2] s32: return "array"
                default: return "other"
                }
            }
            func twice(value: const any)->s64 {
                switch value {
                case s32 as n: return deref n * 2
                case s64 as n: return deref n * 2
                case string as t: return cast(s64, (deref t).count) * 2
                default: return -1
                }
            }
            #main {
                Swag.print(name(1), " ", name("a"), " ", name([1, 2]), " ", name(1.5), "\\n")
                Swag.print(twice(4), " ", twice(5_s64), " ", twice("abc"), " ", twice(true), "\\n")
            }
            """
    expectOutput(source, "s32 string other other\n8 10 6 -1\n")
}

// Any number of arguments, of one type or of any type, that can be passed on.
#test
{
    let source =
        """
            func sum(values: s32...)->s32 { var result = 0
             for value in values { result += value }
             return result }
            func sumAll(first: s32, values: s32...)->s32 => first + sum(values)
            func show(values: ...) { Swag.print(values.count, ":")
             for i in values.count { let value = values[i]
              Swag.print(Swag.kindOf(value).name, " ")
              if value is s32 as n { Swag.print(deref n, " ") } } }
            func pass(values: ...) { show(values) }
            func total!{T}(values: T...)->T { var result: T
             for value in values { result += value }
             return result }
            func outer!{T}(values: T...)->T => total(values)
            #main {
                Swag.print(sum(), " ", sum(1, 2, 3), " ", sumAll(10), " ", sumAll(10, 1, 2), "\\n")
                show()
                show(1, "a", 2.5)
                pass(true, 7)
                Swag.print("\\n", total(1, 2, 3), " ", total(1.5, 2), " ", outer(4, 5, 6), " ", outer!{u8}(1, 2), "\\n")
            }
            """
    expectOutput(source, "0 6 10 13\n0:3:s32 1 string f32 2:bool s32 7 \n6 3.50000000 15 3\n")
}

// Instances know their declaration and their arguments.
#test
{
    let source =
        """
            struct Box!{T, N: s32} { values: [N] T }
            func describe!{T}(value: T)->string => unwrap #typeof(T).name
            func isNumber!{T}()->bool { const Info = #typeof(T)
             return Info.kind == .Native and Info.flags & (Swag.TypeInfoFlags.Integer | Swag.TypeInfoFlags.Float) != .Zero }
            func holds!{T}(value: const any)->bool => value is T
            #main {
                let info = cast(*const Swag.TypeInfoStruct, #typeof(Box!{u16, 7}))
                Swag.print(info.name, " ", info.fromGeneric.name, " ", info.generics[0].name, "=", info.generics[0].pointedType.name, " ")
                Swag.print(info.generics[1].name, "=", deref cast(*const s32, unwrap info.generics[1].value), "\\n")
                Swag.print(describe(1), " ", describe("a"), " ", describe(Box!{u8, 2}{}), " ", isNumber!{f32}(), isNumber!{string}(), "\\n")
                Swag.print(holds!{s32}(3), holds!{Box!{u8, 1}}(Box!{u8, 1}{}), holds!{Box!{u8, 2}}(Box!{u8, 1}{}), "\\n")
            }
            """
    expectOutput(source, "Box!{u16, 7} Box T=u16 N=7\ns32 string Box!{u8, 2} truefalse\ntruetruefalse\n")
}

// Descriptions and dynamic values are used by the code that the compiler runs.
#test
{
    let source =
        """
            struct S { a: s32
             b: string
             c: [4] u8 }
            func fields(type: typeinfo)->u64 { let info = assume cast(*const Swag.TypeInfoStruct, type)
             var size = 0_u64
             let list = unwrap info.fields
             for i in list.count { size += list[i].pointedType()!.sizeof }
             return size }
            func count(value: const any)->s32 { if value is s32 as n { return deref n }
             return -1 }
            const Size = #run fields(S)
            const Known = count(4)
            const Other = count("a")
            #assert(Size == 24)
            #main { Swag.print(Size, " ", Known, " ", Other, " ", fields(S), "\\n") }
            """
    expectOutput(source, "24 4 -1 24\n")
}

// The functions that end, copy and move a value are in the description of its type.
#test
{
    let source =
        """
            struct R { id: s32 = 3 }
            impl R {
             mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") }
            }
            struct Pair { a, b: R }
            struct Plain { v: s32 = 8 }
            #main {
                let info = cast(*const Swag.TypeInfoStruct, #typeof(Pair))
                Swag.print(info.flags & Swag.TypeInfoFlags.HasDrop != .Zero, info.flags & Swag.TypeInfoFlags.CanCopy != .Zero, " ")
                var pair: Pair
                info.opPostCopy!(ref pair)
                info.opPostMove!(ref pair)
                pair.a.id = 1
                info.opDrop!(ref pair)
                let plain = cast(*const Swag.TypeInfoStruct, #typeof(Plain))
                var value = Plain{1}
                plain.opInit!(ref value)
                Swag.print(value.v, plain.opDrop == null, "\\n")
            }
            """
    expectOutput(source, "truetrue c3 c3 m3 m3 ~3 ~1 8true\n~3 ~1 ")
}

// The members that a struct shows are chosen by its attributes.
#test
{
    let source =
        """
            #[Swag.ExportType(.Methods)] struct S { x: s32 }
            impl S { mtd const add(a: s32)->s32 => a + .x
             func five()->s32 => 5 }
            #main {
                let info = cast(*const Swag.TypeInfoStruct, #typeof(S))
                let s = S{5}
                let add = cast(func(*const S, s32)->s32, unwrap info.methods[0].value)
                Swag.print(info.methods.count, " ", info.methods[0].name, " ", add(ref s, 6), " ", info.methods[1].pointedType.name, "\\n")
            }
            """
    expectOutput(source, "2 add 11 func()->s32\n")
}

// What an `any` and a description refuse.
#test
{
    expectMessages("#main { let a: any = 5\n let b = cast(string, a)\n discard b }",
                   "2:10 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant")
    expectMessages("#main { let a: any = 5\n let b: s32 = a\n discard b }",
                   "2:15 sema_err_cannot_cast: 'b' needs 's32', but its initial value has type 'any'")
    expectMessages("#main { let x: const any = 5\n let y: any = x\n discard y }",
                   "2:15 sema_err_cannot_cast_const: cannot cast from 'const any' to 'any', because it would remove the 'const' qualifier")
    expectMessages("#main { let a: any = [1, 2]\n discard a }",
                   "1:22 sema_err_cannot_cast_const: cannot cast from '[2] const s32' to 'any', because it would remove the 'const' qualifier")
    expectMessages("#main { let t: typeinfo = s32\n Swag.print(t.nothing) }",
                   "2:15 sema_err_unknown_symbol: struct 'TypeInfo' has no member 'nothing'")
    expectMessages("func f(values: ..., last: s32) { discard values, last }\n#main { f(1, last: 2) }",
                   "1:8 sema_err_variadic_not_last: variadic parameter 'values' is followed by parameter 'last'; [help] move 'values' to the end of the parameter list")
    expectMessages("#main { let a: any = 5\n if a { discard a } }",
                   "2:5 sema_err_bool_test_not_nullable_absence: an any in a condition tests whether it is null, but 'any' can never be null; [help] declare it nullable with 'maybe' if absence is the question")
}

// A known argument outside of the domain of a mathematical function is an error, whatever the checks.
#test
{
    expectMessages("const A = Swag.sqrt(-1.0_f64)\n#main { Swag.print(A) }",
                   "1:21 safety_err_invalid_argument: argument to 'Swag.sqrt' is outside its accepted domain")
    expectMessages("const A = Swag.sqrt(-1.0_f32)\n#main { Swag.print(A) }",
                   "1:21 safety_err_invalid_argument: argument to 'Swag.sqrt' is outside its accepted domain")
    expectMessages("const A = Swag.log(-1.0_f64)\n#main { Swag.print(A) }",
                   "1:20 safety_err_invalid_argument: argument to 'Swag.log' is outside its accepted domain")
    expectMessages("const A = Swag.log(0.0_f32)\n#main { Swag.print(A) }",
                   "1:20 safety_err_invalid_argument: argument to 'Swag.log' is outside its accepted domain")
    expectMessages("const A = Swag.log2(0.0_f64)\n#main { Swag.print(A) }",
                   "1:21 safety_err_invalid_argument: argument to 'Swag.log2' is outside its accepted domain")
    expectMessages("const A = Swag.log10(-2.0_f64)\n#main { Swag.print(A) }",
                   "1:22 safety_err_invalid_argument: argument to 'Swag.log10' is outside its accepted domain")
    expectMessages("const A = Swag.asin(2.0_f64)\n#main { Swag.print(A) }",
                   "1:21 safety_err_invalid_argument: argument to 'Swag.asin' is outside its accepted domain")
    expectMessages("const A = Swag.acos(-1.5_f32)\n#main { Swag.print(A) }",
                   "1:21 safety_err_invalid_argument: argument to 'Swag.acos' is outside its accepted domain")
    expectMessages("const A = Swag.pow(-1.0_f64, 0.5)\n#main { Swag.print(A) }",
                   "1:20 safety_err_invalid_argument: argument to 'Swag.pow' is outside its accepted domain")
    expectMessages("func f() { let a = Swag.sqrt(-1.0_f64)\n Swag.print(a) }\n#main { f() }",
                   "1:30 safety_err_invalid_argument: argument to 'Swag.sqrt' is outside its accepted domain")
}

// One that is only known at run time stops the program, and gives what the machine computes without the check.
#test
{
    for call in ["Swag.sqrt(x)", "Swag.log(x)", "Swag.log2(x)", "Swag.log10(x)", "Swag.asin(x)", "Swag.acos(x)", "Swag.pow(x, 0.5)"]
    {
        for type in ["f32", "f64"]
        {
            let source = Format.toString("#[Swag.NoInline] func hide(x: %)->% => x\n#main { let x = hide(-3)\n discard % }", type, type, call)
            expectTrap(source.toString(), .Domain, 3, 15)
        }
    }
}

// Without the check, there is no value.
#test
{
    let source =
        """
            #[Swag.NoInline] func hide(x: f64)->f64 => x
            #[Swag.Safety(.Math, false)]
            #main { let r = Swag.sqrt(hide(-1))
             Swag.print(r == r, Swag.sqrt(hide(4)), Swag.asin(hide(1)) > 1.5, Swag.log(hide(1))) }
            """
    expectOutput(source, "false2.0true0.0")
}

// An overload that keeps the default of a parameter is compared with another one.
#test
{
    let source =
        """
            func f(x: s32, k = 7)->s32 => x + k
            func f(x: string)->u64 => x.count
            #main { Swag.print(f(1), f("ab"), f(1, 2)) }
            """
    expectOutput(source, "823")
}

// `null` in an `any` is a value of every pointer type that accepts it.
#test
{
    let source =
        """
            func f(values: ...)->bool
            {
             let p = assume cast(maybe *void, values[0])
             let q = assume cast(maybe *s32, values[0])
             return p == null and q == null }
            #main { const V = #run f(null)
             Swag.print(V, f(null)) }
            """
    expectOutput(source, "truetrue")
}

// `is` asks for the type the value was stored with, which is that of `null`.
#test
{
    expectOutput("func f(values: ...)->bool => values[0] is maybe *s32\n#main { Swag.print(f(null)) }", "false")
}

// `#static switch` tells apart types of any kind, and a type from the one that accepts null.
#test
{
    let source =
        """
            struct S { n: u64 }
            struct T { s: u64 }
            func name!{V}()->string
            {
                #static switch V
                {
                case bool:   return "bool "
                case S:      return "S "
                case string: return "string "
                case T:      return "T "
                default:     return "other "
                }
            }
            func isText!{V}()->bool
            {
                switch V
                {
                case string: return true
                default:     return false
                }
            }
            #main
            {
                Swag.print(name!{bool}(), name!{S}(), name!{string}(), name!{T}(), name!{maybe string}(), name!{u8}())
                Swag.print(isText!{string}(), isText!{S}(), maybe string == string)
            }
            """
    expectOutput(source, "bool S string T other other truefalsetrue")
}

// The type of a value that can be null is compared without a check.
#test
{
    let source =
        """
            struct A { x: s32 }
            interface I { mtd g()->s32 }
            impl I for A { mtd impl g()->s32 => 1 }
            #[Swag.NoInline]
            func ofAny(o: maybe any)->bool => Swag.kindOf(o) == A
            #[Swag.NoInline]
            func ofInterface(o: maybe I)->bool => A != (Swag.kindOf(o))
            #[Swag.NoInline]
            func ofBoth(o, p: maybe any)->bool => Swag.kindOf(o) == Swag.kindOf(p)

            #main
            {
                let a = A{1}
                Swag.print(ofAny(a), ofAny(null), ofInterface(null), ofBoth(a, null), ofBoth(null, null), ofBoth(a, a), "\\n")
            }
            """
    expectOutput(source, "truefalsetruefalsetruetrue\n")
}

// A struct without fields has one byte, so that two of them have two addresses.
#test
{
    let source =
        #raw """
            struct Empty {}
            struct Holder { a: Empty, b: u8 }
            struct Middle { a: u32, b: Empty, c: Empty }
            struct Lent { using a: Empty }
            struct Generic!{T} {}
            func size!{T}()->u64 => #sizeof(T)
            #main
            {
            let info = cast(*const Swag.TypeInfoStruct, #typeof(Empty))
            Swag.print(#sizeof(Empty), size!{Empty}(), info.sizeof, #alignof(Empty), " ")
            Swag.print(#sizeof(Holder), #offsetof(Holder.b), #sizeof(#type [3] Empty), " ")
            Swag.print(#sizeof(Middle), #offsetof(Middle.b), #offsetof(Middle.c), " ", #sizeof(Lent), #sizeof(Generic!{u32}))
            }
            """
    expectOutput(source, "1111 213 845 11")
}
