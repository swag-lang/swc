#global internal
#global namespace Viewers.Pptx

using Core

private struct SlideReference
{
    id:   String
    path: String
}

// Bounded slide canvases and their reading text in declared presentation order.
struct Presentation
{
    slides:        Array!{SlidePage}
    hiddenSlides:  Array!{SlidePage}
    omittedImages: u64
    width:         f32 = 960
    height:        f32 = 720
    properties:    Package.DocumentProperties     // What the package says of the presentation.
    fileVersion:   File.Version
}

private func readSlides(source, relationships: string)->Array!{SlideReference} fail
{
    var scan = Package.Scanner.create(relationships)
    var token:  Package.Token
    var linked: Array!{SlideReference}
    while scan.next(ref token)
    {
        if token.kind != .Start or not token.isElement("Relationship")
        {
            continue
        }

        let id     = token.attribute("Id")
        let target = token.attribute("Target")
        let kind   = token.attribute("Type")
        if not id or not target or not kind
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if Utf8.endsWith(kind, "/slide") and token.attribute("TargetMode") != "External"
        {
            let path = Package.resolveRelationshipTarget("ppt", target)
            if path.isEmpty()
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            linked.add(SlideReference{id, path})
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    scan = Package.Scanner.create(source)
    var result: #returntype
    var inSlideIdList = false
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("sldIdLst")
        {
            inSlideIdList = true
            continue
        }

        if token.kind == .End and token.isElement("sldIdLst")
        {
            inSlideIdList = false
            continue
        }

        if not inSlideIdList or token.kind != .Start or not token.isElement("sldId")
        {
            continue
        }

        let id = token.attribute("r:id")
        if not id
        {
            // Extension section lists reuse the local sldId name but carry numeric ids.
            continue
        }

        var found = false
        for ref slide in linked where slide.id == id
        {
            result.add(slide)
            found = true
            break
        }

        if not found
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if result.count > 200
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }
    }

    if scan.damaged or result.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

// Only authored viewport dimensions can position objects for the thumbnail. When they are
// absent or out of bounds, the reader still extracts text at its default width.
private func previewSlideSize(presentation: string)->Math.Point
{
    var scan = Package.Scanner.create(presentation)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("sldSz")
        {
            let cx = catch StrConv.toU64(token.attribute("cx") orelse "") orelse 0
            let cy = catch StrConv.toU64(token.attribute("cy") orelse "") orelse 0
            if cx >= 9525 and cy >= 9525 and cx <= 100_000_000 and cy <= 100_000_000
            {
                return {cast(f32, cx) / 9525, cast(f32, cy) / 9525}
            }

            break
        }
    }

    return {}
}

// The bounded reader does not resolve layout or master themes, or paint unsupported backgrounds.
private func previewHasUnresolvedStyle(source: string)->bool
{
    var scan         = Package.Scanner.create(source)
    var token: Package.Token
    var inBackground = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("bgPr")
            {
                inBackground = not token.empty
            }
            else if token.isElement("schemeClr") or
                    token.isElement("bgRef") or
                    (inBackground and (token.isElement("blipFill") or token.isElement("gradFill") or token.isElement("pattFill")))
            {
                return true
            }
        }
        else if token.kind == .End and token.isElement("bgPr")
        {
            inBackground = false
        }
    }

    return false
}

