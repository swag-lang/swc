#global private

func nativeFunctionAddressAsPointer()->s32 => 1

func nativeFunctionAddressReturnedReference(value: *s32)->*s32
{
    return value
}

#[Swag.Strict]
alias StrictAddressArray = [3] s32

#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *AA = ref st
    #assert(#typeof(v) == *AA)
    Swag.require(v == ref st)
}

#test
{
    var A  = 10_s32
    var PA = ref A
    #assert(#typeof(PA) == *s32)
    Swag.require(deref PA == 10)
}

#test
{
    var x: [4] s32
    var px = ref x
    #assert(#typeof(px) == #type [*][4] s32)
    Swag.require(px == ref x)
}

#test
{
    var x: StrictAddressArray = cast(StrictAddressArray, [1, 2, 3])
    var px = ref x
    #assert(#typeof(px) == #type [*]StrictAddressArray)
    Swag.require(px == ref x)
}

#test
{
    struct AA { x: s32 }
    var x = 0
    Swag.require(x == 0)
}

#test
{
    struct AA { x: s32 }
    var st: AA
    var z = ref st.x
    Swag.require(z == ref st.x)
}

#test
{
    var x: s32
    var px = ref x
    #assert(#typeof(px) == *s32)
    Swag.require(px == ref x)
}

#test
{
    var x: s32
    var px  = ref x
    var ppx = ref px
    #assert(#typeof(ppx) == **s32)
    Swag.require(deref ppx == ref x)
}

#test
{
    var a: [4] s32
    var p = ref a[0]
    #assert(#typeof(p) == *s32)
    Swag.require(p == ref a[0])
}

#test
{
    struct B { y: s32 }
    struct C { b: B }
    var c: C
    var p = ref c.b.y
    #assert(#typeof(p) == *s32)
    Swag.require(p == ref c.b.y)
}

#test
{
    struct AA { x: s32 }
    var st: AA
    var p1 = ref st
    #assert(#typeof(p1) == *AA)
    Swag.require(p1 == ref st)
}

#test
{
    var x: s32
    var y: s32
    var px = ref x
    var py = ref y
    px = py
    #assert(#typeof(px) == *s32)
    #assert(#typeof(py) == *s32)
    Swag.require(px == ref y)
    Swag.require(py == ref y)
}

#test
{
    var A  = 10_s32
    var B  = 20_s32
    var PA = ref A
    var PB = ref B
    #assert(#typeof(PA) == *s32)
    #assert(#typeof(PB) == *s32)
    Swag.require(deref PA + deref PB == 30)
}

#test
{
    var x: s32
    var y: s32
    var px  = ref x
    var py  = ref y
    var ppx = ref px
    var ppy = ref py
    #assert(#typeof(ppx) == **s32)
    #assert(#typeof(ppy) == **s32)
    Swag.require(deref ppx == ref x)
    Swag.require(deref ppy == ref y)
}

#test
{
    var x: s32
    var y  = x
    var p1 = ref x
    var p2 = ref y
    #assert(#typeof(p1) == *s32)
    #assert(#typeof(p2) == *s32)
    Swag.require(p1 != p2)
}

#test
{
    var x: s32
    var y = ref (x)
    #assert(#typeof(y) == *s32)
    Swag.require(y == ref x)
}

#test
{
    func mutateThroughRefPtr(x: *s32)
    {
        deref x = 55
    }

    func inspectConstRefPtr(x: s32, expected: s32)
    {
        let p = ref x
        #assert(#typeof(p) == *s32)
        Swag.assert(deref p == expected)
    }

    var x: s32 = 10
    mutateThroughRefPtr(ref x)
    Swag.require(x == 55)

    inspectConstRefPtr(x, 55)
    inspectConstRefPtr(4, 4)
    inspectConstRefPtr(2 + 5, 7)

    var y: s32  = 91
    var r: *s32 = ref y
    let rebound = r
    #assert(#typeof(rebound) == *s32)
    deref rebound = 123
    Swag.require(x == 55)
    Swag.require(y == 123)

    var cr: *const s32 = ref x
    let constRefPtr    = cr
    #assert(#typeof(constRefPtr) == *const s32)
    Swag.require(deref constRefPtr == 55)
}

#test
{
    var a: [4] s32
    var i = 1_s32
    var p = ref a[i]
    #assert(#typeof(p) == *s32)
    Swag.require(p == ref a[1])
}

// Taking the address of a constant array element.
#test
{
    const a: [3] s32 = [10, 20, 30]
    let p = ref a[0]
    #assert(#typeof(p) == *const s32)
    let bp = cast([*] const s32, p)
    Swag.require(deref p == 10)
    Swag.require(bp[2] == 30)
}

#test
{
    const a: [4] u8 = [1, 2, 3, 4]
    let p = ref a[2]
    #assert(#typeof(p) == *const u8)
    Swag.require(deref p == 3)
}

#test
{
    const a: StrictAddressArray = cast(StrictAddressArray, [10, 20, 30])
    let p = ref a[0]
    #assert(#typeof(p) == *const s32)
    let bp = cast([*] const s32, p)
    Swag.require(deref p == 10)
    Swag.require(bp[2] == 30)
}

#test
{
    #assert(#typeof(ref nativeFunctionAddressAsPointer) == #type func()->s32)
    #assert(#typeof(cast(u64, nativeFunctionAddressAsPointer())) == u64)
    let p = cast(*const void, ref nativeFunctionAddressAsPointer)
    #assert(#typeof(p) == *const void)
    Swag.require(p != null)

    var value = 77
    let rp    = nativeFunctionAddressReturnedReference(ref value)
    #assert(#typeof(rp) == *s32)
    Swag.require(rp == ref value)
}
