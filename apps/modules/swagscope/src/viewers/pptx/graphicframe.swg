#global internal
#global namespace Viewers.Pptx

using Core

// What the frames of a slide may show, read before its shapes.
struct SlideFrameContent
{
    charts:      [..] const SlideChart
    diagrams:    [..] const SlideDiagram
    tableStyles: string
}

impl SlideShape
{
    // Fills a `p:graphicFrame` with its chart, table, diagram or preview picture. Shapes of a saved diagram
    // drawing are appended to `extra`, above the frame. A frame that shows nothing names what is missing.
    mtd readFrame(source: string, content: *const SlideFrameContent, theme: *const SlideTheme, images: maybe *Package.ImageCatalog, pageWidth: f32, scale: Math.Vector2, extra: *Array!{SlideShape}) fail
    {
        if let chart = findSlideChart(content.charts, source)
        {
            let frameWidth  = .positioned ? cast(f64, .bounds.width * scale.x) : 640.0
            let frameHeight = .positioned ? cast(f64, .bounds.height * scale.y) : 360.0
            let markup      = try chart.render(frameWidth, frameHeight, cast(f64, pageWidth), theme)
            .html            = markup.html.toString()
            .readingTextHtml = markup.reading.toString()
            .plainText       = markup.plainText.toString()
            return
        }

        var scan = Package.Scanner.create(source)
        var token:     Package.Token
        var kind = SlideOmission.Object
        var diagramId: String
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("chart")
            {
                kind = SlideOmission.Chart
            }
            else if token.isElement("relIds")
            {
                kind      = SlideOmission.Diagram
                diagramId = token.attribute("r:dm") orelse ""
            }
            else if token.isElement("tbl")
            {
                kind = SlideOmission.Table
            }
        }

        for ref diagram in content.diagrams where diagram.relationshipId == diagramId
        {
            if not diagram.shapes.isEmpty() and .positioned
            {
                for ref shape in diagram.placed(.bounds)
                {
                    extra.add(shape)
                }

                return
            }

            .html      = diagram.html.toString()
            .plainText = diagram.plainText.toString()
            .fontSize  = 1400
        }

        if kind == SlideOmission.Table
        {
            let table = try SlideTable.parse(source, theme, pageWidth, content.tableStyles, images)
            if not table.html.isEmpty()
            {
                .html            = table.html.toString()
                .readingTextHtml = table.readingHtml.toString()
                .plainText       = table.plainText.toString()
                .omittedImages   += table.omittedImages
                .spacedCells     = true
                if table.requiresSimplified
                {
                    .simplify(SlideOmission.Table)
                }

                return
            }
        }

        // An embedded object is shown by the preview picture that was saved with it.
        if kind == SlideOmission.Object and .picture and not .omittedImages
        {
            return
        }

        .simplify(kind)
        if .html.isEmpty()
        {
            .omissionFrame = true
            .html = Format.toString("<p>[%]</p>", omittedFrameText(kind))
        }
    }
}

private func omittedFrameText(kind: u32)->string
{
    switch kind
    {
    case SlideOmission.Chart:   return texts().ui_ChartOmitted
    case SlideOmission.Diagram: return texts().ui_DiagramOmitted
    case SlideOmission.Table:   return texts().ui_TableOmitted
    default: return texts().ui_FrameOmitted
    }
}

// Names the kinds of content that a slide's `SlideOmission` bits stand for.
func describeOmissions(omissions: u32)->String
{
    var result: #returntype
    let names = [texts().ui_OmitsPictures, texts().ui_OmitsCharts, texts().ui_OmitsDiagrams, texts().ui_OmitsObjects, texts().ui_OmitsTables,
                 texts().ui_OmitsOutlines, texts().ui_OmitsPaint, texts().ui_OmitsText, texts().ui_OmitsPlacement, texts().ui_OmitsBackground]
    for name, index in names where omissions & (1_u32 << cast(u32, index))
    {
        if not result.isEmpty()
        {
            result += ", "
        }

        result += name
    }

    return result
}
