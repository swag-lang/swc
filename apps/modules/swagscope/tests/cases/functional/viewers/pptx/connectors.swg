#global private

using Core, Viewers

// Simple DrawingML connectors render as bounded strokes across horizontal, vertical, and diagonal orientations.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree>
          <p:cxnSp><p:nvCxnSpPr><p:cNvPr id="1" name="Horizontal"/></p:nvCxnSpPr><p:spPr>
            <a:xfrm><a:off x="95250" y="190500"/><a:ext cx="952500" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="19050"><a:solidFill><a:srgbClr val="336699"/></a:solidFill></a:ln>
          </p:spPr></p:cxnSp>
          <p:cxnSp><p:nvCxnSpPr><p:cNvPr id="2" name="Vertical"/></p:nvCxnSpPr><p:spPr>
            <a:xfrm><a:off x="285750" y="95250"/><a:ext cx="0" cy="476250"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="9525"><a:solidFill><a:srgbClr val="993366"/></a:solidFill></a:ln>
          </p:spPr></p:cxnSp>
        </p:spTree></p:sld>
        """, ref theme)

    Swag.require(not page.simplified and page.shapes.count == 2)
    Swag.require(page.shapes[0].connector and page.shapes[0].positioned)
    Swag.require(page.shapes[0].bounds == Math.Rectangle{10, 20, 100, 0})
    Swag.require(page.shapes[1].connector and page.shapes[1].positioned)
    Swag.require(page.shapes[1].bounds == Math.Rectangle{30, 10, 0, 50})
    let html = page.canvasHtml(960, 720)
    Swag.require(Utf8.contains(html, "border-top:") and Utf8.contains(html, "border-left:"))
    Swag.require(Utf8.contains(html, "#336699") and Utf8.contains(html, "#993366"))
}

#test
{
    var theme = Pptx.SlideTheme.defaults()
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:cxnSp><p:nvCxnSpPr><p:cNvPr id="1" name="Diagonal"/></p:nvCxnSpPr><p:spPr>
          <a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="476250"/></a:xfrm>
          <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
          <a:ln><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:ln>
        </p:spPr></p:cxnSp></p:spTree></p:sld>
        """, ref theme)

    Swag.require(not page.simplified and page.shapes[0].positioned)
    let html = page.canvasHtml(960, 720)
    Swag.require(Utf8.contains(html, "clip-path:polygon("))
    Swag.require(Utf8.contains(html, "background-color:#000000"))
}

// Straight and elbow connectors with a preset dash keep their authored polyline and draw each dash as
// its own polygon, instead of simplifying the slide.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/connector-dashes.pptx"))
    Swag.require(deck.slides.count == 2)
    for slide in 2
    {
        let page = ref deck.slides[slide]
        Swag.require(not page.simplified)
        for shape in page.shapes
        {
            Swag.require(shape.positioned and not shape.unsupported and shape.pathStroke)
        }
    }

    // A dashed line is many polygons, a solid one a single polygon.
    let dashed   = deck.slides[0].canvasHtml(1280, 720)
    var polygons = 0_u32
    var at       = 0_u64
    while true
    {
        let found = Utf8.indexOf(dashed[at to], "clip-path:polygon(")
        if found == Swag.U64.Max
        {
            break
        }

        polygons += 1
        at       += found + 1
    }

    Swag.require(polygons > 150)
}
