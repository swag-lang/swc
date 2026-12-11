#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

impl Panel
{
    mtd createSlideNavigation()
    {
        .navigation.selectPage      = func|view = me|(index) { view.showSlide(index) }
        .navigation.preparePreviews = func|view = me|() { view.trimPreviews() }
        .navigation.previewAspect   = func|view = me|(_)->f32 => view.navigation.slideAspect
        .navigation.paintPreview    = func|view = me|(context, index, paper) { view.paintSlidePreview(context, index, paper) }
        .navigation.createPageNavigation(.outline, .pageCollectionName(), texts().ui_Titles)
    }

    mtd clearPreviews()
    {
        for ref layer in .previews where layer.contentTarget
        {
            layer.release()
        }
    }

    mtd trimPreviews()
    {
        let range = .gallery.visibleRange()
        for ref layer, index in .previews where layer.contentTarget and (index < range.first or index >= range.end)
        {
            layer.release()
        }
    }

    // Record the same slide renderer as the reading view at a legible layout size. The gallery
    // scales its cached image, so a thumbnail has no nested scroll area, links or keyboard focus.
    mtd paintSlidePreview(context: *PaintContext, index: u64, paper: Math.Rectangle)
    {
        let layer = ref .previews[index]
        if not layer.contentTarget or layer.deviceScale != context.painter.contentScale()
        {
            let page   = ref .presentation.slides[index]
            let scale  = 384.0 / Math.max(.presentation.width, .presentation.height)
            let width  = Math.max(1, cast(s32, Math.round(.presentation.width * scale)))
            let height = Math.max(1, cast(s32, Math.round(.presentation.height * scale)))
            var style  = HtmlStyle.theme()
            style.followTheme = not page.usesFittedCanvas()
            let preview = HtmlView.createText(me, page.canvasHtml(.presentation.width, .presentation.height), style)
            preview.hide()
            defer preview.destroy()
            preview.resize(cast(f32, width), cast(f32, height))
            preview.applyLayout()
            layer.begin(context.painter, {width: width, height: height})
            preview.paint(context)
            layer.end()
        }

        layer.draw({dstRect: paper, releaseAfterDraw: false})
    }
}
