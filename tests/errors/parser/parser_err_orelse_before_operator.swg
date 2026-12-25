#global private

// The fallback of 'orelse' reaches to the end of the expression, past a comparison that a reader
// takes to apply to the whole of it, so such a fallback needs parentheses.
#assert(a orelse 0 > 5)                  // swc-expected-error {{parser_err_orelse_before_operator}}
#assert(a orelse b == c)                 // swc-expected-error {{parser_err_orelse_before_operator}}
#assert(a orelse b and c)                // swc-expected-error {{parser_err_orelse_before_operator}}
#assert(a orelse b ? c : d)              // swc-expected-error {{parser_err_orelse_before_operator}}
#assert(catch f() orelse x == 0)         // swc-expected-error {{parser_err_orelse_before_operator}}
