#global private

using Swag, Core

#test
{
    var line: RichEditLine
    line.chars.add('x')
    line.styles.add(0)
    Swag.require(line.runeAt(0) == 'x')
    line.setStyleAt(0, 7)
    Swag.require(line.styleAt(0) == 7)
    Swag.require(line.setLexerState(12))
    Swag.require(not line.setLexerState(12))
    Swag.require(line.lexerState() == 12)
    line.dirtyStyle = false
    line.markStyleDirty()
    Swag.require(line.dirtyStyle)
}

// The line-number gutter holds at least three digits, widens for longer numbers, and moves the
// text and the caret past it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 200})
    ed.marginLeft = 4
    ed.setText("first\nsecond")
    Swag.require(ed.leftMargin() == 4)

    ed.setFlags(.LineNumbers)
    let advance = ed.xGlyphSize().x
    Swag.require(ed.leftMargin() == 4 + 6 * advance)
    Swag.require(ed.cursorDisplayPosition({1, 0}).x == ed.leftMargin())

    ed.setFirstLineNumber(99_999)
    Swag.require(ed.leftMargin() == 4 + 9 * advance)
}

// The built-in namespace keeps its own style while its member retains the semantic style.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 200})
    var lexer: RichEditLexerSwag
    ed.setLexer(ref lexer)
    ed.setText("Swag.assert(value)\nSwag.vecSplat(value)\nSwag.CompilerCommand.Test\nSwag.custom(value)\nUserSwag.assert(value)\n#[Swag.Inline]\nunwrap nullable\nunwrapped\nSwag.vecMulRoundQ15(value)")
    ed.lexAll()

    Swag.require(ed.runeAt({0, 0}).style == RichEditLexerSwag.Style.Namespace)
    Swag.require(ed.runeAt({0, 4}).style == RichEditLexerSwag.Style.Default)
    Swag.require(ed.runeAt({0, 5}).style == RichEditLexerSwag.Style.Intrinsic)
    Swag.require(ed.runeAt({1, 0}).style == RichEditLexerSwag.Style.Namespace)
    Swag.require(ed.runeAt({1, 5}).style == RichEditLexerSwag.Style.Builtin)
    Swag.require(ed.runeAt({2, 0}).style == RichEditLexerSwag.Style.Namespace)
    Swag.require(ed.runeAt({2, 5}).style == RichEditLexerSwag.Style.Class)
    Swag.require(ed.runeAt({3, 0}).style == RichEditLexerSwag.Style.Namespace)
    Swag.require(ed.runeAt({3, 5}).style == RichEditLexerSwag.Style.Function)
    Swag.require(ed.runeAt({4, 0}).style == RichEditLexerSwag.Style.Class)
    Swag.require(ed.runeAt({5, 0}).style == RichEditLexerSwag.Style.Preprocessor)
    Swag.require(ed.runeAt({5, 2}).style == RichEditLexerSwag.Style.Namespace)
    Swag.require(ed.runeAt({5, 6}).style == RichEditLexerSwag.Style.Default)
    Swag.require(ed.runeAt({5, 7}).style == RichEditLexerSwag.Style.Preprocessor)
    Swag.require(ed.runeAt({6, 0}).style == RichEditLexerSwag.Style.Keyword)
    Swag.require(ed.runeAt({7, 0}).style == RichEditLexerSwag.Style.Default)
    Swag.require(ed.runeAt({8, 5}).style == RichEditLexerSwag.Style.Builtin)
}

