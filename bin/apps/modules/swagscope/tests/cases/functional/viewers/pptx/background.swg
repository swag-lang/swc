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

    // A cropped picture of the theme follows the rules of a picture that the slide states itself.
    let cropped = expect Pptx.SlidePage.load(ref reader, names[2], 960, ref cache)
    Swag.require(not cropped.simplified and cropped.usesFittedCanvas())
    Swag.require(Utf8.contains(cropped.canvasHtml(960, 540), "width:125.0000vw;"))
}

// A fill written in the slide, its layout or its master covers the slide and reads its own part's pictures.
#test
{
    const Gradient   = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:gradFill rotWithShape="1"><a:gsLst>
          <a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs><a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs>
        </a:gsLst><a:lin ang="0" scaled="0"/></a:gradFill><a:effectLst/></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Shifted    = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:blipFill dpi="0" rotWithShape="1">
          <a:blip r:embed="picture"><a:lum/><a:extLst><a:ext uri="local"><local:mark/></a:ext></a:extLst></a:blip>
          <a:srcRect/><a:stretch><a:fillRect l="50000"/></a:stretch>
        </a:blipFill><a:effectLst/></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Tiled      = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:blipFill><a:blip r:embed="picture"/>
          <a:tile tx="0" ty="0" sx="100000" sy="100000" flip="none" algn="tl"/>
        </a:blipFill><a:effectLst/></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Tinted     = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:blipFill><a:blip r:embed="picture"><a:grayscl/></a:blip>
          <a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Pattern    = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:pattFill prst="pct50"><a:fgClr><a:srgbClr val="112233"/></a:fgClr>
          <a:bgClr><a:srgbClr val="DDEEFF"/></a:bgClr></a:pattFill></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Missing    = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:blipFill><a:blip r:embed="absent"/><a:stretch/></a:blipFill></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Shaded     = """
        <p:sld><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="808080"><a:lumMod val="50000"/></a:srgbClr></a:solidFill>
          <a:effectLst/></p:bgPr></p:bg></p:cSld></p:sld>
        """
    const Inherited  = """<p:sld><p:cSld/></p:sld>"""
    const Layout     = """
        <p:sldLayout><p:cSld><p:bg><p:bgPr><a:blipFill><a:blip r:embed="picture"/><a:srcRect l="50000"/>
          <a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg></p:cSld></p:sldLayout>
        """
    const Bare       = """<p:sldLayout><p:cSld/></p:sldLayout>"""
    const Master     = """
        <p:sldMaster><p:cSld><p:bg><p:bgPr><a:blipFill><a:blip r:embed="picture"/>
          <a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg></p:cSld></p:sldMaster>
        """
    const SlideRels  = """
        <Relationships><Relationship Id="layout" Target="layout.xml" Type="urn:test/slideLayout"/>
          <Relationship Id="picture" Target="media/slide.png" Type="urn:test/image"/></Relationships>
        """
    const BareRels   = """<Relationships><Relationship Id="layout" Target="bare.xml" Type="urn:test/slideLayout"/></Relationships>"""
    const LayoutRels = """
        <Relationships><Relationship Id="master" Target="master.xml" Type="urn:test/slideMaster"/>
          <Relationship Id="picture" Target="media/layout.png" Type="urn:test/image"/></Relationships>
        """
    const MasterRels = """<Relationships><Relationship Id="picture" Target="media/master.png" Type="urn:test/image"/></Relationships>"""
    let parts = [
        {name: "gradient.xml",             xml: Gradient},
        {name: "shifted.xml",              xml: Shifted},
        {name: "tiled.xml",                xml: Tiled},
        {name: "tinted.xml",               xml: Tinted},
        {name: "pattern.xml",              xml: Pattern},
        {name: "missing.xml",              xml: Missing},
        {name: "shaded.xml",               xml: Shaded},
        {name: "inherited.xml",            xml: Inherited},
        {name: "plain.xml",                xml: Inherited},
        {name: "layout.xml",               xml: Layout},
        {name: "bare.xml",                 xml: Bare},
        {name: "master.xml",               xml: Master},
        {name: "_rels/gradient.xml.rels",  xml: SlideRels},
        {name: "_rels/shifted.xml.rels",   xml: SlideRels},
        {name: "_rels/tiled.xml.rels",     xml: SlideRels},
        {name: "_rels/tinted.xml.rels",    xml: SlideRels},
        {name: "_rels/pattern.xml.rels",   xml: SlideRels},
        {name: "_rels/missing.xml.rels",   xml: SlideRels},
        {name: "_rels/shaded.xml.rels",    xml: SlideRels},
        {name: "_rels/inherited.xml.rels", xml: SlideRels},
        {name: "_rels/plain.xml.rels",     xml: BareRels},
        {name: "_rels/layout.xml.rels",    xml: LayoutRels},
        {name: "_rels/bare.xml.rels",      xml: LayoutRels},
        {name: "_rels/master.xml.rels",    xml: MasterRels}]
    var entries: Array!{ZipFixtureEntry}
    for part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = Path.combine("ppt", part.name)
        entry.plain.add(part.xml)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    // The left half of each picture is black and its right half has the color of the part that owns it.
    let green  = Color.fromRgb(0, 160, 0)
    let orange = Color.fromRgb(240, 120, 0)
    let purple = Color.fromRgb(120, 0, 160)
    for name, part in ["slide", "layout", "master"]
    {
        let inks = [green, orange, purple]
        var pixels: [40 * 20 * 4] u8
        for index in 40 * 20
        {
            let ink = index % 40 < 20 ? Argb.Black : inks[part]
            pixels[index * 4]     = ink.r
            pixels[index * 4 + 1] = ink.g
            pixels[index * 4 + 2] = ink.b
            pixels[index * 4 + 3] = 255
        }

        let image = Image.create(40, 20, .RGBA8, pixels)
        var picture: ZipFixtureEntry
        picture.name   = Format.toString("ppt/media/%.png", name)
        picture.plain  = expect Png.encodeToBytes(image)
        picture.packed = picture.plain
        entries.add(#move picture)
    }

    let path = tempFilePath("scope-pptx-direct-background-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    var cache: Pptx.ThemeBackgroundCache

    func draw(page: *const Pptx.SlidePage)->Image
    {
        return expect HtmlView.renderFixedImage(page.canvasHtml(400, 200), {400, 200}, {0, 0, 400, 200}, 1)
    }

    let gradient = expect Pptx.SlidePage.load(ref reader, "ppt/gradient.xml", 400, ref cache, 200)
    Swag.require(not gradient.simplified)
    let ramp = draw(ref gradient)
    Swag.require(ramp.pixelColor(4, 100).r > 240 and ramp.pixelColor(4, 100).b < 15)
    Swag.require(ramp.pixelColor(395, 100).b > 240 and ramp.pixelColor(395, 100).r < 15)

    let shifted = expect Pptx.SlidePage.load(ref reader, "ppt/shifted.xml", 400, ref cache, 200)
    Swag.require(not shifted.simplified)
    let inset = draw(ref shifted)
    Swag.require(inset.pixelColor(100, 100) == Argb.White)
    Swag.require(inset.pixelColor(250, 100) == Argb.Black and inset.pixelColor(370, 100) == green)

    let tiled = expect Pptx.SlidePage.load(ref reader, "ppt/tiled.xml", 400, ref cache, 200)
    Swag.require(not tiled.simplified)
    let tiles = draw(ref tiled)
    Swag.require(tiles.pixelColor(10, 10) == Argb.Black and tiles.pixelColor(30, 10) == green)
    Swag.require(tiles.pixelColor(370, 190) == Argb.Black and tiles.pixelColor(390, 190) == green)

    let inherited = expect Pptx.SlidePage.load(ref reader, "ppt/inherited.xml", 400, ref cache, 200)
    Swag.require(not inherited.simplified and draw(ref inherited).pixelColor(20, 100) == orange)
    let repeated = expect Pptx.SlidePage.load(ref reader, "ppt/inherited.xml", 400, ref cache, 200)
    Swag.require(inherited.themeBackgroundHtml.toSlice().buffer == repeated.themeBackgroundHtml.toSlice().buffer)

    let plain = expect Pptx.SlidePage.load(ref reader, "ppt/plain.xml", 400, ref cache, 200)
    Swag.require(not plain.simplified and draw(ref plain).pixelColor(300, 100) == purple)

    let shaded = expect Pptx.SlidePage.load(ref reader, "ppt/shaded.xml", 400, ref cache, 200)
    Swag.require(not shaded.simplified and shaded.background == "404040")
    Swag.require(not shaded.themeBackgroundHtml.toSlice().count)

    // The dots of a pattern alternate its two colors, half of each.
    let pattern = expect Pptx.SlidePage.load(ref reader, "ppt/pattern.xml", 400, ref cache, 200)
    Swag.require(not pattern.simplified)
    let dots      = draw(ref pattern)
    var sum: Math.Vector4
    var low, high = 128
    for x in 100 until 132
    {
        for y in 50 until 82
        {
            let dot = dots.pixelColor(x, y)
            sum.x += cast(f32, dot.r) / 1024
            sum.z += cast(f32, dot.b) / 1024
            low   = Math.min(low, cast(s32, dot.r))
            high  = Math.max(high, cast(s32, dot.r))
        }
    }

    Swag.require(low < 0x50 and high > 0xA0, Format.toString("% %", low, high))
    Swag.require(Math.abs(sum.x - 0x77) < 8 and Math.abs(sum.z - 0x99) < 8, Format.toString("% %", sum.x, sum.z))

    // An effect is left out of the drawn picture; a missing picture leaves a plain color.
    let tinted = expect Pptx.SlidePage.load(ref reader, "ppt/tinted.xml", 400, ref cache, 200)
    Swag.require(tinted.omissions & Pptx.SlideOmission.Background != 0)
    Swag.require(draw(ref tinted).pixelColor(300, 100) == green)
    let missing = expect Pptx.SlidePage.load(ref reader, "ppt/missing.xml", 400, ref cache, 200)
    Swag.require(missing.usesFittedCanvas() and missing.omissions & Pptx.SlideOmission.Background != 0)
    Swag.require(not missing.themeBackgroundHtml.toSlice().count)
}
