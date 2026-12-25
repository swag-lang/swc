#global private

#assert('\x41' == 'A')
#assert('\x61' == 'a')
#assert('\x30' == '0')
#assert('\x0A' == '\n')
#assert('\x0D' == '\r')
#assert('\x09' == '\t')
#assert('\x00' == '\0')
#assert('\xFF' == 'ÿ')

#assert(#stringof("\n", "\t") == "\n\t")
#assert(#stringof("\r", "\n") == "\r\n")
#assert("A\\B" == #raw "A\B")
#assert("The quote is: \"Hello\"" == "The quote is: \"Hello\"")
#assert("Line one.\r\nLine two." == "Line one.\r\nLine two.")
#assert(#stringof("A", "\n", "B") == "A\nB")
#assert("Hello\u0020World" == "Hello World")
#assert("Quote: \"test\"" == "Quote: \"test\"")

#assert('A' == 'A')
#assert('\'' == '\'')
#assert('\"' == '"')
#assert('\\' == '\\')
#assert('\n' == '\n')
#assert('\t' == '\t')
#assert('\r' == '\r')
#assert('\0' == '\0')

#assert("\x41" == "A")
#assert("\x61" == "a")
#assert("\x0A" == "\n")
#assert("\x0D" == "\r")
#assert("\x09" == "\t")
#assert("\x00" == "\0")

#assert("\u0041" == "A")
#assert("\u000D" == "\r")
#assert("\u000A" == "\n")
#assert("\u0009" == "\t")
#assert("\u2603" == "☃")
#assert("\U0001F600" == "😀")

#assert("\b" == "\b")
#assert("\f" == "\f")
#assert("\v" == "\v")

#assert("\r" == "\r")
#assert("\r\n" != "\n")
#assert("\n" != "\r")
#assert("\t" != " ")

#assert("\0" == "\0")
#assert(#stringof("", "\0", "") == "\0")

#assert("\x42" == "B")
#assert("\x7F".count == 1)
#assert("\x7F"[0] == 0x7F)
#assert("""\x7F""" == "\x7F")

#assert("\u0000" == "\0")
#assert("\u0061" == "a")
#assert("\u00E9" == "é")
#assert("\u00FF" == "ÿ")
#assert("\u00FF".count == 2)
#assert("\u4E00" == "一")

#assert("\U00000041" == "A")
#assert("\U0010FFFF" == "\U0010FFFF")
#assert("\U00000000" == "\0")

#assert(#raw "Line\nNo\tEscape" == "Line\\nNo\\tEscape")
#assert(#raw "C:\Path\To\File" == "C:\\Path\\To\\File")
#assert(#raw "\n" == "\\n")
#assert(#raw "\xFF" == "\\xFF")
#assert(#raw """\xFF""" == "\\xFF")
// A quote is literal inside a raw literal. It cannot sit right before the closing
// delimiter, so the text continues after it.
#assert(#raw """\"end""" == "\\\"end")

#assert("Path\\" == "Path\\")
#assert("\\\\" == "\\\\")
#assert("C:\\\\" == "C:\\\\")
#assert(#raw "C:\\" == "C:\\\\")

const Eol = #raw """


    """

const MultiPhysicalEol = """
    x
    y

    """
#assert(MultiPhysicalEol == "x\ny\n")

const MultiAlign = """
    this is
    a
    string

    """
#assert(MultiAlign == #stringof("this is", Eol, "a", Eol, "string", Eol))

const RawAlign = #raw """
    this is
    a
    string

    """
#assert(RawAlign == #stringof("this is", Eol, "a", Eol, "string", Eol))

const MultiKeepShorter = """
    first
    second
    third
      fourth

    """
#assert(MultiKeepShorter == #stringof("first", Eol, "second", Eol, "third", Eol, "  fourth", Eol))

const MultiTrimAfterContinuation = """
    this is
    a
    string

    """
#assert(MultiTrimAfterContinuation == #stringof("this is", Eol, "a", Eol, "string", Eol))

// An escaped backslash at the end of a line does not join it to the next one.
const MultiEscapedBackslash = """
    a \\
    b \
    c \\\
    d

    """
#assert(MultiEscapedBackslash == #stringof("a \\", Eol, "b c \\d", Eol))

// The value is what stands between the lines of the quotes: the indentation of the closing ones is
// removed, and neither the line ending after the opening quotes nor the one before the closing ones
// is part of it.
const Bare = """
    two
      lines
    """
#assert(Bare == "two\n  lines")

const BlankEnds = """

    text

    """
#assert(BlankEnds == "\ntext\n")

const Nothing = """
    """
#assert(Nothing == "")

// The column of the quotes changes nothing, and a blank line may hold less than the indentation.
const AFarLongerName = """
    two

      lines
    """
#assert(AFarLongerName == "two\n\n  lines")

const AtTheMargin = #raw """
a\b
  c
"""
#assert(AtTheMargin == "a\\b\n  c")

