#global private

func localStructPartialLiteral!{T, V}()->V
{
    struct Local!{A, B = string, C = V}
    {
        first:  A
        second: B
        third:  C
    }

    var third: V
    let data = Local!{T}{first: false, second: "ok", third: third}
    return data.third
}

func localUnionValueDefaultPartialLiteral!{T}()->T
{
    union Local!{N: s32 = 3, U = T}
    {
        value: U
        count: s32
    }

    var value: T
    let data = Local!{5}{value: value}
    return data.value
}

func semaTest001()
{
    #assert(#typeof(localStructPartialLiteral!{bool, f32}()) == f32)
    #assert(#typeof(localUnionValueDefaultPartialLiteral!{f32}()) == f32)
}
