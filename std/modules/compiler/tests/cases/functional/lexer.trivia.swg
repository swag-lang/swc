#global #[Swag.StrictSafety]
#global private

using Core

private const NotUtf8 = "source file is not valid UTF-8; [help] save the file using UTF-8 encoding"

// Comments leave no token.
#test
{
    requireKinds("", [])
    requireKinds(" \t\v\f\r\n", [])
    requireKinds("//", [])
    requireKinds("// a /* b", [])
    requireKinds("a // b\nc", [.Identifier, .Identifier])
    requireKinds("a // b\rc", [.Identifier, .Identifier])
    requireKinds("/**/", [])
    requireKinds("/***/", [])
    requireKinds("/* a */b", [.Identifier])
    requireKinds("/* \" */b", [.Identifier])
    requireKinds("/* // */b", [.Identifier])
}

// A comment parts two tokens as a blank does, and keeps the line breaks found before it.
#test
{
    Swag.require(lexText("a/* c */(").flagsOf(1) == .BlankBefore)
    Swag.require(lexText("a /* c */(").flagsOf(1) == .BlankBefore)
    Swag.require(lexText("a\n/* c */[").flagsOf(1) == (.BlankBefore | .EolBefore))
    Swag.require(lexText("a // c\n[").flagsOf(1) == (.BlankBefore | .EolBefore))
    Swag.require(lexText("a/*\n*/{").flagsOf(1) == (.BlankBefore | .EolBefore))
}

// Block comments nest.
#test
{
    requireKinds("/* /* a */ b */c", [.Identifier])
    requireKinds("/*/**/*/c", [.Identifier])
    requireKinds("/*/*/*//**/*/c*/*/d", [.Identifier])

    var text: String
    for _ in 100
    {
        text.append("/* * / ")
    }

    for _ in 100
    {
        text.append("*/")
    }

    text.append("x")
    requireKinds(text, [.Identifier])
}

#test
{
    const Unclosed = "unclosed block comment; [help] add '*/' to close it before the end of the file"
    requireDiagnostic("a /*", .LexErrUnclosedComment, 2, 2, Unclosed)
    requireDiagnostic("a /*/", .LexErrUnclosedComment, 2, 2, Unclosed)
    requireDiagnostic("a /* /* */ b", .LexErrUnclosedNestedComment, 5, 2, "block comment needs another '*/' because this '/*' opens a nested comment; [help] close the outer comment, or separate '/' and '*' if they are comment text")
}

// The UTF-8 mark is skipped; the marks of other encodings are refused.
#test
{
    let lexed = lexText("\uFEFFlet")
    Swag.require(lexed.unit.diagnostics.items.isEmpty())
    Swag.require(lexed.unit.tokens.items[0].start == 3)
    Swag.require(lexed.unit.tokens.items[0].kind == .KwdLet)
    requireKinds("\uFEFF", [])

    const Marks: [?] struct { bytes: [4] u8, count: u32 } = [
        {[0xFE, 0xFF, 0x00, 0x61], 4},
        {[0xFF, 0xFE, 0x61, 0x00], 4},
        {[0x00, 0x00, 0xFE, 0xFF], 4},
        {[0x0E, 0xFE, 0xFF, 0x00], 3},
        {[0xFB, 0xEE, 0x28, 0x00], 3},
        {[0xF7, 0x64, 0x4C, 0x00], 3},
        {[0xDD, 0x73, 0x66, 0x73], 4},
        {[0x84, 0x31, 0x95, 0x33], 4}]
    for ref mark in Marks
    {
        requireDiagnostic(cast(string, mark.bytes[until mark.count]), .LexErrNotUtf8, 0, 0, NotUtf8)
    }
}

// Bytes and characters no token can start with.
#test
{
    const Refused = "is not allowed in source code; [help] remove this character, or enclose it in a comment or literal"
    requireDiagnostic("a é", .LexErrInvalidChar, 2, 2, joined("character U+00E9 ", Refused))
    requireDiagnostic("a 😀 b", .LexErrInvalidChar, 2, 4, joined("character U+1F600 ", Refused))
    requireDiagnostic("a\uFEFF", .LexErrInvalidChar, 1, 3, joined("character U+FEFF ", Refused))
    requireDiagnostic("a `", .LexErrInvalidChar, 2, 1, joined("character U+0060 ", Refused))
    requireDiagnostic("a $", .LexErrInvalidChar, 2, 1, joined("character U+0024 ", Refused))
    requireDiagnostic("a \x01", .LexErrInvalidChar, 2, 1, joined("character U+0001 ", Refused))

    let invalid:   [5] u8 = ['a', ' ', 0xC3, ' ', 'b']
    let truncated: [4] u8 = ['a', ' ', 0xE2, 0x82]
    requireDiagnostic(cast(string, invalid[to]), .LexErrNotUtf8, 2, 1, NotUtf8)
    Swag.require(lexText(cast(string, truncated[to])).unit.diagnostics.errorCount == 2)
}

