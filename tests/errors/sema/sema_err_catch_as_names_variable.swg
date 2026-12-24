#global private

func asNamesCount()->s32 fail
{
    fail 7
}

// 'as' declares a new name for the error. A name that a variable already carries is the former
// retention spelling, which is 'into'.
#test
{
    var saved: Swag.Error
    discard catch asNamesCount() as saved     // swc-expected-error {{sema_err_catch_as_names_variable}}
}

#test
{
    var count = 0
    let value = catch asNamesCount() as count orelse 1     // swc-expected-error {{sema_err_catch_as_names_variable}}
    discard value, count
}

#test
{
    var saved: Swag.Error
    discard catch asNamesCount() into saved
    let value = catch asNamesCount() as e orelse cast(s32, e != null)
    discard value
}
