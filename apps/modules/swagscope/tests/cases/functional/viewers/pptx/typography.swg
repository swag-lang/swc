#global private

using Core, Viewers

func near(value, expected: f32, tolerance: f32 = 0.01)->bool => Math.abs(value - expected) <= tolerance

// Every body placeholder takes its bullets, indents and sizes from the master, level by level.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text/typography.pptx"))
    let page = ref deck.slides[0]
    Swag.require(deck.slides.count == 4 and not page.simplified and page.shapes.count == 3)
    let left = page.shapes[1].html.toString()
    Swag.require(Utf8.contains(left, "color:#D8A21F;\">•&nbsp;</span>Level 1"))
    Swag.require(Utf8.contains(left, "color:#2F6FB0;\">–&nbsp;</span>Level 2"))
    Swag.require(Utf8.contains(left, "color:#923F22;\">»&nbsp;</span>Level 3"))
    Swag.require(Utf8.contains(left, "font-size:1.4583vw;margin-left:16.8750vw;text-indent:-1.8750vw;"))

    // The second placeholder states a first-level size in its layout, and its own bullets keep the master's color.
    let right = ref page.shapes[2]
    Swag.require(right.fontSize == 2000)
    Swag.require(Utf8.contains(right.html, "color:#D8A21F;\">►&nbsp;</span>Own bullet"))
    Swag.require(Utf8.contains(right.html, "color:#C00000;\">✓&nbsp;</span>Check bullet"))
    Swag.require(Utf8.contains(right.html, "No bullet, no indent</p>") and not Utf8.contains(right.html, "</span>No bullet"))
}

// Numbers follow the scheme of their level, and a deeper list does not interrupt the one above it.
#test
{
    let deck  = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text/typography.pptx"))
    let page  = ref deck.slides[1]
    let left  = page.shapes[1].plainText.toString()
    let right = page.shapes[2].plainText.toString()
    Swag.require(not page.simplified)
    Swag.require(Utf8.startsWith(left, "I. Capital Roman\nII. Second\na) Letters below\nb) Continue\nIII. Third keeps counting\nIV. Fourth"))
    Swag.require(Utf8.startsWith(right, "Y. Starts at 25\nZ. Z follows\nAA. Then doubled letters\n(1) Both parentheses"))
    Swag.require(Utf8.contains(right, "(i) Small Roman"))
    Swag.require(Pptx.autoNumberLabel("romanUcPeriod", 1994) == "MCMXCIV." and Pptx.autoNumberLabel("alphaLcParenBoth", 28) == "(bb)")
    Swag.require(Pptx.autoNumberLabel("hindiNumPeriod", 1).isEmpty())
}

// Runs keep their position, capitals, spacing, highlight, link and field styles on the canvas; the text view keeps the words.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text/typography.pptx"))
    let page = ref deck.slides[2]
    let left = page.shapes[1].html.toString()
    Swag.require(Utf8.contains(left, "<sub>2</sub>") and Utf8.contains(left, "<sup>2</sup>"))
    Swag.require(Utf8.contains(left, "text-transform:uppercase;\">All capitals"))
    Swag.require(Utf8.contains(left, "S<span style=\"font-size:80%;text-transform:uppercase;\">mall</span>"))
    Swag.require(Utf8.contains(left, "letter-spacing:0.3125vw;") and Utf8.contains(left, "background-color:#FFFF00;"))
    Swag.require(Utf8.contains(left, "color:#0563C1;\"><u>A link"))
    let right = page.shapes[2].html.toString()
    Swag.require(Utf8.contains(right, "color:#DC143C;\">Preset") and Utf8.contains(right, "color:#7030A0;\">System"))
    Swag.require(Utf8.contains(right, "-swc-tab-stops:15.0000vw,26.2500vw,33.7500vw;"))
    Swag.require(Utf8.contains(right, "color:#2F6FB0;\"><b>3</b>"))
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "Small Capitals Keep Two Sizes") and not Utf8.contains(reading, "letter-spacing"))

    // A plain line stands for the double and the wavy underline, which the slide reports.
    Swag.require(page.omissions == Pptx.SlideOmission.Text)
}

// Autofit scales the runs, lines take the size of their own text, and turned text runs along the shape's height.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text/typography.pptx"))
    let page = ref deck.slides[3]
    Swag.require(not page.simplified)
    Swag.require(Utf8.contains(page.shapes[3].html, "line-height:1.8000;margin-top:0.5000vw;"))
    Swag.require(Utf8.contains(page.shapes[5].html, "font-size:2.0000vw;\">Sixty percent"))
    Swag.require(Utf8.contains(page.shapes[6].html, "<p style=\"font-size:1.0417vw;\"><span style=\"font-size:1.0417vw;\">Ten point line 0"))
    Swag.require(page.shapes[9].fontSize == 1800)
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "transform:rotate(90deg);z-index:1") and Utf8.contains(canvas, "transform:rotate(-90deg);z-index:1"))
}

// Shadows, outlines, gradients and columns of text are reported instead of dropped silently.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog

    func parse(properties: string, theme: *const Pptx.SlideTheme, images: *Package.ImageCatalog)->Pptx.SlideText
    {
        let source = Format.toString("<p:sp><p:txBody><a:p><a:r><a:rPr>%</a:rPr><a:t>Word</a:t></a:r></a:p></p:txBody></p:sp>", properties)
        return expect Pptx.SlideText.parse(source, images, theme, 960)
    }

    for effect in ["<a:effectLst><a:outerShdw/></a:effectLst>",
                   "<a:ln><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill></a:ln>",
                   "<a:gradFill><a:gsLst><a:gs pos=\"0\"><a:srgbClr val=\"FF0000\"/></a:gs></a:gsLst></a:gradFill>"]
    {
        Swag.require(parse(effect, ref theme, ref images).requiresSimplified, effect)
    }

    // Empty effects and an outline without paint are what PowerPoint writes for plain text.
    let plain = parse("<a:ln><a:noFill/></a:ln><a:solidFill><a:srgbClr val=\"336699\"/></a:solidFill><a:effectLst/>", ref theme, ref images)
    Swag.require(not plain.requiresSimplified and Utf8.contains(plain.html, "color:#336699;"))
    let columns = expect Pptx.SlideShape.parse("""<p:sp><p:txBody><a:bodyPr numCol="2"/><a:p/></p:txBody></p:sp>""", ref theme)
    Swag.require(columns.omissions == Pptx.SlideOmission.Text)
}
