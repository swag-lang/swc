#global #[Swag.StrictSafety]
#global private

// Integers of the three bases.
#test
{
    requireToken("0", .NumberInteger)
    requireToken("123", .NumberInteger)
    requireToken("1_000_000", .NumberInteger)
    requireToken("0b0", .NumberBin)
    requireToken("0b1010_0101", .NumberBin)
    requireToken("0b_1", .NumberBin)
    requireToken("0xF", .NumberHex)
    requireToken("0xfF_00_aB", .NumberHex)
    requireToken("0x_1", .NumberHex)
    requireToken("0xe", .NumberHex)
}

// A point or an exponent makes a float.
#test
{
    requireToken("1.5", .NumberFloat)
    requireKinds("1.", [.NumberInteger, .SymDot])
    requireToken("1_0.2_5", .NumberFloat)
    requireToken("1e10", .NumberFloat)
    requireToken("1e+1_0", .NumberFloat)
    requireToken("2.5e-3", .NumberFloat)
    requireKinds("1.e5", [.NumberInteger, .SymDot, .Identifier])
    requireKinds("1.max(2)", [.NumberInteger, .SymDot, .Identifier, .SymLeftParen, .NumberInteger, .SymRightParen])
    requireKinds("1._5", [.NumberInteger, .SymDot, .Identifier])
    requireKinds(".5", [.SymDot, .NumberInteger])
    requireKinds("-1", [.SymMinus, .NumberInteger])
    requireKinds("1.5.x", [.NumberFloat, .SymDot, .Identifier])
    requireKinds("1..2", [.NumberInteger, .SymDotDot, .NumberInteger])
    requireKinds("1..", [.NumberInteger, .SymDotDot])
}

// A suffix is a `_` marker followed by a name.
#test
{
    requireKinds("10_u32", [.NumberInteger, .SymLiteralSuffixStart, .TypeU32])
    requireKinds("0b1_u8", [.NumberBin, .SymLiteralSuffixStart, .TypeU8])
    requireKinds("0xFF_u8", [.NumberHex, .SymLiteralSuffixStart, .TypeU8])
    requireKinds("1.5_f32", [.NumberFloat, .SymLiteralSuffixStart, .TypeF32])
    requireKinds("1e5_f64", [.NumberFloat, .SymLiteralSuffixStart, .TypeF64])
    requireKinds("5_km", [.NumberInteger, .SymLiteralSuffixStart, .Identifier])
    requireKinds("5_#Mine", [.NumberInteger, .SymLiteralSuffixStart, .SharpIdentifier])
    requireKinds("'a'_u8", [.Character, .SymLiteralSuffixStart, .TypeU8])
    requireKinds("\"a\"_x", [.StringLine, .SymLiteralSuffixStart, .Identifier])

    // An empty suffix is the parser's to report.
    requireKinds("1_", [.NumberInteger, .SymLiteralSuffixStart])
    requireKinds("1_ + 2", [.NumberInteger, .SymLiteralSuffixStart, .SymPlus, .NumberInteger])

    // A name on the next line is a name.
    requireKinds("1\n_x", [.NumberInteger, .Identifier])
    requireKinds("1/*\n*/_x", [.NumberInteger, .Identifier])
}

// The hexadecimal digits `f32` are a suffix only when nothing extends them.
#test
{
    requireKinds("0x1_f32", [.NumberHex, .SymLiteralSuffixStart, .TypeF32])
    requireKinds("0x1_f64)", [.NumberHex, .SymLiteralSuffixStart, .TypeF64, .SymRightParen])
    requireToken("0x1234_F320", .NumberHex)
    requireToken("0x1_f64a", .NumberHex)
    requireToken("0x1_F32_0000", .NumberHex)
    requireToken("0x1_F32", .NumberHex)
    requireToken("0x1_f3", .NumberHex)
    requireToken("0x1_f33", .NumberHex)
}

