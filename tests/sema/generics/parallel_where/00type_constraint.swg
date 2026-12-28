#global namespace ParallelWhere

struct Base
{
    value: s32
}

func compatible!{T}()->u32
    #when #type *T is *Base
{
    return 17
}
