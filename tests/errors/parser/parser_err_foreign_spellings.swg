#global private

func colonReturn(x: s32): s32 => x          // swc-expected-error {{parser_err_return_type_needs_arrow}}
func missingReturn() s32 => 3              // swc-expected-error {{parser_err_return_type_needs_arrow}}

func spacedPostfix()
{
    f (1)                                  // swc-expected-error {{parser_err_spaced_postfix}}
    f/* keep */(1)                         // swc-expected-error {{parser_err_spaced_postfix}}
    discard g !{s32}(1)                    // swc-expected-error {{parser_err_spaced_postfix}}
}

func dottedRange()
{
    for i in 0..10 {}                      // swc-expected-error {{parser_err_range_spelling}}
}

func foreignPunctuation()
{
    discard Enum::Value                    // swc-expected-error {{parser_err_scope_spelling}}
    f(Enum::Value)                         // swc-expected-error {{parser_err_scope_spelling}}
    discard values[1:2]                     // swc-expected-error {{parser_err_slice_spelling}}
    discard values[:2]                      // swc-expected-error {{parser_err_slice_spelling}}
    discard values[1:]                      // swc-expected-error {{parser_err_slice_spelling}}
    n := 3                                 // swc-expected-error {{parser_err_short_declaration}}
}

alias ForeignType = Outer::Inner            // swc-expected-error {{parser_err_scope_spelling}}
