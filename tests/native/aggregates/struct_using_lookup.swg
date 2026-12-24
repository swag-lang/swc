#global private

struct Inner
{
    x: s32
}

#[Swag.Strict]
alias StructUsingStrictInnerPtr = maybe *Inner

struct OuterValue
{
    using v: Inner
}

struct OuterPtr
{
    using p: maybe *Inner
}

struct OuterStrictPtr
{
    using p: StructUsingStrictInnerPtr
}

struct OuterAnonymousStruct
{
    using data: struct
    {
        x: s32
        y: s32
    }
}

struct OuterAnonymousUnion
{
    using data: union
    {
        bytes: [8] u8
        words: [2] u32
    }
}

#test
{
    var a: OuterValue
    a.v.x = 5
    let x = a.x
    #assert(#typeof(x) == s32)
    Swag.require(x == 5)
}

#test
{
    var inner: Inner
    inner.x = 6
    var a: OuterPtr
    a.p = ref inner
    let x = a.x
    #assert(#typeof(x) == s32)
    Swag.require(x == 6)
}

#test
{
    var inner: Inner
    inner.x = 8
    var a: OuterStrictPtr
    a.p = cast(StructUsingStrictInnerPtr, ref inner)
    let x = a.x
    #assert(#typeof(x) == s32)
    Swag.require(x == 8)
}

#test
{
    var s: OuterAnonymousStruct
    s.x = 4
    s.y = 9
    Swag.require(s.data.x == 4)
    Swag.require(s.data.y == 9)
}

#test
{
    var u: OuterAnonymousUnion
    u.bytes[0] = 0x2A
    Swag.require(u.data.bytes[0] == 0x2A)

    u.words[1] = 0x11223344
    Swag.require(u.data.words[1] == 0x11223344)
}

#test
{
    var innerVal: Inner
    var out:      OuterValue
    out.x = 7
    Swag.require(out.v.x == 7)

    var outPtr: OuterPtr
    outPtr.p = ref innerVal
    outPtr.x = 9
    Swag.require(innerVal.x == 9)
}

#test
{
    var out: OuterValue
    out.x = 11

    let basePtr: *const Inner = ref out
    Swag.require(basePtr.x == 11)

    let baseRef: *const Inner = ref out
    Swag.require(baseRef.x == 11)
}

struct Inner2
{
    x: s32
}

struct OuterAmbiguous
{
    using a: Inner
    using b: Inner2
}
