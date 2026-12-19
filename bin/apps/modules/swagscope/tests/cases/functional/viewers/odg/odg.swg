#global private

using Core, Gui, Viewers

// A real LibreOffice Draw package selects the dedicated viewer and keeps its page geometry.
#test
{
    let registry = createViewerPluginRegistry()
    let choices  = registry.choices("odg/sample.odg")
    Swag.require(choices.count and choices[0].key == "odg")
    Swag.require(registry.explicitlySupports("odg/sample.odg"))
    let flatChoices = registry.choices("fodg/sample.fodg")
    Swag.require(flatChoices.count and flatChoices[0].key == "odg")

    let drawing = expect Odg.load(scopeTestFixturePath("odg/sample.odg"))
    Swag.require(drawing.slides.count == 1)
    Swag.require(drawing.width > 0 and drawing.height > 0)
    Swag.require(drawing.slides[0].shapes.count > 0)
    Swag.require(drawing.slides[0].shapes[0].picture)
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].html, "data:image/png;base64,"))
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].html, "alt=\"Embedded image\""))

    let flatSource = expect File.readAllText(scopeTestFixturePath("fodg/sample.fodg"))
    var flatScan   = Package.Scanner.create(flatSource)
    var flatRoot: Package.Token
    while flatScan.next(ref flatRoot) and flatRoot.kind != .Start {}
    Swag.require(flatRoot.isElement("document"))
    Swag.require(flatRoot.attribute("office:mimetype") == "application/vnd.oasis.opendocument.graphics")
    let flatDrawing = expect Odg.load(scopeTestFixturePath("fodg/sample.fodg"))
    Swag.require(flatDrawing.slides.count == 1)
    Swag.require(flatDrawing.width > 0 and flatDrawing.height > 0)
    Swag.require(flatDrawing.slides[0].shapes[0].picture)
    Swag.require(Utf8.contains(flatDrawing.slides[0].shapes[0].html, "data:image/png;base64,"))

    let uppercaseFlatPath = Testing.tempFilePath("scope-uppercase-flat-drawing-", ".FODG")
    let flatBytes         = expect File.readAllBytes(scopeTestFixturePath("fodg/sample.fodg"))
    discard expect File.writeAllBytes(uppercaseFlatPath, flatBytes.toSlice())
    let uppercaseDrawing = expect Odg.load(uppercaseFlatPath)
    Swag.require(uppercaseDrawing.slides.count == 1 and uppercaseDrawing.slides[0].shapes.count > 0)

    var fadedSource = flatSource
    fadedSource.replace("<draw:image draw:mime-type=\"image/png\">",
                        "<draw:image draw:mime-type=\"image/png\" draw:image-opacity=\"50%\">")
    let fadedPath = Testing.tempFilePath("scope-odg-image-effect-", ".fodg")
    discard expect File.writeAllText(fadedPath, fadedSource)
    let fadedDrawing = expect Odg.load(fadedPath)
    Swag.require(fadedDrawing.slides[0].simplified)
    var fadedImage = false
    for shape in fadedDrawing.slides[0].shapes where shape.picture
    {
        fadedImage = shape.unsupported and Utf8.contains(shape.html, "data:image/png;base64,")
        break
    }

    Swag.require(fadedImage)

    var describedSource = flatSource
    describedSource.replace("<draw:image draw:mime-type=\"image/png\">",
                            "<draw:image draw:mime-type=\"image/png\"><svg:title>Map:</svg:title><svg:desc>A &amp; B &quot;routes&quot;</svg:desc>")
    let describedPath = Testing.tempFilePath("scope-odg-description-", ".fodg")
    discard expect File.writeAllText(describedPath, describedSource)
    let describedDrawing = expect Odg.load(describedPath)
    var describedImage   = false
    for shape in describedDrawing.slides[0].shapes where shape.picture
    {
        describedImage = Utf8.contains(shape.html, "alt=\"Map: A &amp; B &quot;routes&quot;\"")
        break
    }

    Swag.require(describedImage)
}

