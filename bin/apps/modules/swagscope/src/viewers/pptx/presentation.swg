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
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    if scan.damaged or result.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

// Resolves the first displayed slide from the real presentation order without opening its assets
// or decoding later slides. Hidden slides preceding it count against the preview's input budget.
func loadPreviewSlide(fileName: string)->SlidePage fail
{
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

    // The shape decoder extracts text with a catalog. An empty catalog cannot read assets.
    var images: Package.ImageCatalog
    for ref slide in order.toSlice()[until Math.min(order.count, 8)]
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let page = try SlidePage.parse(try parts.text(slide.path, limit: ThumbnailXmlLimit), ref theme, ref images)
        if not page.hidden
        {
            return page
        }
    }

    return {}
}

impl Presentation
{
    // Reads slide canvases without evaluating actions, links or embedded objects.
    func load(fileName: string)->Presentation fail
    {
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
        for slide in order
        {
            let page = try SlidePage.load(ref parts, slide.path, result.width, ref backgrounds)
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
            }

            if textBytes > 32 * 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }

        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        return result
    }
}
