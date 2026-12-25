#global private

// 'not' binds tighter than every binary operator, so 'not a == b' compares 'not a'. A reader can
// take it for the negation of the comparison, so it needs parentheses.
#assert(not 1 == 0)                      // swc-expected-error {{parser_err_not_before_operator}}
#assert(not 1 < 0)                       // swc-expected-error {{parser_err_not_before_operator}}
#assert(not x is s32)                    // swc-expected-error {{parser_err_not_before_operator}}
#assert(not 1 + 1)                       // swc-expected-error {{parser_err_not_before_operator}}
