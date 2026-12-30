// Square brackets in expressions read as a value, even before a postfix operator.
const Shape = [2] s32 // swc-expected-error {{parser_err_expected_sep_stmt}}

#test
{
    let value = [1] (4) // swc-expected-error {{parser_err_spaced_postfix}}
}
