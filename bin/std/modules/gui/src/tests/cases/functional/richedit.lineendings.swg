#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Showing line breaks adds ink to the last visual row of a logical line and to a terminated
// blank line. The wrapped continuation, the unterminated tail, and layout keep their positions.
#test
{
    var host: Testing.HeadlessHost
    host.setup(220, 200)
    let ed = RichEditCtrl.create(ref host.root, {0, 0, 210, 190})
    ed.setFlags(.ReadOnly | .WordWrap)
    let source = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n\ntail"
    ed.setText(source)
    let before = host.renderSettled(ed)
    let width  = ed.scrollWnd.scrollSize.x
    let count  = ed.lines.count
    Swag.require(count > 3 and ed.lines[count - 3]!.wordWrap)

    let logicalEnd = ed.lines[count - 3]!.drawingRect.y
    let blank      = ed.lines[count - 2]!.drawingRect.y
    let tail       = ed.lines[count - 1]!.drawingRect.y
    let clip       = ed.edView.localToSurface(ed.edView.clientRect())
    let scroll     = ed.scrollPosition()
    let logicalX   = ed.cursorDisplayPosition({count - 3, ed.lines[count - 3]!.length()}).x
    let blankX     = ed.cursorDisplayPosition({count - 2, 0}).x
    let advance    = ed.xGlyphSize().x
    ed.setFlags(.ReadOnly | .WordWrap | .DrawLineEndings)
    let after = host.renderSettled(ed)
    Swag.require(ed.lines.count == count and ed.scrollWnd.scrollSize.x == width)

    var marksLogicalEnd, marksBlank: bool
    for y in cast(s32, clip.y) until cast(s32, clip.bottom())
    {
        let row = cast(f32, y) - clip.y + scroll.y
        for x in cast(s32, clip.x) until cast(s32, clip.right()) where before.pixelColor(x, y) != after.pixelColor(x, y)
        {
            Swag.require(row >= logicalEnd and row < tail)
            let edge   = row < blank ? logicalX : blankX
            let column = cast(f32, x) - clip.x + scroll.x
            Swag.require(column >= edge - 2 and column < edge + advance + 2)
            marksLogicalEnd = marksLogicalEnd or row < blank
            marksBlank      = marksBlank or row >= blank
        }
    }

    Swag.require(marksLogicalEnd and marksBlank)
}
