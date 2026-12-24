#global private

#test
{
    let value      = 42_s32
    let boxed: any = value
    switch value
    {
    // swc-expected-error@(+1) {{sema_err_switch_binding_has_expr}}
    case let number = catch cast(maybe *s32, boxed):
        break
    }
}
