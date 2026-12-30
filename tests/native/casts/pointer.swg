#global private

#test
{
    var ax: s32  = 42
    var x:  *s32 = ref ax

    var y0 = cast(*const s32, x)
    #assert(#typeof(y0) == *const s32)
    var x1 = cast #unconst (*s32, y0)
    #assert(#typeof(x1) == *s32)
    Swag.require(y0 == x)
    Swag.require(x1 == x)
    Swag.require(deref x1 == 42)
}

#test
{
    var ax: s32  = 7
    var x:  *s32 = ref ax
    var b        = cast([*] s32, x)

    var v: *s32 = b
    #assert(#typeof(v) == *s32)

    var v2 = cast(*s32, b)
    #assert(#typeof(v2) == *s32)

    Swag.require(v == x)
    Swag.require(v2 == x)
}

#test
{
    var ax: s32  = 9
    var x:  *s32 = ref ax
    var b        = cast([*] s32, x)

    var v: *s32 = b
    #assert(#typeof(v) == *s32)

    var v2 = cast(*s32, b)
    #assert(#typeof(v2) == *s32)

    var b3 = cast([*] s32, x)
    #assert(#typeof(b3) == #type [*] s32)
    Swag.require(v == x)
    Swag.require(v2 == x)
    Swag.require(b3 == x)
}

#test
{
    var ax: s32  = 1
    var x:  *s32 = ref ax
    var y        = cast(*u8, x)
    #assert(#typeof(y) == *u8)
    Swag.require(y == cast(*u8, x))
}

#test
{
    var ax: s32        = 2
    var x:  *const s32 = ref ax
    var y              = cast #unconst (*u8, x)
    #assert(#typeof(y) == *u8)
    Swag.require(y == cast #unconst (*u8, x))
}

#test
{
    var ax: s32 = 3
    var x       = cast([*] s32, ref ax)
    var y       = cast([*] u8, x)
    #assert(#typeof(y) == #type [*] u8)
    Swag.require(y == cast([*] u8, x))
}

#test
{
    var ax: s32  = 4
    var x:  *s32 = ref ax
    var y        = cast([*] u8, x)
    #assert(#typeof(y) == #type [*] u8)

    var x1: u64 = 0x1000
    var v1      = cast(*void, x1)

    var x2: u32
    Swag.require(y == cast([*] u8, x))
    Swag.require(v1 != null)
    Swag.require(x2 == 0)
}

#test
{
    var ax: s32        = 5
    var x:  *const s32 = ref ax
    var y              = cast(*const u8, x)
    #assert(#typeof(y) == *const u8)
    Swag.require(y == cast(*const u8, x))
}

#test
{
    var ax: s32        = 6
    var x:  *const s32 = ref ax
    var y              = cast(*const void, x)
    #assert(#typeof(y) == *const void)
    Swag.require(y == cast(*const void, x))
}

#test
{
    var ax: s32 = 8
    var x       = cast([*] const s32, ref ax)
    var y       = cast([*] const u8, x)
    #assert(#typeof(y) == #type [*] const u8)
    Swag.require(y == cast([*] const u8, x))
}

#[Swag.Strict]
alias StrictHandle = maybe *const void

struct PointerConstCastBox
{
    value: s32
}

#test
{
    var handle: StrictHandle = null
    Swag.require(handle == null)
}

#test
{
    let text = "hello"
    let ptr  = cast([*] const u8, text)
    Swag.require(ptr == text.buffer)
    Swag.require(ptr[0] == 'h')
}

#test
{
    const data: [2] u8 = [11_u8, 13_u8]
    let ptr = cast([*] const u8, data)
    #assert(#typeof(ptr) == #type [*] const u8)
    Swag.require(ptr[0] == 11_u8)
    Swag.require(ptr[1] == 13_u8)
}

#test
{
    const value: PointerConstCastBox = PointerConstCastBox{value: 123}
    let ptr = cast(*const PointerConstCastBox, value)
    #assert(#typeof(ptr) == *const PointerConstCastBox)
    Swag.require(ptr.value == 123)
}
