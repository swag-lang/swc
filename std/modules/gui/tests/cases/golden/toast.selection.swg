#global private

using Core

// Both endpoints of the loaded byte interval stay readable in a narrow French editor.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 250)
    defer host.shutdown()
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    host.theme.setLight()
    host.notify(.ThemeChanged)
    expect Clipboard.resetFake()

    const FirstOffset = "0x7FFFFFFFFFFFFFFF"
    const LastOffset  = "0x800000000003FFFF"
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 320, 250})
    editor.setFlags(.ReadOnly)
    editor.setText("Passage chargé du document.\nLa copie utilise cette sélection.")
    editor.querySelectionScope = func| |()->RichEditSelectionScope
    {
        return {limited: true, detail: Format.toString(strings().edit_LoadedByteRange, FirstOffset, LastOffset)}
    }

    editor.setFocus()
    host.keyPress(.A, .Control)
    host.keyPress(.C, .Control)

    let toast = unwrap editor.selectionToast
    Swag.require(toast.message == "Copie du texte chargé uniquement.")
    Swag.require(toast.detail == "Octets 0x7FFFFFFFFFFFFFFF – 0x800000000003FFFF")
    Swag.require(Clipboard.getString() == editor.text())
    Swag.require(toast.wrapped and toast.position.height > toast.themeMetrics().toast_Height)

    var image = host.renderSettled()
    let body  = toast.clientRect()
    var firstVisible, lastVisible: bool
    for ref part in toast.wrappedDetail.chunks where part.visible and not part.isSpace
    {
        Swag.require(part.pos.x >= 0 and part.pos.x + part.boundRect.width <= body.right())
        Swag.require(part.pos.y >= 0 and part.pos.y + part.boundRect.height <= body.bottom())
        firstVisible = firstVisible or toast.wrappedDetail.chunkText(part) == FirstOffset
        lastVisible  = lastVisible or toast.wrappedDetail.chunkText(part) == LastOffset
    }

    Swag.require(firstVisible and lastVisible)
    Pixel.Testing.assertImageGolden(ref image, "toast.selection.french.paper")

    // Ordinary notices keep the inherited single-line layout, even on the same control.
    toast.show("Enregistré", "document.md")
    Swag.require(not toast.wrapped and toast.position.height == toast.themeMetrics().toast_Height)
}
