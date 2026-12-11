#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui.Testing, Pixel, Viewers

// An inherited bitmap resolves against the theme's relationships and stays behind slide content.
#test
{
    const Slide      = """
        <p:sld showMasterSp="0"><p:cSld><p:spTree>
          <p:sp><p:spPr><a:xfrm><a:off x="9525" y="9525"/><a:ext cx="95250" cy="95250"/></a:xfrm></p:spPr>
            <p:txBody><a:p><a:r><a:t>Slide heading</a:t></a:r></a:p></p:txBody>
          </p:sp>
        </p:spTree></p:cSld></p:sld>
        """
    const Override   = """<p:sld><p:cSld><p:bg><p:bgRef idx="1001"><a:srgbClr val="123456"/></p:bgRef></p:bg></p:cSld></p:sld>"""
    const Cropped    = """<p:sld><p:cSld><p:bg><p:bgRef idx="1004"><a:srgbClr val="123456"/></p:bgRef></p:bg></p:cSld></p:sld>"""
    const Layout     = """<p:sldLayout><p:cSld/></p:sldLayout>"""
    const Master     = """
        <p:sldMaster><p:cSld><p:bg><p:bgRef idx="1003"><a:schemeClr val="bg2"/></p:bgRef></p:bg></p:cSld>
          <p:clrMap bg1="lt1" bg2="lt2"/>
        </p:sldMaster>
        """
    const Theme      = """
        <a:theme><a:themeElements><a:clrScheme><a:lt2><a:srgbClr val="345678"/></a:lt2></a:clrScheme>
          <a:fmtScheme><a:bgFillStyleLst>
            <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
            <a:gradFill/>
            <a:blipFill><a:blip r:embed="picture"><a:duotone>
              <a:schemeClr val="phClr"/><a:srgbClr val="888888"><a:lumMod val="200000"/></a:srgbClr>
            </a:duotone></a:blip><a:srcRect/><a:stretch><a:fillRect/></a:stretch></a:blipFill>
            <a:blipFill><a:blip r:embed="picture"/><a:srcRect l="20000"/><a:stretch/></a:blipFill>
          </a:bgFillStyleLst></a:fmtScheme>
        </a:themeElements></a:theme>
        """
    const SlideRels  = """<Relationships><Relationship Id="layout" Target="layout.xml" Type="urn:test/slideLayout"/></Relationships>"""
    const LayoutRels = """<Relationships><Relationship Id="master" Target="master.xml" Type="urn:test/slideMaster"/></Relationships>"""
    const MasterRels = """<Relationships><Relationship Id="theme" Target="theme/style.xml" Type="urn:test/theme"/></Relationships>"""
    const ThemeRels  = """<Relationships><Relationship Id="picture" Target="../media/fill.png" Type="urn:test/image"/></Relationships>"""
    let names = ["ppt/slide.xml", "ppt/override.xml", "ppt/cropped.xml", "ppt/layout.xml", "ppt/master.xml", "ppt/theme/style.xml",
                 "ppt/_rels/slide.xml.rels", "ppt/_rels/override.xml.rels", "ppt/_rels/cropped.xml.rels",
                 "ppt/_rels/layout.xml.rels", "ppt/_rels/master.xml.rels", "ppt/theme/_rels/style.xml.rels"]
    let xml = [Slide, Override, Cropped, Layout, Master, Theme, SlideRels, SlideRels, SlideRels, LayoutRels, MasterRels, ThemeRels]
    var entries: Array!{ZipFixtureEntry}
    for source, index in xml
    {
        var entry: ZipFixtureEntry
        entry.name = names[index]
        entry.plain.add(source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let pixels:  [8] u8 = [0, 0, 0, 255, 255, 255, 255, 127]
    let image = Image.create(2, 1, .RGBA8, pixels)
    var picture: ZipFixtureEntry
    picture.name   = "ppt/media/fill.png"
    picture.plain  = expect Png.encodeToBytes(image)
    picture.packed = picture.plain
    entries.add(#move picture)

    let path = tempFilePath("scope-pptx-theme-bitmap-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    var cache: Pptx.ThemeBackgroundCache
    let fitted = expect Pptx.SlidePage.load(ref reader, names[0], 960, ref cache)
    let repeat = expect Pptx.SlidePage.load(ref reader, names[0], 960, ref cache)
    Swag.require(not fitted.simplified and fitted.usesFittedCanvas())
    let markup = fitted.themeBackgroundHtml.toSlice()
    Swag.require(markup.count and markup.buffer == repeat.themeBackgroundHtml.toSlice().buffer)

    const Prefix = "data:image/png;base64,"
    let html  = fitted.canvasHtml(960, 540)
    let start = Utf8.indexOf(html, Prefix)
    let label = Utf8.indexOf(html, "Slide heading")
    Swag.require(label != Swag.U64.Max and start < label)
    let data  = html.toString()[start + Prefix.count to]
    let end   = Utf8.indexOf(data, "\"")
    let bytes = expect Base64.decode(data[0 until end], 4096)
    let fill  = expect ImageCodecs.pngDecoder().decode(bytes.toSlice())
    Swag.require(fill.width == 2 and fill.height == 1)
    Swag.require(fill.pixelColor(0, 0) == Color.fromArgb(0xFF345678))
    Swag.require(fill.pixelColor(1, 0) == Color.fromArgb(0x7FFFFFFF))

    let overridden = expect Pptx.SlidePage.load(ref reader, names[1], 960, ref cache)
    Swag.require(not overridden.simplified and overridden.background == "123456")
    Swag.require(not overridden.themeBackgroundHtml.toSlice().count)

    let omitted = expect Pptx.SlidePage.load(ref reader, names[2], 960, ref cache)
    Swag.require(omitted.simplified and omitted.usesFittedCanvas())
    Swag.require(not omitted.themeBackgroundHtml.toSlice().count)
}
