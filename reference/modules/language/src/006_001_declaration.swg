#global #[Swag.StrictSafety]
#global private

/**
# Basic Struct Declaration

This section illustrates a basic 'struct' declaration in Swag.
Notice that the 'var' keyword is not required when declaring fields within the struct.
Each field is defined with a specific type.
*/
#test
{
    struct MyStruct
    {
        name: maybe string     // Field 'name' of type 'string'
    }

    struct MyStruct1
    {
        x:    s32          // Field 'x' of type 's32'
        y, z: s32          // Fields 'y' and 'z' of type 's32', declared together
        val:  bool         // Field 'val' of type 'bool'
        myS:  MyStruct     // Field 'myS' of type 'MyStruct', demonstrating a nested struct
    }
}

/**
# Field Separators

A line break or a comma can separate declarations in a struct.
A comma can also follow the last declaration before the closing brace.
*/
#test
{
    struct MyStruct
    {
        name: maybe string,
        val1: bool,
        const DefaultActive = true,
    }

    struct MyStruct1
    {
        x:    s32
        y, z: s32
        val:  bool
        myS:  MyStruct
    }
}

/**
# Anonymous Structs

Write 'struct { ... }' to declare an anonymous struct type. Use a brace literal such as
'{1, 2}' to initialize a value of that type.
This is particularly useful for lightweight, temporary groupings of data.
*/
#test
{
    var tuple: struct
    {
        x: f32     // Field 'x' of type 'f32'
        y: f32     // Field 'y' of type 'f32'
    }

    var tuple1: struct
    {
        x, y: f32     // Anonymous struct with fields 'x' and 'y' of type 'f32'
    }

    tuple.x = 1.0
    tuple.y = 2.0
    Swag.require(tuple.x == 1.0)
    Swag.require(tuple.y == 2.0)
    Swag.require(tuple1.x == 0 and tuple1.y == 0)
}

#test
{
    struct MyStruct
    {
        rgb: struct
        {
            x, y, z: f32     // Nested anonymous struct for RGB values
        }

        hsl: struct
        {
            h, s, l: f32     // Nested anonymous struct for HSL values
        }
    }
}

/**
# Default Field Values

Fields within a struct can be initialized with default values,
providing a convenient way to ensure fields are set to a known state.
*/
#test
{
    struct MyStruct
    {
        x: s32    = 666       // Field 'x' initialized with default value 666
        y: string = "454"     // Field 'y' initialized with default value '454'
    }

    let v = MyStruct{}     // Initializing struct with default values
    Swag.require(v.x == 666)
    Swag.require(v.y == "454")
}

/**
# Struct Initialization

Struct variables can be initialized in multiple ways, providing flexibility
in how you set up your structs. Every form initializes with '=': naming the type
in the initializer ('MyStruct{...}') or in the annotation ('let v: MyStruct = {...}')
is a matter of where the type reads best, never of syntax. Braces without a type take
it from their destination: a declared type, an assignment, a parameter or a return.

Values fill the fields in order, and 'field: value' names one. A bare identifier that names a
field stands for 'field: field'. Before the first named value, it must stand at the place of that
field: '{y, x}' is refused, because it reads as a swap. Any other bare identifier is an ordinary
positional value.
*/
#test
{
    struct MyStruct
    {
        x, y: s32 = 1     // Both 'x' and 'y' initialized to 1
    }

    // Default initialization
    let v0: MyStruct
    Swag.require(v0.x == 1)
    Swag.require(v0.y == 1)

    // Positional initialization
    let v1 = MyStruct{10, 20}
    Swag.require(v1.x == 10)
    Swag.require(v1.y == 20)

    // Named initialization
    let v2 = MyStruct{y: 20}
    Swag.require(v2.x == 1)
    Swag.require(v2.y == 20)

    // The declared type supplies the fields
    let v3: MyStruct = {10, 20}
    Swag.require(v3.x == 10)
    Swag.require(v3.y == 20)

    // Identifiers named like fields initialize those fields, at their places
    let x = 40
    let y = 30
    let v4: MyStruct = {x, y}
    Swag.require(v4.x == 40)
    Swag.require(v4.y == 30)

    // Other identifiers are positional values
    let width        = 50
    let height       = 60
    let v5: MyStruct = {width, height}
    Swag.require(v5.x == 50)
    Swag.require(v5.y == 60)
}

/**
# Const Structs

A struct can be defined as a constant, provided its values can be evaluated
at compile time. This ensures immutability throughout program execution.
*/
#test
{
    struct MyStruct
    {
        x: s32    = 666
        y: string = "454"
    }

    const X = MyStruct{50, "value"}

    #assert(X.x == 50)     // Compile-time assertion
    #assert(X.y == "value")
}

/**
# Structs as Function Arguments

Functions take a struct argument as an immutable **value**: the callee cannot
write through the parameter, and nothing else may change the caller's struct
while the call runs. The compiler relies on that. It passes the struct's address
rather than copying it, at zero copy cost, and it may read each field once and
keep the value across stores and calls. The code behaves as if a private copy
had been made, and a program that changes the caller's struct during the call,
through another pointer or from another thread, has no reliable image of it.

To let a function modify the caller's struct, pass its address explicitly
through a pointer parameter ('*Struct3'). A pointer is also what a function
takes when it must watch an object that changes while it runs, such as a thread
body polling its stop flag: a read through a pointer sees the live storage, and
a value another thread publishes is read with 'Swag.atomicLoad' or an atomic type.
*/

struct Struct3
{
    x, y, z: s32 = 666
}

func toto(v: Struct3)
{
    Swag.assert(v.x == 5)
    Swag.assert(v.y == 5)
    Swag.assert(v.z == 666)
}

func titi(v: Struct3)
{
    Swag.assert(v.x == 5)
    Swag.assert(v.y == 666)
}

#test
{
    // Calling with explicit values
    toto(Struct3{5, 5, 666})

    // The parameter type supplies the fields
    toto({5, 5, 666})
    toto({z: 666, y: 5, x: 5})

    // Partial initialization
    titi({5})
    titi({5, 666})

    // Named field initialization
    titi({x: 5, z: 5})
}
