#global private

using Core, Gui, Viewers, Viewers.Code

// Returns the runes framed around the caret placed at `line` and `character`.
func marksAt(view: *Code.Panel, line, character: u64)->Array!{RichEditTextMark}
{
    view.editor.setCursorPos(view.editor.cursorFromLogicalPosition(line, character))
    var result: #returntype
    view.markDelimiters(ref result)
    return result
}

// The delimiter at the caret and its partner are framed alike, one without a partner in the color
// of a problem, and the cue follows the text and its own command.
#test
{
    let fileName = Testing.tempFilePath("scope-delimiters-", ".cpp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "int main() {\n    call(\")\", 1); // )\n}\n)\n")

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(Code.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Code.Panel, session.view)
    discard host.render(view)
    let colors = view.themeColors()

    // From the brace, across a string and a comment that hold a parenthesis.
    var marks = marksAt(view, 0, 11)
    Swag.require(marks.count == 2 and marks[0].color == marks[1].color)
    Swag.require(marks[0].cursor.charPosInLine == 11 and marks[1].cursor.lineIndex == 2)
    marks = marksAt(view, 1, 8)
    Swag.require(marks.count == 2 and marks[1].cursor.charPosInLine == 15)

    // The caret after a delimiter reads it too, and a place without one frames nothing.
    marks = marksAt(view, 2, 1)
    Swag.require(marks.count == 2 and marks[1].cursor.lineIndex == 0)
    Swag.require(marksAt(view, 0, 1).isEmpty())

    marks = marksAt(view, 3, 0)
    Swag.require(marks.count == 1 and marks[0].color == colors.edit_ErrorBorder)

    view.sendCommandEvent("scope.code.delimiterMarks")
    host.pumpPostedEvents()
    Swag.require(marksAt(view, 0, 11).isEmpty())
    view.sendCommandEvent("scope.code.delimiterMarks")
    host.pumpPostedEvents()
    Swag.require(marksAt(view, 0, 11).count == 2)
}

// A partner past the text read so far is not reported as missing, and word wrap keeps the pair.
#test
{
    let fileName = Testing.tempFilePath("scope-delimiters-window-", ".cpp")
    defer discard catch File.delete(fileName)
    var source: String = "void open() {\n    wide("
    for _ in 200
    {
        source += "1, "
    }

    source += "2);\n"
    for _ in 40_000
    {
        source += "    step(1, 2, 3); step(4, 5, 6);\n"
    }

    source += "}\n"
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(Code.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Code.Panel, session.view)
    view.resize(640, 360)
    view.applyLayout()
    discard host.render(view)
    Swag.require(view.bytesRead < view.fileSize)
    var marks = marksAt(view, 0, 12)
    Swag.require(marks.count == 1 and marks[0].color == view.themeColors().label_TextFaint)

    marks = marksAt(view, 1, 8)
    Swag.require(marks.count == 2)
    let wide = view.editor.logicalPositionFromCursor(marks[1].cursor)
    Swag.require(marks[1].cursor.lineIndex == 1 and not view.wrapping)
    view.toggleWrap()
    defer view.toggleWrap()
    discard host.render(view)
    marks = marksAt(view, 1, 8)
    let wrapped = view.editor.logicalPositionFromCursor(marks[1].cursor)
    Swag.require(marks[1].cursor.lineIndex > 1)
    Swag.require(wrapped.lineIndex == wide.lineIndex and wrapped.charPosInLine == wide.charPosInLine)
}
