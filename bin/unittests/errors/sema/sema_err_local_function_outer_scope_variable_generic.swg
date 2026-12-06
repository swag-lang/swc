#global private

// A generic local function sees the enclosing body's declarations, but not its variables.
#test
{
    var outer = 40
    func read!{T}(value: T)->s32
    {
        return outer + cast(s32, value)     // swc-expected-error {{sema_err_local_function_outer_scope_variable}}
    }

    discard read(2_s32)
}
