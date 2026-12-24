#global private

using Core, Viewers

// An expanded generated briefing keeps speaker notes separate and preserves vector drawing bounds.
#test
{
    let presentation = expect Odp.load(scopeTestFixturePath("odp/watershed.odp"))
    Swag.require(presentation.slides.count == 3)
    let slide = ref presentation.slides[2]
    Swag.require(slide.title == "Field station status" and slide.shapes.count == 5)
    Swag.require(slide.shapes[1].round and slide.shapes[1].positioned)
    Swag.require(Utf8.contains(slide.shapes[1].plainText, "North Marsh"))
    Swag.require(not slide.shapes[2].unsupported and
                 slide.shapes[2].positioned and
                 slide.shapes[2].fillGradient.count > 0)
    Swag.require(not slide.shapes[3].unsupported and slide.shapes[3].positioned and slide.shapes[3].picture)
    Swag.require(not slide.simplified and Utf8.contains(slide.notesHtml, "Recalibrate the lower marker"))
    Swag.require(presentation.omittedImages == 0)
}

// Master dimensions, static drawings and backgrounds survive, while master placeholder text stays out.
#test
{
    let styles = """<styles><page-layout name="Wide"><page-layout-properties page-width="10in" page-height="5.625in"/></page-layout><style name="Paper" family="drawing-page"><drawing-page-properties fill="solid" fill-color="#dff1e8"/></style><style name="Green" family="graphic"><graphic-properties fill="solid" fill-color="#216a56" stroke="none"/></style><master-page name="Master" page-layout-name="Wide" style-name="Paper"><rect style-name="Green" x="0in" y="5in" width="10in" height="0.5in"/><frame placeholder="true" class="title" x="0in" y="0in" width="8in" height="1in"><text-box><p>Master placeholder</p></text-box></frame></master-page></styles>"""
    let path   = odpTestPackage("""<draw:page draw:name="Reading" draw:master-page-name="Master"><draw:frame svg:x="0.5in" svg:y="0.5in" svg:width="8in" svg:height="1in"><draw:text-box><text:p>Actual page text</text:p></draw:text-box></draw:frame></draw:page>""", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    let page         = ref presentation.slides[0]
    Swag.require(Math.abs(presentation.width - 960) < 0.01 and Math.abs(presentation.height - 540) < 0.01)
    Swag.require(page.background == "dff1e8" and page.shapes.count == 2)
    Swag.require(page.shapes[0].fill == "216a56")
    Swag.require(Utf8.contains(page.readingHtml(), "Actual page text") and not Utf8.contains(page.readingHtml(), "Master placeholder"))
}

// Imported master banners and straight rules stay on the fitted slide, including flat strokes.
#test
{
    let styles = """<styles><page-layout name="Wide"><page-layout-properties page-width="10in" page-height="5.625in"/></page-layout><style name="Banner" family="graphic"><graphic-properties fill="solid" fill-color="#33cccc" stroke="none"/></style><style name="Rule" family="graphic"><graphic-properties fill="none" stroke="solid" stroke-color="#33cccc" stroke-width="1pt" stroke-linejoin="round"/></style><master-page name="Master" page-layout-name="Wide"><custom-shape style-name="Banner" x="0in" y="0in" width="10in" height="0.3in"><enhanced-geometry type="ooxml-rect"/></custom-shape><custom-shape style-name="Rule" x="0in" y="5in" width="0.3in" height="0in"><enhanced-geometry type="mso-spt32" viewBox="0 0 21600 21600" enhanced-path="M 0 0 L 21600 21600 N"/></custom-shape></master-page></styles>"""
    let path   = odpTestPackage("""<draw:page draw:name="Master design" draw:master-page-name="Master"><draw:frame svg:x="0.5in" svg:y="0.5in" svg:width="8in" svg:height="1in"><draw:text-box><text:p>Published slide title</text:p></draw:text-box></draw:frame></draw:page><draw:page draw:name="Other shape"><draw:custom-shape draw:style-name="Rule" svg:x="1in" svg:y="1in" svg:width="1in" svg:height="1in"><draw:enhanced-geometry draw:type="mso-spt32" svg:viewBox="0 0 21600 21600" draw:enhanced-path="M 0 0 L 21600 21600 N" draw:mirror-horizontal="true"/></draw:custom-shape><draw:custom-shape draw:style-name="Rule" svg:x="2in" svg:y="1in" svg:width="1in" svg:height="1in"><draw:enhanced-geometry draw:type="rectangle"/></draw:custom-shape></draw:page>""", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    let page         = ref presentation.slides[0]
    Swag.require(page.usesFittedCanvas() and page.shapes.count == 3)
    Swag.require(page.shapes[0].fill == "33cccc" and Math.abs(page.shapes[0].bounds.width - 960) < 0.01)
    let rule = ref page.shapes[1]
    Swag.require(rule.positioned and rule.picture and rule.bounds.height == 0)
    Swag.require(rule.pathPadding > 0 and Utf8.contains(rule.html, "data:image/svg+xml;base64,"))
    let html = page.canvasHtml(960, 540)
    Swag.require(Utf8.contains(html, "display:block;width:") and Utf8.contains(html, "Published slide title"))

    // A mirrored path is drawn the other way around, and an outlined box keeps its round corners.
    let other = ref presentation.slides[1]
    Swag.require(not other.simplified and other.shapes[0].picture and not other.shapes[1].unsupported)
}

// ODF presentation styles and paragraph/span resets compose into scalable authored type.
#test
{
    let styles = """<styles><style name="Base" family="presentation"><text-properties font-size="20pt" font-weight="bold" color="#216a56"/></style><style name="Quiet" family="paragraph"><text-properties font-weight="normal" font-size="150%"/></style><style name="Small" family="text"><text-properties font-size="50%" font-style="italic"/></style></styles>"""
    let path   = odpTestPackage("""<draw:page draw:name="Type"><draw:frame presentation:style-name="Base" svg:x="0in" svg:y="0in" svg:width="8in" svg:height="2in"><draw:text-box><text:p text:style-name="Quiet">Quiet <text:span text:style-name="Small">detail</text:span></text:p></draw:text-box></draw:frame></draw:page>""", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    let html         = presentation.slides[0].shapes[0].html
    Swag.require(Utf8.contains(html, "font-weight:normal;") and Utf8.contains(html, "<i>detail</i>"))
    Swag.require(Utf8.contains(html, "font-size:4.1667vw;") and Utf8.contains(html, "font-size:2.0833vw;"))
    Swag.require(Utf8.contains(html, "color:#216a56"))
}

// Decimal slide fields use presentation order and a master number respects slide visibility.
#test
{
    let styles = """<styles><page-layout name="Wide"><page-layout-properties page-width="10in" page-height="5.625in"/></page-layout><style name="Numbered" family="drawing-page"><drawing-page-properties display-page-number="true"/></style><style name="Unnumbered" family="drawing-page" parent-style-name="Numbered"><drawing-page-properties display-page-number="false"/></style><page-layout name="Roman"><page-layout-properties page-width="10in" page-height="5.625in" num-format="i"/></page-layout><master-page name="RomanMaster" page-layout-name="Roman"/><master-page name="Master" page-layout-name="Wide" style-name="Numbered"><frame class="page-number" placeholder="true" x="8in" y="5in" width="1in" height="0.4in"><text-box><p><span><page-number>&lt;Number&gt;</page-number></span>/<page-count>4</page-count></p></text-box></frame><frame class="page-number" x="0in" y="0in" width="1in" height="1in"><text-box><p>Master sample</p></text-box></frame></master-page></styles>"""
    let path   = odpTestPackage("""<draw:page draw:name="Start" draw:master-page-name="Master" draw:style-name="Unnumbered"><draw:frame presentation:class="page-number" svg:x="1in" svg:y="1in" svg:width="4in" svg:height="1in"><draw:text-box><text:p>Slide <text:page-number>99</text:page-number> fixed <text:page-number text:fixed="true">67</text:page-number> roman <text:page-number style:num-format="i">v</text:page-number> next <text:page-number text:select-page="next">8</text:page-number> adjusted <text:page-number text:page-adjust="2">3</text:page-number></text:p></draw:text-box></draw:frame></draw:page><draw:page draw:master-page-name="Master"><draw:frame svg:x="1in" svg:y="1in" svg:width="4in" svg:height="1in"><draw:text-box><text:p>Content <text:page-number text:fixed="0" style:num-format="1"/></text:p></draw:text-box></draw:frame><presentation:notes><draw:frame presentation:class="notes"><draw:text-box><text:p>Saved notes page <text:page-number>95</text:page-number></text:p></draw:text-box></draw:frame></presentation:notes></draw:page><draw:page draw:name="Hidden" presentation:visibility="hidden" draw:master-page-name="Master"/><draw:page draw:name="End" draw:master-page-name="Master"/><draw:page draw:name="Roman" draw:master-page-name="RomanMaster"><draw:frame svg:x="1in" svg:y="1in" svg:width="4in" svg:height="1in"><draw:text-box><text:p>folio <text:page-number>v</text:page-number> decimal <text:page-number style:num-format="1">88</text:page-number></text:p></draw:text-box></draw:frame></draw:page>""", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    Swag.require(presentation.slides.count == 5)
    let first = ref presentation.slides[0]
    Swag.require(first.shapes.count == 1 and Utf8.contains(first.shapes[0].plainText, "Slide 1 fixed 67 roman v next 8 adjusted 3"))
    let agenda = ref presentation.slides[1]
    Swag.require(agenda.usesFittedCanvas() and agenda.shapes.count == 2 and agenda.title == "Content 2")
    Swag.require(Utf8.contains(agenda.shapes[0].plainText, "2/4") and Utf8.contains(agenda.notesHtml, "Saved notes page 95"))
    Swag.require(Utf8.contains(presentation.slides[3].shapes[0].plainText, "4/4"))
    Swag.require(Utf8.contains(presentation.slides[4].shapes[0].plainText, "folio v decimal 5"))
}

// Notes, comments and active content cannot enter a slide's reading text.
#test
{
    let path = odpTestPackage("""<draw:page draw:name="Quiet"><draw:frame svg:x="0in" svg:y="0in" svg:width="8in" svg:height="2in"><draw:text-box><text:p>Before<office:annotation><text:p>Private comment</text:p></office:annotation>After</text:p></draw:text-box></draw:frame><presentation:notes><draw:frame><draw:text-box><text:p>Speaker secret</text:p></draw:text-box></draw:frame></presentation:notes><office:scripts><text:p>Script text</text:p></office:scripts></draw:page>""")
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    let html         = presentation.slides[0].readingHtml()
    Swag.require(Utf8.contains(html, "BeforeAfter"))
    Swag.require(not Utf8.contains(html, "Private comment") and
                 not Utf8.contains(html, "Speaker secret") and
                 not Utf8.contains(html, "Script text"))
}

// External/traversing image references remain explicit omissions and do not fetch resources.
#test
{
    for target in ["https://example.invalid/picture.jpg", "%2e%2e/picture.jpg", "file:///tmp/picture.jpg"]
    {
        let body = Format.toString("""<draw:page draw:name="Images"><draw:frame svg:x="0in" svg:y="0in" svg:width="4in" svg:height="3in"><draw:image xlink:href="%"/></draw:frame></draw:page>""", target)
        let path = odpTestPackage(body)
        defer discard catch File.delete(path)
        let presentation = expect Odp.load(path)
        Swag.require(presentation.omittedImages == 1 and not Utf8.contains(presentation.slides[0].canvasHtml(960, 720), "<img"))
        Swag.require(Utf8.contains(presentation.slides[0].readingHtml(), Pptx.texts().ui_ImageOmitted))
    }
}

// A group's own transform is ignored as in Impress; hidden slides retain their label.
#test
{
    let path = odpTestPackage("""<draw:page draw:name="Grouped" presentation:visibility="hidden"><draw:g draw:transform="rotate(0.5)"><draw:frame svg:x="0in" svg:y="0in" svg:width="4in" svg:height="2in"><draw:text-box><text:p>Still readable</text:p></draw:text-box></draw:frame></draw:g></draw:page>""")
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    let page         = ref presentation.slides[0]
    Swag.require(not page.simplified and Utf8.contains(page.title, "hidden"))
    Swag.require(Utf8.contains(page.canvasHtml(960, 720), "Still readable"))
}

// Malformed XML, missing pages and encrypted content fail with a typed readable error.
#test
{
    for body in ["<draw:page><draw:frame>", ""]
    {
        let path = odpTestPackage(body)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Odp.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    let path = odpTestPackage("<draw:page draw:name='Encrypted'/>", manifest: "<manifest><encryption-data/></manifest>")
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Odp.load(path) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// A slide can explicitly hide the master's static objects and background.
#test
{
    let styles = "<styles><style name='Hide' family='drawing-page'><drawing-page-properties background-objects-visible='false' background-visible='false'/></style><style name='Paper' family='drawing-page'><drawing-page-properties fill='solid' fill-color='#216a56'/></style><master-page name='Master' style-name='Paper'><rect x='0in' y='0in' width='1in' height='1in'/></master-page></styles>"
    let path   = odpTestPackage("<draw:page draw:name='Visible body' draw:master-page-name='Master' draw:style-name='Hide'><draw:frame svg:x='0in' svg:y='0in' svg:width='4in' svg:height='1in'><draw:text-box><text:p>Body</text:p></draw:text-box></draw:frame></draw:page>", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    Swag.require(presentation.slides[0].shapes.count == 1 and presentation.slides[0].background == "FFFFFF")
}

// Changing a saved paint color does not re-enable an inherited no-fill or no-stroke mode.
#test
{
    let styles = "<styles><style name='None' family='graphic'><graphic-properties fill='none' stroke='none' fill-color='#216a56' stroke-color='#216a56'/></style><style name='Color' family='graphic' parent-style-name='None'><graphic-properties fill-color='#234567' stroke-color='#234567'/></style></styles>"
    let path   = odpTestPackage("<draw:page draw:name='No paint'><draw:frame draw:style-name='Color' svg:x='0in' svg:y='0in' svg:width='4in' svg:height='1in'><draw:text-box><text:p>Clear background</text:p></draw:text-box></draw:frame></draw:page>", styles)
    defer discard catch File.delete(path)
    let presentation = expect Odp.load(path)
    Swag.require(presentation.slides[0].shapes[0].fill.isEmpty() and presentation.slides[0].shapes[0].line.isEmpty())
}
