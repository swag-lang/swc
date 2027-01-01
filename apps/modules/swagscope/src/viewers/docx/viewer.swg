#global internal
#global namespace Viewers.Docx

using Core, Gui, Pixel

// Offers readable Word text before the generic ZIP package structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "docx"
        .staticName   = "Word document"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Docx)
        .create       = ref createViewer
        .smokeFixture = "docx/sample.docx"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".docx;.docm;.dotx;.dotm")
    }

    return result
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled() or (try File.info(fileName)).size > richThumbnailPackageLimit()
    {
        return {}
    }

    let doc      = catch Document.loadProjection(fileName, true) { return {} }
    let width    = readingStyle(ref doc).maxContentWidth
    let viewport = Math.Point{width, doc.pageHeight > 0 ? cast(f32, doc.pageHeight) / 15 : width * 1.25}
    return try renderRichDocumentThumbnail(doc.html, maxSide, viewport, readingStyle(ref doc).followTheme ? colors : null)
}

alias Panel = RichDocumentPage!{Document}

func readingStyle(doc: *const Document)->HtmlStyle
{
    var style = HtmlStyle.theme()
    style.maxContentWidth = doc.pageWidth > 0 ? cast(f32, doc.pageWidth) / 15 : 680
    style.followTheme     = not doc.usePaperColors
    return style
}

// The commands of the reader: the display of tracked changes and the way from one change to the next.
private const ReviewCommands = ChangeCommands{"scope.docx.setMarkup", "scope.docx.nextChange", "scope.docx.previousChange", "scope.docx.goToChange"}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host, "scope.docx", func()->string => texts().ui_Preparing, ref readingStyle, loadOpening: ref Document.loadOpening)
    view.openLinks     = true
    view.commandPrefix = "scope.docx."
    view.lensSource    = func(page, entries) { describeChangeReview(page, entries, ReviewCommands) }
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
