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
        .addSelectors(".odg;.fodg;.otg")
    }

    return result
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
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

    return try Pptx.renderSlideThumbnail(ref drawing.slides[0], {drawing.width, drawing.height}, maxSide, colors)
}
