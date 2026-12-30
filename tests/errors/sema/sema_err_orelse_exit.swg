#global private

func noBreak(pointer: maybe *s32)
{
    discard pointer orelse break     // swc-expected-error {{sema_err_break_outside_breakable}}
}

func noContinue(pointer: maybe *s32)
{
    discard pointer orelse continue     // swc-expected-error {{sema_err_continue_outside_breakable}}
}

func needsReturnValue(pointer: maybe *s32)->s32
{
    let value = pointer orelse return     // swc-expected-error {{sema_err_return_missing_value}}
    return deref value
}

func noFailure(pointer: maybe *s32)
{
    discard pointer orelse fail Swag.BaseError{"not ready"}     // swc-expected-error {{sema_err_fail_outside_fallible_context}}
}

func noNewBinding(pointer: maybe *s32)->*s32
{
    let value = pointer orelse return value     // swc-expected-error {{sema_err_unknown_symbol}}
    return value
}

func exitsDefer(pointer: maybe *s32)
{
    defer discard pointer orelse return     // swc-expected-error {{sema_err_control_flow_leaves_defer}}
}

func constants()
{
    const Bad = cast(maybe *s32, null) orelse return     // swc-expected-error {{sema_err_orelse_exit_outside_body}}
    discard Bad
}

const Bad = cast(maybe *s32, null) orelse return     // swc-expected-error {{sema_err_orelse_exit_outside_body}}

func noZero()
{
    discard 0 orelse return     // swc-expected-error {{sema_err_orelse_not_nullable_type}}
}
