#global private

using Core, Gui.Testing, Viewers

#test
{
    const Polygon = """
        <p:sp><p:spPr>
          <a:xfrm><a:off x="9525" y="9525"/><a:ext cx="952500" cy="952500"/></a:xfrm>
          <a:custGeom><a:avLst/><a:pathLst><a:path w="100" h="200">
            <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
            <a:lnTo><a:pt x="100" y="100"/></a:lnTo>
            <a:lnTo><a:pt x="0" y="200"/></a:lnTo>
            <a:close/>
          </a:path></a:pathLst></a:custGeom>
          <a:solidFill><a:srgbClr val="000000"><a:lumMod val="65000"/><a:lumOff val="35000"/></a:srgbClr></a:solidFill>
          <a:ln><a:noFill/></a:ln>
        </p:spPr></p:sp>
        """
    var theme = Pptx.SlideTheme.defaults()
    let shape = expect Pptx.SlideShape.parse(Polygon, ref theme)
    Swag.require(not shape.unsupported and shape.positioned and shape.fill == "595959")
    Swag.require(shape.clipPolygon == "0.0000% 0.0000%,100.0000% 50.0000%,0.0000% 100.0000%")

    var curve = String.from(Polygon)
    curve.replace("<a:lnTo>", "<a:quadBezTo>")
    curve.replace("</a:lnTo>", "</a:quadBezTo>")
    let malformed = expect Pptx.SlideShape.parse(curve, ref theme)
    Swag.require(malformed.unsupported and malformed.clipPolygon.isEmpty() and not malformed.vector)

    var stroked = String.from(Polygon)
    stroked.replace("<a:noFill/>", """<a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>""")
    let outline = expect Pptx.SlideShape.parse(stroked, ref theme)
    Swag.require(not outline.unsupported and outline.clipPolygon.isEmpty() and outline.vector)
    let geometry = outline.geometry()
    Swag.require(geometry.paths.count == 1 and geometry.extent() == Math.Rectangle{0, 0, 100, 100})
    Swag.require(geometry.paths[0].svgData({}) == "M0.00 0.00L100.00 50.00L0.00 100.00Z")
}

// Layout artwork stays on the canvas, and its empty paragraphs do not lead the reading view.
#test
{
    const Slide      = """
        <p:sld><p:cSld><p:spTree><p:sp><p:spPr>
          <a:xfrm><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Authored slide</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>
        """
    const Layout     = """
        <p:sldLayout showMasterSp="0"><p:cSld><p:spTree><p:grpSp>
          <p:grpSpPr><a:xfrm><a:off x="95250" y="190500"/><a:ext cx="952500" cy="952500"/>
            <a:chOff x="0" y="0"/><a:chExt cx="952500" cy="952500"/>
          </a:xfrm></p:grpSpPr>
          <p:sp><p:spPr>
            <a:xfrm><a:off x="9525" y="9525"/><a:ext cx="95250" cy="95250"/></a:xfrm>
            <a:custGeom><a:pathLst><a:path w="10" h="10"><a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="10" y="0"/></a:lnTo><a:lnTo><a:pt x="0" y="10"/></a:lnTo><a:close/>
            </a:path></a:pathLst></a:custGeom>
            <a:solidFill><a:srgbClr val="123456"/></a:solidFill><a:ln><a:noFill/></a:ln>
          </p:spPr><p:txBody><a:p/></p:txBody></p:sp>
        </p:grpSp><p:sp><p:spPr>
          <a:xfrm><a:off x="95250" y="95250"/><a:ext cx="952500" cy="476250"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Layout label</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sldLayout>
        """
    const Master     = """
        <p:sldMaster><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="EEEEEE"/></a:solidFill></p:bgPr></p:bg>
          <p:spTree><p:sp><p:spPr>
            <a:xfrm><a:off x="9525" y="9525"/><a:ext cx="95250" cy="95250"/></a:xfrm>
            <a:solidFill><a:srgbClr val="FF0000"/></a:solidFill><a:custGeom/>
          </p:spPr></p:sp></p:spTree>
        </p:cSld></p:sldMaster>
        """
    const SlideRels  = """<Relationships><Relationship Id="layout" Target="layout.xml" Type="urn:test/slideLayout"/></Relationships>"""
    const LayoutRels = """<Relationships><Relationship Id="master" Target="master.xml" Type="urn:test/slideMaster"/></Relationships>"""
    let names = ["ppt/slide.xml", "ppt/layout.xml", "ppt/master.xml", "ppt/_rels/slide.xml.rels", "ppt/_rels/layout.xml.rels"]
    let xml   = [Slide, Layout, Master, SlideRels, LayoutRels]
    var entries: Array!{ZipFixtureEntry}
    for source, index in xml
    {
        var entry: ZipFixtureEntry
        entry.name = names[index]
        entry.plain.add(source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-pptx-freeform-group-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    let page   = expect Pptx.SlidePage.load(ref reader, names[0], 960)
    Swag.require(not page.simplified and page.shapes.count == 3 and page.background == "EEEEEE")
    Swag.require(page.shapes[0].bounds == Math.Rectangle{11, 21, 10, 10})
    let html = page.canvasHtml(960, 540)
    Swag.require(Utf8.contains(html, "clip-path:polygon(") and Utf8.contains(html, "#123456"))
    Swag.require(not Utf8.contains(html, "#FF0000"))
    Swag.require(Utf8.contains(html, "Layout label") and Utf8.contains(html, "Authored slide"))
    Swag.require(page.readingHtml() == "<p>Layout label</p><p>Authored slide</p>")
}
