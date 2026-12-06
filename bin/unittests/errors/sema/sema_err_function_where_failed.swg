#global private

#test
{
    discard range(1.0_f32, 2.0_f32)     // swc-expected-error {{sema_err_function_where_failed}}
}

#test
{
    discard rangeTo(1.0_f32, 2.0_f32)     // swc-expected-error {{sema_err_function_where_failed}}
}

func requiresText!{T}(value: T)->T where T == string
{
    return value
}

#test
{
    requiresText(1)     // swc-expected-error {{sema_err_function_where_failed}}
}

interface IConditionalValue
{
    mtd value()->s32
}

struct RejectedConditionalValue
{
    number: s32 = 42
}

impl IConditionalValue for RejectedConditionalValue
{
    mtd value()->s32 where false
    {
        return .number
    }
}

#test
{
    var value: RejectedConditionalValue
    let view:  IConditionalValue = ref value     // swc-expected-error {{sema_err_function_where_failed}}
    discard view
}
