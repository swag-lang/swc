#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func glyphNode(nodes: [..] const Accessibility.Node, character: rune)->maybe *const Accessibility.Node
{
    for ref node in nodes where node.id.role == .Cell and cast(rune, cast #wrap (u32, node.id.address)) == character
    {
        return node
    }

    return null
}

// The character map describes the active face and only visible glyphs plus its offscreen focus.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ttf/arabic.ttf"), false, 900, 620)
    defer host.shutdown()
    let panel    = assume cast(*Typeface.Panel, window.currentView)
    let document = panel.document
    let source   = unwrap Accessibility.source(document)
    const Character = 'ع'
    document.showCharacter(Character)
    discard host.render(ref host.surfaceWnd)

    let shown = source.snapshot()
    Swag.require(shown.count > 1 and shown.count <= document.cells.count + 1)
    Swag.require(shown[0].id.role == .Grid and shown[0].name == Typeface.texts().ui_CharacterMap)
    Swag.require(Utf8.contains(shown[0].value.toString(), document.face!.familyName.toString()))
    let cell = unwrap glyphNode(shown.toSlice(), Character)
    Swag.require(cell.parent == shown[0].id and cell.name == "U+0639")
    Swag.require(Utf8.startsWith(cell.value, "ع") and not cell.bounds.isEmpty())
    Swag.require(cell.state.has(.Selected) and cell.actions.has(.Focus | .Copy))
    let id = cell.id
    Swag.require(source.perform(id, .Focus) and document.hasFocus())

    document.scroll.setScrollPos(0, 0)
    discard host.render(ref host.surfaceWnd)
    let scrolled = source.snapshot()
    let hidden   = unwrap glyphNode(scrolled.toSlice(), Character)
    Swag.require(hidden.id == id and hidden.bounds.isEmpty())
    Swag.require(hidden.state.has(.Offscreen | .Focused | .Selected))
    Swag.require(source.perform(hidden.id, .Copy) and Clipboard.getString() == "ع")

    Swag.require(source.perform(id, .Focus))
    host.surface.showNormalAt({0, 0, 640, 520})
    discard host.render(ref host.surfaceWnd)
    Swag.require(source.perform(id, .Focus))
    let resized = source.snapshot()
    let same    = unwrap glyphNode(resized.toSlice(), Character)
    Swag.require(same.id == id and not same.bounds.isEmpty())

    host.keyPress(.Right)
    Swag.require(document.shown != Character)
    var expected: String
    expected.append(document.shown)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == expected)
}

// A collection member switch never interprets a node from the previous face as the new glyph.
#test
{
    let previous = String.from(Typeface.g_FaceSelectionStoreOverride)
    let store    = Testing.tempFilePath("scope-font-accessibility-faces-", ".json")
    Typeface.g_FaceSelectionStoreOverride = store
    defer
    {
        discard catch File.delete(store)
        Typeface.g_FaceSelectionStoreOverride = previous
    }

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ttc/arabic.ttc"), false)
    defer host.shutdown()
    let panel    = assume cast(*Typeface.Panel, window.currentView)
    let document = panel.document
    let source   = unwrap Accessibility.source(document)
    document.showCharacter('ع')
    discard host.render(ref host.surfaceWnd)
    let original = source.snapshot()
    let oldID    = unwrap glyphNode(original.toSlice(), 'ع')

    expect panel.selectFace(1)
    Swag.require(not source.perform(oldID.id, .Focus) and not source.perform(oldID.id, .Copy))
    document.showCharacter('ع')
    discard host.render(ref host.surfaceWnd)
    let replacement = source.snapshot()
    Swag.require(Utf8.contains(replacement[0].value, "Bold"))
    let newID = unwrap glyphNode(replacement.toSlice(), 'ع')
    Swag.require(newID.id != oldID.id and newID.name == oldID.name)
    Swag.require(source.perform(newID.id, .Focus))
}
