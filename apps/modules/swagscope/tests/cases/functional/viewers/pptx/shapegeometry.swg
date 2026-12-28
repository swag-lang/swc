#global private

using Core, Viewers

func near(value, expected: f32)->bool => Math.abs(value - expected) <= 0.02

// Every DrawingML preset has an outline that stays near its box at several proportions.
#test
{
    let deck     = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/drawing/presets.pptx"))
    var presets  = 0_u32
    var standIns = 0_u32
    for ref page in deck.slides
    {
        Swag.require(page.usesFittedCanvas())
        for ref shape in page.shapes where shape.geometryKind != "rect"
        {
            presets += 1
            for size in [Math.Vector2{120, 80}, Math.Vector2{30, 200}, Math.Vector2{400, 10}]
            {
                let outline = Pptx.presetGeometry(shape.geometryKind, [], size.x, size.y)
                let extent  = outline.extent()
                Swag.require(outline.paths.count > 0, shape.geometryKind)
                Swag.require(extent.width >= 0 and extent.width <= 3 * size.x + 60, shape.geometryKind)
                Swag.require(extent.height >= 0 and extent.height <= 3 * size.y + 60, shape.geometryKind)
            }

            standIns += shape.unsupported ? 1 : 0
        }
    }

    Swag.require(presets == 169 and standIns == 14)
}

// Adjustments, flips and transposed presets follow the DrawingML formulas.
#test
{
    let arrow = Pptx.presetGeometry("rightArrow", [Pptx.GeometryAdjustment{"adj1", 70000}, Pptx.GeometryAdjustment{"adj2", 30000}], 220, 110)
    Swag.require(arrow.paths[0].svgData({}) == "M0.00 16.50L187.00 16.50L187.00 0.00L220.00 55.00L187.00 110.00L187.00 93.50L0.00 93.50Z")
    let left = Pptx.presetGeometry("leftArrow", [], 100, 40)
    Swag.require(left.paths[0].svgData({}) == "M100.00 10.00L20.00 10.00L20.00 0.00L0.00 20.00L20.00 40.00L20.00 30.00L100.00 30.00Z")
    let down = Pptx.presetGeometry("downArrow", [], 40, 100)
    Swag.require(down.paths[0].svgData({}) == "M10.00 0.00L10.00 80.00L0.00 80.00L20.00 100.00L40.00 80.00L30.00 80.00L30.00 0.00Z")

    // The single adjustment of a preset is written with either name.
    let named = Pptx.presetGeometry("chevron", [Pptx.GeometryAdjustment{"adj1", 25000}], 100, 100)
    Swag.require(near(named.paths[0].commands[5].target.x, 25))

    // A quarter circle passes through its ends and its middle.
    let pie = Pptx.presetGeometry("pie", [Pptx.GeometryAdjustment{"adj1", 0}, Pptx.GeometryAdjustment{"adj2", 5_400_000}], 100, 100)
    let arc = ref pie.paths[0].commands
    Swag.require(arc.count == 4 and near(arc[0].target.x, 100) and near(arc[0].target.y, 50))
    Swag.require(near(arc[1].target.x, 50) and near(arc[1].target.y, 100))
    let line = pie.paths[0].polyline()
    Swag.require(near(line[12].x, 85.36) and near(line[12].y, 85.36))
    Swag.require(Pptx.presetGeometry("noSuchPreset", [], 10, 10).paths.isEmpty())
    Swag.require(not Pptx.isKnownPreset("arc | adj1") and not Pptx.isKnownPreset(""))
}

// Custom outlines draw quadratic and cubic curves, arcs, guides, holes and separately painted paths.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/drawing/shapes.pptx"))
    let page = ref deck.slides[1]
    Swag.require(not page.simplified and page.shapes.count == 10)
    for ref shape in page.shapes
    {
        Swag.require(shape.positioned and not shape.unsupported)
    }

    let leaf = page.shapes[0].geometry()
    Swag.require(leaf.paths[0].svgData({}) == "M0.00 70.00C73.33 -23.33 146.67 -23.33 220.00 70.00C146.67 163.33 73.33 163.33 0.00 70.00Z")
    let wave = page.shapes[1].geometry()
    Swag.require(wave.paths[0].fill == .None and page.shapes[1].lineHead and page.shapes[1].lineTail)
    Swag.require(wave.paths[0].strokeEnd(tail: true).open and wave.paths[0].strokeEnd(tail: true).at == Math.Vector2{240, 70})

    // `*/ h 2 5` places the arch's springing line.
    let arch = page.shapes[2].geometry()
    Swag.require(near(arch.paths[0].commands[0].target.y, 56) and near(arch.extent().y, 0))
    Swag.require(page.shapes[3].geometry().paths[0].commands.count == 10)
    let two = page.shapes[4].geometry()
    Swag.require(two.paths.count == 2 and not two.paths[0].stroked and two.paths[1].fill == .None)

    // A curved connector runs along its preset curve between its two ends.
    let curve = page.shapes[5].connectorPath()
    Swag.require(curve.count == 25 and near(curve[0].x, 60) and near(curve[0].y, 260))
    Swag.require(near(curve[24].x, 240) and near(curve[24].y, 380))
    Swag.require(near(curve[12].x, 60 + 0.6875 * 180) and near(curve[12].y, 260 + 0.3125 * 120))
}

