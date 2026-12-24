#global private

func first(a, b: string)->string where result a or b     // swc-expected-error {{parser_err_clause_needs_word}}
{
    return a.count != 0 ? a : b
}

func same(a: string)->string where result a     // swc-expected-error {{parser_err_clause_needs_word}}
{
    return a
}

// Right: a loan without a group ends with the call.
func give(a: *s32) where lends a
{
    discard a
}
