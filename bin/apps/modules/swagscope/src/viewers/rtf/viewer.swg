#global internal
#global namespace Viewers.Rtf

using Core, Gui, Pixel

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let doc      = catch Document.load(fileName) { return {} }
    let width    = readingStyle(ref doc).maxContentWidth
    let viewport = Math.Point{width, doc.pageHeight > 0 ? cast(f32, doc.pageHeight) / 15 : width * 1.25}
    return try renderRichDocumentThumbnail(doc.html, maxSide, viewport, doc.paper ? null : colors)
}

// Reads formatted RTF body content before offering its raw source as basic text.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "rtf"
        .staticName   = "Rich text document"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Rtf)
        .create       = ref createViewer
        .probe        = func(content: Viewer.ProbeContent)->bool => content.opensWith("{\\rtf")
        .thumbnail    = ref loadThumbnail
        .textual      = true
        .readsContent = true
        .smokeFixture = "rtf/sample.rtf"
        .addSelectors(".rtf")
    }

    return result
}

alias Panel = RichDocumentPage!{Document}

func readingStyle(doc: *const Document)->HtmlStyle
{
    var style = HtmlStyle.theme()
    style.maxContentWidth = doc.pageWidth > 0 ? cast(f32, doc.pageWidth) / 15 : 680
    style.followTheme     = not doc.paper
    return style
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host, "scope.rtf", ref texts().ui_Preparing, ref readingStyle, decode: ref Document.decode)
    view.openLinks = true
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
