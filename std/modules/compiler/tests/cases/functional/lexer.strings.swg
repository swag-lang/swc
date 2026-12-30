#global #[Swag.StrictSafety]
#global private

using Core

private func flagsOf(text: string)->TokenFlags
{
    let lexed = lexText(text)
    Swag.require(lexed.unit.tokens.items.count == 2, text)
    return lexed.flagsOf(0)
}

// Strings on one line.
#test
{
    requireToken("\"\"", .StringLine)
    requireToken("\"abc\"", .StringLine)
    requireToken("\"a\\\"b\"", .StringLine)
    requireToken("\"\\\\\"", .StringLine)
    requireToken("\"// é /*\"", .StringLine)
    requireToken(quoted(#raw "\0\a\b\\\t\n\f\r\v\'\x7F\u00E9\U0001F600"), .StringLine)
    requireKinds("\"a\"\"b\"", [.StringLine, .StringLine])

    Swag.require(flagsOf("\"abc\"") == .Zero)
    Swag.require(flagsOf("\"a\\n\"") == .Escaped)
}

// Strings on several lines.
#test
{
    requireToken(tripled(""), .StringMultiLine)
    requireToken(tripled("a \"b\" \"\"c"), .StringMultiLine)
    requireToken(tripled("\\\""), .StringMultiLine)
    requireKinds("\"\"\"a\"\"\"\"b\"", [.StringMultiLine, .StringLine])

    Swag.require(flagsOf(tripled("a")) == .Zero)
    Swag.require(flagsOf(tripled("a\nb")) == .EolInside)
    Swag.require(flagsOf(tripled("a\\\nb")) == (.EolInside | .Escaped))
    Swag.require(flagsOf(tripled("a\\\r\nb")) == (.EolInside | .Escaped))
    Swag.require(flagsOf(tripled("a\\tb")) == .Escaped)
}

// The quotes of a string on several lines stand alone.
#test
{
    const Open   = "text follows the opening '\"\"\"' of a multi-line string; [help] start the text on the next line"
    const Close  = "text precedes the closing '\"\"\"' of a multi-line string; [help] move the closing quotes to their own line"
    const Indent = "line does not start with the indentation of the closing '\"\"\"'; [help] indent the line, or move the closing quotes left"

    requireToken(tripled("\n"), .StringMultiLine)
    requireToken(tripled("  \n  a\n\n \n  "), .StringMultiLine)
    requireToken(tripled("\r\n\ta\r\n\t"), .StringMultiLine)
    requireDiagnostic(tripled("ab\n"), .LexErrStringOpenLine, 3, 2, Open)
    requireDiagnostic(tripled("\\\n"), .LexErrStringOpenLine, 3, 1, Open)
    requireDiagnostic(tripled("\n a"), .LexErrStringCloseLine, 6, 3, Close)
    requireDiagnostic(tripled("\n a\n  "), .LexErrStringIndent, 4, 1, Indent)
    requireDiagnostic(tripled("\n  a\n\t"), .LexErrStringIndent, 4, 2, Indent)
}

// `#raw` makes the backslashes of the next string plain, whatever trivia separates them.
#test
{
    const Backslash = "\"\\\""
    for separator in ["", " ", "\n", "/*x*/", " // x\n"]
    {
        let text  = joined(joined("#raw", separator), Backslash)
        let lexed = lexText(text)
        requireKinds(text, [.ModifierRaw, .StringLine])
        Swag.require((lexed.flagsOf(1) & (.Raw | .Escaped)) == .Raw)
        Swag.require(lexed.textOf(1) == Backslash)
    }

    let lines = lexText("#raw \"\"\"\n\\\n\"\"\"")
    Swag.require(lines.unit.diagnostics.items.isEmpty())
    Swag.require(lines.flagsOf(1) == (.BlankBefore | .Raw | .EolInside))

    // It arms one string only.
    let second = lexText("#raw \"a\" \"b\"")
    Swag.require(second.flagsOf(2) == .BlankBefore)
}

// Characters.
#test
{
    requireToken("'a'", .Character)
    requireToken("'é'", .Character)
    requireToken("'😀'", .Character)
    requireToken("'\"'", .Character)
    requireToken(#raw "'\''", .Character)
    requireToken(#raw "'\\'", .Character)
    requireToken(#raw "'\xFF'", .Character)
    requireToken(#raw "'\u00E9'", .Character)
    requireToken(#raw "'\U0001F600'", .Character)
    Swag.require(flagsOf("'a'") == .Zero)
    Swag.require(flagsOf(#raw "'\n'") == .Escaped)
}

// A literal that never ends.
#test
{
    const Unclosed = "unclosed string literal; [help] add the closing quote"
    const Eol      = "newline inside a single-line string literal; [help] close the string with '\"' on the same line, or use a multi-line string '\"\"\" ... \"\"\"'"
    const Char     = "unclosed character literal; [help] add the closing quote"
    requireDiagnostic("a \"", .LexErrUnclosedString, 2, 1, Unclosed)
    requireDiagnostic("a \"bc", .LexErrUnclosedString, 2, 1, Unclosed)
    requireDiagnostic("a \"\"\"b\nc\"\"", .LexErrUnclosedString, 2, 3, Unclosed)
    requireDiagnostic("#raw \"\\", .LexErrUnclosedString, 5, 1, Unclosed)
    requireDiagnostic("a '", .LexErrUnclosedChar, 2, 1, Char)
    requireDiagnostic("a 'bc", .LexErrUnclosedChar, 2, 3, Char)
    requireDiagnostic("a 'b\nc", .LexErrUnclosedChar, 2, 2, Char)
    requireDiagnostic("a 'b\rc", .LexErrUnclosedChar, 2, 2, Char)

    // The next line is read again from its start.
    let lexed = lexText("\"ab\nlet")
    let item  = ref lexed.unit.diagnostics.items[0]
    Swag.require(item.id == .LexErrStringEol and item.start == 3 and item.length == 1)
    Swag.require(item.message == Eol)
    Swag.require(lexed.unit.tokens.items[1].kind == .KwdLet)
}

// A character literal holds one character.
#test
{
    const Empty = #raw "empty character literal; [help] write exactly one character or escape between the quotes, e.g. 'a' or '\n'"
    const Many = "characters; [help] use a string literal \"...\" for multiple characters"
    requireDiagnostic("a ''", .LexErrEmptyChar, 2, 2, Empty)
    requireDiagnostic("a 'xy'", .LexErrTooManyCharChar, 2, 4, joined("character literal contains 2 ", Many))
    requireDiagnostic(#raw "'éé\n'", .LexErrTooManyCharChar, 0, 8, joined("character literal contains 3 ", Many))
}

// An escape that does not exist.
#test
{
    const Any = "is not recognized; [help] after a backslash, use one of: 0 a b f n r t v x u U or the literal characters backslash, single-quote, or double-quote"
    requireDiagnostic(quoted(#raw "a\qb"), .LexErrInvalidEscape, 2, 2, joined("escape sequence '\\q' ", Any))
    requireDiagnostic(quoted(#raw "\N"), .LexErrInvalidEscape, 1, 2, #raw "escape sequence '\N' is not recognized; [help] use '\n' instead")
    requireDiagnostic(#raw "'\T'", .LexErrInvalidEscape, 1, 2, #raw "escape sequence '\T' is not recognized; [help] use '\t' instead")
    requireDiagnostic(quoted(#raw "\X41"), .LexErrInvalidEscape, 1, 2, joined("escape sequence '\\X' ", Any))

    // The range holds a whole character, and never leaves the text or the line.
    requireDiagnostic(quoted(#raw "\é"), .LexErrInvalidEscape, 1, 3, joined("escape sequence '\\é' ", Any))
    requireDiagnostic(#raw "'\é'", .LexErrInvalidEscape, 1, 3, joined("escape sequence '\\é' ", Any))
    requireDiagnostic("\"\\", .LexErrInvalidEscape, 1, 1, joined("escape sequence '\\' ", Any))
    requireDiagnostic("'\\", .LexErrInvalidEscape, 1, 1, joined("escape sequence '\\' ", Any))
    requireDiagnostic("\"\"\"\\", .LexErrInvalidEscape, 3, 1, joined("escape sequence '\\' ", Any))
    requireDiagnostic("\"a\\\nb\"", .LexErrInvalidEscape, 2, 1, joined("escape sequence '\\' ", Any))

    // A string continued after a backslash spans two lines.
    let lexed = lexText("\"a\\\r\nb\" c")
    Swag.require(lexed.textOf(0) == "\"a\\\r\nb\"")
    Swag.require(lexed.flagsOf(0) == (.Escaped | .EolInside))
}

// Hexadecimal escapes have a fixed number of digits.
#test
{
    const Takes2 = #raw "; [help] '\x' takes 2 digits, '\u' takes 4, '\U' takes 8 (expected 2)"
    const Takes4 = #raw "; [help] '\x' takes 2 digits, '\u' takes 4, '\U' takes 8 (expected 4)"
    const Takes8 = #raw "; [help] '\x' takes 2 digits, '\u' takes 4, '\U' takes 8 (expected 8)"
    const Empty = #raw "; [help] add the expected hex digits after '\x', '\u', or '\U'"
    const Digit = "does not belong in a hexadecimal literal; [help] use 0-9, a-f, or A-F"
    requireDiagnostic(quoted(#raw "\x4"), .LexErrIncompleteHexEscape, 1, 3, joined(#raw "incomplete hexadecimal escape '\x4'", Takes2))
    requireDiagnostic(quoted(#raw "\u004z"), .LexErrIncompleteHexEscape, 1, 5, joined(#raw "incomplete hexadecimal escape '\u004'", Takes4))
    requireDiagnostic(#raw "'\U0001F60'", .LexErrIncompleteHexEscape, 1, 9, joined(#raw "incomplete hexadecimal escape '\U0001F60'", Takes8))
    requireDiagnostic(quoted(#raw "\x"), .LexErrEmptyHexEscape, 1, 2, joined(#raw "empty hexadecimal escape '\x'", Empty))
    requireDiagnostic(#raw "'\u'", .LexErrEmptyHexEscape, 1, 2, joined(#raw "empty hexadecimal escape '\u'", Empty))
    requireDiagnostic(quoted(#raw "\xz"), .LexErrInvalidHexDigit, 3, 1, joined("digit 'z' ", Digit))
    requireDiagnostic(quoted(#raw "\x'"), .LexErrInvalidHexDigit, 3, 1, joined("digit ''' ", Digit))
    requireDiagnostic(quoted(#raw "\xé"), .LexErrInvalidHexDigit, 3, 2, joined("digit 'é' ", Digit))

    // The end of the text is not a digit.
    requireDiagnostic("\"\\x", .LexErrEmptyHexEscape, 1, 2, joined(#raw "empty hexadecimal escape '\x'", Empty))
    requireDiagnostic("\"\\U000", .LexErrIncompleteHexEscape, 1, 5, joined(#raw "incomplete hexadecimal escape '\U000'", Takes8))
}

// `\x` writes a byte, so a string only takes the ASCII ones.
#test
{
    const Text = "is outside ASCII; [help] use '\\u00E9' for Unicode text, or a 'u8' array for bytes"
    requireDiagnostic(quoted(#raw "\xE9"), .LexErrNonAsciiStringEscape, 1, 4, joined(#raw "string escape '\xE9' ", Text))
    requireDiagnostic(tripled(#raw "\xE9"), .LexErrNonAsciiStringEscape, 3, 4, joined(#raw "string escape '\xE9' ", Text))
}
