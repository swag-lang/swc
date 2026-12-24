#global private

struct RequiresBool!{T} where 1
{
    value: T
}

#test
{
    var value: RequiresBool!{s32}     // swc-expected-error {{sema_err_generic_struct_where_not_bool}}
    Swag.print(value)
}
