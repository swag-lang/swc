#global internal
using Swag

namespace LocalFunctionInGenericImpl
{
    struct Box!{T}
    {
        values: [3] T
    }

    impl Box
    {
        #[Swag.NoInline]
        mtd const countValues()->s64
        {
            var total = 0_s64
            for value in .values
            {
                func keep(v: T)->T
                {
                    return v
                }

                if keep(value) == value
                {
                    total += 1
                }
            }

            return total
        }
    }
}

#test
{
    let box = LocalFunctionInGenericImpl.Box!{s32}{values: [1, 2, 3]}
    Swag.require(box.countValues() == 3)
}
