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
        .addSelectors(".odt")
    }

    return result
}

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let preview = catch loadPreview(fileName) { return {} }
    var image   = catch renderStyledThumbnail(ref preview, maxSide) orelse {}
    if image.isValid()
    {
        return #move image
    }

    return try renderRichDocumentThumbnail("ODT", preview.html, maxSide)
}

// The reader's authored measure and paragraph styles fit a bounded portrait viewport.
private func renderStyledThumbnail(preview: *const Preview, maxSide: u32)->Image fail
{
    if preview.layoutWidth <= 0 or Swag.isCancelled()
    {
        return {}
    }

    let text = HtmlView.extractText(preview.html)
    if not Latin1.trim(text).count
    {
        return {}
    }

    let viewport = Math.Point{preview.layoutWidth, preview.layoutWidth * 1.25}
    let side     = cast(s32, Math.min(maxSide, 320))
    let scale    = cast(f32, side) / viewport.y
    var image    = try HtmlView.renderFixedImage(preview.html, viewport, {0, 0, viewport.x, viewport.y}, scale)
    if image.width > side or image.height > side
    {
        image.resize(Math.min(image.width, side), Math.min(image.height, side), .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}

alias Panel = RichDocumentPage!{Document}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host, "scope.odt", ref texts().ui_Preparing, func(doc)->HtmlStyle
    {
        var style = HtmlStyle.theme()
        style.maxContentWidth = doc.readingWidth
        style.followTheme     = false
        return style
    })
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
