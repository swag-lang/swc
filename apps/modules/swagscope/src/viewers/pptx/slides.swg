#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

// One slide that the worker decoded, back in the deck's order.
struct DecodedSlide
{
    index: u64
    page:  SlidePage
}

// Decodes what the reader sees first: the open slide, then the previews on screen, then the
// neighbouring slides. The content that is far from them leaves memory.
impl Panel
{
    // Starts decoding the deferred slides that the reader needs, unless the worker is already busy.
    mtd requestSlides()
        where ends .requested
    {
        if .decoding.isPending() or
           not .presentation.hasSlideSource() or
           .slide >= .presentation.slides.count
        {
            return
        }

        const BatchSlides = 8
        .requested.clear()
        .request(.slide)
        if .gallery.isVisible()
        {
            let range = .gallery.visibleRange()
            for index in range.first until range.end where .requested.count < BatchSlides
            {
                .request(index)
            }
        }

        .request(.slide + 1)
        .request(.slide - Math.min(.slide, 1))
        if .requested.isEmpty()
        {
            return
        }

        Atomic.set(ref .decodingStale, 0)
        .decoding.start(func|view = me|()->Array!{DecodedSlide} fail => view.decodeRequested(), me)
    }

    private mtd request(index: u64)
    {
        if index < .presentation.slides.count and
           .presentation.slides[index].deferred and
           not .requested.contains(index)
        {
            .requested.add(index)
        }
    }

    // Runs on the worker, which owns the cache and only reads the request and the slide source.
    // A slide that cannot be read says so in its place; the rest of the deck stays usable.
    private mtd decodeRequested()->Array!{DecodedSlide}
    {
        var result: #returntype
        for index in .requested
        {
            if Swag.isCancelled() or Atomic.get(ref .decodingStale)
            {
                break
            }

            var decodeError: Swag.Error
            var page = catch .presentation.decodeSlide(index, ref .cache) into decodeError orelse SlidePage{}
            if decodeError.value()
            {
                page.failure = Viewer.FailureDiagnostic.fromError(decodeError.value()).text()
            }

            result.add({index, #move page})
        }

        return result
    }

    // Publishes the decoded slides. Returns whether the open slide is one of them.
    mtd receiveSlides()->bool
    {
        var decoded: Array!{DecodedSlide}
        discard .decoding.finish(ref decoded)
        var opened = false
        for ref slide in decoded where slide.index < .presentation.slides.count
        {
            let place = ref .presentation.slides[slide.index]
            if slide.page.title.isEmpty()
            {
                slide.page.title = place.title
            }

            .decodedBytes += slide.page.contentBytes()
            deref place   = #move slide.page
            opened        = opened or slide.index == .slide
        }

        .releaseDistantSlides()
        .gallery.invalidate()
        return opened
    }

    // Drops the decoded slides that are the farthest from the open one until the rest fits the budget.
    private mtd releaseDistantSlides()
    {
        let range = .gallery.visibleRange()
        let shown = .gallery.isVisible()
        var first = 0_u64
        var end   = .presentation.slides.count
        while .decodedBytes > decodedSlidesByteLimit() and first < end
        {
            var index: u64
            if .slide - Math.min(.slide, first) >= end - Math.min(end, .slide + 1)
            {
                index = first
                first += 1
            }
            else
            {
                end   -= 1
                index = end
            }

            let near = index + 1 >= .slide and index <= .slide + 1
            let page = ref .presentation.slides[index]
            if page.deferred or near or (shown and index >= range.first and index < range.end)
            {
                continue
            }

            .decodedBytes -= Math.min(.decodedBytes, page.contentBytes())
            deref page    = page.outline()
        }
    }
}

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
        // The sheet stays blank until the worker has read the slide.
        if .presentation.slides[index].deferred
        {
            context.painter.fillRect(paper, Argb.White)
            .requestSlides()
            return
        }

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
