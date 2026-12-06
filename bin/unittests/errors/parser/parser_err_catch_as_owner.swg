#global private

struct CatchOwnerHolder
{
    error: Swag.Error
}

func catchOwnerCount()->s32 fail
{
    fail 7
}

// 'as' declares a new name for the error. Retaining it in an existing place is 'into'.
#test
{
    var holder: CatchOwnerHolder
    discard catch catchOwnerCount() as holder.error     // swc-expected-error {{parser_err_catch_as_owner}}
}

#test
{
    var owners: [2] Swag.Error
    discard catch catchOwnerCount() as owners[1]     // swc-expected-error {{parser_err_catch_as_owner}}
}

#test
{
    var holder: CatchOwnerHolder
    discard catch catchOwnerCount() into holder.error
}
