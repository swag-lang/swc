#global private

func functionAddressAsPointer()->s32 => 0

func functionAddressReturnedReference(value: *s32)->*s32
{
    return value
}

func semaTest001()
{
    var x: s32
    var px = ref x
    #assert(#typeof(px) == *s32)
}

func semaTest002()
{
    var x: s32
    var px  = ref x
    var ppx = ref px
    #assert(#typeof(ppx) == **s32)
}

func semaTest003()
{
    var a: [4] s32
    var p = ref a[0]
    #assert(#typeof(p) == *s32)
}

func semaTest004()
{
    struct AA { x: s32 }
    var st: AA
    var p1 = ref st
    #assert(#typeof(p1) == *AA)
}

func semaTest005()
{
    var x: s32
    var y: s32
    var px = ref x
    var py = ref y
    px = py
    #assert(#typeof(px) == *s32)
    #assert(#typeof(py) == *s32)
}

func semaTest006()
{
    var A  = 10_s32
    var B  = 20_s32
    var PA = ref A
    var PB = ref B
    #assert(#typeof(PA) == *s32)
    #assert(#typeof(PB) == *s32)
}

func semaTest007()
{
    var x: s32
    var y: s32
    var px  = ref x
    var py  = ref y
    var ppx = ref px
    var ppy = ref py
    #assert(#typeof(ppx) == **s32)
    #assert(#typeof(ppy) == **s32)
}

func semaTest008()
{
    var x: s32
    var y  = x
    var p1 = ref x
    var p2 = ref y
    #assert(#typeof(p1) == *s32)
    #assert(#typeof(p2) == *s32)
}

func semaTest009()
{
    var x: s32
    var y = ref (x)
    #assert(#typeof(y) == *s32)
}

func semaTest010()
{
    func refPtr(x: *s32)->*s32
    {
        let p = x
        #assert(#typeof(p) == *s32)
        return p
    }

    func constRefPtr(x: s32)->s32
    {
        let p = x
        #assert(#typeof(p) == s32)
        return p
    }

    var x: s32
    var r: *s32 = ref x
    let p       = r
    #assert(#typeof(p) == *s32)

    var cr: *const s32 = ref x
    let cp = cr
    #assert(#typeof(cp) == *const s32)
}

func semaTest011()
{
    var a: [4] s32
    var i = 1_s32
    var p = ref a[i]
    #assert(#typeof(p) == *s32)
}

func semaTest012()
{
    #assert(#typeof(ref functionAddressAsPointer) == #type func()->s32)
    #assert(#typeof(cast(u64, functionAddressAsPointer())) == u64)
    let p = cast(*const void, ref functionAddressAsPointer)
    #assert(#typeof(p) == *const void)

    var value: s32
    let rp = functionAddressReturnedReference(ref value)
    #assert(#typeof(rp) == *s32)
}
