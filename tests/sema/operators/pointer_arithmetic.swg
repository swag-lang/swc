#global private

func semaTest001()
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
}
