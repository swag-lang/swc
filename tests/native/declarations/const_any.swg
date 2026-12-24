#global private

#test
{
    const A: any = 1_s8
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == s8)
    Swag.require(assume cast(s8, A) == 1_s8)
}

#test
{
    const A: any = 2_s16
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == s16)
    Swag.require(assume cast(s16, A) == 2_s16)
}

#test
{
    const A: any = 3_s32
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == s32)
    Swag.require(assume cast(s32, A) == 3_s32)
}

#test
{
    const A: any = 4_s64
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == s64)
    Swag.require(assume cast(s64, A) == 4_s64)
}

#test
{
    const A: any = 5_u8
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == u8)
    Swag.require(assume cast(u8, A) == 5_u8)
}

#test
{
    const A: any = 6_u16
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == u16)
    Swag.require(assume cast(u16, A) == 6_u16)
}

#test
{
    const A: any = 7_u32
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == u32)
    Swag.require(assume cast(u32, A) == 7_u32)
}

#test
{
    const A: any = 8_u64
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == u64)
    Swag.require(assume cast(u64, A) == 8_u64)
}

#test
{
    const A: any = 1.5_f32
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == f32)
    Swag.require(assume cast(f32, A) == 1.5_f32)
}

#test
{
    const A: any = 2.5_f64
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == f64)
    Swag.require(assume cast(f64, A) == 2.5_f64)
}

#test
{
    const A: any = true
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == bool)
    Swag.require(assume cast(bool, A) == true)
}

#test
{
    const A: any = 'Z'
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == rune)
    Swag.require(assume cast(rune, A) == 'Z')
}

#test
{
    const A: any = "abc"
    #assert(#typeof(A) == any)
    Swag.require(Swag.kindOf(A) == string)
    Swag.require(assume cast(string, A) == "abc")
}

#test
{
    const A: maybe any = null
    #assert(#typeof(A) == maybe any)
    Swag.require(A == null)
}

#test
{
    const A: any = 10
    const B: any = 3.0
    const C: any = 0x1_0000_0000
    const D: any = 1e40
    #assert(#typeof(A) == any)
    #assert(#typeof(B) == any)
    #assert(#typeof(C) == any)
    #assert(#typeof(D) == any)
    Swag.require(Swag.kindOf(A) == s32)
    Swag.require(Swag.kindOf(B) == f32)
    Swag.require(Swag.kindOf(C) == s64)
    Swag.require(Swag.kindOf(D) == f64)
    Swag.require(assume cast(s32, A) == 10_s32)
    Swag.require(assume cast(f32, B) == 3.0_f32)
    Swag.require(assume cast(s64, C) == 4294967296_s64)
    Swag.require(assume cast (f64, D) == 1e40_f64)
}