// Resolves the first displayed slide without opening its assets or decoding later slides.
// Hidden slides count against the input budget. A zero viewport requests a text preview.
func loadPreviewSlide(fileName: string, viewport: maybe *Math.Point = null)->SlidePage fail
{
    if viewport
    {
        deref viewport = {}
    }

    if Swag.isCancelled() or (try File.info(fileName)).size > ThumbnailPackageLimit
    {
        return {}
    }

    let archive = try Archive.Zip.load(fileName)
    if archive.entries.count > 4096
    {
        return {}
    }

    let parts         = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let presentation  = try parts.text("ppt/presentation.xml", limit: ThumbnailXmlLimit)
    let relationships = try parts.text("ppt/_rels/presentation.xml.rels", limit: ThumbnailXmlLimit)
    let order         = try readSlides(presentation, relationships)
    let theme         = SlideTheme.defaults()
    let size          = previewSlideSize(presentation)
    let width         = size.x > 0 ? size.x : 960.0_f32

    // The shape decoder extracts text with a catalog. An empty catalog cannot read assets.
    var images: Package.ImageCatalog
    const SlidePartLimit = 8_u64
    for ref slide, index in order.toSlice()[until Math.min(order.count, SlidePartLimit)]
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let source = try parts.text(slide.path, limit: ThumbnailXmlLimit)
        var page   = try SlidePage.parse(source, ref theme, ref images, pageWidth: width)
        if page.hidden
        {
            continue
        }

        if viewport and size.x > 0 and not Swag.isCancelled() and not previewHasUnresolvedStyle(source)
        {
            // Optional parts use the same XML allowance as the skipped slide candidates.
            var remainingParts = SlidePartLimit - index - 1
            if page.background.isEmpty()
            {
                if not remainingParts
                {
                    return page
                }

                remainingParts -= 1
                let slideLinks = catch parts.relationships(slide.path) { return page }
                if not Package.relationshipPath(slideLinks.toSlice(), "/slideLayout").isEmpty()
                {
                    return page     // The slide's backdrop can come from its layout or master.
                }
            }

            var hasTable = false
            for ref shape in page.shapes where Utf8.startsWith(shape.html, "<table")
            {
                hasTable = true
                break
            }

            if hasTable
            {
                if not remainingParts
                {
                    return page
                }

                let styles = catch parts.text("ppt/tableStyles.xml", required: false, limit: ThumbnailXmlLimit) { return page }
                if previewHasUnresolvedStyle(styles)
                {
                    return page
                }

                if styles.count
                {
                    page = catch SlidePage.parse(source, ref theme, ref images, pageWidth: width, tableStyles: styles) { return page }
                }
            }

            deref viewport = size
            if page.background.isEmpty()
            {
                page.background = theme.color("bg1")
            }

            for ref shape in page.shapes
            {
                if not shape.fontSize
                {
                    shape.fontSize = shape.isTitle() ? theme.titleSize : theme.bodySize
                }

                if shape.textColor.isEmpty()
                {
                    shape.textColor = theme.color("tx1")
                }
            }
        }

        return page
    }

    return {}
}

impl Presentation
{
    // Reads slide canvases without evaluating actions, links or embedded objects.
    func load(fileName: string, preview = false, publishFirst: maybe func||(page: *const SlidePage, size: Math.Point) = null)->Presentation fail
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let archive = try Archive.Zip.load(fileName)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let source  = try parts.text("ppt/presentation.xml")
        let order   = try readSlides(source, try parts.text("ppt/_rels/presentation.xml.rels"))
        var result: #returntype
        var scan    = Package.Scanner.create(source)
        var token:  Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("sldSz")
            {
                let cx = catch StrConv.toU64(token.attribute("cx") orelse "") orelse 0
                let cy = catch StrConv.toU64(token.attribute("cy") orelse "") orelse 0
                if cx < 9525 or cy < 9525 or cx > 100_000_000 or cy > 100_000_000
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                result.width  = cast(f32, cx) / 9525
                result.height = cast(f32, cy) / 9525
            }
        }

        var textBytes = 0_u64
        var backgrounds: ThemeBackgroundCache
        for slide, index in order
        {
            if Swag.isCancelled()
            {
                return {}
            }

            if preview and index >= 8
            {
                return result
            }

            let page = try SlidePage.load(ref parts, slide.path, result.width, ref backgrounds, result.height)
            textBytes += page.notesHtml.count
            for shape in page.shapes
            {
                textBytes += shape.html.count
            }

            result.omittedImages += page.omittedImages
            if page.hidden
            {
                result.hiddenSlides.add(page)
            }
            else
            {
                result.slides.add(page)
                if preview
                {
                    return result
                }
            }

            // A picture counts on every slide that repeats it, so a long deck with one large cover needs the room.
            if textBytes > 64 * 1024 * 1024
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }

            if publishFirst and
               not page.hidden and
               result.slides.count == 1 and
               index + 1 < order.count
            {
                publishFirst(ref result.slides[0], {result.width, result.height})
            }
        }

        if Swag.isCancelled()
        {
            return {}
        }

        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        return result
    }
}