// Every named compiler token has a highlighting style. Operators made of punctuation are
// deliberately outside this comparison, as are contextual identifiers handled by the parser.
#test
{
    // The tables of the compiler, whose rows are `table.set(.KwdFunc, "func")` and `{.Abs, "abs", ...}`.
    const Tokens     = #include("../../../../../compiler/src/syntax/tokenkind.swg")
    const Intrinsics = #include("../../../../../compiler/src/syntax/intrinsickind.swg")
    var tokens: Array!{string}
    var source: String
    for row in Tokenize.splitLines(cast(string, Tokens))
    {
        let fields = Tokenize.split(row, '"'_u8, maxSplit: 2)
        if fields.count == 3 and
           Utf8.contains(fields[0], "table.set(.") and
           not Utf8.contains(fields[0], "(.Sym")
        {
            tokens.add(fields[1])
            source += fields[1]
            source += "\n"
        }
    }

    for row in Tokenize.splitLines(cast(string, Intrinsics)) where Utf8.startsWith(row, "    {.")
    {
        let fields = Tokenize.split(row, '"'_u8, maxSplit: 2)
        source += "Swag."
        source += fields[1]
        source += "\n"
    }

    // These views stay valid, since the text is complete.
    for row in Tokenize.splitLines(source.toString()) where Utf8.startsWith(row, "Swag.")
    {
        tokens.add(row)
    }

    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 460, 180})
    var lexer: RichEditLexerSwag
    editor.setLexer(ref lexer)
    editor.setText(source)
    editor.lexAll()

    Swag.require(tokens.count >= 250)
    using RichEditLexerSwag.Style
    var roundQ15Line: u64 = Swag.U64.Max
    for word, line in tokens
    {
        let first = Utf8.startsWith(word, "Swag.") ? 5_u64 : 0_u64
        let style = editor.runeAt({line, first}).style
        Swag.require(style != Default and style != Error and style != Class, word)
        if word == "Swag.vecMulRoundQ15"
        {
            roundQ15Line = line
        }
    }

    Swag.require(roundQ15Line != Swag.U64.Max and
                 editor.runeAt({roundQ15Line, 5}).style == Builtin)
}

// Raw and multiline strings use the compiler's delimiters. A broken single-line literal
// must never hide code on the next line, and an operator must not be swallowed by a number.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 460, 180})
    var lexer: RichEditLexerSwag
    editor.setLexer(ref lexer)
    editor.setText("#raw /* gap\n*/ \"C:\\\" parallel\n\"\"\" // inside\n\"x\"\n\"\"\" is\n\"broken\nnot 0xFF+1 1..2 1E-3\n#raw \"\"\"\n\\\"\"\" return\n// scope\nscope\n1.limit(2)")
    editor.lexAll()

    using RichEditLexerSwag.Style
    Swag.require(editor.runeAt({1, 3}).style == String)
    Swag.require(editor.runeAt({1, 9}).style == Control)
    Swag.require(editor.runeAt({2, 4}).style == String)
    Swag.require(editor.runeAt({3, 0}).style == String)
    Swag.require(editor.runeAt({4, 4}).style == Control)
    Swag.require(editor.runeAt({6, 0}).style == Control)
    Swag.require(editor.runeAt({6, 8}).style == Default)
    Swag.require(editor.runeAt({6, 12}).style == Default)
    Swag.require(editor.runeAt({6, 17}).style == Numeric)
    Swag.require(editor.runeAt({8, 5}).style == Control)
    Swag.require(editor.runeAt({9, 3}).style == Comment)
    Swag.require(editor.runeAt({10, 0}).style == Control)
    Swag.require(editor.runeAt({11, 0}).style == Numeric)
    Swag.require(editor.runeAt({11, 1}).style == Default)
    Swag.require(editor.runeAt({11, 2}).style == Function)
}

// A suffix after a closing quote is read separately from the literal and from a bare name.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 460, 180})
    var lexer: RichEditLexerSwag
    editor.setLexer(ref lexer)
    editor.setText("'/'_u8 0_u8\n'\\\\'_u8\n#[Tag('/'_u8)]\n\"text\"_label\n\"\"\"first\nlast\"\"\"_label\n'/' _u8")
    editor.lexAll()

    using RichEditLexerSwag.Style
    Swag.require(editor.runeAt({0, 3}).style == Character)
    Swag.require(editor.runeAt({0, 4}).style == Type and editor.runeAt({0, 5}).style == Type)
    Swag.require(editor.runeAt({0, 9}).style == Type)
    Swag.require(editor.runeAt({1, 4}).style == Character and editor.runeAt({1, 5}).style == Type)
    Swag.require(editor.runeAt({2, 10}).style == Type and editor.runeAt({2, 13}).style == Preprocessor)
    Swag.require(editor.runeAt({3, 6}).style == String and editor.runeAt({3, 7}).style == Default)
    Swag.require(editor.runeAt({5, 7}).style == String and editor.runeAt({5, 8}).style == Default)
    Swag.require(editor.runeAt({6, 4}).style == Default)
}