// Rectangles, ellipses, circles, lines and embedded text keep their basic Draw geometry.
#test
{
    let styles  = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0">
          <office:automatic-styles>
            <style:style style:name="solid" style:family="graphic">
              <style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="solid" draw:stroke-color="#1f2937" svg:stroke-width="1pt" draw:textarea-horizontal-align="justify" draw:textarea-vertical-align="bottom"/>
            </style:style>
          </office:automatic-styles>
        </office:document-styles>
        """
    let body    = """
        <draw:rect draw:style-name="solid" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"><text:p>Draw label</text:p></draw:rect>
        <draw:ellipse draw:style-name="solid" svg:x="6cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"/>
        <draw:circle draw:style-name="solid" svg:x="9cm" svg:y="1cm" svg:width="2cm" svg:height="2cm"/>
        <draw:line draw:style-name="solid" svg:x1="1cm" svg:y1="5cm" svg:x2="5cm" svg:y2="6cm"/>
        <draw:line draw:style-name="solid" svg:x1="6cm" svg:y1="6cm" svg:x2="8cm" svg:y2="5cm"/>
        <draw:custom-shape draw:style-name="solid" svg:x="12cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"><draw:enhanced-geometry draw:type="round-rectangle"/></draw:custom-shape>
        """
    let path    = odgTestPackage(body, styles)
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].shapes.count == 6)
    Swag.require(not drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes[0].fill == "216a56")
    Swag.require(drawing.slides[0].shapes[0].line == "1f2937")
    Swag.require(drawing.slides[0].shapes[0].textAlign == "justify")
    Swag.require(drawing.slides[0].shapes[0].bottomed)
    Swag.require(drawing.slides[0].shapes[0].bounds.x > 0 and drawing.slides[0].shapes[0].bounds.width > 0)
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].plainText, "Draw label"))
    Swag.require(drawing.slides[0].shapes[1].ellipse and
                 drawing.slides[0].shapes[1].bounds.width > drawing.slides[0].shapes[1].bounds.height)
    Swag.require(drawing.slides[0].shapes[2].ellipse)
    Swag.require(drawing.slides[0].shapes[3].connector)
    Swag.require(drawing.slides[0].shapes[3].bounds.x > 0 and drawing.slides[0].shapes[3].bounds.y > 0)
    Swag.require(drawing.slides[0].shapes[4].connectorReverse)
    Swag.require(drawing.slides[0].shapes[5].round)
    let canvas = drawing.slides[0].canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(canvas, "border-radius:"))
    Swag.require(Utf8.contains(canvas, "clip-path:polygon("))
    Swag.require(Utf8.contains(canvas, "text-align:justify;"))
    Swag.require(Utf8.contains(canvas, "justify-content:flex-end;"))
}

// LibreOffice-authored Draw pages retain vector geometry and report unsupported path art.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("odg/shapes.odg"))
    Swag.require(drawing.slides.count == 2)
    Swag.require(drawing.slides[0].title == "Vector showcase")
    Swag.require(drawing.slides[1].title == "Unsupported shape")
    Swag.require(drawing.width > 0 and drawing.height > 0)
    Swag.require(drawing.slides[0].shapes.count == 4 and not drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes[0].fill == "216a56")
    Swag.require(drawing.slides[0].shapes[0].line == "127a02")
    Swag.require(drawing.slides[0].shapes[0].bounds.width > 0)
    Swag.require(drawing.slides[0].shapes[1].ellipse)
    Swag.require(drawing.slides[0].shapes[2].connector and drawing.slides[0].shapes[2].positioned)
    Swag.require(drawing.slides[0].shapes[2].line.count and
                 drawing.slides[0].shapes[2].bounds.x > 0 and
                 drawing.slides[0].shapes[2].bounds.y > 0 and
                 drawing.slides[0].shapes[2].bounds.width > 0)
    Swag.require(Utf8.contains(drawing.slides[0].readingHtml(), "Draw text frame"))
    Swag.require(drawing.slides[1].simplified)
    Swag.require(drawing.slides[1].shapes.count == 2 and drawing.slides[1].shapes[1].unsupported)

    let flatDrawing = expect Odg.load(scopeTestFixturePath("fodg/shapes.fodg"))
    Swag.require(flatDrawing.slides.count == 2)
    Swag.require(flatDrawing.slides[0].title == "Vector showcase")
    Swag.require(flatDrawing.slides[1].title == "Unsupported shape")
    Swag.require(Math.abs(flatDrawing.width / flatDrawing.height - 20.0 / 12) < 0.01)
    Swag.require(flatDrawing.slides[0].shapes.count == 4 and not flatDrawing.slides[0].simplified)
    Swag.require(flatDrawing.slides[1].simplified)
}

// LibreOffice's saved group wrappers retain absolute child bounds and can be flattened safely.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("odg/polygons-grouped.odg"))
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].title == "Free polygons")
    Swag.require(not drawing.slides[0].simplified and drawing.slides[0].shapes.count == 3)
    Swag.require(drawing.slides[0].shapes[0].positioned and
                 not drawing.slides[0].shapes[0].unsupported and
                 drawing.slides[0].shapes[0].fill == "216a56" and
                 drawing.slides[0].shapes[0].bounds.x > 0)
}

// Partial Draw ellipses are not shown as complete ellipses without an explicit fallback.
#test
{
    let path    = odgTestPackage("""<draw:ellipse draw:kind="arc" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""")
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes.count == 1 and drawing.slides[0].shapes[0].unsupported)
    Swag.require(Utf8.contains(drawing.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
}

// ODG pages inherit master backgrounds and objects unless their page style hides them.
#test
{
    let styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0">
          <office:automatic-styles>
            <style:page-layout style:name="Layout"><style:page-layout-properties page-width="25.4cm" page-height="19.05cm"/></style:page-layout>
            <style:style style:name="DefaultPage" style:family="drawing-page"><style:drawing-page-properties/></style:style>
            <style:style style:name="HiddenPage" style:family="drawing-page"><style:drawing-page-properties draw:background-visible="false" draw:background-objects-visible="false"/></style:style>
            <style:style style:name="BackgroundHiddenPage" style:family="drawing-page"><style:drawing-page-properties draw:background-visible="false"/></style:style>
            <style:style style:name="ObjectsHiddenPage" style:family="drawing-page"><style:drawing-page-properties draw:background-objects-visible="false"/></style:style>
            <style:style style:name="MasterPaint" style:family="drawing-page"><style:drawing-page-properties draw:fill="solid" draw:fill-color="#223344"/></style:style>
            <style:style style:name="MasterRect" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56"/></style:style>
          </office:automatic-styles>
          <office:master-styles>
            <style:master-page style:name="Default" style:page-layout-name="Layout" draw:style-name="MasterPaint"><draw:rect draw:style-name="MasterRect" svg:x="1cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"/></style:master-page>
          </office:master-styles>
        </office:document-styles>
        """
    var catalog: Odp.Styles
    expect catalog.read(styles)
    let parsedMaster = catalog.masters.tryFind("Default")
    Swag.require(parsedMaster != null and parsedMaster.value.style == "MasterPaint")
    let masterPaint = catalog.paint(parsedMaster.value.style, "drawing-page")
    Swag.require(masterPaint.fill == "223344")
    let visiblePage = odgTestPackage("""<draw:rect svg:x="5cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"/>""",
                                     styles,
                                     "draw:style-name=\"DefaultPage\" draw:master-page-name=\"Default\"")
    let hiddenPage = odgTestPackage("""<draw:rect svg:x="5cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"/>""",
                                    styles,
                                    "draw:style-name=\"HiddenPage\" draw:master-page-name=\"Default\"")
    let backgroundHiddenPage = odgTestPackage("""<draw:rect svg:x="5cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"/>""",
                                              styles,
                                              "draw:style-name=\"BackgroundHiddenPage\" draw:master-page-name=\"Default\"")
    let objectsHiddenPage = odgTestPackage("""<draw:rect svg:x="5cm" svg:y="1cm" svg:width="3cm" svg:height="2cm"/>""",
                                           styles,
                                           "draw:style-name=\"ObjectsHiddenPage\" draw:master-page-name=\"Default\"")
    let visible          = expect Odg.load(visiblePage)
    let hidden           = expect Odg.load(hiddenPage)
    let backgroundHidden = expect Odg.load(backgroundHiddenPage)
    let objectsHidden    = expect Odg.load(objectsHiddenPage)
    Swag.require(visible.slides.count == 1)
    Swag.require(visible.slides[0].background == "223344")
    Swag.require(visible.slides[0].shapes.count == 2)
    Swag.require(visible.slides[0].shapes[0].fill == "216a56")
    Swag.require(hidden.slides.count == 1)
    Swag.require(hidden.slides[0].background == "FFFFFF")
    Swag.require(hidden.slides[0].shapes.count == 1)
    Swag.require(backgroundHidden.slides[0].background == "FFFFFF")
    Swag.require(backgroundHidden.slides[0].shapes.count == 2)
    Swag.require(objectsHidden.slides[0].background == "223344")
    Swag.require(objectsHidden.slides[0].shapes.count == 1)
}

