#global private

enum AnyKind
{
    A = 1,
    B = 4
}

#test
{
    func anyToEnum()->bool
    {
        var boxed: any = AnyKind.B
        let value      = assume cast(AnyKind, boxed)
        return value == AnyKind.B
    }

    const V = #run anyToEnum()
    #assert(V)
}

#test
{
    func anyToPointer()->bool
    {
        var value: s32 = 77
        var boxed: any = ref value
        let ptr        = assume cast(*s32, boxed)
        return ptr == ref value and deref ptr == 77
    }

    const V = #run anyToPointer()
    #assert(V)
}

#test
{
    func anyToSlice()->bool
    {
        var data:  [4] s32 = [3, 6, 9, 12]
        let src            = cast([..] s32, data)
        var boxed: any     = src
        let dst            = assume cast([..] s32, boxed)
        return dst.count == 4 and dst[0] == 3 and dst[2] == 9 and dst[3] == 12
    }

    const V = #run anyToSlice()
    #assert(V)
}
