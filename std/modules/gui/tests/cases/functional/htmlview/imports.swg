#global private

using Core

private func styleImportWidth(view: *HtmlView, id: string)->f32
{
    return view.layout.constBox(view.boxOfNode(view.elementById(id))).content.width
}

// Import order, stylesheet-relative paths, resource confinement and nested media all apply
// to the same offline document. An active cycle does not suppress later legal imports.
#test
{
    let scratch = Testing.tempFilePath("html-style-imports-", "")
    let root    = Path.combine(scratch, "publication")
    let pages   = Path.combine(root, "pages")
    let styles  = Path.combine(root, "styles")
    let nested  = Path.combine(styles, "nested")
    expect Directory.create(pages, recurse: true)
    expect Directory.create(nested, recurse: true)
    defer discard catch Directory.delete(scratch, recurse: true)

    let document = Path.combine(pages, "document.html")
    expect File.writeAllText(document, """

        <style>
        @import '../styles/inline.css';
        #order, #media, #outside, #late, #conditional { width: 40px }
        </style>
        <link rel="stylesheet" href="../styles/main.css?v=17#current" media="screen and (min-width: 500px)">
        <div id=order>Order</div><div id=media>Media</div><div id=outside>Outside</div>
        <div id=late>Late</div><div id=conditional>Conditional</div><div id=inline>Inline</div><div id=flexible>Flexible</div>

        """)
    expect File.writeAllText(Path.combine(styles, "main.css"), """

        @charset "UTF-8";
        @import url("nested/title;part.css?edition=2") (max-width: 600px);
        @import 'first.css';
        @import url(second.css);
        @import 'first.css';
        @import 'flexible.css' supports(display: grid) screen;
        @import 'late.css' supports((display: subgrid));
        @media screen { @import 'late.css'; }
        #media { height: 20px }
        @import 'late.css';

        """)
    expect File.writeAllText(Path.combine(nested, "title;part.css"), """

        @import '.././main.css';
        @import '../../../outside.css';
        #media { width: 120px }

        """)
    expect File.writeAllText(Path.combine(styles, "inline.css"), "#inline { width: 72px }")
    expect File.writeAllText(Path.combine(styles, "first.css"), "#order { width: 100px }")
    expect File.writeAllText(Path.combine(styles, "second.css"), "#order { width: 140px }")
    expect File.writeAllText(Path.combine(styles, "late.css"), "#late, #conditional { width: 99px }")
    expect File.writeAllText(Path.combine(styles, "flexible.css"), "#flexible { width: 88px }")
    expect File.writeAllText(Path.combine(scratch, "outside.css"), "#outside { width: 99px }")

    var host: Testing.HeadlessHost
    host.setup(660, 300)
    let view = HtmlView.createFile(ref host.root, document, localResourceRoot: root)
    view.resize(660, 300)
    view.applyLayout()
    view.rebuild()
    let parseCount = view.styles.sheet.parseCount

    let cases: [3] struct { viewport: u32, order: f32, media: f32 } = [{540, 100, 120}, {660, 100, 40}, {480, 40, 40}]
    for sample in cases
    {
        Swag.require(view.setFixedViewport(sample.viewport, 300))
        Swag.require(styleImportWidth(view, "order") == sample.order and styleImportWidth(view, "media") == sample.media)
        Swag.require(styleImportWidth(view, "inline") == 72)
        Swag.require((styleImportWidth(view, "flexible") == 88) == (sample.viewport >= 500))
        Swag.require(styleImportWidth(view, "outside") == 40 and
                     styleImportWidth(view, "late") == 40 and
                     styleImportWidth(view, "conditional") == 40)
        Swag.require(view.styles.sheet.parseCount == parseCount)
    }
}
