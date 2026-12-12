#global internal
#global namespace Viewers.Odg

using Core, Gui, Pixel

func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "odg"
        .staticName   = "OpenDocument Drawing"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Odg)
        .create       = func(host) { Pptx.createPresentationViewer(host, ref load, true) }
        .smokeFixture = "odg/sample.odg"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".odg;.fodg")
    }

    return result
}

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let drawing = catch loadPreviewDrawing(fileName) { return {} }
    if drawing.slides.isEmpty()
    {
        return {}
    }

    let format = Path.lowercaseExtension(fileName) == ".fodg" ? "FODG" : "ODG"
    return try Pptx.renderSlideThumbnail(ref drawing.slides[0], {drawing.width, drawing.height}, format, maxSide)
}
