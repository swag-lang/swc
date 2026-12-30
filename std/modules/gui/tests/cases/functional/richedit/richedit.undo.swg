#global private

using Swag, Core

// Creates an editor that holds `text`, with its caret at the beginning.
func editorWith(host: *Testing.HeadlessHost, text: string)->*RichEditCtrl
{
    host.setup(420, 220)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 400, 200})
    ed.setText(text)
    return ed
}

// Undoes one step, checks the text and redoes it.
func requireUndo(ed: *RichEditCtrl, before: string)
{
    let after = ed.text()
    ed.undo()
    Swag.require(ed.text() == before)
    ed.redo()
    Swag.require(ed.text() == after)
}

// Nothing follows the end of the document.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "ab\ncd")
    ed.setSelection({1, 2}, {1, 2})
    ed.executeCommand(.CursorRight)
    ed.executeCommand(.DeleteRight)
    Swag.require(ed.text() == "ab\ncd")
    Swag.require(ed.cursorPos.lineIndex == 1 and ed.cursorPos.charPosInLine == 2)
}

// A deletion modifies the document.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "abc")
    ed.setSelection({0, 0}, {0, 2})
    ed.deleteSelection()
    Swag.require(ed.text() == "c" and ed.modified)
    ed.undo()
    Swag.require(ed.text() == "abc" and not ed.modified)
}

// Every insertion of a group is undone where it was made.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "ab\ncd")
    ed.pushUndo()
    ed.setSelection({0, 1}, {0, 1})
    ed.insertText("1\n2")
    ed.setSelection({2, 2}, {2, 2})
    ed.insertText("3")
    ed.popUndo()
    Swag.require(ed.text() == "a1\n2b\ncd3")
    requireUndo(ed, "ab\ncd")
}

// Removing the indentation starts at the first column of each selected line, and keeps the
// selection on the text it covers.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "\tab\n\tcd")
    ed.setSelection({0, 2}, {1, 1})
    ed.deleteBegLine("\t", false)
    Swag.require(ed.text() == "ab\ncd")
    Swag.require(ed.selBeg.lineIndex == 0 and ed.selBeg.charPosInLine == 1)
    Swag.require(ed.cursorPos.lineIndex == 1 and ed.cursorPos.charPosInLine == 0)
    requireUndo(ed, "\tab\n\tcd")

    // With nothing to remove, there is no step to undo and the previous one is left alone.
    let steps = ed.currentUndo
    ed.deleteBegLine("\t", false)
    Swag.require(ed.text() == "ab\ncd" and ed.currentUndo == steps)
    ed.undo()
    Swag.require(ed.text() == "\tab\n\tcd" and not ed.canUndo())

    ed.clear()
    ed.deleteBegLine("\t", true)
    Swag.require(ed.text().isEmpty())
}

// Deleting a word deletes the selection alone when there is one.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "one two three")
    ed.setSelection({0, 4}, {0, 7})
    ed.deleteWordLeft()
    Swag.require(ed.text() == "one  three")
    ed.setSelection({0, 0}, {0, 1})
    ed.deleteWordRight()
    Swag.require(ed.text() == "ne  three")
}

// Typed runes form one step, which a save and a change of the overwrite mode do not blur.
#test
{
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, "abcd")
    ed.setSelection({0, 0}, {0, 0})
    ed.insertRune('1')
    ed.insertRune('2')
    ed.overwriteMode = true
    ed.insertRune('3')
    Swag.require(ed.text() == "123bcd")
    ed.overwriteMode = false
    ed.insertRune('4')
    Swag.require(ed.text() == "1234bcd")
    requireUndo(ed, "abcd")

    ed.resetModified()
    ed.insertRune('5')
    Swag.require(ed.modified)
    ed.undo()
    Swag.require(ed.text() == "1234bcd" and not ed.modified)
}

// A rectangle reads, deletes, receives and undoes a column, and the text stays the whole document.
#test
{
    const Source = "abcd\ne\nfghi"
    var host: Testing.HeadlessHost
    let ed = editorWith(ref host, Source)
    ed.setSelection({0, 1}, {2, 3})
    ed.setRectangularSelection(true)
    Swag.require(ed.text() == Source)
    Swag.require(ed.selectedText() == "bc\n\ngh\n")

    ed.deleteSelection()
    Swag.require(ed.text() == "ad\ne\nfi")
    requireUndo(ed, Source)

    // The caret then stands on the three lines.
    ed.insertRune('1')
    ed.insertRune('2')
    Swag.require(ed.text() == "a12d\ne12\nf12i")
    requireUndo(ed, "ad\ne\nfi")

    ed.deleteLeft()
    Swag.require(ed.text() == "a1d\ne1\nf1i")
    requireUndo(ed, "a12d\ne12\nf12i")

    // A pasted rectangle continues below the last line.
    let rows = "xy\nz\n"
    var styles: Array!{u8}
    styles.resize(Utf8.countRunes(rows))
    ed.setSelection({2, 1}, {2, 1})
    ed.setRectangularSelection(true)
    ed.pushUndo()
    ed.insertText(rows, styles)
    ed.popUndo()
    Swag.require(ed.text() == "a1d\ne1\nfxy1i\nz")
    requireUndo(ed, "a1d\ne1\nf1i")
}
