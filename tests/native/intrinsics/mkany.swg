#global private

struct MkanyPair
{
    a: s32
    b: s32
}

enum MkanyKind: u16
{
    A = 3
    B = 9
}

#[Swag.Strict]
alias MkanyStrictS32Ptr   = *s32

#[Swag.Strict]
alias MkanyStrictVoidPtr  = *void

#[Swag.Strict]
alias MkanyStrictS32      = s32

#[Swag.Strict]
alias MkanyStrictTypeInfo = typeinfo

#test
{
    var x: s32 = 42
    let a: any = Swag.makeAny(ref x, s32)
    let p      = cast(*s32, a.buffer)

    Swag.require(Swag.kindOf(a) == s32)
    Swag.require(deref p == 42)
}

#test
{
    var x: s32 = 123
    var y: s32 = 7
    var a: any = Swag.makeAny(ref x, s32)
    var b: any = Swag.makeAny(ref y, s32)
    b = a
    let p = cast(*s32, b.buffer)

    Swag.require(deref p == 123)
}

#test
{
    var p: MkanyPair = MkanyPair{a: 11, b: 31}
    let a: any       = Swag.makeAny(ref p, MkanyPair)
    p.b = 10
    let data  = cast(*MkanyPair, a.buffer)
    let value = deref data

    Swag.require(Swag.kindOf(a) == MkanyPair)
    Swag.require(value.a == 11)
    Swag.require(value.b == 10)
}