// Unsupported Draw paint effects are surfaced even when the shape geometry is supported.
#test
{
    for effect in ["draw:stroke=\"dash\"", "draw:shadow=\"visible\"", "draw:fill-opacity=\"150%\"", "draw:image-opacity=\"50%\"", "draw:color-mode=\"greyscale\"", "svg:stroke-linejoin=\"round\"", "svg:stroke-linecap=\"round\"", "svg:stroke-miterlimit=\"8\""]
    {
        let styles  = Format.toString("""<office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"><office:automatic-styles><style:style style:name="effect" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" svg:stroke-color="#1f2937" svg:stroke-width="1pt" %/></style:style></office:automatic-styles></office:document-styles>""", effect)
        let path    = odgTestPackage("""<draw:rect draw:style-name="effect" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""", styles)
        let drawing = expect Odg.load(path)
        Swag.require(drawing.slides[0].simplified and
                     drawing.slides[0].shapes.count == 1 and
                     drawing.slides[0].shapes[0].unsupported)
    }
}

// Dashes, markers and opacity are drawn when the drawing defines them, on a line or around a box.
#test
{
    let styles  = """<office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"><office:styles><draw:stroke-dash draw:name="Dash" draw:style="rect" draw:dots1="2" draw:dots1-length="0.2cm" draw:distance="0.1cm"/><draw:marker draw:name="Arrow" svg:viewBox="0 0 20 30" svg:d="m10 0-10 30h20z"/></office:styles><office:automatic-styles><style:style style:name="dashed" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:fill-transparency="20%" draw:stroke="dash" draw:stroke-dash="Dash" svg:stroke-color="#1f2937" svg:stroke-width="1pt" draw:marker-end="Arrow"/></style:style><style:style style:name="ghost" style:family="graphic"><style:graphic-properties draw:stroke="solid" svg:stroke-color="#1f2937" svg:stroke-width="2pt" svg:stroke-opacity="50%" draw:marker-end="Missing"/></style:style></office:automatic-styles></office:document-styles>"""
    let path    = odgTestPackage("""<draw:rect draw:style-name="dashed" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/><draw:line draw:style-name="dashed" svg:x1="1cm" svg:y1="6cm" svg:x2="6cm" svg:y2="7cm"/><draw:line draw:style-name="ghost" svg:x1="1cm" svg:y1="8cm" svg:x2="6cm" svg:y2="8cm"/>""", styles)
    let drawing = expect Odg.load(path)
    let page    = ref drawing.slides[0]
    Swag.require(page.shapes.count == 3)

    // A box keeps its fill, with the dashed outline in an overlay and a marker ignored on a closed shape.
    Swag.require(not page.shapes[0].unsupported and
                 page.shapes[0].line.isEmpty() and
                 not page.shapes[0].strokeHtml.isEmpty())
    Swag.require(Math.abs(page.shapes[0].fillAlpha - 0.8) < 0.001)

    // A dashed line with an arrow is a picture, and a marker that is not defined is named as unsupported.
    Swag.require(not page.shapes[1].unsupported and page.shapes[1].picture)
    Swag.require(page.shapes[2].unsupported)
}

