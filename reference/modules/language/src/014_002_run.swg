#global #[Swag.StrictSafety]
#global private

/**
# Forced Compile-Time Execution with '#run'

The '#run' directive allows any function to execute at compile time, even if
it’s not marked with '#[Swag.ConstExpr]'. This means you can trigger compile-time
execution of regular, external, or system functions as part of your program.
*/

// Regular runtime function
func isThisRelease() => true

// Forcing compile-time evaluation with '#run'
#static if #run isThisRelease() == false
{
    #error("this should not be called!")
}

/**
Any function — including system or user-defined ones — can be executed
at compile time using '#run'.
*/

// Example: sum without 'ConstExpr'
func sum(values: s32...)->s32
{
    var result = 0_s32
    for v in values
    {
        result += v
    }

    return result
}

// Force execution at compile time
const SumValue = #run sum(1, 2, 3, 4) + 10
#assert(SumValue == 20)

/**
# The '#run' Block

'#run' blocks execute arbitrary logic at compile time. They are useful for
initializing globals or precomputing data before runtime.

When a '#run' block writes a global declared with its normal safe default, the
compiler promotes that global to emitted initialized storage automatically. The
computed bytes therefore survive into the native artifact without requiring a
special initializer in source. The array below uses `tls` so each thread has its
own copy.

The '#run' blocks of one file run in the order they are written. Files have no
order, so a '#run' block cannot change a global of its module that a '#run'
block of another file uses. Keep those blocks in one file, or give the variable
one writer.
*/

// Thread-local array initialized at compile time
tls var G: [5] f32

#run
{
    var value = 1_f32
    for i in G.count
    {
        G[i]  = value
        value *= 2
    }
}

// Validate precomputed results
#test
{
    Swag.require(G[0] == 1)
    Swag.require(G[1] == 2)
    Swag.require(G[2] == 4)
    Swag.require(G[3] == 8)
    Swag.require(G[4] == 16)
}

/**
Swag can act like a scripting language: if a project only contains '#run'
blocks, it behaves like a compile-time script.
*/

/**
# The '#run' Expression

A '#run' used as an expression computes a value. A block expression gets its
result from its 'return' statements. Each evaluation gets its own view of the
program's data. It can change that data while it runs, and only its result is
kept. Its changes to globals do not carry into other evaluations or the emitted program.
Use a file-scope '#run' block to initialize globals in the emitted program.
*/
#test
{
    const Value = #run
    {
        var result: f32
        for _ in 10
        {
            result += 1
        }

        return result
    }

    #assert(Value == 10.0)
}

/**
Example: initializing a static array at compile time.
*/
#test
{
    const N = 4
    const PowerOfTwo: [N] s32 = #run
    {
        var arr: [N] s32
        for i in arr.count
        {
            arr[i] = 1 << cast(u32, i)
        }

        return arr
    }

    #assert(PowerOfTwo[0] == 1)
    #assert(PowerOfTwo[1] == 2)
    #assert(PowerOfTwo[2] == 4)
    #assert(PowerOfTwo[3] == 8)
}

/**
Example: compile-time string construction.
*/
#test
{
    const MyString: string = #run
    {
        var str: [3] u8
        str[0] = 'a'
        str[1] = 'b'
        str[2] = str[1] + 1
        return cast(string, str)
    }

    #assert(MyString == "abc")
}

/**
Example: initializing a struct in a '#run' block.
*/
#test
{
    struct RGB
    {
        r, g, b: u8
    }

    const White: RGB = #run
    {
        var rgb: RGB
        rgb.r = 255
        rgb.g = rgb.r
        rgb.b = rgb.r
        return rgb
    }

    Swag.require(White.r == 255 and White.g == 255 and White.b == 255)
}

/**
> NOTE:
> Complex structs that implement 'opCount' and 'opSlice' can be converted to
> static arrays at compile time. The compiler calls 'opCount' for array size,
> 'opSlice' for initialization, and 'opDrop' after conversion if present.
>
> A native program can embed fixed-size arrays returned by '#run'. A value that
> still points into compile-time heap storage cannot be embedded directly;
> copy its needed bytes into a fixed-size array before returning from '#run'.
*/
