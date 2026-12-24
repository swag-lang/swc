#global private

func localStructExplicitLiteral!{U}()->u16
{
    struct Local!{T = U}
    {
        value: T
    }

    let data = Local!{u16}{value: 1_u16}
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

    let data = Local!{u16}{value: 1_u16}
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

func semaTest001()
{
    #assert(#typeof(localStructExplicitLiteral!{f32}()) == u16)
    #assert(#typeof(localStructImplicitLiteral(1.0_f32)) == f32)
    #assert(#typeof(localUnionExplicitLiteral!{f32}()) == u16)
    #assert(#typeof(localUnionImplicitLiteral(1.0_f32)) == f32)
}
