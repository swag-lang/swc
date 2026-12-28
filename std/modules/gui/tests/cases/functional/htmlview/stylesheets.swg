#global private

using Core, Pixel

// A local linked sheet keeps its own media condition when the view changes size. A nested
// @media rule needs both conditions, even when the same sheet is linked with different media.
#test
{
    let htmlPath = Testing.tempFilePath("html-linked-media-", ".html")
    let cssPath  = Testing.tempFilePath("html-linked-media-", ".css")
    defer discard catch File.delete(htmlPath)
    defer discard catch File.delete(cssPath)
    expect File.writeAllText(cssPath, """

        #plain { width: 110px }
        @media (max-width: 560px) { #nested { width: 220px } }

        """)
    let cssName = unwrap Path.fileName(cssPath)
    let source  = Format.toString("""

        <style>#plain, #nested { width: 40px }</style>
        <link rel="stylesheet" href="%" media="print">
        <link rel="stylesheet" href="%" media="screen and (min-width: 480px)">
        <div id="plain">Plain</div><div id="nested">Nested</div>

        """, cssName, cssName)
    expect File.writeAllText(htmlPath, source.toString())

    var host: Testing.HeadlessHost
    host.setup(640, 320)
    let view = HtmlView.createFile(ref host.root, htmlPath)
    view.resize(640, 320)
    view.applyLayout()
    view.rebuild()
    let plain      = view.elementById("plain")
    let nested     = view.elementById("nested")
    let parseCount = view.styles.sheet.parseCount

    let cases: [4] struct { viewportWidth: u32, plainWidth: f32, nestedWidth: f32 } = [
        {400, 40,  40},
        {520, 110, 220},
        {600, 110, 40},
        {400, 40,  40}]
    for sample in cases
    {
        let changed = view.setFixedViewport(sample.viewportWidth, 300)
        Swag.require(changed)
        Swag.require(view.layout.constBox(view.boxOfNode(plain)).content.width == sample.plainWidth)
        Swag.require(view.layout.constBox(view.boxOfNode(nested)).content.width == sample.nestedWidth)
        Swag.require(view.styles.sheet.parseCount == parseCount)
    }
}

// Legacy style wrappers leave the first rule and the rule after the closing delimiter intact.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let view = HtmlView.createText(ref host.root, """

        <style>
        <!--
        a.copiable-link { visibility: hidden }
        -->
        #after { width: 72px }
        </style>
        <h1>Bash Reference Manual<a id="copy" class="copiable-link" href="#copy">¶</a></h1>
        <div id="after">After</div>

        """)
    view.resize(320, 200)
    view.applyLayout()
    view.rebuild()

    let copy  = view.elementById("copy")
    let after = view.layout.constBox(view.boxOfNode(view.elementById("after")))
    Swag.require(not view.layout.styleOfNode(copy).visible)
    Swag.require(after.content.width == 72)
}

// Generated text uses CSS escape and newline rules, even for private-use and invalid scalars.
#test
{
    let cases: [7] struct { source: string, expected: string } = [
        {"'\\f104\\f105'",                  "\uF104\uF105"},
        {"\"\\000041B\\42\r\nC\\1F642\"",   "ABBC\U0001F642"},
        {"\"A\\\r\nB\\\nC\\\rD\\\u000CE\"", "ABCDE"},
        {"\"\\0\\D800\\110000\"",           "\uFFFD\uFFFD\uFFFD"},
        {"'\\é\\\\' \"&amp;\"",             "é\\&amp;"},
        {"'End\\",                          "End"},
        {"''",                              ""}]
    for sample in cases
    {
        let decoded = htmlDecodeCssText(sample.source)
        Swag.require(decoded.valid and decoded.text == sample.expected)
    }

    Swag.require(not htmlDecodeCssText("'broken\n'").valid)
    Swag.require(not htmlDecodeCssText("'broken\r'").valid)
    Swag.require(not htmlDecodeCssText("'broken\u000C'").valid)
}

// A quote escaped inside a string cannot expose its semicolon, brace or comment to the parser.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 160)
    let escaped = HtmlView.createText(ref host.root, """

        <style>
        #label::before { content: "\\45 scaped\\\";}/*text*/! &amp;" !important; color: red }
        #label::before { content: "wrong" }
        #bad::before { content: "bad
        ; color: red }
        #after { width: 72px }
        </style>
        <p id="label"></p><p id="bad"></p><div id="after"></div>

        """)
    let literal = HtmlView.createText(ref host.root, """

        <style>
        #label::before { content: 'Escaped";}/*text*/! &amp;'; color: red }
        #after { width: 72px }
        </style>
        <p id="label"></p><p id="bad"></p><div id="after"></div>

        """)
    for view in [escaped, literal]
    {
        view.resize(480, 160)
        view.applyLayout()
        view.rebuild()
    }

    let label  = escaped.elementById("label")
    let pseudo = unwrap escaped.resolver.pseudoStyle(label, .Before)
    Swag.require(escaped.pool.text(pseudo.content) == "Escaped\";}/*text*/! &amp;")
    Swag.require(escaped.resolver.pseudoStyle(escaped.elementById("bad"), .Before) == null)
    let actual    = host.render(escaped)
    let reference = host.render(literal)
    Swag.require(actual.isValid() and reference.isValid())
    let actualPixels    = unwrap actual.pixels.buffer
    let referencePixels = unwrap reference.pixels.buffer
    Swag.require(actual.pixels.count == reference.pixels.count and
                 not Swag.memcmp(actualPixels, referencePixels, actual.pixels.count))
}
