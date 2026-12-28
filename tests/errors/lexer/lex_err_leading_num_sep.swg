#global private

// An exponent separator sits between its digits.
1e_5           // swc-expected-error {{lex_err_leading_num_sep}}
1e+_5          // swc-expected-error {{lex_err_leading_num_sep}}
