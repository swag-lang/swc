#global private

func iterate()
{
    for 3 { break } // swc-expected-error {{parser_err_for_missing_binding}}
    for [1, 2] { break } // swc-expected-error {{parser_err_for_missing_binding}}
}