#test
{
    var arr: [6] s32 = [1, 2, 3, 4, 5, 6]
    let ptr          = cast(*[6] s32, ref arr)
    let a:   any     = Swag.makeAny(ptr, #type [6] s32)
    let p            = cast(*[6] s32, a.buffer)
    let value        = deref p
    var acc: s32     = 0
    for v, i in value
    {
        acc += v * cast(s32, (i + 1))
    }

    Swag.require(acc == 91)
}

#test
{
    var x: s32 = 55
    let ptr    = cast([*] void, ref x)
    let a: any = Swag.makeAny(ptr, s32)
    let p      = cast(*s32, a.buffer)

    Swag.require(Swag.kindOf(a) == s32)
    Swag.require(deref p == 55)
}

#test
{
    var k: MkanyKind = MkanyKind.B
    let a: any       = Swag.makeAny(ref k, MkanyKind)
    let p            = cast(*MkanyKind, a.buffer)

    Swag.require(Swag.kindOf(a) == MkanyKind)
    Swag.require(deref p == MkanyKind.B)
}

#test
{
    var s0: s64 = 10
    var s1: s64 = 20
    var s2: s64 = 30
    var s3: s64 = 40
    var a:  any = Swag.makeAny(ref s0, s64)
    var b:  any = Swag.makeAny(ref s1, s64)
    var c:  any = Swag.makeAny(ref s2, s64)
    var d:  any = Swag.makeAny(ref s3, s64)

    b = a
    c = b
    d = c
    a = Swag.makeAny(ref s3, s64)
    b = Swag.makeAny(ref s2, s64)
    c = Swag.makeAny(ref s1, s64)
    d = Swag.makeAny(ref s0, s64)

    let p0 = cast(*s64, a.buffer)
    let p1 = cast(*s64, b.buffer)
    let p2 = cast(*s64, c.buffer)
    let p3 = cast(*s64, d.buffer)

    Swag.require(cast(u64, (deref p0 + deref p1 + deref p2 + deref p3)) == 100_u64)
}

#test
{
    var b:  bool = true
    var r:  rune = 'A'
    let ab: any  = Swag.makeAny(ref b, bool)
    let ar: any  = Swag.makeAny(ref r, rune)
    let pb       = cast(*bool, ab.buffer)
    let pr       = cast(*rune, ar.buffer)

    Swag.require(cast(s32, deref pb) + cast(s32, deref pr) == 66)
}

#test
{
    var boxed: any
    var value: s64 = 9000
    boxed = Swag.makeAny(ref value, s64)
    let p = cast(*s64, boxed.buffer)

    Swag.require(Swag.kindOf(boxed) == s64)
    Swag.require(deref p == 9000)
}

#test
{
    var text:  string = "alpha"
    let boxed: any    = Swag.makeAny(ref text, string)
    let ptr           = cast(*string, boxed.buffer)

    text = "beta"

    Swag.require(Swag.kindOf(boxed) == string)
    Swag.require(deref ptr == "beta")
    Swag.require((deref ptr).count == 4)
    Swag.require(assume cast(string, boxed) == "beta")
}

func mkanyCastStringFromAny(value: any)->string
{
    let reboxed: any = Swag.makeAny(value.buffer, Swag.kindOf(value))
    return assume cast(string, reboxed)
}

func mkanyStringBytesLen(bytes: maybe [..] const u8)->u64
{
    return bytes.count
}

func mkanyCastStringToBytesFromAny(value: any)->u64
{
    let reboxed: any = Swag.makeAny(value.buffer, Swag.kindOf(value))
    return mkanyStringBytesLen(assume cast(string, reboxed))
}

#test
{
    Swag.require(mkanyCastStringFromAny("gamma") == "gamma")
    Swag.require(mkanyCastStringToBytesFromAny("delta") == 5)
}

#test
{
    var buffer: [4] s32  = [3, 6, 9, 12]
    var values: [..] s32 = buffer
    let boxed:  any      = Swag.makeAny(ref values, #type [..] s32)
    let ptr              = cast(*[..] s32, boxed.buffer)

    values[1] = 77
    values    = buffer[1 to 3]

    Swag.require(Swag.kindOf(boxed) == #type [..] s32)
    Swag.require((deref ptr).count == 3)
    Swag.require((deref ptr)[0] == 77)
    Swag.require((deref ptr)[2] == 12)
}

#test
{
    var x:     s32 = 314
    let ptr        = cast(MkanyStrictS32Ptr, ref x)
    let boxed: any = Swag.makeAny(ptr, s32)
    let data       = cast(*s32, boxed.buffer)

    Swag.require(Swag.kindOf(boxed) == s32)
    Swag.require(deref data == 314)
}

#test
{
    var x:     s32 = 271
    let ptr        = cast(MkanyStrictVoidPtr, ref x)
    let boxed: any = Swag.makeAny(ptr, s32)
    let data       = cast(*s32, boxed.buffer)

    Swag.require(Swag.kindOf(boxed) == s32)
    Swag.require(deref data == 271)
}

#test
{
    var x:     s32 = 812
    let info       = cast(MkanyStrictTypeInfo, #typeof(s32))
    let boxed: any = Swag.makeAny(ref x, info)
    let data       = cast(*s32, boxed.buffer)

    Swag.require(Swag.kindOf(boxed) == s32)
    Swag.require(deref data == 812)
}

#test
{
    var x = cast(MkanyStrictS32, 409)
    let boxed: any = Swag.makeAny(ref x, MkanyStrictS32)

    Swag.require(Swag.kindOf(boxed) == MkanyStrictS32)
    Swag.require(assume cast(MkanyStrictS32, boxed) == cast(MkanyStrictS32, 409))
}

#test
{
    var text       = "omega"
    let info       = #typeof(text)
    let boxed: any = Swag.makeAny(ref text, info)

    Swag.require(Swag.kindOf(boxed) == string)
    Swag.require(assume cast(string, boxed) == "omega")
}

#test
{
    var value = 733_s32
    let ptr: *const s32 = ref value
    let boxed = Swag.makeAny(ptr, s32)
    let data  = assume cast(*const s32, boxed)
    let raw   = cast(*const s32, boxed.buffer)

    Swag.require(Swag.kindOf(boxed) == s32)
    Swag.require(deref data == 733)
    Swag.require(deref raw == 733)
}

#test
{
    var value             = 123_s32
    let ptr:   *const s32 = ref value
    let boxed: const any  = Swag.makeAny(ptr, s32)
    let data              = assume cast(*const s32, boxed)

    #assert(#typeof(boxed) == const any)
    Swag.require(deref data == 123)
}

#test
{
    var storage: [3] u8        = [3_u8, 5_u8, 8_u8]
    let bytes:   [..] const u8 = cast([..] const u8, storage)
    let boxed                  = Swag.makeAny(ref bytes, #type [..] const u8)
    let view                   = assume cast([..] const u8, boxed)

    Swag.require(view.count == 3)
    Swag.require(view[0] == 3_u8)
    Swag.require(view[2] == 8_u8)
}

#test
{
    var storage: [4] u8        = ['a'_u8, 'n'_u8, 'y'_u8, 0]
    let text:    const cstring = cast(const cstring, ref storage[0])
    let boxed                  = Swag.makeAny(ref text, const cstring)
    let view                   = assume cast(const cstring, boxed)

    Swag.require(view.count == 3)
    Swag.require(view[0] == 'a'_u8)
    Swag.require(view[2] == 'y'_u8)
}

#test
{
    var storage: [6] u8        = ['b'_u8, 'o'_u8, 'x'_u8, 'e'_u8, 'd'_u8, 0]
    let text:    const cstring = cast(const cstring, ref storage[0])
    let boxed:   const any     = text
    let view = assume cast(const cstring, boxed)

    Swag.require(view.count == 5)
    Swag.require(view[0] == 'b'_u8)
    Swag.require(view[4] == 'd'_u8)
}