// The default shortcut table contains one command per key/modifier pair.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    Swag.require(ed.commandForShortcut(Input.Key.Down, Input.KeyModifiers.Shift) == .SelectRuneDown)
    Swag.require(ed.commandForShortcut(Input.Key.Down, Input.KeyModifiers.Control) == .ScrollLineDown)

    let mappingCount = ed.mapping.count
    ed.setDefaultMapping()
    Swag.require(ed.mapping.count == mappingCount)

    for i in ed.mapping.count
    {
        for j in i + 1 until ed.mapping.count
        {
            Swag.require(ed.mapping[i].key != ed.mapping[j].key or ed.mapping[i].modifiers != ed.mapping[j].modifiers)
        }
    }
}

// Editing keys stay in a multiline editor. Escape leaves the editor before dismissing the modal.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 260)

    let dlg = Dialog.create(ref host.surface, 320, 230, title: "Edit")
    let ed  = RichEditCtrl.create(dlg.view(), {16, 16, 280, 120})
    dlg.addButton("Ok", Dialog.BtnOk, true)
    dlg.addButton("Cancel", Dialog.BtnCancel)
    dlg.applyLayout()

    var checked: bool
    host.app.sigFrame += func|host = ref host, ed, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        deref checked = true
        ed.setFocus()

        host.keyPress(Input.Key.Return)
        host.sendRune(Input.Key.Return, '\n')
        Swag.require(ed.text() == "\n")
        host.keyPress(Input.Key.Tab)
        Swag.require(ed.text().count > 1)
        Swag.require(ed.focusTarget().hasFocus())
        host.keyPress(Input.Key.Escape)
        Swag.require(not ed.focusTarget().hasFocus())
        host.keyPress(Input.Key.Escape)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnCancel)
    Swag.require(checked)
}

// A control character that a chord typed, such as `Ctrl K`, is not text; a line break is.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setFocus()

    host.sendRune(Input.Key.K, '\x0B', .Control)
    host.sendRune(Input.Key.I, '\t', .Control)
    Swag.require(ed.text().isEmpty())
    host.sendRune(Input.Key.Return, '\n')
    Swag.require(ed.text() == "\n")
}

// setText/text round-trips; addText appends; clear empties.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("Hello")
    Swag.require(ed.text() == "Hello")

    ed.addText(" World")
    Swag.require(ed.text() == "Hello World")

    ed.clear()
    Swag.require(ed.text() == "")
}

// Clearing a laid-out document drops both scroll extents and returns the view to its origin.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 100})
    var text: Core.String
    for _ in 80
    {
        text += "a very long line that must overflow horizontally\n"
    }

    ed.setText(text.toString())
    discard host.render(ed)
    discard host.render(ed)

    let viewWidth  = ed.scrollWnd.paddedClientRect().width
    let viewHeight = ed.scrollWnd.view.position.height
    Swag.require(ed.scrollWnd.scrollSize.x > viewWidth)
    Swag.require(ed.scrollWnd.scrollSize.y > viewHeight)

    ed.scrollWnd.setScrollPos(80, 80)
    ed.clear()
    discard host.render(ed)

    Swag.require(ed.text().isEmpty())
    Swag.require(ed.scrollWnd.scrollSize.x <= viewWidth)
    Swag.require(ed.scrollWnd.scrollSize.y == 0)
    Swag.require(ed.scrollPosition() == Math.Point{})
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 100})
    var notified: bool
    ed.sigScrollPositionChanged += func|ref notified|(_, _, newPosition)
    {
        notified = newPosition.y > 0
    }

    for _ in 80
    {
        ed.addText("one line\n")
    }

    host.settleAnimations(ed)
    Swag.require(ed.scrollableClientRect().height > ed.paddedClientRect().height)

    ed.scrollWnd.setScrollPos(0, 40)
    Swag.require(ed.scrollPosition().y > 0)
    Swag.require(notified)
}

