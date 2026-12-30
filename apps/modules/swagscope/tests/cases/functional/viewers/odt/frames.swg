#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// A paragraph-anchored text box or picture lets the paragraph's text flow beside it, ahead of
// the paragraph, and a frame without wrapping stands alone as a centered block.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/frames.odt"))
    let html     = document.html
    let side     = Utf8.indexOf(html, "Side note on the right")
    let intro    = Utf8.indexOf(html, "The anchored frame sits inside")
    Swag.require(side != Swag.U64.Max and side < intro)
    Swag.require(Utf8.contains(html, "float:right;"))
    Swag.require(Utf8.contains(html, "float:left;"))
    Swag.require(Utf8.contains(html, "<img"))
    Swag.require(Utf8.contains(html, "margin-left:auto;margin-right:auto;"))
    Swag.require(Utf8.contains(html, "background-color:#deeaf6;"))
    Swag.require(document.images == 1 and not Utf8.contains(document.details(), "simplified"), document.details())
}

// A page-anchored frame appears once, above the paragraph that starts its page.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/frames.odt"))
    let html     = document.html
    let frame    = Utf8.indexOf(html, "Anchored to page 2")
    let before   = Utf8.indexOf(html, "Text that belongs to page one.")
    let after    = Utf8.indexOf(html, "Text that starts page two.")
    Swag.require(frame != Swag.U64.Max and Utf8.indexOf(html, "Anchored to page 2", frame + 1) == Swag.U64.Max)
    Swag.require(before < frame and frame < after)
    Swag.require(Utf8.contains(html, "margin-left:"))
}

// A soft page break saved by Writer starts the next page, so a frame anchored to a column of
// that page lands above the paragraph that starts the column.
#test
{
    const Source = """

        <text:p><draw:frame text:anchor-type="page" text:anchor-page-number="2" svg:x="11cm" svg:width="8cm" draw:style-name="Box"><draw:text-box><text:p>Title for page two</text:p></draw:text-box></draw:frame>First page one</text:p><text:p text:style-name="Column">Second column of page one</text:p>
        <text:p text:style-name="Column">Third column of page one</text:p>
        <text:p><text:soft-page-break/>First column of page two</text:p>
        <text:p text:style-name="Column">Second column of page two</text:p>

        """
    const Styles = """

        <styles><page-layout-properties page-width="29.7cm" margin-left="1cm" margin-right="1cm"><columns column-count="3"/></page-layout-properties>
        <style name="Column" family="paragraph"><paragraph-properties break-before="column"/></style>
        <style name="Box" family="graphic"><graphic-properties wrap="none" horizontal-rel="page"/></style></styles>
        """
    let path = odtTestPackage(Source, styles: Styles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html
    let title    = Utf8.indexOf(html, "Title for page two")
    Swag.require(title != Swag.U64.Max and Utf8.indexOf(html, "Title for page two", title + 1) == Swag.U64.Max, html)
    Swag.require(Utf8.indexOf(html, "First column of page two") < Utf8.indexOf(html, "Second column of page two"), html)
    Swag.require(Utf8.indexOf(html, "First column of page two") < title and title < Utf8.indexOf(html, "Second column of page two"), html)
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())
}

// A frame whose page the text never reaches keeps its content after the text and flags the layout.
#test
{
    const Source = """

        <text:p>Only page</text:p>
        <text:p><draw:frame text:anchor-type="page" text:anchor-page-number="7" svg:width="4cm"><draw:text-box><text:p>Far away frame</text:p></draw:text-box></draw:frame>Anchor text</text:p>
        <text:p>Last paragraph</text:p>
        """
    let path = odtTestPackage(Source)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.indexOf(html, "Last paragraph") < Utf8.indexOf(html, "Far away frame"), html)
    Swag.require(document.simplified and document.paragraphs == 4, html)
}

// An inline frame and the text around its anchor keep their reading order.
#test
{
    const Source = """

        <text:p>Before <draw:frame text:anchor-type="as-char" svg:width="2cm" svg:height="1cm"><draw:text-box><text:p>Boxed</text:p></draw:text-box></draw:frame> after</text:p>
        <text:p>Next <draw:frame text:anchor-type="paragraph" svg:width="2cm"><draw:text-box><text:p>Margin</text:p></draw:text-box></draw:frame>paragraph</text:p>
        """
    let path = odtTestPackage(Source)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "Margin") and Utf8.indexOf(html, "Margin") < Utf8.indexOf(html, "Next"), html)
    Swag.require(Utf8.indexOf(html, "Next") < Utf8.indexOf(html, "paragraph<"), html)
}

// Writer's wrapped frames and a page-anchored label sit around the paragraphs in the viewer.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/frames.odt"), false, "viewer.odt.frames.encre", 960, 760)
}
