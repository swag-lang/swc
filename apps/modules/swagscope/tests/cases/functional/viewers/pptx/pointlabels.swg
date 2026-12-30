#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A line's custom, deleted and formatted labels stay local to their points on the secondary axis.
#test
{
    let path = scopeTestFixturePath("pptx/chart-point-labels.pptx")
    let deck = expect Pptx.Presentation.load(path)
    let page = ref deck.slides[0]
    Swag.require(not page.simplified and page.usesFittedCanvas())
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "North: 0.25") and Utf8.contains(reading, "West: 0.42"))
    Swag.require(Utf8.contains(reading, "South: 0.65") and Utf8.contains(reading, "East: 0.55"))

    let archive = expect Archive.Zip.load(path)
    let parts   = Package.PartReader{path, ref archive, "Invalid fixture", "Fixture too large"}
    let source  = expect parts.text("ppt/charts/chart1.xml")
    let theme   = Pptx.SlideTheme.defaults()
    let chart   = expect Pptx.SlideChart.parse(source, "rId1", ref theme)
    let model   = ref chart.model
    Swag.require(chart.supported and model.hasSecondaryLine())
    let custom = Pptx.ChartPlot.labelAt(model, 1, 0)
    Swag.require(Pptx.ChartPlot.labelText(model, ref custom, 1, 0, 0) == "Read & review\nVerified")
    Swag.require(custom.position == "l")
    let masked = Pptx.ChartPlot.labelAt(model, 1, 1)
    Swag.require(Pptx.ChartPlot.labelText(model, ref masked, 1, 1, 0).isEmpty())
    let formatted = Pptx.ChartPlot.labelAt(model, 1, 2)
    Swag.require(Pptx.ChartPlot.labelText(model, ref formatted, 1, 2, 0) == "65.0%")
    Swag.require(formatted.position == "b")
    let inherited = Pptx.ChartPlot.labelAt(model, 1, 3)
    Swag.require(Pptx.ChartPlot.labelText(model, ref inherited, 1, 3, 0) == "55%")
    Swag.require(inherited.position == "t")

    var canvas = Pptx.ChartCanvas.create(1088, 576, 1280)
    Pptx.ChartPlot.paint(ref canvas, model, ref theme)
    Swag.require(Utf8.contains(canvas.labels, ">Read &amp; review</div>"))
    Swag.require(Utf8.contains(canvas.labels, ">Verified</div>"))
    Swag.require(Utf8.contains(canvas.labels, ">65.0%</div>") and Utf8.contains(canvas.labels, ">55%</div>"))
    Swag.require(not Utf8.contains(canvas.labels, ">42%</div>") and not Utf8.contains(canvas.labels, ">25%</div>"))
    Swag.require(Utf8.contains(canvas.labels, ">2,200</div>"))
}

// A linked label uses its cache. A series point wins over its group's point, and each
// repeated line group can override the same category independently.
#test
{
    let theme  = Pptx.SlideTheme.defaults()
    let source = """

        <c:chartSpace><c:chart><c:plotArea><c:lineChart><c:ser>
        <c:dLbls><c:dLbl><c:idx val="0"/><c:tx><c:strRef>
        <c:f>Sheet1!$Z$7</c:f><c:strCache><c:pt idx="0"><c:v>Cached</c:v></c:pt></c:strCache>
        </c:strRef></c:tx><c:delete val="0"/></c:dLbl></c:dLbls>
        <c:cat><c:strLit><c:pt idx="0"><c:v>A</c:v></c:pt><c:pt idx="1"><c:v>B</c:v></c:pt></c:strLit></c:cat>
        <c:val><c:numLit><c:pt idx="0"><c:v>1</c:v></c:pt><c:pt idx="1"><c:v>2</c:v></c:pt></c:numLit></c:val>
        </c:ser><c:dLbls><c:dLbl><c:idx val="0"/><c:delete val="1"/></c:dLbl><c:showVal val="1"/></c:dLbls>
        </c:lineChart><c:lineChart><c:ser>
        <c:cat><c:strLit><c:pt idx="0"><c:v>A</c:v></c:pt><c:pt idx="1"><c:v>B</c:v></c:pt></c:strLit></c:cat>
        <c:val><c:numLit><c:pt idx="0"><c:v>11</c:v></c:pt><c:pt idx="1"><c:v>12</c:v></c:pt></c:numLit></c:val>
        </c:ser><c:dLbls><c:dLbl><c:idx val="1"/><c:delete val="1"/></c:dLbl></c:dLbls>
        </c:lineChart></c:plotArea></c:chart></c:chartSpace>

        """
    let chart  = expect Pptx.SlideChart.parse(source, "rId1", ref theme)
    let model  = ref chart.model
    Swag.require(chart.supported)
    let linked = Pptx.ChartPlot.labelAt(model, 0, 0)
    Swag.require(Pptx.ChartPlot.labelText(model, ref linked, 0, 0, 0) == "Cached")
    let inherited = Pptx.ChartPlot.labelAt(model, 0, 1)
    Swag.require(Pptx.ChartPlot.labelText(model, ref inherited, 0, 1, 0) == "2")
    let next = Pptx.ChartPlot.labelAt(model, 1, 0)
    Swag.require(Pptx.ChartPlot.labelText(model, ref next, 1, 0, 0) == "11")
    let hidden = Pptx.ChartPlot.labelAt(model, 1, 1)
    Swag.require(Pptx.ChartPlot.labelText(model, ref hidden, 1, 1, 0).isEmpty())
}