// A streaming document can expose its eventual height before all text is resident, and appending
// another chunk does not move a viewport already positioned in that virtual range.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 100})
    for _ in 20
    {
        ed.addText("one line\n")
    }

    host.settleAnimations(ed)

    let loadedHeight = ed.loadedDocumentHeight()
    Swag.require(loadedHeight > 0)
    ed.setEstimatedDocumentHeight(loadedHeight * 4)
    ed.setScrollPosition(Math.Point{0, loadedHeight * 2})
    let position = ed.scrollPosition()
    Swag.require(position.y > loadedHeight)

    // Rendering the not-yet-resident gap must stay safe and blank while the owner fetches more.
    host.settleAnimations(ed)
    for _ in 10
    {
        ed.addText("another line\n")
    }

    host.settleAnimations(ed)
    Swag.require(ed.scrollPosition() == position)
    Swag.require(ed.scrollableClientRect().height >= loadedHeight * 4)

    ed.setEstimatedDocumentHeight(0)
    host.settleAnimations(ed)
    Swag.require(ed.scrollableClientRect().height == ed.loadedDocumentHeight())
}

// selectAll selects the whole content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("Selectable")
    ed.selectAll()
    Swag.require(ed.selectedText() == "Selectable")
}

// Selecting a word uses the active cursor even when it already has a selection anchor.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("foo bar baz")
    ed.setSelection({0, 0}, {0, 4})
    ed.selectWord()

    Swag.require(ed.selectedText() == "bar")

    ed.setSelection({0, 11}, {0, 3})
    ed.selectWord()
    Swag.require(ed.selectedText() == "foo")
}

// A nonpositive tab size behaves like one column in layout, navigation, and tab-to-spaces editing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("\t")
    ed.tabSize = 0
    let tabEnd = ed.cursorDisplayPosition({0, 1}).x

    ed.tabSize = 1
    Swag.require(tabEnd == ed.cursorDisplayPosition({0, 1}).x)

    ed.tabSize = 0
    ed.setCursorPos({0, 0})
    ed.executeCommand(.CursorRight)
    Swag.require(ed.cursorLogicalCharPos() == 1)
    Swag.require(ed.cursorDisplayPosition(ed.cursorPos).x == tabEnd)

    ed.clear()
    ed.setFlags(.TabToSpaces)
    ed.insertRune('\t')
    Swag.require(ed.text() == " ")
}

// An Alt-drag selects a rectangular range when the pointer moves from right to left.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 340, 200})
    ed.setText("abcdef")
    host.root.applyLayout()
    discard host.render(ed)

    let anchor   = ed.cursorDisplayPosition({0, 5})
    let active   = ed.cursorDisplayPosition({0, 2})
    let halfLine = ed.xGlyphSize().y * 0.5
    let from     = ed.edView.localToSurface(Math.Point{anchor.x, anchor.y - halfLine})
    let target   = ed.edView.localToSurface(Math.Point{active.x, active.y - halfLine})
    host.drag(from, target, modifiers: .Alt)

    let start = ed.selectionStart()
    let end   = ed.selectionEnd()
    Swag.require(ed.hasSelRect)
    Swag.require(start.charPosInLine == 2 and end.charPosInLine == 5)
    Swag.require(ed.selectionRect().width > 0)
}

// insertText at the cursor, with undo/redo.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("abc")

    // An undoable edit is bracketed by pushUndo()/popUndo().
    ed.pushUndo()
    ed.insertText("X")
    ed.popUndo()
    Swag.require(ed.text() == "Xabc")

    ed.undo()
    Swag.require(ed.text() == "abc")

    ed.redo()
    Swag.require(ed.text() == "Xabc")
}

// The context menu reaches the same clipboard commands the keyboard does, and a read-only
// editor only offers the reading half of the vocabulary.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("First line")

    host.clickPopupMenuItemWhenShown(RichEditCtrl.CtxSelectAll)
    ed.showContextMenu({60, 60})
    host.pump()
    Swag.require(ed.selectedText() == "First line")

    host.clickPopupMenuItemWhenShown(RichEditCtrl.CtxCopy)
    ed.showContextMenu({60, 60})
    host.pump()
    Swag.require(Clipboard.getString() == "First line")

    // Cut through the menu edits the document, which a read-only editor must refuse to offer.
    host.clickPopupMenuItemWhenShown(RichEditCtrl.CtxCut)
    ed.showContextMenu({60, 60})
    host.pump()
    Swag.require(ed.text() == "")

    ed.setText("Frozen")
    ed.setFlags(.ReadOnly)
    ed.selectAll()
    host.clickPopupMenuItemWhenShown(RichEditCtrl.CtxCopy)
    ed.showContextMenu({60, 60})
    host.pump()
    Swag.require(Clipboard.getString() == "Frozen")
    Swag.require(ed.text() == "Frozen")
}

