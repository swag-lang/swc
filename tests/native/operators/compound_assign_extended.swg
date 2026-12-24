#global private

// Compound assignment on array elements
#test
{
    var arr: [5] s32 = [1, 2, 3, 4, 5]
    arr[0] += 10
    arr[1] -= 1
    arr[2] *= 3
    arr[3] /= 2
    arr[4] %= 3
    Swag.require(arr[0] == 11)
    Swag.require(arr[1] == 1)
    Swag.require(arr[2] == 9)
    Swag.require(arr[3] == 2)
    Swag.require(arr[4] == 2)
}

// Compound assignment on array elements - bitwise
#test
{
    var arr: [3] u32 = [0xFF_u32, 0x0F_u32, 0x01_u32]
    arr[0] &= 0x0F_u32
    arr[1] |= 0xF0_u32
    arr[2] ^= 0x03_u32
    Swag.require(arr[0] == 0x0F_u32)
    Swag.require(arr[1] == 0xFF_u32)
    Swag.require(arr[2] == 0x02_u32)
}

// Compound assignment in a loop
#test
{
    var total: s32 = 0
    for i in 10
    {
        total += cast(s32, i)
    }
    Swag.require(total == 45)
}

// Compound multiply in loop (factorial)
#test
{
    var result: s64 = 1
    for i in 1 to 10
    {
        result *= cast(s64, i)
    }
    Swag.require(result == 3628800)     // 10!
}

// Chained compound assignments on same variable
#test
{
    var x: s32 = 1
    x += 1     // 2
    x *= 3     // 6
    x -= 1     // 5
    x += 5     // 10
    x /= 2     // 5
    Swag.require(x == 5)
}

// Compound shift on u64
#test
{
    var a: u64 = 1_u64
    a <<= 32
    Swag.require(a == 0x0000_0001_0000_0000_u64)
    a >>= 16
    Swag.require(a == 0x0000_0000_0001_0000_u64)
}

// Compound assignment with f32
#test
{
    var f: f32 = 1.0_f32
    f += 0.5_f32
    Swag.require(f == 1.5_f32)
    f *= 4.0_f32
    Swag.require(f == 6.0_f32)
    f -= 1.0_f32
    Swag.require(f == 5.0_f32)
    f /= 2.5_f32
    Swag.require(f == 2.0_f32)
}

// XOR swap pattern
#test
{
    var a: u32 = 42
    var b: u32 = 99
    a ^= b
    b ^= a
    a ^= b
    Swag.require(a == 99)
    Swag.require(b == 42)
}

// XOR swap with u64
#test
{
    var a: u64 = 0xDEAD_BEEF_u64
    var b: u64 = 0xCAFE_BABE_u64
    a ^= b
    b ^= a
    a ^= b
    Swag.require(a == 0xCAFE_BABE_u64)
    Swag.require(b == 0xDEAD_BEEF_u64)
}

// Compound assignment through pointer
#test
{
    var x: s32 = 10
    var p      = ref x
    deref p += 5
    Swag.require(x == 15)
    deref p *= 2
    Swag.require(x == 30)
}

// Compound modulo
#test
{
    var x: s32 = 100
    x %= 30
    Swag.require(x == 10)
    x %= 7
    Swag.require(x == 3)
}

// All compound bitwise on same variable
#test
{
    var x: u32 = 0xFF_u32
    x &= 0x3F_u32     // 0x3F
    x |= 0x80_u32     // 0xBF
    x ^= 0x0F_u32     // 0xB0
    x <<= 4           // 0xB00
    x >>= 8           // 0x0B
    Swag.require(x == 0x0B_u32)
}
