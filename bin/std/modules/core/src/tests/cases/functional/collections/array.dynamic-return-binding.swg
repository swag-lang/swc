#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#[Swag.DynCast]
struct ArrayBindingBase {}

struct ArrayBindingMiddle
{
    using base: ArrayBindingBase
}

struct ArrayBindingDerived
{
    using middle: ArrayBindingMiddle
    value:        s32 = 42
}

func findArrayBinding(items: *Array!{*ArrayBindingBase})->maybe *ArrayBindingDerived
{
    for child in deref items
    {
        if child is ArrayBindingDerived as derived
        {
            return derived
        }
    }

    return null
}

#test
{
    var middle:  ArrayBindingMiddle
    var derived: ArrayBindingDerived
    var items:   Array!{*ArrayBindingBase}
    items.add(ref middle)
    items.add(ref derived)
    Swag.require(findArrayBinding(ref items) == ref derived)

    items.removeBack()
    Swag.require(findArrayBinding(ref items) == null)
}
