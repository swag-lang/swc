#global private

func echo!{T}(value: T)->T => value

#test
{
    // Without '{ }', the '!' after a function name asserts a presence, which a function always has.
    discard echo!(4_s32, 5)     // swc-expected-error {{sema_err_notnull_operand_function}}
}

#test
{
    discard echo!(func() {}, 5)     // swc-expected-error {{sema_err_notnull_operand_function}}
}
