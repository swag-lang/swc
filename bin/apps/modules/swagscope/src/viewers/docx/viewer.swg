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
        .addSelectors(".docx")
    }

    return result
}

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let html = catch loadPreviewHtml(fileName) { return {} }
    return try renderRichDocumentThumbnail("DOCX", html, maxSide)
}

alias Panel = RichDocumentPage!{Document}

func readingStyle(doc: *const Document)->HtmlStyle
{
    var style = HtmlStyle.theme()
    style.maxContentWidth = doc.pageWidth > 0 ? cast(f32, doc.pageWidth) / 15 : 680
    style.followTheme     = not doc.usePaperColors
    return style
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host, "scope.docx", ref texts().ui_Preparing, ref readingStyle)
    view.openLink = func(url) { Env.openUrl(url) }
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
