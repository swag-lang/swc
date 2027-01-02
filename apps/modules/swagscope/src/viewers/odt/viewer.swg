#global internal
#global namespace Viewers.Odt

using Core, Gui, Pixel

// Offers readable OpenDocument text before the generic ZIP package structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "odt"
        .staticName   = "OpenDocument Text"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Odt)
        .create       = ref createViewer
        .smokeFixture = "odt/sample.odt"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".odt;.ott")
    }

    return result
}

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled() or (try File.info(fileName)).size > richThumbnailPackageLimit()
    {
        return {}
    }

    let doc = catch Document.load(fileName)
    {
        let preview = catch loadPreview(fileName) { return {} }
        return try renderRichDocumentThumbnail(preview.html, maxSide)
    }

    return try renderRichDocumentThumbnail(doc.html, maxSide, {doc.readingWidth, doc.readingHeight})
}

// The commands of the reader: the display of tracked changes and the way from one change to the next.
private const ReviewCommands = ChangeCommands{"scope.odt.setMarkup", "scope.odt.nextChange", "scope.odt.previousChange", "scope.odt.goToChange"}

alias Panel = RichDocumentPage!{Document}

func createViewer(host: Viewer.Host)
{
    func readingStyle(doc: *const Document)->HtmlStyle
    {
        var style = HtmlStyle.theme()
        style.maxContentWidth = doc.readingWidth
        style.followTheme     = false
        return style
    }

    let view = Panel.create(host, "scope.odt", func()->string => texts().ui_Preparing, ref readingStyle, loadOpening: ref Document.loadOpening)
    view.openLinks     = true
    view.commandPrefix = "scope.odt."
    view.lensSource    = func(page, entries) { describeChangeReview(page, entries, ReviewCommands) }
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
