// Preserve leaves numeric literals untouched.
#test
{
    const Source = """#assert(0xAbCd == 0xAbCd)
                      #assert(0x8000_0000 == 0x8000_0000)
                      #assert(1_000_000 == 1_000_000)
                      #assert(3.14e10 == 3.14e10)
                      #assert(42_U32 == 42_U32)
                      """

    requireUnchanged(Source, "")
}

// Preserve explicit suffix syntax.
#test
{
    const Source = """#assert('A'_u8 == 65)
                      #assert(#typeof('\\n'_rune) == rune)
                      #assert(42_u32 == 42_u32)
                      """

    requireUnchanged(Source, "")
}

// Normalize hex digit separators.
#test
{
    const Source = "#assert(0xDEADBEEFCAFE == 0x1_2345678)\n"

    const Expected = "#assert(0xDEAD_BEEF_CAFE == 0x1234_5678)\n"

    const Style = """normalize-digit-separators = true
                     hex-digit-separator-group-size = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Normalize binary digit separators.
#test
{
    const Source = "#assert(0b1010101010 == 0b11110000_11110000)\n"

    const Expected = "#assert(0b10_1010_1010 == 0b1111_0000_1111_0000)\n"

    const Style = """normalize-digit-separators = true
                     hex-digit-separator-group-size = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Normalize decimal digit separators.
#test
{
    const Source = "#assert(1234567 == 12345)\n"

    const Expected = "#assert(1_234_567 == 12_345)\n"

    const Style = """normalize-digit-separators = true
                     decimal-digit-separator-group-size = 3
                     """
    requireFormat(Source, Expected, Style)
}

// Normalize float digit separators.
#test
{
    const Source = "#assert(12345.67890e12345 == 1.0)\n"

    const Expected = "#assert(12_345.678_90e12_345 == 1.0)\n"

    const Style = """normalize-digit-separators = true
                     decimal-digit-separator-group-size = 3
                     """
    requireFormat(Source, Expected, Style)
}

// Combined hex case and normalization.
#test
{
    const Source = "#assert(0XdeadBEEFcafe == 0Xff)\n"

    const Expected = "#assert(0xDEAD_BEEF_CAFE == 0xFF)\n"

    const Style = """hex-literal-case = upper
                     hex-literal-prefix-case = lower
                     normalize-digit-separators = true
                     hex-digit-separator-group-size = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Hex digits take either case.
#test
{
    const Source = "#assert(0xAbCd == 0xdead_beef)\n"
    requireFormat(Source, "#assert(0xABCD == 0xDEAD_BEEF)\n", "hex-literal-case = upper")
    requireFormat(Source, "#assert(0xabcd == 0xdead_beef)\n", "hex-literal-case = lower")
}

// Hex prefixes take either case.
#test
{
    const Source = "#assert(0xFF == 0XFF)\n"
    requireFormat(Source, "#assert(0XFF == 0XFF)\n", "hex-literal-prefix-case = upper")
    requireFormat(Source, "#assert(0xFF == 0xFF)\n", "hex-literal-prefix-case = lower")
}

// Exponents take either case.
#test
{
    const Source = "#assert(1.5e10 == 1.5E-3)\n"
    requireFormat(Source, "#assert(1.5E10 == 1.5E-3)\n", "float-exponent-case = upper")
    requireFormat(Source, "#assert(1.5e10 == 1.5e-3)\n", "float-exponent-case = lower")
}
