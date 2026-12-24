#global private

#test
{
    func typedNullString()->bool
    {
        let value = cast(maybe string, null)
        return value == null and value.count == 0
    }

    const V = #run typedNullString()
    #assert(V)
}

#test
{
    func typedNullSlice()->bool
    {
        let value = cast(maybe [..] s32, null)
        return value == null and value.count == 0
    }

    const V = #run typedNullSlice()
    #assert(V)
}

#test
{
    func typedNullAny()->bool
    {
        let value = cast(maybe any, null)
        return value == null
    }

    const V = #run typedNullAny()
    #assert(V)
}

#test
{
    func typedNullConstBytes()->bool
    {
        let value = cast(maybe [..] const u8, null)
        return value == null and value.count == 0
    }

    const V = #run typedNullConstBytes()
    #assert(V)
}

#test
{
    func typedNullPointerOrelse()->bool
    {
        let value         = cast(maybe *s32, null)
        var fallback: s32 = 19
        let resolved      = value orelse ref fallback
        return value == null and resolved == ref fallback and deref resolved == 19
    }

    const V = #run typedNullPointerOrelse()
    #assert(V)
}

#test
{
    func typedNullConditional(flag: bool)->bool
    {
        let left          = cast(maybe string, null)
        let right: string = "ok"
        let resolved      = flag ? left : right
        if flag
        {
            return resolved == null
        }
        return resolved == "ok"
    }

    const V0 = #run typedNullConditional(true)
    const V1 = #run typedNullConditional(false)
    #assert(V0)
    #assert(V1)
}
