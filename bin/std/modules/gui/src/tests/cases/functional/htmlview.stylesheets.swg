#global if #command == Swag.CompilerCommand.Test
#global private

using Core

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
    let parseCount = view.sheet.parseCount

    let cases: [4] { viewportWidth: u32, plainWidth: f32, nestedWidth: f32 } = [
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
        Swag.require(view.sheet.parseCount == parseCount)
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