// Master-page bitmap backgrounds remain visible as a stated simplification.
#test
{
    let styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" xmlns:xlink="http://www.w3.org/1999/xlink">
          <office:automatic-styles><style:page-layout style:name="Layout"><style:page-layout-properties page-width="25.4cm" page-height="19.05cm"/></style:page-layout></office:automatic-styles>
          <office:master-styles><style:master-page style:name="ImageMaster" style:page-layout-name="Layout"><style:background-image xlink:href="Pictures/background.png"/></style:master-page></office:master-styles>
        </office:document-styles>
        """
    let path   = odgTestPackage("""<draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""",
                                styles,
                                "draw:master-page-name=\"ImageMaster\"")
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides[0].simplified)
}

// Quarter-turn labels use Draw coordinates, other turns rotate their frame, and a skew retains a text projection.
#test
{
    let styles = """<office:document-styles><office:automatic-styles><style:page-layout style:name="Wide"><style:page-layout-properties page-width="12in" page-height="6in"/></style:page-layout><style:style style:name="Polyline" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#9cceff" draw:stroke="solid" svg:stroke-color="#000000"/></style:style></office:automatic-styles><office:master-styles><style:master-page style:name="Master" style:page-layout-name="Wide"/></office:master-styles></office:document-styles>"""
    let body   = """
        <draw:page draw:name="Diagram" draw:master-page-name="Master">
          <draw:frame svg:width="2in" svg:height="1in" draw:transform="rotate (1.5707963267949) translate (10in 3in)"><draw:text-box><text:p>Right label</text:p></draw:text-box></draw:frame>
          <draw:frame svg:width="2in" svg:height="1in" draw:transform="rotate(-1.5707963267949) translate(3in 1in)"><draw:text-box><text:p>Left label</text:p></draw:text-box></draw:frame>
          <draw:polyline draw:style-name="Polyline" svg:x="1in" svg:y="1in" svg:width="1in" svg:height="1in" svg:viewBox="0 0 30 30" draw:points="0,0 0,30 30,30"/>
        </draw:page>
        <draw:page draw:name="Other transform" draw:master-page-name="Master">
          <draw:frame svg:width="2in" svg:height="1in" draw:transform="skewX(0.5) translate(3in 2in)"><draw:text-box><text:p>Unplaced label</text:p></draw:text-box></draw:frame>
        </draw:page>
        <draw:page draw:name="Turned" draw:master-page-name="Master">
          <draw:frame svg:width="2in" svg:height="1in" draw:transform="rotate(0.5) translate(3in 2in)"><draw:text-box><text:p>Turned label</text:p></draw:text-box></draw:frame>
        </draw:page>
        """
    let path   = odgTestPackage(body, styles, rawPages: true)
    defer discard catch File.delete(path)
    let drawing = expect Odg.load(path)
    let page    = ref drawing.slides[0]
    Swag.require(page.simplified and page.usesFittedCanvas() and page.shapes.count == 3)
    let right = ref page.shapes[0]
    let left  = ref page.shapes[1]
    Swag.require(right.positioned and right.picture and right.bounds.x == 960 and right.bounds.y == 96)
    Swag.require(left.positioned and left.picture and left.bounds.x == 192 and left.bounds.y == 96)
    Swag.require(right.bounds.width == 96 and right.bounds.height == 192)
    Swag.require(page.shapes[2].fill.isEmpty() and page.shapes[2].line.isEmpty())
    let canvas = page.canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(canvas, "data:image/png;base64,") and Utf8.contains(canvas, "alt=\"Right label\""))
    Swag.require(not Utf8.contains(canvas, Odp.texts().ui_ObjectOmitted))
    Swag.require(Utf8.contains(page.readingHtml(), Odp.texts().ui_ObjectOmitted) and Utf8.contains(page.readingHtml(), "Right label"))
    Swag.require(not drawing.slides[1].usesFittedCanvas() and Utf8.contains(drawing.slides[1].readingHtml(), "Unplaced label"))

    // The frame turns counter-clockwise about its top-left corner, which then moves to (3in, 2in).
    let turned = ref drawing.slides[2].shapes[0]
    Swag.require(turned.positioned and
                 Math.abs(turned.rotation + 28.6479) < 0.001 and
                 Utf8.contains(turned.plainText, "Turned label"))
    Swag.require(Math.abs(turned.bounds.horzCenter() - 395.26) < 0.1 and Math.abs(turned.bounds.vertCenter() - 188.10) < 0.1)
}

// A wide master canvas and positions beyond the text-length limit stay fitted together.
#test
{
    let styles     = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0">
          <office:automatic-styles>
            <style:page-layout style:name="Poster"><style:page-layout-properties fo:page-width="60cm" fo:page-height="45cm"/></style:page-layout>
            <style:style style:name="Pen" style:family="graphic"><style:graphic-properties draw:stroke="solid" svg:stroke-color="#223344" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"/></style:style>
          </office:automatic-styles>
          <office:master-styles><style:master-page style:name="Poster" style:page-layout-name="Poster"/></office:master-styles>
        </office:document-styles>
        """
    let body       = """
        <draw:rect svg:x="1cm" svg:y="1cm" svg:width="56.65cm" svg:height="2cm"><text:p>Wide drawing</text:p></draw:rect>
        <draw:g><draw:rect svg:x="57.4cm" svg:y="5cm" svg:width="2cm" svg:height="1cm"><text:p>Right edge</text:p></draw:rect></draw:g>
        <draw:line draw:style-name="Pen" svg:x1="57cm" svg:y1="9cm" svg:x2="59.25cm" svg:y2="10cm"/>
        """
    let attributes = "draw:master-page-name=\"Poster\""
    let path       = odgTestPackage(body, styles, attributes)
    defer discard catch File.delete(path)
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides.count == 1)
    let page = ref drawing.slides[0]
    Swag.require(not page.simplified and page.shapes.count == 3)

    let pixelsPerCm = 96.0_f32 / 2.54
    Swag.require(Math.isEqualEpsilon(drawing.width, 60 * pixelsPerCm, 0.01))
    Swag.require(Math.isEqualEpsilon(drawing.height, 45 * pixelsPerCm, 0.01))
    Swag.require(Math.isEqualEpsilon(page.shapes[0].bounds.width, 56.65 * pixelsPerCm, 0.01))
    Swag.require(Math.isEqualEpsilon(page.shapes[1].bounds.x, 57.4 * pixelsPerCm, 0.01))
    Swag.require(Math.isEqualEpsilon(page.shapes[2].bounds.right(), 59.25 * pixelsPerCm, 0.01))
    Swag.require(Utf8.contains(page.readingHtml(), "Right edge"))

    var oversizeStyles = String.from(styles)
    oversizeStyles.replace("60cm", "10000pt")
    let oversize = odgTestPackage(body, oversizeStyles, attributes)
    defer discard catch File.delete(oversize)
    var error: Swag.Error
    discard catch Odg.load(oversize) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Pages using a different master-page size keep an explicit simplification notice.
#test
{
    let styles  = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0">
          <office:automatic-styles>
            <style:page-layout style:name="Standard"><style:page-layout-properties page-width="25.4cm" page-height="19.05cm"/></style:page-layout>
            <style:page-layout style:name="Wide"><style:page-layout-properties page-width="30cm" page-height="20cm"/></style:page-layout>
          </office:automatic-styles>
          <office:master-styles>
            <style:master-page style:name="Standard" style:page-layout-name="Standard"/>
            <style:master-page style:name="Wide" style:page-layout-name="Wide"/>
          </office:master-styles>
        </office:document-styles>
        """
    let pages   = """
        <draw:page draw:master-page-name="Standard"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/></draw:page>
        <draw:page draw:master-page-name="Wide"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/></draw:page>
        """
    let path    = odgTestPackage(pages, styles, rawPages: true)
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides.count == 2)
    Swag.require(not drawing.slides[0].simplified and drawing.slides[1].simplified)
}

