#global private

using Core, Pixel

// A caret inside a continuation still names the same authored line and column.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    defer host.shutdown()
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    var source: String
    for _ in 120
    {
        source += 'a'
    }

    source += "\nsecond authored line"
    for flags in [RichEditFlags.None, RichEditFlags.WordWrap]
    {
        editor.setFlags(flags)
        editor.setText(source)
        host.root.applyLayout()
        discard host.render(editor)

        let first = editor.cursorFromLogicalPosition(0, 80)
        Swag.require((first.lineIndex != 0) == flags.has(.WordWrap))
        editor.setCursorPos(first)
        Swag.require(editor.cursorLogicalLineIndex() == 0 and editor.cursorLogicalCharPos() == 80)
        editor.setCursorPos(editor.cursorFromLogicalPosition(1, 2))
        Swag.require(editor.cursorLogicalLineIndex() == 1 and editor.cursorLogicalCharPos() == 2)

        let logical = editor.logicalPositionFromCursor(first)
        Swag.require(logical.lineIndex == 0 and logical.charPosInLine == 80)
    }
}

// The owner frames runes of its choice around their glyph. A mark past the text draws nothing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    defer host.shutdown()
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    editor.setText("first {\n}")
    host.root.applyLayout()
    discard host.render(editor)
    let plain = host.render(editor)

    editor.queryTextMarks = func(marks)
    {
        marks.add({{0, 6}, Argb.Red})
        marks.add({{0, 7}, Argb.Red})
        marks.add({{9, 0}, Argb.Red})
    }

    // Every changed pixel lies in one box, as large as the framed glyph.
    let framed = host.render(editor)
    var left   = plain.width
    var top    = plain.height
    var right, bottom: s32 = -1
    for y in cast(s32, plain.height)
    {
        for x in cast(s32, plain.width) where plain.pixelColor(x, y) != framed.pixelColor(x, y)
        {
            left   = Math.min(left, x)
            top    = Math.min(top, y)
            right  = Math.max(right, x)
            bottom = Math.max(bottom, y)
        }
    }

    let origin = editor.edView.surfaceRect()
    let corner = editor.cursorDisplayPosition({0, 6})
    let width  = editor.cursorDisplayPosition({0, 7}).x - corner.x
    let found  = Format.toString("% % % %", left, top, right, bottom)
    Swag.require(right > left, found)
    Swag.require(Math.abs(cast(f32, left) - origin.x - corner.x) <= 1.5 and
                 Math.abs(cast(f32, bottom) - origin.y - corner.y) <= 1.5,
                 found)
    Swag.require(Math.abs(cast(f32, right - left) - width) <= 2 and
                 Math.abs(cast(f32, bottom - top) - editor.lineHeight()) <= 2,
                 found)
}
