#global private

func removedErrCount()->s32 fail
{
    fail 7
}

// 'Swag.err' no longer exists: the error is named with 'catch ... as e'.
#test
{
    let value = catch removedErrCount() orelse cast(s32, Swag.err != null)     // swc-expected-error {{parser_err_swag_err_removed}}
    discard value
}

#test
{
    catch removedErrCount()
    {
        discard Swag.err     // swc-expected-error {{parser_err_swag_err_removed}}
    }
}

// The binding that replaces it parses.
#test
{
    let value = catch removedErrCount() as e orelse cast(s32, e != null)
    discard value
}