// Draw screen visibility follows layer display modes while missing modes stay visible.
#test
{
    let styles  = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:master-styles>
            <draw:layer-set>
              <draw:layer draw:name="default"/>
              <draw:layer draw:name="screen" draw:display="screen"/>
              <draw:layer draw:name="always" draw:display="always"/>
              <draw:layer draw:name="printer" draw:display="printer"/>
              <draw:layer draw:name="hidden" draw:display="none"/>
            </draw:layer-set>
          </office:master-styles>
        </office:document-styles>
        """
    let body    = """
        <draw:rect draw:layer="default" svg:x="1cm" svg:y="1cm" svg:width="2cm" svg:height="1cm"><text:p>Default layer</text:p></draw:rect>
        <draw:rect draw:layer="screen" svg:x="1cm" svg:y="3cm" svg:width="2cm" svg:height="1cm"><text:p>Screen layer</text:p></draw:rect>
        <draw:rect draw:layer="always" svg:x="1cm" svg:y="5cm" svg:width="2cm" svg:height="1cm"><text:p>Always layer</text:p></draw:rect>
        <draw:rect draw:layer="printer" svg:x="1cm" svg:y="7cm" svg:width="2cm" svg:height="1cm"><text:p>Printer layer</text:p></draw:rect>
        <draw:rect draw:layer="hidden" svg:x="1cm" svg:y="9cm" svg:width="2cm" svg:height="1cm"><text:p>Hidden layer</text:p></draw:rect>
        <draw:g draw:layer="hidden"><draw:rect svg:x="1cm" svg:y="11cm" svg:width="2cm" svg:height="1cm"><text:p>Hidden group</text:p></draw:rect></draw:g>
        """
    let drawing = expect Odg.load(odgTestPackage(body, styles))
    Swag.require(drawing.slides[0].shapes.count == 3)
    Swag.require(not drawing.slides[0].simplified)
    Swag.require(Utf8.contains(drawing.slides[0].readingHtml(), "Default layer"))
    Swag.require(Utf8.contains(drawing.slides[0].readingHtml(), "Screen layer"))
    Swag.require(Utf8.contains(drawing.slides[0].readingHtml(), "Always layer"))
    Swag.require(not Utf8.contains(drawing.slides[0].readingHtml(), "Printer layer"))
    Swag.require(not Utf8.contains(drawing.slides[0].readingHtml(), "Hidden layer"))
    Swag.require(not Utf8.contains(drawing.slides[0].readingHtml(), "Hidden group"))
}

// Simple filled regular polygons retain their native vertex geometry.
#test
{
    let styles  = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="fill" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style></office:automatic-styles>
        </office:document-styles>
        """
    let path    = odgTestPackage("""<draw:regular-polygon draw:style-name="fill" draw:corners="6" svg:x="2cm" svg:y="2cm" svg:width="5cm" svg:height="4cm"/>""", styles)
    let drawing = expect Odg.load(path)
    Swag.require(not drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes.count == 1)
    Swag.require(drawing.slides[0].shapes[0].positioned)
    Swag.require(drawing.slides[0].shapes[0].clipPolygon.count > 0)
    Swag.require(not Utf8.contains(drawing.slides[0].shapes[0].html, Odp.texts().ui_ObjectOmitted))
    let canvas = drawing.slides[0].canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(canvas, "clip-path:polygon(50.00% 0.00%"))

    let concavePath = odgTestPackage("""<draw:regular-polygon draw:style-name="fill" draw:corners="7" draw:concave="true" svg:x="2cm" svg:y="2cm" svg:width="5cm" svg:height="4cm"/>""", styles)
    let concave     = expect Odg.load(concavePath)
    Swag.require(concave.slides[0].simplified and concave.slides[0].shapes[0].unsupported)
    Swag.require(Utf8.contains(concave.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))

    var outlinedStyles: String = styles
    outlinedStyles.replace("draw:stroke=\"none\"", "draw:stroke=\"solid\" draw:stroke-color=\"#1f2937\"")
    let outlinedPath = odgTestPackage("""<draw:regular-polygon draw:style-name="fill" draw:corners="6" svg:x="2cm" svg:y="2cm" svg:width="5cm" svg:height="4cm"/>""", outlinedStyles)
    let outlined     = expect Odg.load(outlinedPath)
    Swag.require(outlined.slides[0].simplified and outlined.slides[0].shapes[0].unsupported)
}