// Wrapping uses the stable viewport inset beside an overlaid vertical scrollbar.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 340, 200})
    ed.marginLeft  = 12
    ed.marginRight = 12
    ed.setFlags(.ReadOnly | .WordWrap)
    var text: Core.String
    for _ in 16_384
    {
        text += "x"
    }

    ed.setText(text.toString())
    ed.setVirtualDocumentRange(0, 100_000)
    host.root.applyLayout()
    discard host.render(ed)
    discard host.render(ed)
    Swag.require(ed.scrollWnd.barWidthV > 0)
    Swag.require(ed.lines.count > 1)
    let right = ed.scrollWnd.paddedClientRect().width - ed.marginRight
    for line, index in ed.lines
    {
        let position = ed.cursorDisplayPosition(RichEditCursor{index, line!.length()})
        Swag.require(position.x <= right + 1)
    }

    Swag.require(ed.text() == text)
    ed.addText(" tail")
    text += " tail"
    discard host.render(ed)
    Swag.require(ed.text() == text)
    ed.setFlags(.ReadOnly)
    discard host.render(ed)
    Swag.require(ed.lines.count == 1 and ed.text() == text)
}

// A document with no line answers the origin for any point instead of reading a missing line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 200})
    ed.clear()
    let cursor = ed.cursorAt({20, 20})
    Swag.require(cursor.lineIndex == 0 and cursor.charPosInLine == 0)
}

// Navigation and deletion commands leave a cleared, line-less document in a valid empty state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 220)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 200})
    ed.setText("content")
    ed.setSelection({0, 0}, {0, 1})
    ed.setRectangularSelection(true)
    ed.clear()
    Swag.require(not ed.hasSelRect)

    ed.executeCommand(.CursorLeft)
    ed.executeCommand(.CursorRight)
    ed.executeCommand(.CursorUp)
    ed.executeCommand(.CursorDown)
    ed.executeCommand(.CursorStartLine)
    ed.executeCommand(.CursorEndLine)
    ed.executeCommand(.CursorWordLeft)
    ed.executeCommand(.CursorWordRight)
    ed.executeCommand(.CursorPageUp)
    ed.executeCommand(.CursorPageDown)
    ed.executeCommand(.DeleteLeft)
    ed.executeCommand(.DeleteRight)
    ed.executeCommand(.DeleteWordLeft)
    ed.executeCommand(.DeleteWordRight)
    ed.executeCommand(.DeleteLine)

    Swag.require(ed.text().isEmpty())
    Swag.require(ed.cursorLogicalLineIndex() == 0 and ed.cursorLogicalCharPos() == 0)
}

// Counts the lines a paint asks to be lexed.
struct CountingLexer
{
    lexed: u32
}

impl IRichEditLexer for CountingLexer
{
    mtd impl setup(_: *RichEditCtrl) {}
    mtd impl setupTheme(_: *RichEditCtrl) {}
    mtd impl insertRune(_: *RichEditCtrl, _: rune)->bool => false
    mtd impl compute(_: maybe *RichEditLine, _: *RichEditLine, _: maybe *RichEditLine) { .lexed += 1 }
}

// A viewport change must not re-lex the document. Lexing reads the text, not the rectangle it is
// shown in, and running it over every line of a large file on each frame of a border drag is what
// made the window stop following the pointer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 260)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 240})
    var lexer: CountingLexer
    ed.setLexer(ref lexer)

    var text: Core.String
    for _ in 200
    {
        text += "let value = 1\n"
    }

    ed.setText(text.toString())
    host.root.applyLayout()
    discard host.render(ed)
    Swag.require(lexer.lexed > 0, "the first paint lexes the document it was given")

    lexer.lexed = 0
    ed.setPosition({0, 0, 300, 240})
    host.root.applyLayout()
    discard host.render(ed)
    Swag.require(lexer.lexed == 0, "a resize must not lex a single line")
}

