#global private

const C: maybe string = null
const D = C orelse "d"
#assert(D == "d")

const E: string = "e"
const F         = E orelse "f"
#assert(F == "e")

const S0: maybe [..] const u8 = null
const S1 = S0 orelse "abc"
#assert(#typeof(S1) == [..] const u8)
#assert(S1[0] == 'a')
#assert(S1[1] == 'b')
#assert(S1[2] != 'd')

enum NullCEnum { A, B }

var NullCoercCounter: s32
var NullCoercValue:   s32 = 33

func fallbackU32()->u32
{
    NullCoercCounter += 1
    return 91_u32
}

func fallbackPointer()->*s32
{
    NullCoercCounter += 1
    return ref NullCoercValue
}

func fallbackString()->string
{
    NullCoercCounter += 1
    return "fallback"
}

#test
{
    var a: s32
    Swag.require((a != 0 ? a : 11) == 11)
    a = 5
    Swag.require((a != 0 ? a : 11) == 5)
}

// Out-of-line so `p` is not flow-narrowed at the `orelse` site: a proven non-null left
// side would make the `null` fallback uncastable (and pointless).
func nullCoalescingNullFallback(p: maybe *s32)->maybe *s32 => p orelse null

#test
{
    var p: maybe *s32
    var v: s32 = 10
    Swag.require((p orelse ref v) == ref v)
    p = ref v
    Swag.require(nullCoalescingNullFallback(p) == ref v)
}

#test
{
    var s: maybe string
    Swag.require((s orelse "fallback") == "fallback")
    s = "ok"
    Swag.require((s orelse "fallback") == "ok")
}

#test
{
    NullCoercCounter = 0
    let value = 12_u32 != 0 ? 12_u32 : fallbackU32()

    Swag.require(value == 12_u32)
    Swag.require(NullCoercCounter == 0)
}

#test
{
    NullCoercCounter = 0
    var ptr: maybe *s32 = null
    let value      = ptr orelse fallbackPointer()

    Swag.require(value == ref NullCoercValue)
    Swag.require(deref value == 33)
    Swag.require(NullCoercCounter == 1)
}

#test
{
    NullCoercCounter = 0
    var s: maybe string = null
    let value      = s orelse fallbackString()

    Swag.require(value == "fallback")
    Swag.require(NullCoercCounter == 1)
}

#test
{
    NullCoercCounter = 0
    let s: string = "ok"
    let value     = s orelse fallbackString()

    Swag.require(value == "ok")
    Swag.require(NullCoercCounter == 0)
}