// Common filled Draw custom shapes map to the viewer's bounded vector primitives.
#test
{
    let styles  = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="fill" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style></office:automatic-styles>
        </office:document-styles>
        """
    let body    = """
        <draw:custom-shape draw:style-name="fill" svg:x="1cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="triangle"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="5cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="diamond"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="9cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star5"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="13cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star4"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="17cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="octagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="21cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="flowchart-extract"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="1cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="pentagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="5cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="hexagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="9cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star6"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="13cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star8"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="17cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="parallelogram"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="21cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="trapezoid"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="25cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="cross"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="29cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="right-triangle"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="33cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="left-right-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="37cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="right-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="41cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="left-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="45cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="up-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="fill" svg:x="49cm" svg:y="6cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="down-arrow"/></draw:custom-shape>
        """
    let drawing = expect Odg.load(odgTestPackage(body, styles))
    Swag.require(not drawing.slides[0].simplified and drawing.slides[0].shapes.count == 19)
    Swag.require(drawing.slides[0].shapes[0].triangle)
    Swag.require(drawing.slides[0].shapes[1].diamond)
    Swag.require(drawing.slides[0].shapes[2].star5)
    Swag.require(drawing.slides[0].shapes[3].star4)
    Swag.require(drawing.slides[0].shapes[4].octagon)
    Swag.require(drawing.slides[0].shapes[5].flowChartExtract)
    Swag.require(drawing.slides[0].shapes[6].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[7].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[8].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[9].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[10].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[11].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[12].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[13].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[14].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[15].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[16].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[17].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[18].clipPolygon.count)
    let canvas = drawing.slides[0].canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(canvas, "clip-path:polygon(50% 0,100% 100%,0 100%)"))
    Swag.require(Utf8.contains(canvas, "clip-path:polygon(50% 0,61% 35%"))

    var strokedStyles: String = styles
    strokedStyles.replace("draw:stroke=\"none\"", "draw:stroke=\"solid\" draw:stroke-color=\"#1f2937\"")
    let strokedPath = odgTestPackage("""<draw:custom-shape draw:style-name="fill" svg:x="1cm" svg:y="1cm" svg:width="3cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star5"/></draw:custom-shape>""", strokedStyles)
    let stroked     = expect Odg.load(strokedPath)
    Swag.require(stroked.slides[0].simplified and stroked.slides[0].shapes[0].unsupported)
    Swag.require(Utf8.contains(stroked.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
}

// LibreOffice-authored flat XML arrows retain their normalized filled outlines.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("fodg/arrows.fodg"))
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].shapes.count == 5)
    Swag.require(not drawing.slides[0].simplified)
    for shape, index in drawing.slides[0].shapes
    {
        Swag.require(not shape.unsupported and shape.clipPolygon.count)
        let expected = index == 0 ? "0 50%,20% 0,20% 25%,80% 25%,80% 0,100% 50%,80% 100%,80% 75%,20% 75%,20% 100%" :
                       index == 1 ? "0 25%,75% 25%,75% 0,100% 50%,75% 100%,75% 75%,0 75%" :
                       index == 2 ? "100% 25%,25% 25%,25% 0,0 50%,25% 100%,25% 75%,100% 75%" :
                       index == 3 ? "25% 100%,25% 25%,0 25%,50% 0,100% 25%,75% 25%,75% 100%" :
                       "25% 0,75% 0,75% 75%,100% 75%,50% 100%,0 75%,25% 75%"
        Swag.require(shape.clipPolygon == expected)
    }
}

// LibreOffice-authored straight connectors keep their endpoints and stroke.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("fodg/connectors.fodg"))
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].shapes.count == 3)
    Swag.require(not drawing.slides[0].simplified)
    for shape, index in drawing.slides[0].shapes
    {
        Swag.require(shape.connector and shape.connectorLine and not shape.unsupported)
        Swag.require(shape.positioned and not shape.line.isEmpty())
        if index == 0
        {
            Swag.require(shape.bounds.width > 0 and shape.bounds.height > 0 and not shape.connectorReverse)
        }
        else if index == 1
        {
            Swag.require(shape.bounds.width > 0 and shape.bounds.height == 0)
        }
        else
        {
            Swag.require(shape.bounds.width > 0 and shape.bounds.height > 0 and shape.connectorReverse)
        }
    }

    var routedSource = expect File.readAllText(scopeTestFixturePath("fodg/connectors.fodg"))
    routedSource.replace("draw:type=\"line\"", "draw:type=\"standard\"")
    let routedPath = Testing.tempFilePath("scope-odg-routed-connectors-", ".fodg")
    discard expect File.writeAllText(routedPath, routedSource)
    let routed = expect Odg.load(routedPath)
    Swag.require(routed.slides[0].simplified)
    for shape in routed.slides[0].shapes
    {
        Swag.require(shape.unsupported)
        Swag.require(Utf8.contains(shape.html, Odp.texts().ui_ObjectOmitted))
    }

    Swag.require(Utf8.contains(routed.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
}

// The common LibreOffice flowchart nodes retain their filled geometry.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("fodg/flowchart.fodg"))
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].shapes.count == 5)
    Swag.require(not drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes[0].fill == "216a56")
    Swag.require(drawing.slides[0].shapes[1].diamond)
    Swag.require(drawing.slides[0].shapes[2].roundFull)
    Swag.require(drawing.slides[0].shapes[3].clipPolygon.count)
    Swag.require(drawing.slides[0].shapes[4].flowChartExtract)
    for shape in drawing.slides[0].shapes
    {
        Swag.require(not shape.unsupported)
    }
}

// SVG-only flat drawings use an omission marker when no safe raster fallback is available.
#test
{
    let source = """<office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" office:mimetype="application/vnd.oasis.opendocument.graphics"><office:body><office:drawing><draw:page><draw:frame svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"><draw:image draw:mime-type="image/svg+xml"><office:binary-data>PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciLz4=</office:binary-data></draw:image></draw:frame></draw:page></office:drawing></office:body></office:document>"""
    let path   = Testing.tempFilePath("scope-odg-svg-only-", ".fodg")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, source)
    let drawing = expect Odg.load(path)
    Swag.require(drawing.slides.count == 1 and drawing.omittedImages == 1)
    Swag.require(drawing.slides[0].shapes.count == 1)
    Swag.require(not drawing.slides[0].shapes[0].picture)
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].html, Pptx.texts().ui_ImageOmitted))
}

// Unsupported polygon and grouped content take the reading layout instead of vanishing silently,
// while a turned rectangle keeps its place.
#test
{
    let polygon                = odgTestPackage("""<draw:polygon svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm" draw:points="0,0 1,0 0.5,1"/>""")
    let regularPolygon         = odgTestPackage("""<draw:regular-polygon svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm" draw:concave="false" draw:corners="5"/>""")
    let scene                  = odgTestPackage("""<draw:frame svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"><dr3d:scene/></draw:frame>""")
    let unknownShape           = odgTestPackage("""<draw:custom-shape svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"><draw:enhanced-geometry draw:type="star"/></draw:custom-shape>""")
    let polyline               = odgTestPackage("""<draw:polyline svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm" draw:points="0,0 1,1 2,0"/>""")
    let connector              = odgTestPackage("""<draw:connector svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""")
    let caption                = odgTestPackage("""<draw:caption svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"><text:p>Callout</text:p></draw:caption>""")
    let measure                = odgTestPackage("""<draw:measure svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""")
    let gradient               = odgTestPackage("""<draw:rect draw:style-name="gradient" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""", """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="gradient" style:family="graphic"><style:graphic-properties draw:fill="gradient"/></style:style></office:automatic-styles>
        </office:document-styles>
        """)
    let advancedPaint          = odgTestPackage("""<draw:rect draw:style-name="arrows" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""", """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="arrows" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:marker-end="Arrow" draw:shadow="visible" draw:opacity="50%" draw:textarea-horizontal-align="justify"/></style:style></office:automatic-styles>
        </office:document-styles>
        """)
    let grouped                = odgTestPackage("""<draw:g draw:transform="translate(1cm 1cm)"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"><text:p>Grouped label</text:p></draw:rect></draw:g>""")
    let nestedGrouped          = odgTestPackage("""<draw:g draw:transform="translate(1cm 1cm)"><draw:g draw:transform="translate(2cm 3cm)"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"/></draw:g></draw:g>""")
    let rotatedGroup           = odgTestPackage("""<draw:g draw:transform="rotate(0.5)"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"><text:p>Rotated group label</text:p></draw:rect></draw:g>""")
    let boundedGroup           = odgTestPackage("""<draw:g draw:transform="translate(1cm 1cm)" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm" svg:viewBox="0 0 400 200"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"><text:p>Bounded group label</text:p></draw:rect></draw:g>""")
    let transformed            = odgTestPackage("""<draw:rect draw:transform="rotate(0.5)" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm"><text:p>Transformed label</text:p></draw:rect>""")
    let transformedLine        = odgTestPackage("""<draw:line draw:transform="rotate(0.5)" svg:x1="1cm" svg:y1="1cm" svg:x2="4cm" svg:y2="3cm"/>""")
    let polygonDrawing         = expect Odg.load(polygon)
    let regularPolygonDrawing  = expect Odg.load(regularPolygon)
    let sceneDrawing           = expect Odg.load(scene)
    let unknownShapeDrawing    = expect Odg.load(unknownShape)
    let polylineDrawing        = expect Odg.load(polyline)
    let connectorDrawing       = expect Odg.load(connector)
    let captionDrawing         = expect Odg.load(caption)
    let measureDrawing         = expect Odg.load(measure)
    let gradientDrawing        = expect Odg.load(gradient)
    let advancedPaintDrawing   = expect Odg.load(advancedPaint)
    let groupDrawing           = expect Odg.load(grouped)
    let nestedGroupDrawing     = expect Odg.load(nestedGrouped)
    let rotatedGroupDrawing    = expect Odg.load(rotatedGroup)
    let boundedGroupDrawing    = expect Odg.load(boundedGroup)
    let transformedDrawing     = expect Odg.load(transformed)
    let transformedLineDrawing = expect Odg.load(transformedLine)
    let polygonPage            = polygonDrawing.slides[0]
    let regularPolygonPage     = regularPolygonDrawing.slides[0]
    let scenePage              = sceneDrawing.slides[0]
    let unknownShapePage       = unknownShapeDrawing.slides[0]
    let polylinePage           = polylineDrawing.slides[0]
    let connectorPage          = connectorDrawing.slides[0]
    let captionPage            = captionDrawing.slides[0]
    let measurePage            = measureDrawing.slides[0]
    let gradientPage           = gradientDrawing.slides[0]
    let advancedPaintPage      = advancedPaintDrawing.slides[0]
    let groupPage              = groupDrawing.slides[0]
    Swag.require(polygonPage.simplified and polygonPage.shapes.count == 1 and polygonPage.shapes[0].unsupported)
    Swag.require(regularPolygonPage.simplified and
                 regularPolygonPage.shapes.count == 1 and
                 regularPolygonPage.shapes[0].unsupported)
    Swag.require(Utf8.contains(regularPolygonPage.shapes[0].html, "[Drawing or embedded content not shown]"))
    Swag.require(scenePage.simplified and
                 scenePage.shapes.count == 1 and
                 scenePage.shapes[0].unsupported)
    Swag.require(Utf8.contains(scenePage.shapes[0].html, "[Drawing or embedded content not shown]"))
    Swag.require(unknownShapePage.simplified and
                 unknownShapePage.shapes.count == 1 and
                 unknownShapePage.shapes[0].unsupported)
    Swag.require(polylinePage.simplified and
                 polylinePage.shapes.count == 1 and
                 polylinePage.shapes[0].unsupported)
    Swag.require(Utf8.contains(polylinePage.shapes[0].html, "[Drawing or embedded content not shown]"))
    Swag.require(connectorPage.simplified and
                 connectorPage.shapes.count == 1 and
                 connectorPage.shapes[0].unsupported)
    Swag.require(captionPage.simplified and
                 captionPage.shapes.count == 1 and
                 captionPage.shapes[0].unsupported and
                 Utf8.contains(captionPage.shapes[0].plainText, "Callout"))
    Swag.require(measurePage.simplified and
                 measurePage.shapes.count == 1 and
                 measurePage.shapes[0].unsupported and
                 Utf8.contains(measurePage.shapes[0].html, "[Drawing or embedded content not shown]"))
    Swag.require(gradientPage.simplified and
                 gradientPage.shapes.count == 1 and
                 gradientPage.shapes[0].unsupported)
    Swag.require(advancedPaintPage.simplified and
                 advancedPaintPage.shapes.count == 1 and
                 advancedPaintPage.shapes[0].unsupported)

    // Impress 24.2 ignores `draw:transform` on a group, which Draw never writes, so a child keeps its own coordinates.
    Swag.require(not groupPage.simplified and
                 groupPage.shapes.count == 1 and
                 groupPage.shapes[0].positioned and
                 not groupPage.shapes[0].unsupported and
                 Math.isEqualEpsilon(groupPage.shapes[0].bounds.x, 1 * 96.0_f32 / 2.54, 0.01) and
                 Math.isEqualEpsilon(groupPage.shapes[0].bounds.y, 1 * 96.0_f32 / 2.54, 0.01))
    Swag.require(Utf8.contains(groupPage.readingHtml(), "Grouped label"))
    Swag.require(not nestedGroupDrawing.slides[0].simplified and
                 nestedGroupDrawing.slides[0].shapes[0].positioned and
                 Math.isEqualEpsilon(nestedGroupDrawing.slides[0].shapes[0].bounds.x, 1 * 96.0_f32 / 2.54, 0.01) and
                 Math.isEqualEpsilon(nestedGroupDrawing.slides[0].shapes[0].bounds.y, 1 * 96.0_f32 / 2.54, 0.01))
    Swag.require(not rotatedGroupDrawing.slides[0].simplified and
                 rotatedGroupDrawing.slides[0].shapes[0].positioned and
                 rotatedGroupDrawing.slides[0].shapes[0].rotation == 0)
    Swag.require(boundedGroupDrawing.slides[0].simplified and
                 not boundedGroupDrawing.slides[0].shapes[0].positioned and
                 boundedGroupDrawing.slides[0].shapes[0].unsupported and
                 Utf8.contains(boundedGroupDrawing.slides[0].readingHtml(), "Bounded group label"))
    Swag.require(not transformedDrawing.slides[0].simplified and
                 transformedDrawing.slides[0].shapes.count == 1 and
                 transformedDrawing.slides[0].shapes[0].positioned and
                 not transformedDrawing.slides[0].shapes[0].unsupported and
                 Math.abs(transformedDrawing.slides[0].shapes[0].rotation + 28.6479) < 0.001 and
                 Utf8.contains(transformedDrawing.slides[0].readingHtml(), "Transformed label"))
    Swag.require(transformedLineDrawing.slides[0].simplified and
                 transformedLineDrawing.slides[0].shapes.count == 1 and
                 not transformedLineDrawing.slides[0].shapes[0].positioned and
                 transformedLineDrawing.slides[0].shapes[0].unsupported and
                 Utf8.contains(transformedLineDrawing.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
}

// LibreOffice freeform polygons preserve concave filled silhouettes; stroked or invalid paths are reported.
#test
{
    let drawing = expect Odg.load(scopeTestFixturePath("fodg/polygons.fodg"))
    Swag.require(drawing.slides.count == 1 and drawing.slides[0].title == "Free polygons")
    Swag.require(drawing.slides[0].shapes.count == 3 and not drawing.slides[0].simplified)
    Swag.require(drawing.slides[0].shapes[0].fill == "216a56")
    Swag.require(drawing.slides[0].shapes[1].fill == "e27a36")
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].clipPolygon, "49.99% 69.44%"))
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].clipPolygon, "100.00% 100.00%"))
    let canvas = drawing.slides[0].canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(canvas, "clip-path:polygon("))

    let stroked        = odgTestPackage("""<draw:polygon draw:style-name="filled" svg:viewBox="0 0 10 10" draw:points="0,0 10,0 10,10 0,10" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""", """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="filled" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="solid"/></style:style></office:automatic-styles>
        </office:document-styles>
        """)
    let selfCrossing   = odgTestPackage("""<draw:polygon draw:style-name="filled" svg:viewBox="0 0 10 10" draw:points="0,0 10,10 0,10 10,0" svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm"/>""", """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles><style:style style:name="filled" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style></office:automatic-styles>
        </office:document-styles>
        """)
    let strokedDrawing = expect Odg.load(stroked)
    Swag.require(strokedDrawing.slides[0].simplified and
                 strokedDrawing.slides[0].shapes.count == 1 and
                 strokedDrawing.slides[0].shapes[0].unsupported and
                 Utf8.contains(strokedDrawing.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
    let crossingDrawing = expect Odg.load(selfCrossing)
    Swag.require(crossingDrawing.slides[0].simplified and
                 crossingDrawing.slides[0].shapes.count == 1 and
                 crossingDrawing.slides[0].shapes[0].unsupported and
                 Utf8.contains(crossingDrawing.slides[0].readingHtml(), Odp.texts().ui_ObjectOmitted))
}

// Draw geometry reuses the fitted page controls and outline used by Impress.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odg/shapes.odg"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "odg")
    let panel = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(panel.view != null and panel.presentation.slides.count == 2)
    Swag.require(panel.drawingMode)
    Swag.require(panel.slideLabel.text() == Viewer.pageReading(.Page, 0, 2))
    panel.turn(1)
    Swag.require(panel.slide == 1 and panel.slideLabel.text() == Viewer.pageReading(.Page, 1, 2))
    panel.turn(-1)
    Swag.require(panel.slide == 0)
}
