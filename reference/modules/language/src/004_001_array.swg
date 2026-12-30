#global #[Swag.StrictSafety]
#global private

/**
# Static Arrays in Swag

Static arrays are fixed-size arrays where the size is known at compile time.
Unlike dynamic arrays from the standard 'core' module, they cannot grow or shrink
during execution. Static arrays are ideal when size and memory usage are
deterministic.
*/

/**
# Declaring a Static Array

A static array is declared using the syntax '[N] type', where 'N' is the number
of elements. This form is used where the grammar asks for a type, such as a
variable declaration or a cast destination. Write `#type [N] T` when an
expression needs the type itself, such as `#sizeof(#type [4] s32)` or
`Array!{#type [4] s32}`. The same rule applies to `[..] T`, `[*] T` and `[?] T`.
*/
#test
{
    var array: [2] s32
    array[0] = 1
    array[1] = 2
}

/**
# Array Size and Memory

The '.count' intrinsic returns the number of elements in an array, while
'#sizeof' returns the total memory size in bytes.
*/
#test
{
    var array: [2] s32
    #assert(#typeof(array).count == 2)
    #assert(array.count == 2)
    #assert(#sizeof(array) == 2 * #sizeof(s32))
}

/**
# Obtaining the Address of an Array

The '.buffer' intrinsic retrieves the address of the first element in an array.
Use the array or a slice to index its elements with the bound still available.
*/
#test
{
    var array: [2] s32
    let ptr   = array.buffer
    let first = ref array[0]
    Swag.require(ptr == cast([*] s32, first))

    deref first = 1
    array[1]    = 2
    Swag.require(array[0] == 1)
    Swag.require(array[1] == 2)
}

/**
# Array Literals

An array literal is a list of elements enclosed in brackets '[A, B, ...]'.
An opening bracket in an expression starts this list. Index it directly as `[10, 20][1]`.
*/
#test
{
    var arr = [1, 2, 3, 4]
    #assert(arr.count == 4)
    #assert(#typeof(arr) == #type [4] s32)
    let picked = [10, 20][1]
    Swag.require(picked == 20)
}

/**
# Type Deduction in Arrays

Swag can deduce array size and element type from the initialization expression.
*/
#test
{
    var array: [?] s32 = [1, 2]
    Swag.require(array[0] == 1)
    Swag.require(array[1] == 2)
    #assert(array.count == 2)
    var array1 = ["10", "20", "30"]
    Swag.require(array1[0] == "10")
    Swag.require(array1[1] == "20")
    Swag.require(array1[2] == "30")
    #assert(array1.count == 3)
}

/**
# Default Initialization

Static arrays are automatically initialized with their element type's safe default
(0 for numbers and 'false' for booleans). An element type without a safe default,
such as a non-null pointer or string, needs a complete explicit initializer.
*/
#test
{
    var array: [2] s32
    Swag.require(array[0] == 0)
    Swag.require(array[1] == 0)
}

/**
# Initialization and Performance

Arrays whose element type has a safe default start with that value in every
element. Keep the ordinary declaration and fill elements normally; an optimization
may omit a redundant clear only when it proves complete element coverage.
*/
#test
{
    var array: [100] s32
    for i in array.count
    {
        array[i] = i
    }
}

/**
# Constant Arrays

Arrays initialized with compile-time values can be declared as 'const', making
them immutable after declaration.
*/
#test
{
    const array = [1, 2, 3, 4]
    #assert(array[0] == 1)
    #assert(array[3] == 4)
}

/**
# Type Inference from Array Literals

If no explicit type is specified, Swag infers one element type that fits every
element, following the usual promotion rules. It is not simply the type of the
first element: a later element widens the result, and an explicit suffix on the
first one does not pin it down.

An unsuffixed floating-point literal takes the type of the typed floating-point elements beside
it, as in a binary operation. Its value never widens them, even when 'f32' only holds it rounded.

```swag
let widened = [1_s32, 2.75, 3]     // a '[3] f32', not a '[3] s32'
```
*/
#test
{
    var arr = [1_f64, 2, 3, 4]
    #assert(arr.count == 4)
    #assert(#typeof(arr) == #type [4] f64)
    Swag.require(arr[3] == 4.0)

    let mixed = [0.5_f32, 0.1]
    #assert(#typeof(mixed) == #type [2] f32)
}

/**
# Multi-Dimensional Arrays

Swag supports multi-dimensional arrays using the syntax '[X, Y, Z...]', where
each number represents a dimension. The dimension list accepts a trailing comma.
*/
#test
{
    var array: [2, 2,] s32
    array[0, 0] = 1
    array[0, 1] = 2
    array[1, 0] = 3
    array[1, 1] = 4
}

/**
# C/C++ Style Nested Arrays

Nested array syntax is also accepted, similar to C/C++. A bracket indexes the dimensions
of one array, so a nested array takes one bracket per level: '[i][j]'.

> WARNING:
> The two spellings are **not** the same type. '[2, 2] s32' is one array with two
> dimensions, while '[2][2] s32' is a one-dimensional array of '[2] s32'. They do
> not convert to each other. '[i, j]' indexes only the first, and '[i][j]' indexes
> the nested one; the compiler rejects a comma list that crosses into an element array.
*/
#test
{
    var array: [2, 2] s32
    array[0, 0] = 1
    array[0, 1] = 2
    array[1, 0] = 3
    array[1, 1] = 4

    // A different type from 'array': one bracket per level.
    var array1: [2][2] s32
    array1[0][0] = 1
    array1[0][1] = 2
    array1[1][0] = 3
    array1[1][1] = 4
}

/**
# Array Size Deduction

Swag can infer the dimensions of arrays — including multi-dimensional ones —
directly from the initialization expression.
*/
#test
{
    var array  = [1, 2, 3, 4]
    var array1 = [[1, 2], [3, 4]]
    #assert(array.count == 4)
    #assert(array1.count == 2)
}

/**
# Single Value Initialization

An entire array can be initialized with a single value. This feature applies to
variables (not constants) and works for basic types such as integers, floats,
strings, booleans, and runes.
*/
#test
{
    var arr: [2, 2] bool = true
    Swag.require(arr[0, 0] == true)
    Swag.require(arr[1, 1] == true)
    var arr1: [5, 10] string = "string"
    Swag.require(arr1[0, 0] == "string")
    Swag.require(arr1[4, 9] == "string")
}
