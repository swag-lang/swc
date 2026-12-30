#global #[Swag.StrictSafety]
#global private

/**
# Function Overloading
Swag allows multiple functions to share the same name when their parameter signatures differ.
This feature, called *function overloading*, enables writing concise and intuitive APIs.
The compiler chooses the correct overload from the call arguments.
*/

#[Swag.ConstExpr]
{
    // Overload: two parameters
    func sum(x, y: s32) => x + y

    // Overload: three parameters
    func sum(x, y, z: s32) => x + y + z
}

/**
The compiler chooses the correct overload based on the number and types of arguments.
This allows calling `sum` naturally for different scenarios.
*/

#assert(sum(1, 2) == 3)        // Calls the two-parameter version
#assert(sum(1, 2, 3) == 6)     // Calls the three-parameter version

/**
## Choosing Among Several Candidates

When more than one overload accepts the arguments, they are compared one argument at a time: an
argument that keeps its type fits a parameter more directly than one that is converted. A function
wins only when it takes every argument at least as directly as each other candidate, and one of them
more directly. When two functions each take a different argument more directly, the call is
ambiguous. Neither the order of the arguments nor that of the declarations decides.

When the arguments tell nothing apart, the function that needs no default value wins, then the one
that is not generic, then, for a call written on a value, the method.
*/

#[Swag.ConstExpr]
{
    func pick(a: s64, b: s32)->s32
    {
        discard a
        discard b
        return 1
    }

    func pick(a: s32, b: s64)->s32
    {
        discard a
        discard b
        return 2
    }
}

#assert(pick(1_s64, 2_s32) == 1)           // Both arguments keep their type with the first one.
#assert(pick(b: 1_s64, a: 2_s32) == 2)     // Named arguments are compared with their parameter.

/**
With two 's32' values, `pick` is ambiguous: the first function takes 'b' as it is, the second one 'a'.
A 'cast' says which one is meant, and so does a third function that takes both arguments as they are.

Values already have a type when they are compared. A constant such as 'const Tolerance = 0.001' is an
'f64', so `Math.isEqualEpsilon(x, y, Tolerance)` with two 'f32' values is ambiguous: declare the
constant with the type it is meant for, or cast it.
*/

#[Swag.ConstExpr]
{
    func pick(a, b: s32)->s32
    {
        discard a
        discard b
        return 3
    }
}

#assert(pick(1_s32, 2_s32) == 3)
