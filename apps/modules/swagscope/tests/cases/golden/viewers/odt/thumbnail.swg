#global private

using Core, Gui, Viewers

// Explorer displays the authored opening paragraphs in the document tile.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window    = boardWindow(ref host, false, films: false, width: 880, height: 560)
    let explorer  = unwrap window.explorer
    let file      = scopeTestFixturePath("odt/sample.odt")
    let thumbnail = unwrap Odt.viewerPlugin().thumbnail
    var preview   = expect thumbnail(file, 320)
    Swag.require(preview.isValid())
    let framing = ThumbnailFraming.fromImage(ref preview)
    explorer.entries.add({name: "Field notes.odt", path: file, attempted: true,
                          texture: host.app.renderer.addImage(ref preview),
                          framing: framing})
    showBoard(ref host, window, "Documents", "Field notes")
    let image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "explorer.odt.thumbnail.encre")
}
