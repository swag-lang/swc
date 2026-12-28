#global private

var RuntimeConstraint: bool

func requiresConstant!{T}(value: T)->T #when RuntimeConstraint
{
    return value
}

#test
{
    requiresConstant(1)     // swc-expected-error {{sema_err_function_where_not_const}}
}
