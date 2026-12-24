#global private

// 'const' belongs directly before the type it makes read-only, not before the sigil that holds it.
enum A1: const *s32 { Z }               // swc-expected-error {{parser_err_const_before_constructor}}
enum A2: const [..] s32 { Z }           // swc-expected-error {{parser_err_const_before_constructor}}
enum A3: const [4] s32 { Z }            // swc-expected-error {{parser_err_const_before_constructor}}
enum A4: const [*] s32 { Z }            // swc-expected-error {{parser_err_const_before_constructor}}
enum A5: *const *s32 { Z }              // swc-expected-error {{parser_err_const_before_constructor}}
enum A6: [..] const [..] s32 { Z }      // swc-expected-error {{parser_err_const_before_constructor}}
enum A7: [4] const *s32 { Z }           // swc-expected-error {{parser_err_const_before_constructor}}
func f1(x: const [..] u8) {}            // swc-expected-error {{parser_err_const_before_constructor}}
func f2()->const *s32 => null           // swc-expected-error {{parser_err_const_before_constructor}}
