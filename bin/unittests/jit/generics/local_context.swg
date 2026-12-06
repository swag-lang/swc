#global private

func localStructDefaultType!{U}()->bool
{
    struct Local!{T = U}
    {
        value: T
    }

    var data: Local
    data.value = cast(U, 2)
    return #typeof(data.value) == U and data.value == cast(U, 2)
}

func localStructExplicitType!{U}()->u16
{
    struct Local!{T = U}
    {
        value: T
    }

    var data: Local!{u16}
    data.value = 7
    return data.value
}

func localUnionDefaultType!{U}()->bool
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    var data: Local
    data.value = cast(U, 3)
    return #typeof(data.value) == U and data.value == cast(U, 3)
}

func localUnionExplicitType!{U}()->u16
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    var data: Local!{u16}
    data.value = 9
    return data.value
}

func localStructExplicitLiteral!{U}()->u16
{
    struct Local!{T = U}
    {
        value: T
    }

    let data = Local!{u16}{value: 11_u16}
    return data.value
}

func localStructImplicitLiteral!{U}(value: U)->U
{
    struct Local!{T = U}
    {
        value: T
    }

    let data = Local{value: value}
    return data.value
}

func localUnionExplicitLiteral!{U}()->u16
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    let data = Local!{u16}{value: 13_u16}
    return data.value
}

func localUnionImplicitLiteral!{U}(value: U)->U
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    let data = Local{value: value}
    return data.value
}

func localStructPartialLiteral!{T, V}(tail: V)->V
{
    struct Local!{A, B = string, C = V}
    {
        first:  A
        second: B
        third:  C
    }

    let data = Local!{T}{first: false, second: "ok", third: tail}
    return data.third
}

func localUnionPartialLiteral!{T}(value: T)->T
{
    union Local!{N: s32 = 3, U = T}
    {
        value: U
        count: s32
    }

    let data = Local!{5}{value: value}
    return data.value
}

#test
{
    Swag.require(localStructDefaultType!{f32}())
    Swag.require(localUnionDefaultType!{f32}())

    let structValue = localStructExplicitType!{f32}()
    let unionValue  = localUnionExplicitType!{f32}()
    #assert(#typeof(structValue) == u16)
    #assert(#typeof(unionValue) == u16)
    Swag.require(structValue == 7_u16)
    Swag.require(unionValue == 9_u16)
}

#test
{
    let structExplicit = localStructExplicitLiteral!{f32}()
    let structImplicit = localStructImplicitLiteral(1.5_f32)
    let unionExplicit  = localUnionExplicitLiteral!{f32}()
    let unionImplicit  = localUnionImplicitLiteral(2.5_f32)

    #assert(#typeof(structExplicit) == u16)
    #assert(#typeof(structImplicit) == f32)
    #assert(#typeof(unionExplicit) == u16)
    #assert(#typeof(unionImplicit) == f32)
    Swag.require(structExplicit == 11_u16)
    Swag.require(structImplicit == 1.5_f32)
    Swag.require(unionExplicit == 13_u16)
    Swag.require(unionImplicit == 2.5_f32)
}

#test
{
    let structPartial = localStructPartialLiteral!{bool, f32}(4.5)
    let unionPartial  = localUnionPartialLiteral!{f32}(6.5)

    #assert(#typeof(structPartial) == f32)
    #assert(#typeof(unionPartial) == f32)
    Swag.require(structPartial == 4.5_f32)
    Swag.require(unionPartial == 6.5_f32)
}