// Separators stand alone, between two digits.
#test
{
    const Doubled  = "consecutive '_' separators in numeric literal; [help] use at most one '_' between digits"
    const Leading  = "leading '_' before the exponent digits; [help] place '_' only between digits"
    const Trailing = "trailing '_' in numeric literal; [help] remove it, or place it between two digits"
    requireDiagnostic("1__2", .LexErrConsecutiveNumSep, 1, 2, Doubled)
    requireDiagnostic("1____2", .LexErrConsecutiveNumSep, 1, 4, Doubled)
    requireDiagnostic("0xF__F", .LexErrConsecutiveNumSep, 3, 2, Doubled)
    requireDiagnostic("1e_5", .LexErrLeadingNumSep, 2, 1, Leading)
    requireDiagnostic("1e+_5", .LexErrLeadingNumSep, 3, 1, Leading)
    requireDiagnostic("1_+2", .LexErrTrailingNumSep, 1, 1, Trailing)
    requireDiagnostic("1_.5", .LexErrTrailingNumSep, 1, 1, Trailing)
    requireDiagnostic("1.5_)", .LexErrTrailingNumSep, 3, 1, Trailing)
    requireDiagnostic("0x1_)", .LexErrTrailingNumSep, 3, 1, Trailing)
}

// A prefix or an exponent needs digits.
#test
{
    const NoHex = "hexadecimal literal '0x' has no digits; [help] add at least one digit in 0-9, a-f, or A-F"
    const NoBin = "binary literal '0b' has no digits; [help] add at least one binary digit (0 or 1)"
    const NoExp = "exponent has no digits; [help] write the exponent as 'e' followed by an optional sign and one or more digits, as in '1e10' or '2.5e-3'"
    requireDiagnostic("0x", .LexErrMissingHexDigit, 0, 2, NoHex)
    requireDiagnostic("0x_)", .LexErrMissingHexDigit, 0, 3, NoHex)
    requireDiagnostic("0xg", .LexErrMissingHexDigit, 0, 2, NoHex)
    requireDiagnostic("0b", .LexErrMissingBinDigit, 0, 2, NoBin)
    requireDiagnostic("0b2", .LexErrMissingBinDigit, 0, 2, NoBin)
    requireDiagnostic("1e", .LexErrMissingExponent, 1, 1, NoExp)
    requireDiagnostic("1e+", .LexErrMissingExponent, 2, 1, NoExp)
    requireDiagnostic("1.5E-;", .LexErrMissingExponent, 4, 1, NoExp)
}

// A digit outside the base, and a name glued to a number.
#test
{
    const Suffix = "is attached to a numeric literal; [help] separate it with a space, or write a literal suffix after '_' as in '10_u32'"
    requireDiagnostic("0b12", .LexErrInvalidBinDigit, 3, 1, "digit '2' does not belong in a binary literal; [help] use only '0' or '1'")
    requireDiagnostic("0b1a", .LexErrInvalidBinDigit, 3, 1, "digit 'a' does not belong in a binary literal; [help] use only '0' or '1'")
    requireDiagnostic("0xFg", .LexErrInvalidHexDigit, 3, 1, "digit 'g' does not belong in a hexadecimal literal; [help] use 0-9, a-f, or A-F")
    requireDiagnostic("123abc", .LexErrInvalidNumberSuffix, 3, 3, joined("identifier 'abc' ", Suffix))
    requireDiagnostic("1.5x_y z", .LexErrInvalidNumberSuffix, 3, 3, joined("identifier 'x_y' ", Suffix))
    requireDiagnostic("1e5u32", .LexErrInvalidNumberSuffix, 3, 3, joined("identifier 'u32' ", Suffix))
}

// A number reports its first error only.
#test
{
    let lexed = lexText("1__2__3e")
    Swag.require(lexed.unit.diagnostics.items.count == 1)
    Swag.require(lexed.unit.diagnostics.items[0].id == .LexErrConsecutiveNumSep)
}
