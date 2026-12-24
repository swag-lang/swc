#global namespace ParallelWhere

struct Base
{
    value: s32
}

func compatible!{T}()->u32
    where #type *T is *Base
{
    return 17
}
