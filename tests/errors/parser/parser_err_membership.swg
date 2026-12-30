#global private

#assert(1 in ())                    // swc-expected-error {{parser_err_empty_membership}}
#assert(1 in (2) == false)           // swc-expected-error {{parser_err_chained_comparison}}
#assert(true == 1 not in (2))        // swc-expected-error {{parser_err_chained_comparison}}
#assert(not 1 in (2))                // swc-expected-error {{parser_err_not_before_operator}}
