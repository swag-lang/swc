#global private

func freeAccepts!{T, U}(first: T, second: U)->bool
{
    return #typeof(first) == T and #typeof(second) == U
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
    return #typeof(data.first) == bool and #typeof(data.second) == string and #typeof(data.third) == f32
}

func localStructPartialTypeAnnotation!{A, B}()->bool
{
    struct Local!{T, U = string, V = B}
    {
        first:  T
        second: U
        third:  V
    }

    var data: Local!{A}
    return #typeof(data.first) == A and #typeof(data.second) == string and #typeof(data.third) == B
}

struct SimpleMethodProbe {}

impl SimpleMethodProbe
{
    mtd accepts!{T, U}(first: T, second: U)->bool
    {
        return #typeof(first) == T and #typeof(second) == U
    }
}

func semaTest001()
{
    var simple = SimpleMethodProbe{}

    #assert(#typeof(freeAccepts!{bool}(true, 0.0_f32)) == bool)
    #assert(#typeof(simple.accepts!{bool}(true, 0.0_f32)) == bool)
    #assert(#typeof(concreteLocalStructPartialTypeAnnotation()) == bool)
    #assert(#typeof(localStructPartialTypeAnnotation!{bool, f32}()) == bool)
}
