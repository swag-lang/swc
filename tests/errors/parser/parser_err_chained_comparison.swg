#global private

// Comparisons do not chain: 'a == b == c' compares the boolean of 'a == b' with 'c'.
#assert(1 == 1 == true)                  // swc-expected-error {{parser_err_chained_comparison}}
#assert(1 < 2 == true)                   // swc-expected-error {{parser_err_chained_comparison}}
#assert(true == 1 < 2)                   // swc-expected-error {{parser_err_chained_comparison}}
#assert(1 < 2 < 3)                       // swc-expected-error {{parser_err_chained_comparison}}
#assert(1 <=> 2 == -1)                   // swc-expected-error {{parser_err_chained_comparison}}
#assert(x is s32 == true)                // swc-expected-error {{parser_err_chained_comparison}}