// A zero byte is refused once, wherever it is, and hides nothing.
#test
{
    requireDiagnostic("a\0b", .LexErrNotUtf8, 1, 1, NotUtf8)
    requireDiagnostic("/*\0*/b", .LexErrNotUtf8, 2, 1, NotUtf8)
    requireDiagnostic("\"\0\"b", .LexErrNotUtf8, 1, 1, NotUtf8)
    requireDiagnostic("\"\"\"\0\"\"\"b", .LexErrNotUtf8, 3, 1, NotUtf8)
    requireDiagnostic("'\0a'", .LexErrNotUtf8, 1, 1, NotUtf8)
    requireDiagnostic("\0\0a\0", .LexErrNotUtf8, 0, 1, NotUtf8)

    // What surrounds the byte still separates the tokens.
    let lexed = lexText("1\n\0_x\0y")
    Swag.require(lexed.unit.tokens.items.count == 4)
    Swag.require(lexed.unit.tokens.items[1].kind == .Identifier)
    Swag.require(lexed.flagsOf(1) == (.BlankBefore | .EolBefore))
    Swag.require(lexed.flagsOf(2) == .Zero)
}

private func isSkipped(text: string, options: LexOptions = {})->bool
{
    let lexed = lexText(text, options)
    Swag.require(lexed.unit.diagnostics.items.isEmpty(), text)

    // An excluded source stops at its directive.
    let tokens = ref lexed.unit.tokens
    Swag.require(tokens.items.back().kind == .EndOfFile)
    Swag.require(not tokens.skipped or tokens.items[tokens.items.count - 2].kind == .CompilerGlobal)
    return tokens.skipped
}

// A false `#global if` excludes the source.
#test
{
    Swag.require(isSkipped("#global if false"))
    Swag.require(isSkipped("#global if false\nlet a = 1"))
    Swag.require(isSkipped("#global private\n#global if false"))
    Swag.require(not isSkipped("#global if true"))
    Swag.require(not isSkipped("#global private"))
    Swag.require(not isSkipped("#global if false", {neverSkip: true}))

    let onLinux   = LexOptions{os: .Linux}
    let onWindows = LexOptions{os: .Windows}
    Swag.require(isSkipped("#global if #os == Swag.TargetOs.Windows", onLinux))
    Swag.require(not isSkipped("#global if #os == Swag.TargetOs.Windows", onWindows))
    Swag.require(not isSkipped("#global if #os != Swag.TargetOs.Windows", onLinux))
    Swag.require(isSkipped("#global if #os!=Swag.TargetOs.Windows", onWindows))

    Swag.require(isSkipped("#global if #command == Swag.CompilerCommand.Test"))
    Swag.require(not isSkipped("#global if #command == Swag.CompilerCommand.Test", {command: .Test}))
    Swag.require(not isSkipped("#global if #command == Swag.CompilerCommand.Format", {command: .Format}))
    Swag.require(isSkipped("#global if #command != Swag.CompilerCommand.Build"))
}

// A condition the lexer cannot decide alone keeps the source.
#test
{
    Swag.require(not isSkipped("#global if false or true"))
    Swag.require(not isSkipped("#global if false\nor true"))
    Swag.require(not isSkipped("#global if false /* x */ or true"))
    Swag.require(not isSkipped("#global if false // x\n or true"))
    Swag.require(not isSkipped("#global if false // x\r or true"))
    Swag.require(not isSkipped("#global if false == false"))
    Swag.require(not isSkipped("#global if (false)"))
    Swag.require(not isSkipped("#global if not true"))
    Swag.require(not isSkipped("#global if falsey"))
    Swag.require(not isSkipped("#global if #arch == Swag.TargetArch.X86_64"))
    Swag.require(not isSkipped("#global if #os == Swag.CompilerCommand.Test"))
    Swag.require(not isSkipped("#global if #os == Swag.TargetOs.Haiku"))
    Swag.require(not isSkipped("#global if #os"))
    Swag.require(not isSkipped("#global if"))
    Swag.require(isSkipped("#global if false /* a /* b */ */ // c\n; let x = 0"))
    Swag.require(isSkipped("#global if false\n#[A]"))
}

// A misspelled instruction suggests the nearest one.
#test
{
    requireDiagnostic("#glob", .ParserErrInvalidCompiler, 0, 5, "unknown compiler instruction: '#glob'; [help] use '#global' instead")
    requireDiagnostic("a #assrt", .ParserErrInvalidCompiler, 2, 6, "unknown compiler instruction: '#assrt'; [help] use '#assert' instead")
    requireDiagnostic("#golbal", .ParserErrInvalidCompiler, 0, 7, "unknown compiler instruction: '#golbal'; [help] use '#global' instead")
    for word in ["#", "#zzzzzz", "#callerlocations_of", "#a_name_that_is_longer_than_every_compiler_word"]
    {
        let text = Format.toString("unknown compiler instruction: '%'; [help] check the spelling of the instruction name", word)
        requireDiagnostic(word, .ParserErrInvalidCompiler, 0, cast(u32, word.count), text)
    }

    requireKinds("#callerlocation", [.CompilerCallerLocation])
}
