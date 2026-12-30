#global private

func missingBody()
{
    discard #code(renamed)
}   // swc-expected-error {{parser_err_code_needs_body}}