// A placeholder without its own geometry draws the outline of its layout.
#test
{
    let theme  = Pptx.SlideTheme.defaults()
    var catalog: Package.ImageCatalog
    let layout = expect Pptx.SlidePage.parse("""

        <p:sldLayout><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr>
        <a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm><a:prstGeom prst="hexagon"/>
        </p:spPr></p:sp></p:spTree></p:sldLayout>

        """, ref theme, ref catalog)
    var shape:   Pptx.SlideShape
    shape.fill = "336699"
    shape.inherit(ref layout.shapes[0])
    Swag.require(shape.vector and shape.positioned and shape.geometry().paths[0].commands.count == 7)
}

// A path the reader cannot follow gives no outline, however hostile the guides are.
#test
{
    func outline(guides, path: string)->Pptx.ShapeGeometry
    {
        let source = Format.toString("<a:custGeom><a:gdLst>%</a:gdLst><a:pathLst><a:path w=\"10\" h=\"10\">%</a:path></a:pathLst></a:custGeom>", guides, path)
        return Pptx.customGeometry(source, 100, 100)
    }

    const Start = """<a:moveTo><a:pt x="0" y="0"/></a:moveTo>"""
    const Line  = """<a:lnTo><a:pt x="g" y="10"/></a:lnTo>"""
    var whole = String.from(Start)
    whole += Line
    Swag.require(outline("""<a:gd name="g" fmla="*/ 10 1 2"/>""", whole).paths[0].commands[1].target == Math.Vector2{50, 100})
    Swag.require(outline("", whole).paths.isEmpty())
    Swag.require(outline("""<a:gd name="g" fmla="bogus 1 2"/>""", whole).paths.isEmpty())
    Swag.require(outline("""<a:gd name="g" fmla="*/ 1000000000 1000000000 1"/>""", whole).paths.isEmpty())
    Swag.require(outline("", """<a:lnTo><a:pt x="1" y="1"/></a:lnTo>""").paths.isEmpty())
    Swag.require(outline("", """<a:cubicBezTo><a:pt x="1" y="1"/></a:cubicBezTo>""").paths.isEmpty())

    // Dividing by zero gives zero instead of an endless coordinate.
    Swag.require(outline("""<a:gd name="g" fmla="*/ 10 1 0"/>""", whole).paths[0].commands[1].target == Math.Vector2{0, 100})
    var guides: String
    for index in 1500
    {
        guides += Format.toString("<a:gd name=\"g%\" fmla=\"val 1\"/>", index)
    }

    Swag.require(outline(guides, Start).paths.isEmpty())
    var points = String.from(Start)
    for _ in 9000
    {
        points += """<a:lnTo><a:pt x="1" y="1"/></a:lnTo>"""
    }

    Swag.require(outline("", points).paths.isEmpty())
}

// SmartArt shows the drawing saved with it, or the texts of its data model.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/drawing/shapes.pptx"))
    let page = ref deck.slides[2]
    Swag.require(page.usesFittedCanvas() and page.simplified)
    var steps = 0_u32
    for ref shape in page.shapes where shape.geometryKind == "homePlate" or shape.geometryKind == "chevron"
    {
        Swag.require(shape.vector and
                     near(shape.bounds.x, 100 + cast(f32, steps) * 200) and
                     near(shape.bounds.y, 120))
        steps += 1
    }

    Swag.require(steps == 4)
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "Plan") and Utf8.contains(reading, "<p>Saved without a drawing</p><p>Second item</p>"))
    Swag.require(Utf8.contains(page.canvasHtml(1280, 720), "[Embedded object not shown]"))
    Swag.require(page.omissions == (Pptx.SlideOmission.Diagram | Pptx.SlideOmission.Object))

    Swag.require(Pptx.describeOmissions(page.omissions) == "diagrams, embedded objects")
    Swag.require(deck.slides[0].omissions == 0)
}
