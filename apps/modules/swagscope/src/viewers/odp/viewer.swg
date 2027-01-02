#global internal
#global namespace Viewers.Odp

using Core, Gui, Pixel

func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "odp"
        .staticName   = "OpenDocument Presentation"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Odp)
        .create       = func(host) { Pptx.createPresentationViewer(host, ref load) }
        .smokeFixture = "odp/sample.odp"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".odp;.otp")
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

    let presentation = catch loadPresentation(fileName, textPreview: false, firstPage: true) { return {} }
    if presentation.slides.isEmpty()
    {
        return {}
    }

    return try Pptx.renderSlideThumbnail(ref presentation.slides[0], {presentation.width, presentation.height}, maxSide, colors)
}
