#global private

func first(a, b: string)->string where result a or b     // swc-expected-error {{parser_err_clause_needs_word}}
{
    return a.count != 0 ? a : b
}

func give(a: *s32) where lends a     // swc-expected-error {{parser_err_clause_needs_word}}
{
    discard a
}
