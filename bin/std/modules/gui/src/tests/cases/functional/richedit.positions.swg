#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A caret inside a continuation still names the same authored line and column.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    defer host.shutdown()
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 300, 200})
    var source: String
    for 120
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
    }
}