// A wrapped document reflows once, when the border drag ends, instead of at every size the
// pointer passes through. Re-wrapping a whole file cannot run at pointer cadence, and the text is
// clipped to the viewport for as long as the gesture lasts anyway.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 260)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 240})
    ed.setFlags(.WordWrap)

    var text: Core.String
    for _ in 400
    {
        text += "word "
    }

    ed.setText(text.toString())
    host.root.applyLayout()
    discard host.render(ed)

    let wrapped = ed.lines.count
    Swag.require(wrapped > 1)

    host.surface.setSizing(true)
    ed.setPosition({0, 0, 200, 240})
    host.root.applyLayout()
    discard host.render(ed)
    Swag.require(ed.lines.count == wrapped, "a live border drag must not reflow the document")

    host.surface.setSizing(false)
    discard host.render(ed)
    Swag.require(ed.lines.count > wrapped, "the narrower viewport must reflow once the drag ends")
}

// A logical offset at a wrap boundary belongs to the continuation that starts there.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 140})
    ed.setFlags(.WordWrap)
    var text: Core.String
    for _ in 80
    {
        text += "a"
    }

    ed.setText(text.toString())
    host.root.applyLayout()
    discard host.render(ed)
    Swag.require(ed.lines.count > 1 and ed.lines[1]!.wordWrap)

    let boundary = ed.lines[0]!.length()
    let cursor   = ed.cursorFromLogicalPosition(0, boundary)
    Swag.require(cursor.lineIndex == 1 and cursor.charPosInLine == 0)
}

// Home and End address the authored line even when the caret is on a wrapped continuation.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 140})
    ed.setFlags(.WordWrap)
    var text: Core.String = "  "
    for _ in 80
    {
        text += "a"
    }

    ed.setText(text.toString())
    host.root.applyLayout()
    discard host.render(ed)
    Swag.require(ed.lines.count > 1 and ed.lines[1]!.wordWrap)

    ed.setCursorPos({1, 1})
    ed.executeCommand(.CursorEndLine)
    Swag.require(ed.cursorLogicalCharPos() == 82)

    ed.executeCommand(.CursorStartLine)
    Swag.require(ed.cursorLogicalCharPos() == 2)

    let last = ed.lines.count - 1
    ed.setSelection({0, 0}, {last, ed.lines[last]!.length()})
    Swag.require(ed.selectedText().count == 82)
}

// The caret reports each new place once, whether a call, a command, an edit or an undo moved it,
// and its place reads as a logical line and rune offset.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("first\nsecond")

    var moves: u32
    ed.sigCaretMoved += func|ref moves|(_) { moves += 1 }

    ed.setCursorPos({1, 3})
    Swag.require(moves == 1 and ed.cursorLogicalLineIndex() == 1 and ed.cursorLogicalCharPos() == 3)
    ed.setCursorPos({1, 3})
    Swag.require(moves == 1)

    ed.clearSelection()
    ed.executeCommand(.CursorRight)
    Swag.require(moves == 2 and ed.cursorLogicalCharPos() == 4)

    ed.pushUndo()
    ed.insertText("xy")
    ed.popUndo()
    Swag.require(moves == 3 and ed.cursorLogicalCharPos() == 6)

    ed.undo()
    Swag.require(moves == 4 and ed.cursorLogicalCharPos() == 4)
}

// A long highlighted line keeps its complete scroll extent and only paints the visible runs.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 100})
    var lexer: RichEditLexerSwag
    ed.setLexer(ref lexer)
    var source: String
    for _ in 500
    {
        source += "var value = 123 + process(456) "
    }

    source += "return invalid"
    ed.setText(source)
    let front = host.render(ed)
    let width = ed.scrollWnd.scrollSize.x
    Swag.require(width > 10_000)
    Swag.require(host.surface.painter.vertexBuffer.count < 1500)

    ed.scrollWnd.setScrollPos(width, 0)
    let end = host.render(ed)
    Swag.require(ed.scrollWnd.scrollSize.x == width and ed.scrollPosition().x > 0)
    Swag.require(host.surface.painter.vertexBuffer.count < 1500)
    Swag.require(not Slice.equals(front.pixels.toSlice(), end.pixels.toSlice()))
}

// The air kept past the caret widens a document whose lines overflow the view, and never makes a
// document whose every line fits scroll for it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    ed.setText("a short line")
    discard host.render(ed)
    let view = ed.scrollWnd.paddedClientRect().width
    Swag.require(ed.scrollWnd.scrollSize.x <= view)

    ed.setText("0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789")
    discard host.render(ed)
    Swag.require(ed.scrollWnd.scrollSize.x > view)
}
