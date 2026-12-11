#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Scope exposes the saved Project records and the ASCII DXF entities as searchable source.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()

    window.openFile(scopeTestDataPath("qualification/viewer.north-basin-project.xml"), remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "code")
    let project = assume cast(*Code.Panel, window.currentView)
    let xml     = project.editor.text()
    Swag.require(Utf8.contains(xml, "http://schemas.microsoft.com/project"))
    Swag.require(Utf8.contains(xml, "<Name>Survey complete</Name>"))
    Swag.require(Utf8.contains(xml, "<OutlineNumber>1.3</OutlineNumber>"))
    Swag.require(Utf8.contains(xml, "<PredecessorUID>3</PredecessorUID>"))
    Swag.require(Utf8.contains(xml, "<Milestone>1</Milestone>"))

    window.openFile(scopeTestDataPath("qualification/viewer.north-basin.dxf"), remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey)
    let drawing = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, drawing)
    let source = drawing.editor.text()
    for token in ["AC1009", "$EXTMIN", "$EXTMAX", "BANK", "STATIONS", "LINE", "ARC", "CIRCLE", "TEXT", "North Basin", "SOLID"]
    {
        Swag.require(Utf8.contains(source, token), token)
    }
}

// The Visio package exposes both authored pages in Archive, with their physical order reversed.
#test
{
    let path     = scopeTestDataPath("qualification/viewer.north-basin.vsdx")
    let archive  = expect Archive.Zip.load(path)
    let parts    = Package.PartReader{path, ref archive, "Invalid Visio fixture", "Visio fixture is too large"}
    let document = expect parts.text("visio/pages/pages.xml")
    let links    = expect parts.text("visio/pages/_rels/pages.xml.rels")
    let overview = unwrap archive.tryFindEntry("visio/pages/page1.xml")
    let detail   = unwrap archive.tryFindEntry("visio/pages/page2.xml")
    Swag.require(detail.localOffset < overview.localOffset)
    Swag.require(Utf8.indexOf(document, "Name=\"Overview\"") < Utf8.indexOf(document, "Name=\"Sample detail\""))
    Swag.require(Utf8.contains(document, "V=\"Survey notes\""))
    Swag.require(Utf8.contains(links, "Id=\"overview\"") and Utf8.contains(links, "Id=\"detail\""))
    Swag.require(Utf8.contains(expect parts.text(overview.path), "<Text>North Basin</Text>"))
    Swag.require(Utf8.contains(expect parts.text(detail.path), "<Text>Reed bed</Text>"))

    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and explorer.listing.isArchive)
    Swag.require(explorer.listing.archive.tryFindEntry("visio/pages/page1.xml") != null)
    Swag.require(explorer.listing.archive.tryFindEntry("visio/pages/page2.xml") != null)
}

private func checkDjvuBytes(view: *Hex.Panel, offset: u64, bytes: [..] const u8)
{
    let doc = ref view.grid.doc
    Swag.require(doc.ensure(offset, bytes.count))
    for byte, index in bytes
    {
        Swag.require(doc.byteAt(offset + index) == byte, Format.toString("DjVu byte %", offset + index))
    }
}

// Hex reads the document directory and both size and image chunk markers at their source offsets.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    for name in ["viewer.survey-outline.djvu", "viewer.survey-bundle.djvu"]
    {
        let path = Path.combine("qualification", name)
        window.openFile(scopeTestDataPath(path), remember: false)
        completeQueuedViewerFile(ref host, window)
        let active = window.choices[window.activeChoiceIndex].key
        Swag.require(active == "binary" or active == "hex", active)
        for ref choice, index in window.choices where choice.key == "hex" and index != window.activeChoiceIndex
        {
            window.selectViewer(cast(u32, index))
            completeQueuedViewerFile(ref host, window)
            break
        }

        Swag.require(window.currentView is Hex.Panel)
        let view = assume cast(*Hex.Panel, window.currentView)
        checkDjvuBytes(view, 0, cast([..] const u8, "AT&TFORM"))
        if name == "viewer.survey-outline.djvu"
        {
            checkDjvuBytes(view, 12, cast([..] const u8, "DJVUINFO"))
            checkDjvuBytes(view, 24, [0, 96, 0, 64])
            checkDjvuBytes(view, 34, cast([..] const u8, "Sjbz"))
            continue
        }

        checkDjvuBytes(view, 12, cast([..] const u8, "DJVMDIRM"))
        checkDjvuBytes(view, 24, [0x81, 0, 2, 0, 0, 0, 86, 0, 0, 0, 162])
        checkDjvuBytes(view, 106, [0, 96, 0, 64])
        checkDjvuBytes(view, 116, cast([..] const u8, "Sjbz"))
        checkDjvuBytes(view, 182, [0, 64, 0, 96])
        checkDjvuBytes(view, 192, cast([..] const u8, "BG44"))
    }
}
