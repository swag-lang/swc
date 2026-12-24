#global private     //

// null pointer literal
#test
{
    var p: maybe *s32 = null
    #assert(#typeof(p) == maybe *s32)
    Swag.require(p == null)
    Swag.require(not p)
}

// null assignment and comparison
#test
{
    var v: s32        = 42
    var p: maybe *s32 = ref v

    Swag.require(p != null)
    p = null
    Swag.require(p == null)
}

// null for different pointer types
#test
{
    var a: maybe *u8   = null
    var b: maybe *f64  = null
    var c: maybe *void = null
    Swag.require(a == null)
    Swag.require(b == null)
    Swag.require(c == null)
}

// null optional-style: pointer used as bool
#test
{
    var p: maybe *s32 = null
    Swag.require(not p)

    var v: s32 = 7
    p = ref v
    Swag.require(p != null)
}

// Default-initialized scalars can be assigned normally before use.
#test
{
    var a: s32
    a = 42
    Swag.require(a == 42)
}

#test
{
    var a: u64
    a = 0xDEAD_BEEF_u64
    Swag.require(a == 0xDEAD_BEEF_u64)
}

#test
{
    var a: f64
    a = 3.14_f64
    Swag.require(a > 3.13_f64 and a < 3.15_f64)
}

// Default-initialized pointer: assign before use.
#test
{
    var a: *s32
    var v: s32 = 99
    a = ref v
    Swag.require(deref a == 99)
}

struct Point { x: s32, y: s32 }

// Struct fields have safe defaults and can be set normally.
#test
{
    struct Vec2 { x: f32, y: f32 }

    var v: Vec2
    v.x = 1.0_f32
    v.y = 2.0_f32
    Swag.require(v.x == 1.0_f32)
    Swag.require(v.y == 2.0_f32)
}

// Array elements can be set before reading.
#test
{
    var arr: [3] s32
    arr[0] = 10
    arr[1] = 20
    arr[2] = 30
    Swag.require(arr[0] == 10)
    Swag.require(arr[1] == 20)
    Swag.require(arr[2] == 30)
}
