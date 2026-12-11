#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui.Testing, Viewers

// Layout placeholder text styles belong to their paragraph levels; an explicit paragraph wins.
#test
{
    const Slide     = """
        <p:sld><p:cSld><p:spTree><p:sp>
          <p:nvSpPr><p:nvPr><p:ph type="subTitle" idx="1"/></p:nvPr></p:nvSpPr>
          <p:txBody>
            <a:p><a:r><a:t>Base heading</a:t></a:r></a:p>
            <a:p><a:pPr lvl="2" algn="l"><a:defRPr><a:solidFill><a:srgbClr val="123456"/></a:solidFill></a:defRPr></a:pPr>
              <a:r><a:t>Direct paragraph</a:t></a:r>
            </a:p>
            <a:p><a:pPr lvl="2"/><a:r><a:t>Third level</a:t></a:r>
              <a:r><a:rPr><a:solidFill><a:srgbClr val="6699CC"/></a:solidFill></a:rPr><a:t>Different run</a:t></a:r>
            </a:p>
          </p:txBody>
        </p:sp></p:spTree></p:cSld></p:sld>
        """
    const Layout    = """
        <p:sldLayout><p:cSld><p:spTree><p:sp>
          <p:nvSpPr><p:nvPr><p:ph type="subTitle" idx="1"/></p:nvPr></p:nvSpPr>
          <p:spPr><a:xfrm><a:off x="9525" y="9525"/><a:ext cx="1905000" cy="952500"/></a:xfrm></p:spPr>
          <p:txBody><a:lstStyle>
            <a:lvl1pPr algn="r"><a:defRPr><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:defRPr></a:lvl1pPr>
            <a:lvl3pPr algn="ctr"><a:defRPr><a:solidFill><a:srgbClr val="AB1234"/></a:solidFill></a:defRPr></a:lvl3pPr>
          </a:lstStyle><a:p><a:r><a:t>Layout sample</a:t></a:r></a:p></p:txBody>
        </p:sp></p:spTree></p:cSld></p:sldLayout>
        """
    const Relations = """<Relationships><Relationship Id="layout" Target="layout.xml" Type="urn:test/slideLayout"/></Relationships>"""
    let names = ["ppt/slide.xml", "ppt/layout.xml", "ppt/_rels/slide.xml.rels"]
    let parts = [Slide, Layout, Relations]
    var entries: Array!{ZipFixtureEntry}
    for source, index in parts
    {
        var entry: ZipFixtureEntry
        entry.name = names[index]
        entry.plain.add(source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-pptx-layout-paragraphs-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    let page   = expect Pptx.SlidePage.load(ref reader, names[0], 960)
    Swag.require(not page.simplified and page.shapes.count == 1)
    let shape = ref page.shapes[0]
    Swag.require(shape.textColor == "000000" and shape.positioned)
    Swag.require(Utf8.contains(shape.html, """<p style="text-align:right;">Base heading</p>"""))
    Swag.require(Utf8.contains(shape.html, """<p style="text-align:left"><span style="color:#123456;">Direct paragraph</span></p>"""))
    Swag.require(Utf8.contains(shape.html, """<p style="text-align:center;"><span style="color:#AB1234;">Third level"""))
    Swag.require(Utf8.contains(shape.html, """<span style="color:#6699CC;">Different run</span>"""))
    let reading = page.readingHtml()
    Swag.require(not Utf8.contains(reading, "color:") and not Utf8.contains(reading, "Layout sample"))
}
