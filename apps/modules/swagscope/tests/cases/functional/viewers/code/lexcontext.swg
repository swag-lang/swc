#global private

using Core, Pixel, Gui, Viewers

alias Style = Code.GenericLexer.Style

// Reads the window the view holds, then the lexical state its scans look for.
func settleLexicalState(host: *Testing.HeadlessHost, view: *Code.Panel)
{
    completeLoading(host, "the source and its lexical state to load", func|view|()->bool => view.loadTimer != null or view.lexLoad.started)
    discard host.render(view)
}

func styleAtLine(view: *Code.Panel, token: string)->RichEditStyleRef
{
    let text   = view.editor.textAndStyles()
    let offset = Utf8.fromUnicode(text.text.toSlice()).indexOf(token)
    Swag.require(offset != Swag.U64.Max, token)
    return text.styles[offset]
}

// Opens a file whose `opening` line starts a construct that a long run of lines continues, jumps
// far inside it, and expects the lines there to keep the construct's style.
func requireStateAfterSeek(extension, opening, closing: string, style: RichEditStyleRef)
{
    let fileName = Testing.tempFilePath("scope-lexcontext-", extension)
    defer discard catch File.delete(fileName)
    var source: String = "int first = 1;\n"
    source += opening
    let line = "return value + other; if while\n"
    while source.length < 900 * 1024
    {
        source += line
    }

    let inside = source.length - 100 * 1024
    source += closing
    source += "int last = 2;\n"
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = Code.Panel.create(ref host.root, fileName)
    view.resize(900, 600)
    view.applyLayout()
    settleLexicalState(ref host, view)

    // The seek lands far from the opening line, which the window does not hold.
    Swag.require(view.revealOffset(inside, "", caret: true))
    settleLexicalState(ref host, view)
    Swag.require(view.residentStart > opening.count + 16)
    Swag.require(view.lexer.seeded)
    Swag.require(styleAtLine(view, "return") == style)
    Swag.require(view.lexCheckpoints.count > 0)

    // The state of a window already seen is known at once.
    let start = view.residentStart
    Swag.require(view.revealOffset(0, "", caret: true))
    settleLexicalState(ref host, view)
    Swag.require(view.revealOffset(inside, "", caret: true))
    Swag.require(view.residentStart == start and view.lexer.seeded and not view.lexLoad.started)
    settleLexicalState(ref host, view)
    Swag.require(styleAtLine(view, "return") == style)

    discard view.retire()
}

// A block comment opened before the window still colors it.
#test
{
    requireStateAfterSeek(".cpp", "/*\n", "*/\n", cast(RichEditStyleRef, Style.Comment))
}

// So does a multiline literal, in the generic lexer and in the Swag one.
#test
{
    requireStateAfterSeek(".py", "text = \"\"\"\n", "\"\"\"\n", cast(RichEditStyleRef, Style.String))
}

#test
{
    requireStateAfterSeek(".swg", "/* /*\n*/\n", "*/\n", cast(RichEditStyleRef, RichEditLexerSwag.Style.Comment))
}
