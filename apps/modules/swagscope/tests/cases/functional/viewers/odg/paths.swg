#global private

using Core, Gui, Pixel, Viewers

// Atlas-style linear regions retain their view box, multiple contours, fill, and physical stroke.
#test
{
    const Styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0">
          <office:automatic-styles>
            <style:style style:name="Region" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#6AAED6" draw:stroke="solid" svg:stroke-color="#1A4F7A" svg:stroke-width="1.5pt" svg:fill-rule="evenodd"/></style:style>
          </office:automatic-styles>
        </office:document-styles>
        """
    const Body   = """
        <draw:g draw:transform="translate(72pt 0pt)">
          <draw:path draw:style-name="Region" svg:x="72pt" svg:y="36pt" svg:width="72pt" svg:height="36pt"
                     svg:viewBox="10,20 100 50" svg:d="M10,20 L110,20 110,70 10,70Z M40,30 L80,30 80,60 40,60Z">
            <svg:desc>Île-de-France &amp; voisins</svg:desc>
          </draw:path>
        </draw:g>
        """
    let fileName = odgTestPackage(Body, Styles)
    defer discard catch File.delete(fileName)
    let drawing = expect Odg.load(fileName)
    Swag.require(drawing.slides.count == 1)
    let page = ref drawing.slides[0]
    Swag.require(not page.simplified and page.shapes.count == 1)
    let shape = ref page.shapes[0]
    Swag.require(shape.picture and shape.positioned and not shape.unsupported)
    Swag.require(shape.bounds == Math.Rectangle{96, 48, 96, 48} and shape.pathPadding == 4)
    Swag.require(Utf8.contains(shape.html, "alt=\"Île-de-France &amp; voisins\""))

    const Prefix = "data:image/svg+xml;base64,"
    let start = Utf8.indexOf(shape.html, Prefix)
    Swag.require(start != Swag.U64.Max)
    let payload = shape.html.toString()[start + Prefix.count until shape.html.count - 2]
    let bytes   = expect Base64.decode(payload, 4096)
    let vector  = expect Svg.Drawing.parse(cast(string, bytes.toSlice()))
    let image   = vector.rasterize(104, 56, 1)
    Swag.require(image.isValid())
    Swag.require(image.pixelColor(15, 15) == Color.fromArgb(0xFF6AAED6))
    Swag.require(image.pixelColor(50, 4) == Color.fromArgb(0xFF1A4F7A))
    Swag.require(image.pixelColor(52, 28).a == 0)

    let fitted = page.canvasHtml(drawing.width, drawing.height)
    Swag.require(Utf8.contains(fitted, Prefix) and not Utf8.contains(fitted, "background-color:#6AAED6"))
}

// Curves, relative commands and open contours are drawn as well.
#test
{
    const Styles = "<office:document-styles><office:automatic-styles><style:style style:name='Pen' style:family='graphic'><style:graphic-properties draw:fill='solid' draw:fill-color='#6AAED6' draw:stroke='solid' svg:stroke-color='#1A4F7A'/></style:style></office:automatic-styles></office:document-styles>"
    for commands in ["M0 0 C2 3 6 8 10 10 Z", "M0 0 L10 5", "m0 0 l10 5 -4 3 z", "M0 5 q5 -10 10 0 t-5 5 z", "M0 0 a5 5 0 0 1 10 10 z"]
    {
        let source   = Format.toString("""<draw:path draw:style-name="Pen" svg:width="10cm" svg:height="5cm" svg:viewBox="0 0 10 10" svg:d="%"/>""", commands)
        let fileName = odgTestPackage(source, Styles)
        defer discard catch File.delete(fileName)
        let drawing = expect Odg.load(fileName)
        let shape   = ref drawing.slides[0].shapes[0]
        Swag.require(shape.picture and shape.positioned and not shape.unsupported)
    }
}

// An incomplete path remains a local omission with no data image.
#test
{
    for commands in ["M0 0 C2 3 6 8 10 Z", "M0 0 L10", "L10 5 z", "M0 0 R1 2"]
    {
        let source   = Format.toString("""<draw:path svg:width="10cm" svg:height="5cm" svg:viewBox="0 0 10 10" svg:d="%"/>""", commands)
        let fileName = odgTestPackage(source)
        defer discard catch File.delete(fileName)
        let drawing = expect Odg.load(fileName)
        Swag.require(drawing.slides.count == 1 and drawing.slides[0].shapes.count == 1)
        let shape = ref drawing.slides[0].shapes[0]
        Swag.require(shape.unsupported and not shape.picture and shape.html == Odp.texts().ui_ObjectOmitted)
    }
}
