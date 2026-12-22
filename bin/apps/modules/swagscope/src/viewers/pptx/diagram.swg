#global internal
#global namespace Viewers.Pptx

using Core

private const DiagramLimit       = 64_u64
private const DiagramSourceLimit = 4 * 1024 * 1024_u64

// A SmartArt frame: the drawing its author's application saved with it, or the list of its texts.
struct SlideDiagram
{
    relationshipId: String     // The `r:dm` id of the frame.
    shapes:         Array!{SlideShape}     // In coordinates of the frame.
    html:           String     // The texts of a diagram that was saved without a drawing.
    plainText:      String
}

impl SlideDiagram
{
    // The shapes of the saved drawing, moved to their frame on the slide.
    mtd const placed(frame: Math.Rectangle)->Array!{SlideShape}
    {
        var result = .shapes
        for ref shape in result
        {
            shape.bounds.x += frame.x
            shape.bounds.y += frame.y
        }

        return result
    }
}

private func readDiagramDrawing(source: string, theme: *const SlideTheme, images: *Package.ImageCatalog, pageWidth: f32)->Array!{SlideShape} fail
{
    var result: #returntype
    var scan  = Package.Scanner.create(source)
    var token:  Package.Token
    var start = Swag.U64.Max
    while true
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .Start and token.isElement("sp") and not token.empty and start == Swag.U64.Max
        {
            start = at
        }
        else if token.kind == .End and token.isElement("sp") and start != Swag.U64.Max
        {
            var shape = try SlideShape.parse(source[start until scan.offset], theme, images, pageWidth)
            start = Swag.U64.Max
            if shape.hidden
            {
                continue
            }

            if not shape.fontSize
            {
                shape.fontSize = 1800
            }

            shape.bakePicture(images)
            result.add(shape)
            if result.count > 1024
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

// Lists the node texts of a diagram's data model, one paragraph for each.
private func readDiagramTexts(diagram: *SlideDiagram, source: string)
{
    var scan    = Package.Scanner.create(source)
    var token:     Package.Token
    var content = false     // Inside a node or assistant point, not a transition or a layout placeholder.
    var inText  = false
    var paragraph: String
    while scan.next(ref token)
    {
        if token.isElement("pt")
        {
            let kind = token.attribute("type") orelse "node"
            content = token.kind == .Start and not token.empty and (kind == "node" or kind == "asst")
        }
        else if content and token.isElement("t")
        {
            // `dgm:t` wraps the body and `a:t` holds the characters.
            inText = token.kind == .Start and Utf8.startsWith(token.name, "a:")
        }
        else if inText and token.kind == .Text
        {
            paragraph += token.text
        }
        else if token.kind == .End and token.isElement("p") and not paragraph.isEmpty()
        {
            diagram.html += "<p>"
            Package.appendHtmlEscaped(ref diagram.html, paragraph)
            diagram.html      += "</p>"
            diagram.plainText += paragraph
            diagram.plainText += "\n"
            paragraph.clear()
        }
    }
}

// Loads the SmartArt diagrams that a slide's frames refer to.
func diagramsForSlide(source: string, parts: *const Package.PartReader, path: string, theme: *const SlideTheme, pageWidth: f32)->Array!{SlideDiagram} fail
{
    var result: #returntype
    if not Utf8.contains(source, ":relIds")
    {
        return result
    }

    let relationships = try parts.relationships(path)
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind != .Start or not token.isElement("relIds")
        {
            continue
        }

        if result.count >= DiagramLimit
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        let id = token.attribute("r:dm") orelse ""
        for ref relation in relationships where relation.id == id
        {
            var diagram: SlideDiagram
            diagram.relationshipId = id
            let data = try parts.text(relation.path, required: false, limit: DiagramSourceLimit)

            // The data model names the relationship of its saved drawing in an extension.
            var drawingId:  String
            var modelScan = Package.Scanner.create(data)
            var modelToken: Package.Token
            while modelScan.next(ref modelToken)
            {
                if modelToken.kind == .Start and modelToken.isElement("dataModelExt")
                {
                    drawingId = modelToken.attribute("relId") orelse ""
                }
            }

            for ref drawing in relationships where drawing.id == drawingId and Utf8.endsWith(drawing.kind, "/diagramDrawing")
            {
                // A damaged drawing leaves the texts of the data model.
                let drawingSource = try parts.text(drawing.path, required: false, limit: DiagramSourceLimit)
                var images        = try slideImageCatalog(parts, drawing.path)
                diagram.shapes = catch readDiagramDrawing(drawingSource, theme, ref images, pageWidth) orelse {}
            }

            if diagram.shapes.isEmpty()
            {
                readDiagramTexts(ref diagram, data)
            }

            result.add(diagram)
            break
        }
    }

    return result
}
