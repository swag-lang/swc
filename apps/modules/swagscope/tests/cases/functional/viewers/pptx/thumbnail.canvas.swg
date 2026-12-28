#global private

using Core, Gui, Pixel, Viewers

func storePreviewCanvas(content: string, inheritBackground = false, hiddenSlides = 1_u32)->String fail
{
    const Relationships      = """

        <Relationships>
        <Relationship Id="draft" Type="relationships/slide" Target="slides/draft.xml"/>
        <Relationship Id="cover" Type="relationships/slide" Target="slides/cover.xml"/>
        <Relationship Id="later" Type="relationships/slide" Target="slides/later.xml"/>
        </Relationships>

        """
    const LayoutRelationship = """

        <Relationships><Relationship Id="layout" Type="relationships/slideLayout"
        Target="../slideLayouts/layout.xml"/></Relationships>

        """
    const Layout             = """

        <p:sldLayout><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FAF7F0"/>
        </a:solidFill></p:bgPr></p:bg></p:cSld></p:sldLayout>

        """
    var order: String = "<p:presentation><p:sldIdLst>"
    for _ in hiddenSlides
    {
        order += """<p:sldId r:id="draft"/>"""
    }

    order += """

        <p:sldId r:id="cover"/><p:sldId r:id="later"/>
        </p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>

        """
    let slideLinks = inheritBackground ? LayoutRelationship : "<Relationships/>"
    let files      = [StoredZipFile{"ppt/presentation.xml", cast([..] const u8, order)},
                      StoredZipFile{"ppt/_rels/presentation.xml.rels", cast([..] const u8, Relationships)},
                      StoredZipFile{"ppt/slides/draft.xml", cast([..] const u8, "<p:sld show=\"0\"/>")},
                      StoredZipFile{"ppt/slides/cover.xml", cast([..] const u8, content)},
                      StoredZipFile{"ppt/slides/_rels/cover.xml.rels", cast([..] const u8, slideLinks)},
                      StoredZipFile{"ppt/slideLayouts/layout.xml", cast([..] const u8, Layout)},
                      StoredZipFile{"ppt/slides/later.xml", cast([..] const u8, "<p:sld")}]
    let file = Testing.tempFilePath("scope-slide-canvas-", ".pptx")
    defer #fail discard catch File.delete(file)
    discard try File.writeAllBytes(file, storedZipBytes(files[until files.count]).toSlice())
    return file
}

// Positions and colors of two text-free shapes come from the first visible slide's canvas.
#test
{
    const Cover = """

        <p:sld><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FAF7F0"/>
        </a:solidFill></p:bgPr></p:bg><p:spTree>
        <p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="4876800" cy="2743200"/></a:xfrm>
        <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="BB2026"/></a:solidFill></p:spPr></p:sp>
        <p:sp><p:spPr><a:xfrm><a:off x="7315200" y="3429000"/><a:ext cx="3657600" cy="1371600"/></a:xfrm>
        <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="2B6CC0"/></a:solidFill></p:spPr></p:sp>
        </p:spTree></p:cSld></p:sld>

        """
    let file = expect storePreviewCanvas(Cover)
    defer discard catch File.delete(file)
    let plugin    = Pptx.viewerPlugin()
    let thumbnail = unwrap plugin.thumbnail
    let image     = expect thumbnail(file, 128)
    Swag.require(image.isValid() and image.width == 128 and image.height == 72)
    Swag.require(image.pixelColor(5, 5) == Color.fromRgb(250, 247, 240))
    Swag.require(image.pixelColor(32, 18) == Color.fromRgb(187, 32, 38))
    Swag.require(image.pixelColor(98, 43) == Color.fromRgb(43, 108, 192))

    let capped = expect thumbnail(file, 1024)
    Swag.require(capped.isValid() and capped.width == 320 and capped.height == 180)
}

// The table's explicitly colored header belongs at its authored position on the cover.
#test
{
    let plugin    = Pptx.viewerPlugin()
    let thumbnail = unwrap plugin.thumbnail
    let image     = expect thumbnail(scopeTestFixturePath("pptx/table.pptx"), 128)
    Swag.require(image.isValid() and image.width == 128 and image.height == 72)
    Swag.require(image.pixelColor(32, 16) == Color.fromRgb(221, 235, 247))
    Swag.require(image.pixelColor(4, 16) == Color.fromRgb(255, 255, 255))
}

// The cover keeps its canvas and positioned text with a missing image or an inherited background.
#test
{
    const Picture             = """

        <p:sld><p:cSld><p:spTree>
        <p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="4876800" cy="2743200"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Cover with a missing picture</a:t></a:r></a:p></p:txBody></p:sp>
        <p:pic><p:blipFill><a:blip r:embed="missing"/></p:blipFill>
        <p:spPr><a:xfrm><a:off x="7315200" y="3429000"/><a:ext cx="3657600" cy="1371600"/></a:xfrm></p:spPr></p:pic>
        </p:spTree></p:cSld></p:sld>

        """
    const ThemeBackground     = """

        <p:sld><p:cSld><p:bg><p:bgRef idx="1001"><a:srgbClr val="FAF7F0"/>
        </p:bgRef></p:bg><p:spTree>
        <p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="4876800" cy="2743200"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Cover with a theme background</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld></p:sld>

        """
    const InheritedBackground = """

        <p:sld><p:cSld><p:spTree>
        <p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="4876800" cy="2743200"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Cover with an inherited background</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld></p:sld>

        """
    let plugin    = Pptx.viewerPlugin()
    let thumbnail = unwrap plugin.thumbnail
    for cover, index in [Picture, ThemeBackground, InheritedBackground]
    {
        let file = expect storePreviewCanvas(cover, inheritBackground: index == 2)
        defer discard catch File.delete(file)
        let image = expect thumbnail(file, 128)
        Swag.require(image.isValid() and image.width == 128 and image.height == 72)

        var ink: u32
        for y in 7 to 29
        {
            for x in 13 to 64
            {
                let color = image.pixelColor(x, y)
                if color.r < 160 and color.g < 160 and color.b < 160
                {
                    ink += 1
                }
            }
        }

        Swag.require(ink > 0, "the preview should retain text at its authored position")
    }
}

// The slide relationships share the allowance for candidate slide parts.
#test
{
    const Cover = """

        <p:sld><p:cSld><p:spTree>
        <p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="4876800" cy="2743200"/></a:xfrm>
        </p:spPr><p:txBody><a:p><a:r><a:t>Late visible cover</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld></p:sld>

        """
    let plugin    = Pptx.viewerPlugin()
    let thumbnail = unwrap plugin.thumbnail
    for hiddenSlides in [6_u32, 7, 8]
    {
        let file = expect storePreviewCanvas(Cover, hiddenSlides: hiddenSlides)
        defer discard catch File.delete(file)
        let image = expect thumbnail(file, 128)
        if hiddenSlides == 8
        {
            Swag.require(not image.isValid())
        }
        else
        {
            Swag.require(image.isValid() and image.width == 128 and image.height == 72)
        }
    }
}
