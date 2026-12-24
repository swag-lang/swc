#global private

func freeAccepts!{T, U}(first: T, second: U)->bool
{
    return #typeof(first) == T and #typeof(second) == U and first == true and second == 0.0_f32
}

func concreteLocalStructPartialTypeAnnotation()->bool
{
    struct Local!{T, U = string, V = f32}
    {
        first:  T
        second: U
        third:  V
    }

    var data: Local!{bool}
    data.first  = true
    data.second = "ok"
    data.third  = 3.5
    return #typeof(data.first) == bool and
           #typeof(data.second) == string and
           #typeof(data.third) == f32 and
           data.first and
           data.second == "ok" and
           data.third == 3.5_f32
}

func localStructPartialTypeAnnotation!{A, B}(value: A, tail: B)->bool
{
    struct Local!{T, U = string, V = B}
    {
        first:  T
        second: U
        third:  V
    }

    var data: Local!{A}
    data.first  = value
    data.second = "ok"
    data.third  = tail
    return #typeof(data.first) == A and
           #typeof(data.second) == string and
           #typeof(data.third) == B and
           data.first == value and
           data.second == "ok" and
           data.third == tail
}

struct SimpleMethodProbe {}

impl SimpleMethodProbe
{
    mtd accepts!{T, U}(first: T, second: U)->bool
    {
        return #typeof(first) == T and #typeof(second) == U and first == true and second == 0.0_f32
    }
}

#test
{
    var simple   = SimpleMethodProbe{}
    let freeOk   = freeAccepts!{bool}(true, 0.0_f32)
    let methodOk = simple.accepts!{bool}(true, 0.0_f32)

    #assert(#typeof(freeOk) == bool)
    #assert(#typeof(methodOk) == bool)
    Swag.require(freeOk)
    Swag.require(methodOk)
}

#test
{
    let concrete = concreteLocalStructPartialTypeAnnotation()
    let local    = localStructPartialTypeAnnotation!{bool, f32}(true, 1.5)

    #assert(#typeof(concrete) == bool)
    #assert(#typeof(local) == bool)
    Swag.require(concrete)
    Swag.require(local)
}
