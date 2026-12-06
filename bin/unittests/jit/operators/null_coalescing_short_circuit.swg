#global private

var GNullCoercCounter: s32
var GNullCoercValue:   s32 = 33

func fallbackU32()->u32
{
    GNullCoercCounter += 1
    return 91_u32
}

func fallbackPointer()->*s32
{
    GNullCoercCounter += 1
    return ref GNullCoercValue
}

func fallbackString()->string
{
    GNullCoercCounter += 1
    return "fallback"
}

#test
{
    // The ternary short-circuits the same way 'orelse' does.
    func intSkipsFallback()->s32
    {
        GNullCoercCounter = 0
        let value = 12_u32 != 0 ? 12_u32 : fallbackU32()
        return cast(s32, value) + GNullCoercCounter * 100
    }

    const V = #run intSkipsFallback()
    #assert(V == 12)
}

#test
{
    func pointerUsesFallbackOnce()->s32
    {
        GNullCoercCounter = 0
        var ptr: maybe *s32 = null
        let value      = ptr orelse fallbackPointer()
        return deref value + GNullCoercCounter * 100
    }

    const V = #run pointerUsesFallbackOnce()
    #assert(V == 133)
}

#test
{
    func stringSkipsFallback()->bool
    {
        GNullCoercCounter = 0
        let value: string = "ok"
        let resolved      = value orelse fallbackString()
        return resolved == "ok" and GNullCoercCounter == 0
    }

    const V = #run stringSkipsFallback()
    #assert(V)
}

#test
{
    func nullStringUsesFallbackOnce()->bool
    {
        GNullCoercCounter = 0
        var value: maybe string = null
        let resolved       = value orelse fallbackString()
        return resolved == "fallback" and GNullCoercCounter == 1
    }

    const V = #run nullStringUsesFallbackOnce()
    #assert(V)
}
