#global private

/**
# The '#ast' Block

The '#ast' block lets you dynamically generate and inject Swag code at compile time.
It produces a string that the compiler treats as if it were written directly in the
source. This allows for dynamic, context-dependent code generation.
*/

/**
# Basic '#ast' Usage
A '#ast' block can return a simple string expression representing Swag code.
*/
#test
{
    #ast "var x = 666"
    Swag.require(x == 666)
}

/**
Written as a call, '#ast' takes the parts of the source and writes them one after
the other, each shown the way a constant prints.
*/
#test
{
    const Value = 666
    #ast("var y = ", Value)
    Swag.require(y == 666)
}

/**
# Returning Source from '#ast'
A '#ast' block can include logic and must return a string to compile.
*/
#test
{
    var cpt = 2
    #ast
    {
        const INC = 5
        return #stringof("cpt += ", INC)
    }

    Swag.require(cpt == 7)
}

/**
# Generating Structs and Enums
You can use '#ast' inside struct or enum definitions to generate members dynamically.
*/
#test
{
    struct MyStruct
    {
        #ast
        {
            return "x, y: s32 = 666"
        }
    }

    let v: MyStruct
    Swag.require(v.x == 666)
    Swag.require(v.y == 666)
}

/**
# Generating Generic Code
'#ast' works with generics for flexible and reusable code generation.
*/
#test
{
    struct MyStruct!{T}
    {
        #ast
        {
            return #stringof("x, y: ", #typeof(T).name)
        }

        z: maybe string
    }

    let v: MyStruct!{bool}
    #assert(#typeof(v.x) == bool)
    #assert(#typeof(v.y) == bool)
    #assert(#typeof(v.z) == maybe string)

    let v1: MyStruct!{f64}
    #assert(#typeof(v1.x) == f64)
    #assert(#typeof(v1.y) == f64)
    #assert(#typeof(v1.z) == maybe string)
}

/**
# Constructing Strings in '#ast'
'#ast' must return a string. You can construct it dynamically, e.g. by using a buffer.
*/
#test
{
    #[Swag.Compiler]
    func append(buf: [*] u8, start: s32, val: string)->s32
    {
        Swag.memcpy(buf + start, val.buffer, cast(u64, val.count))
        return start + cast(s32, val.count)
    }

    struct Vector3
    {
        #ast
        {
            var buf: [256] u8
            var len = 0
            len = append(buf, len, "x: f32 = 1\n")
            len = append(buf, len, "y: f32 = 2\n")
            len = append(buf, len, "z: f32 = 3\n")
            return cast(string, Swag.makeSlice(ref buf[0], cast(u64, len)))
        }
    }

    let v: Vector3
    Swag.require(v.x == 1)
    Swag.require(v.y == 2)
    Swag.require(v.z == 3)
}

/**
# Real-World Example
Example from Core — dynamically generates a struct with all fields of another
struct replaced by bools.

```swag
struct IsSet!{T}
{
    #ast
    {
        var str = StrConv.StringBuilder{}
        let typeof = #typeof(T)
        for f in typeof.fields:
            str.appendFormat("%: bool\n", f.name)
        return str.toString()
    }
}
```

*/

/**

# '#ast' at Global Scope

'#ast' can generate global declarations dynamically as well.
*/
#ast
{
    const value = 666
    return #stringof("const myGeneratedConst = ", value)
}

#assert(myGeneratedConst == 666)
