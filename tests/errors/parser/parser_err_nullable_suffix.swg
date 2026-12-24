#global private

// The nullable suffix '?' was replaced by the 'maybe' prefix.
enum A1: *s32? { Z }                    // swc-expected-error {{parser_err_nullable_suffix}}
enum A2: [..] s32? { Z }                // swc-expected-error {{parser_err_nullable_suffix}}
enum A3: *(s32?) { Z }                  // swc-expected-error {{parser_err_nullable_suffix}}
func f1(x: string?) {}                  // swc-expected-error {{parser_err_nullable_suffix}}
func f2()->*s32? => null                // swc-expected-error {{parser_err_nullable_suffix}}
var V1: [3] *s32?                       // swc-expected-error {{parser_err_nullable_suffix}}
