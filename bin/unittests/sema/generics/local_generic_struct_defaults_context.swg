#global private

func localGenericStructDefaultType!{U}()->bool
{
    struct Local!{T = U}
    {
        value: T
    }

    var data: Local
    return #typeof(data.value) == U
}

func localGenericStructExplicitType!{U}()->bool
{
    struct Local!{T = U}
    {
        value: T
    }

    var data: Local!{u16}
    return #typeof(data.value) == u16
}

func localGenericUnionExplicitType!{U}()->bool
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    var data: Local!{u16}
    return #typeof(data.value) == u16
}

func localGenericUnionDefaultType!{U}()->bool
{
    union Local!{T = U}
    {
        value: T
        other: s32
    }

    var data: Local
    return #typeof(data.value) == U
}

func semaTest001()
{
    #assert(localGenericStructDefaultType!{f32}())
    #assert(localGenericStructExplicitType!{f32}())
    #assert(localGenericUnionExplicitType!{f32}())
    #assert(localGenericUnionDefaultType!{f32}())
}
