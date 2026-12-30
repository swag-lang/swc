// Parentheses show which function the trailing 'fail' belongs to.
func factory()->func() fail => null // swc-expected-error {{parser_err_return_function_needs_parentheses}}

alias Factory = func()->maybe func||() // swc-expected-error {{parser_err_return_function_needs_parentheses}}

#test
{
    let factory = func()->mtd||(*void) => null // swc-expected-error {{parser_err_return_function_needs_parentheses}}
}
