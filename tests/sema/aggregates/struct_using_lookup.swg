#global private

struct Inner
{
    x: s32
}

struct OuterValue
{
    using v: Inner
}

struct OuterPtr
{
    using p: maybe *Inner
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

func semaTest001()
{
    var a: OuterValue
    let x = a.x
    #assert(#typeof(x) == s32)
}

func semaTest002()
{
    var inner: Inner
    var a = OuterPtr{ref inner}
    let x = a.x
    #assert(#typeof(x) == s32)
}

func semaTest003()
{
    var s: OuterAnonymousStruct
    #assert(#typeof(s.x) == s32)
    #assert(#typeof(s.y) == s32)
    #assert(#typeof(s.data.x) == s32)
}

func semaTest004()
{
    var u: OuterAnonymousUnion
    #assert(#typeof(u.bytes) == #type [8] u8)
    #assert(#typeof(u.words) == #type [2] u32)
    #assert(#typeof(u.data.words) == #type [2] u32)
}

func semaTest005()
{
    var innerVal: Inner
    var out:      OuterValue
    out.x = 7
    Swag.assert(out.v.x == 7)

    var outPtr: OuterPtr
    outPtr.p = ref innerVal
    outPtr.x = 9
    Swag.assert(innerVal.x == 9)
}

func semaTest006()
{
    var out: OuterValue
    out.x = 11

    let basePtr: *const Inner = ref out
    #assert(#typeof(basePtr) == *const Inner)

    let baseRef: *const Inner = ref out
    #assert(#typeof(baseRef) == *const Inner)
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
