#global private

// A shift or a bit operator binds looser than arithmetic, which a reader of C can expect to be
// otherwise, so an arithmetic operand of one needs parentheses.
#assert(1 << 2 + 3)                      // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
#assert(1 + 2 << 3)                      // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
#assert(8 >> 1 * 1)                      // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
#assert(1 & 2 - 1)                       // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
#assert(2 * 3 | 1)                       // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
#assert(1 ^ 2 % 3)                       // swc-expected-error {{parser_err_mixed_bit_arithmetic}}
