#global private

const X = 1;                 // swc-expected-error {{parser_err_statement_semicolon}}
func increment()
{
    var i = 0; i += 1       // swc-expected-error {{parser_err_statement_semicolon}}
    return;                 // swc-expected-error {{parser_err_statement_semicolon}}
}
