#global private

#[Swag.DynCast]
struct ForBindingBase {}

struct ForBindingMiddle
{
    using base: ForBindingBase
}

struct ForBindingDerived
{
    using middle: ForBindingMiddle
    value:        s32 = 42
}

func findForBinding(items: [..] *ForBindingBase)->maybe *ForBindingDerived
{
    for child in items
    {
        if child is ForBindingDerived as derived
        {
            return derived
        }
    }

    return null
}

#test
{
    var derived: ForBindingDerived
    var middle:  ForBindingMiddle
    var items:   [2] *ForBindingBase = [ref middle, ref derived]
    Swag.require(findForBinding(items) == ref derived)

    let unmatched: [1] *ForBindingBase = [ref middle]
    Swag.require(findForBinding(unmatched) == null)
}
