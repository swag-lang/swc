#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The text of the projection alone, with one line per paragraph.
func readLines(html: string)->String
{
    var result: String
    var inTag = false
    var at    = 0_u64
    while at < html.count
    {
        let rest = html[at to]
        if Utf8.startsWith(rest, "</p>") or Utf8.startsWith(rest, "</h")
        {
            result += "\n"
        }

        if rest[0] == '<'_u8
        {
            inTag = true
        }

        if not inTag
        {
            result += rest[0]
        }

        if rest[0] == '>'_u8
        {
            inTag = false
        }

        at += 1
    }

    return result
}

// Each label counts in its own format and shows the levels above it, later lists continue earlier ones,
// and the headings follow the outline (`odt/lists.odt`, whose labels LibreOffice 24.2 shows the same way).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/lists.odt"))
    let text     = readLines(document.html)
    for line in ["1.&nbsp;Scope of works\n", "1.1Materials\n", "1.2Access\n", "1.Clear the site\n", "\nand keep the paths open",
                 "2.Lay the base\n", "a)sand\n", "b)gravel\n", "2.b.1.fine\n", "2.b.2.coarse\n", "3.Compact it\n",
                 "–Dash bullet\n", "✓Check bullet\n", "Article IV :Term\n", "Article V :Notice\n", "Article IX :Renewal\n",
                 "2.&nbsp;Payment\n", "2.1Schedule\n", "1.Older label width mode\n", "\nHeader without a number\n",
                 "2.Second older item\n", "4.Joined to the first list\n", "\nNumbered by its paragraph style\n"]
    {
        Swag.require(Utf8.contains(text, line), Format.toString("% in %", line, text))
    }
}

// A label takes the room that its hanging line leaves, and every paragraph of an item keeps the margin of its text.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/lists.odt"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "min-width:18.00pt;"), html)
    let label = Utf8.indexOf(html, "min-width:18.00pt;")
    let next  = Utf8.indexOf(html, "and keep the paths")
    Swag.require(label < next and Utf8.indexOf(html, "min-width", label + 1) > next)
    Swag.require(not Utf8.contains(html, "<li>") and not Utf8.contains(html, "<ul"))
}

// Values outside the format's range leave the list readable: unknown levels, huge numbers and a missing style.
#test
{
    let styles = "<office:document-styles xmlns:office=\"o\" xmlns:text=\"t\" xmlns:style=\"s\"><office:styles><text:list-style style:name=\"L\"><text:list-level-style-number text:level=\"1\" style:num-format=\"1\" text:start-value=\"4294967295\" text:display-levels=\"99\" style:num-suffix=\".\"/><text:list-level-style-number text:level=\"99\" style:num-format=\"1\"/></text:list-style></office:styles></office:document-styles>"
    let path   = odtTestPackage("<text:list text:style-name=\"L\"><text:list-item><text:p>One</text:p></text:list-item><text:list-item text:start-value=\"x\"><text:p>Two</text:p></text:list-item></text:list><text:list text:style-name=\"Missing\" text:continue-list=\"nowhere\"><text:list-item><text:p>Three</text:p></text:list-item></text:list>", styles)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let text     = readLines(document.html)
    Swag.require(Utf8.contains(text, "2147483647.One\n"), text)
    Swag.require(Utf8.contains(text, "1.Two\n") and Utf8.contains(text, "•Three\n"), text)
}
