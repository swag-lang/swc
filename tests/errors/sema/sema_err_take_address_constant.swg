#global private

// Taking the address of a constant expression is not allowed; only lvalues are addressable.
#test
{
    var a = ref 0     // swc-expected-error {{sema_err_take_address_constant}}
}

#test
{
    var b = ref 42_u32     // swc-expected-error {{sema_err_take_address_constant}}
}

#test
{
    var c = ref "hi"     // swc-expected-error {{sema_err_take_address_constant}}
}
