#global private

0X2            // swc-expected-error {{lex_err_number_marker_case}}
0B10           // swc-expected-error {{lex_err_number_marker_case}}
2.5E-1         // swc-expected-error {{lex_err_number_marker_case}}
010            // swc-expected-error {{lex_err_leading_zero}}
0_00           // swc-expected-error {{lex_err_leading_zero}}
00.25E2        // swc-expected-error {{lex_err_leading_zero}}
