#global private

#assert(#nameof(#type func(s32)) == "func(s32)")
#assert(#nameof(#type func(s32, bool)) == "func(s32, bool)")
#assert(#nameof(#type func(s32, bool)->string) == "func(s32, bool)->string")
#assert(#nameof(#type func(s32, string)->maybe *s32 fail) == "func(s32, string)->maybe *s32 fail")
#assert(#nameof(#type func||(s32)) == "func||(s32)")
#assert(#nameof(#type func||(s32, bool)) == "func||(s32, bool)")
#assert(#nameof(#type func||(s32, bool)->string) == "func||(s32, bool)->string")
#assert(#nameof(#type func||(s32, string)->maybe *s32 fail) == "func||(s32, string)->maybe *s32 fail")

struct RecursiveFuncField
{
    cb: func(RecursiveFuncField)
}

struct RecursiveClosureField
{
    cb: func||(RecursiveClosureField)
}

struct LambdaTypeBox!{T}
{
    value: T
}

#assert(#type LambdaTypeBox!{func||(s32)} == #type LambdaTypeBox!{func||(s32)})

#assert(#nameof(#type func()) == "func()")
#assert(#nameof(#type func(...)) == "func(...)")
#assert(#nameof(#type func(s32...)) == "func(s32...)")

#assert(#nameof(#type func(a: s32)) == "func(a: s32)")

func PtrMatch0() {}
func PtrMatch1(_: s32) {}
func PtrMatch2(_: s32, _: bool)->string => "ok"
func PtrMatch4(values: s32...)->s32
{
    var result = 0
    for value in values
    {
        result += value
    }
    return result
}
func PtrMatch5(values: ...)->s32
{
    return cast(s32, values.count)
}

func semaTest001()
{
    let p0: func()                  = ref PtrMatch0
    let p1: func(value: s32)        = ref PtrMatch1
    let p2: func(s32, bool)->string = ref PtrMatch2
    let p4: func(s32...)->s32       = ref PtrMatch4
    let p5: func(...)->s32          = ref PtrMatch5

    p0()
    p1(10)

    let text = p2(1, true)
    #assert(#typeof(text) == string)

    let total = p4(1, 2, 3)
    #assert(#typeof(total) == s32)

    let count = p5(1, true, "ok")
    #assert(#typeof(count) == s32)
}
