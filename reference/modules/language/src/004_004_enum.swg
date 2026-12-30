#global #[Swag.StrictSafety]
#global private

/**
# Enums in Swag

Enums define a set of named constant values. Unlike C/C++, Swag allows enum values to end with `;`, `,`, or simply a new line.
*/
#test
{
    enum Values0 { A, B }
    enum Values1 { A, B }
    enum Values2 { A, B }
    enum Values3 { A, B }
}

/**
# Enum Underlying Type

By default, enums use the `s32` type for storage.
*/

#test
{
    enum Values { A, B }
    let type = #typeof(Values)
    Swag.require(type.rawType == s32)
    #assert(#typeof(Values) == Values)
}

/**
# Custom Enum Underlying Type

A custom base type can be specified after the enum name.
*/

#test
{
    enum Values1: s64
    {
        A
        B
        C
    }

    #assert(#typeof(Values1).rawType == s64)
    #assert(#typeof(Values1.A) == Values1)
}

/**
# Default and Custom Enum Values

Without explicit values, enums start at 0 and increment by 1.
*/
#test
{
    enum Value: s64 { A, B, C }
    #assert(Value.A == 0)
    #assert(Value.B == 1)
    #assert(Value.C == 2)
}

/**
# Default Value of an Enum

A variable or a field of an enum type that is given no value holds zero. When no member of the enum is worth zero, it holds the
first member: an enum holds only the values that its members have. Flags and open enums can hold any number, so theirs is zero.
*/
#test
{
    enum Light: u8 { Red = 1, Amber, Green }
    struct Signal { light: Light }

    var light:  Light
    var signal: Signal
    var row:    [4] Light
    Swag.require(light == .Red)
    Swag.require(signal.light == .Red)
    Swag.require(row[3] == .Red)
}

/**
Custom values can be assigned manually.
*/
#test
{
    enum Value: s64 { A = 10, B = 20, C = 30 }
    #assert(Value.A == 10)
    #assert(Value.B == 20)
    #assert(Value.C == 30)
}

/**
# Incremental Enum Values

After a custom value, following values auto-increment.
*/
#test
{
    enum Value: u32
    {
        A = 10
        B
        C
    }

    #assert(Value.A == 10)
    #assert(Value.B == 11)
    #assert(Value.C == 12)
}

/**
# Non-Integer Enum Values

Non-integer enums require explicit assignments.
*/

#test
{
    enum Value1: string { A = "string 1", B = "string 2", C = "string 3" }
    #assert(Value1.A == "string 1")

    enum Value2: f32
    {
        A = 1.0
        B = 3.14
        C = 6.0
    }

    #assert(Swag.abs(cast(f32, Value2.B) - 3.14) < 0.001)
}

/**
# Counting Enum Values

`.count` returns the number of enum members.
*/
#test
{
    enum Value: string
    {
        A = "1"
        B = "2"
        C = "3"
    }

    Swag.require(Value.count == 3)
}

/**
# Using `using` with Enums

`using` allows direct access to enum values without prefixing with the enum name.
*/
#test
{
    enum Value { A, B, C }
    using Value

    Swag.require(A == 0)
    Swag.require(B == 1)
    Swag.require(Value.C == 2)
}

/**
# Enums as Flags

With `#[Swag.EnumFlags]`, enum values represent bit flags. They should use unsigned integer types.
*/
#test
{
    #[Swag.EnumFlags]
    enum MyFlags: u8 { A, B, C, D }

    #assert(MyFlags.A == 0b00000001)
    #assert(MyFlags.B == 0b00000010)
    #assert(MyFlags.C == 0b00000100)

    let value = MyFlags.B | MyFlags.C
    Swag.require(value == 0b00000110)
}

/**
# Enums with Arrays

Enums can store array constants.
*/
#test
{
    enum Value: [2] const s32 { A = [1, 2], B = [10, 20] }
    #assert(#typeof(Value).rawType == #type [2] const s32)
}

/**
# Enums with Slices

Enums can also store slices.
*/
#test
{
    enum Value: [..] const s32 { A = [1, 2], B = [10, 20, 30] }
    let a = cast([..] const s32, Value.A)
    let b = cast([..] const s32, Value.B)
    #assert(a.count == 2)
    #assert(b.count == 3)
    Swag.require(b[2] == 30)
}

/**
# Enum-indexed Arrays

An enum can define the index domain of an array. Its values must be unique integers
forming the contiguous range from zero to the last value.
*/
#test
{
    enum MyIndex { First, Second, Third }

    const Array: [MyIndex] s32 = [0, 1, 2]
    const Valu = Array[MyIndex.First]
    Swag.require(Valu == 0)

    var index = MyIndex.Third
    Swag.require(Array[index] == 2)
}

/**
# Specific Enum Attributes

`#[Swag.NoDuplicate]` prevents duplicate values.
*/
#test
{
    #[Swag.NoDuplicate]
    enum MyEnum { Val0 = 0 }
}

/**
# Enum Type Inference

Swag infers enum types automatically in assignments and expressions.
*/

#test
{
    enum Values { A, B }
    let x: Values = Values.A
    let y: Values = .A
    Swag.require(x == y)
}

/**
# Type Inference in `switch`

Enum types are inferred inside `switch` statements. A case value uses the same
auto-scope syntax as any other inferred enum value: keep the leading dot.
The bare form `case A` does not implicitly enter the enum scope.
*/
#test
{
    enum Values { A, B }
    let x = Values.A

    switch x
    {
    case .A: break
    case .B: break
    }
}

/**
# Simplified Enum Syntax

You can omit the enum name when the type is already known.
*/
#test
{
    enum Values { A, B }
    let x = Values.A
    Swag.require(x == .A)
}

/**
# Simplified Enum Syntax in a Conditional

When nothing else says which type is expected, the second branch of a conditional takes the
enum of the first one.
*/
#test
{
    enum Values { A, B }
    let pickFirst = true
    let x         = pickFirst ? Values.A : .B
    Swag.require(x == .A)
}

/**
# Simplified Enum Flags Syntax

This works with flags too.
*/
#test
{
    #[Swag.EnumFlags]
    enum Values { A, B }

    let x = Values.A | Values.B
    Swag.require((x & .A) and (x & .B))
}

/**
# Simplified Enum Syntax in Functions
*/
#test
{
    enum Values { A, B }
    func toto(v1, v2: Values) => Swag.require(v1 == .A and v2 == .B)
    toto(.A, .B)
}

/**
# Iterating Over Enum Values

You can loop over the number of enum values with `for`, or iterate the values themselves by binding a name.
*/
#test
{
    enum RGB { R, G, B }
    var cpt = 0
    for _ in RGB
    {
        cpt += 1
    }

    Swag.require(cpt == 3)
}

/**
Binding a name offers a structured way to iterate and handle specific values.
*/
#test
{
    enum RGB { R, G, B }
    for val in RGB
    {
        switch val
        {
        case .R: break
        case .G: break
        case .B: break
        default: Swag.require(false)
        }
    }
}
