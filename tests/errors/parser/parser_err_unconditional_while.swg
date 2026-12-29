#global private

func spin()
{
    while true { break } // swc-expected-error {{parser_err_unconditional_while}}
    while (true) { break } // swc-expected-error {{parser_err_unconditional_while}}
}
