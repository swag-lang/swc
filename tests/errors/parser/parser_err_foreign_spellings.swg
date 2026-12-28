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

func foreignTypes(x: Shape<s32, f32>) {}   // swc-expected-error {{parser_err_angle_generic}}
func foreignCall() { f<s32>(1) }           // swc-expected-error {{parser_err_angle_generic}}
func foreignCast(x: u32)->s32 => x as s32  // swc-expected-error {{parser_err_infix_cast_spelling}}
func parameter(const x: s32) {}            // swc-expected-error {{parser_err_const_parameter}}

func foreignStatements(x: s32, value: maybe *s32)->s32
{
    var i = 1
    i++                                   // swc-expected-error {{parser_err_postfix_update}}
    i--                                   // swc-expected-error {{parser_err_postfix_update}}
    var a, b = 1, 2                        // swc-expected-error {{parser_err_multiple_initializers}}
    discard value orelse return 0          // swc-expected-error {{parser_err_orelse_return}}

    if x == 0 {}
    elif x == 1 {}                         // swc-expected-error {{parser_err_elif_spelling}}

    switch x
    {
    case 1 { discard i }                   // swc-expected-error {{parser_err_case_brace}}
    default: discard i
    }

    return x
}
