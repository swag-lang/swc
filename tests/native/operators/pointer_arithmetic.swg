#global private

#[Swag.Strict]
alias PointerArithmeticStrictS32Ptr = [*] s32

#[Swag.Strict]
alias PointerArithmeticStrictU8Ptr  = [*] u8

#[Swag.Strict]
alias PointerArithmeticStrictU8     = u8

#test
{
    var x0: s32
    var p:  [*]s32 = cast([*]s32, ref x0)

    var off1: u8 = 1

    let a = p + 1
    #assert(#typeof(a) == #type [*]s32)

    let a2 = p + off1
    #assert(#typeof(a2) == #type [*]s32)

    let b = 1 + p
    #assert(#typeof(b) == #type [*]s32)

    let b2 = off1 + p
    #assert(#typeof(b2) == #type [*]s32)

    let c = p - 1
    #assert(#typeof(c) == #type [*]s32)

    let c2 = p - off1
    #assert(#typeof(c2) == #type [*]s32)
    Swag.require((a - p) == 1)
    Swag.require((a2 - p) == 1)
    Swag.require((b - p) == 1)
    Swag.require((b2 - p) == 1)
    Swag.require((p - c) == 1)
    Swag.require((p - c2) == 1)
}

#assert(#typeof(cast(maybe [*] s32, null) - cast(maybe [*] s32, null)) == s64)

#test
{
    var data: [5] s32 = [10, 20, 30, 40, 50]
    let base = cast([*] s32, ref data[0])
    let p2   = base + 2
    let p4   = 4 + base
    let p1   = p4 - 3

    Swag.require(deref p2 == 30)
    Swag.require(deref p4 == 50)
    Swag.require(deref p1 == 20)
    Swag.require((p4 - base) == 4)
    Swag.require((p2 - p1) == 1)
}

#test
{
    var data: [4] u8 = [0, 1, 2, 3]
    var ptr = cast([*] u8, ref data[0])
    ptr += 1_u8
    Swag.require(ptr[0] == 1_u8)
    Swag.require(ptr[1] == 2_u8)
    ptr -= 1
    Swag.require(ptr[3] == 3_u8)
}

#test
{
    var data: [5] s32 = [10, 20, 30, 40, 50]
    let base = cast(PointerArithmeticStrictS32Ptr, ref data[0])
    let p2   = base + 2
    let p4   = 4 + base
    let p1   = p4 - 3

    Swag.require(deref cast(*const s32, p2) == 30)
    Swag.require(deref cast(*const s32, p4) == 50)
    Swag.require(deref cast(*const s32, p1) == 20)
    Swag.require((p4 - base) == 4)
    Swag.require((p2 - p1) == 1)
}

#test
{
    var data: [4] u8 = [0, 1, 2, 3]
    var ptr = cast(PointerArithmeticStrictU8Ptr, ref data[0])
    ptr += 1_u8
    Swag.require(cast([*] u8, ptr)[0] == 1_u8)
    Swag.require(cast([*] u8, ptr)[1] == 2_u8)
    ptr -= 1
    Swag.require(cast([*] u8, ptr)[3] == 3_u8)
}

#test
{
    var data: [256] u8
    data[255] = 42
    var ptr    = cast([*] u8, ref data[0])
    let offset = cast(PointerArithmeticStrictU8, 255)
    ptr += offset
    Swag.require(deref ptr == 42)
    ptr -= offset
    Swag.require(ptr[255] == 42)
}
