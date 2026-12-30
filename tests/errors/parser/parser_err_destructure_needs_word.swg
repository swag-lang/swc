#global private

func needsWord()
{
    var left, right: s32
    (left, right) = (1, 2)     // swc-expected-error {{parser_err_destructure_needs_word}}
}

func needsPattern()
{
    destructure     // swc-expected-error {{parser_err_destructure_needs_pattern}}
}
