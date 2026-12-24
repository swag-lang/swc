#global private

interface IDynamicField {}
struct DynamicField { value: s32 = 42 }
impl IDynamicField for DynamicField {}

struct NestedDynamicField { inner: DynamicField }
impl IDynamicField for NestedDynamicField {}

func borrowNestedDynamicField(view: IDynamicField)->maybe *s32
{
    if view is NestedDynamicField as value
    {
        return ref value.inner.value
    }
    return null
}

func borrowDynamicField(view: IDynamicField)->maybe *s32
{
    switch view
    {
    case DynamicField as value:
        return ref value.value
    }
    return null
}

#test
{
    var value: DynamicField
    let field = borrowDynamicField(ref value)
    Swag.require(field == ref value.value)
    var nested: NestedDynamicField
    Swag.require(borrowNestedDynamicField(ref nested) == ref nested.inner.value)
}
