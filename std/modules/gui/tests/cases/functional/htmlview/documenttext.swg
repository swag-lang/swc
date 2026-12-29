#global private

using Core, Pixel

// A page reads as its words: white space collapses, markup inside a line disappears, and blocks,
// cells and forced breaks stay apart.
#test
{
    let cases: [13] struct { source: string, text: string } = [
        {"<p>Р Рх</p>",                                              "Р Рх\n"},
        {"<p>find <b>this</b> phrase</p>",                           "find this phrase\n"},
        {"<p>find<b> this </b> phrase</p>",                          "find this phrase\n"},
        {"<p>one\n   two\t three </p>\n<p> four</p>",                "one two three\nfour\n"},
        {"<p>un<i>break</i>able</p>",                                "unbreakable\n"},
        {"<table><tr><td>a</td><td>b</td></tr></table>",             "a\nb\n"},
        {"line<br>break",                                            "line\nbreak\n"},
        {"<pre>  keep\n  this</pre>",                                "  keep\n  this\n"},
        {"<p>10&nbsp;km co&shy;operate &eacute;t&eacute;</p>",       "10 km cooperate été\n"},
        {"<head><title>no</title></head><style>no</style><p>yes",    "yes\n"},
        {"<p>a<script>no()</script>b</p><svg><text>no</text></svg>", "ab\n"},
        {"",                                                         ""},
        {"<p>&shy;</p>",                                             ""}]
    for sample in cases
    {
        let content = HtmlDocumentText.parse(sample.source)
        Swag.require(content.text == sample.text, Format.toString("[%] %", content.text, sample.source).toString())
    }
}

// A passage across markup is found, marked over each of its runs, and named by the same offsets
// whether the page was parsed alone or is displayed with some of its text hidden.
#test
{
    const Source = "<style>.no { display: none }</style><p>Find <b>this <i>long</i></b> phrase, <span class=no>secret</span>this LONG phrase.</p>"
    var host: Testing.HeadlessHost
    let view   = openHeadlessHtmlView(ref host, Source, 600, 200)
    let parsed = HtmlDocumentText.parse(Source)
    let shown  = view.documentText()
    Swag.require(parsed.text.length == shown.text.length)
    Swag.require(Utf8.contains(parsed.text, "secret") and not Utf8.contains(shown.text, "secret"))

    let first  = Utf8.indexOf(parsed.text, "this long phrase")
    let second = Utf8.indexOf(shown.text, "this LONG phrase")
    Swag.require(first != Swag.U64.Max and second != Swag.U64.Max)
    let marked = view.revealText(first, ("this long phrase").count)
    Swag.require(marked and view.searchNode != view.searchEndNode)
    var whole: Math.Rectangle
    Swag.require(view.searchMatchRect(ref whole))
    let short = view.revealText(first, ("this long").count)
    Swag.require(short)
    var part: Math.Rectangle
    Swag.require(view.searchMatchRect(ref part) and part.x == whole.x and part.width < whole.width)

    // The same words are found again after the marked ones, then the search wraps.
    view.clearSearch()
    Swag.require(view.searchMatchCount("this long phrase") == 2 and view.searchMatchCount("secret") == 0)
    Swag.require(view.findText("this long phrase") and view.searchNode != view.searchEndNode)
    Swag.require(view.findText("this long phrase") and view.searchNode == view.searchEndNode)
    Swag.require(view.findText("this long phrase") and view.searchNode != view.searchEndNode)

    let outside = view.revealText(parsed.text.length, 1) or
                  view.revealText(0, 0) or
                  view.revealText(3, Swag.U64.Max)
    Swag.require(not outside)
}

// A match far down one long paragraph is brought into view, not only the paragraph it belongs to.
#test
{
    var source: String = "<p>"
    for _ in 400
    {
        source += "filling words "
    }

    source += "needle</p>"
    var host: Testing.HeadlessHost
    let view = openHeadlessHtmlView(ref host, source.toString(), 300, 200)
    Swag.require(view.findText("needle") and view.scroll.scrollPosition().y > 200)
    var bounds: Math.Rectangle
    Swag.require(view.searchMatchRect(ref bounds))
    Swag.require(view.surfaceRect().contains(bounds.center()))
}

// A run covers what follows the bytes of its node: a paragraph needs one, not one for each word, and
// only what the text leaves out or collapses starts another.
#test
{
    var paragraph: String
    for index in 1000
    {
        paragraph += Format.toString("word% ", index)
    }

    let content = HtmlDocumentText.parse(Format.toString("<p>%</p><p>one  two&nbsp;three</p>", paragraph))
    let whole   = content.locate(content.text.indexOf("word500"), 7)
    Swag.require(content.runs.count < 8)
    Swag.require(whole.first.node == whole.last.node and whole.first.offset == paragraph.indexOf("word500"))
    Swag.require(whole.last.offset == whole.first.offset + 7)
    let words = content.locate(content.text.indexOf("two three"), 9)
    Swag.require(words.first.offset == 5)
}

// Hostile nesting and stray ends neither recurse nor lose the text around them.
#test
{
    var source: String
    for _ in 20_000
    {
        source += "<div><b>"
    }

    source += "deep</b></i></p>"
    let content = HtmlDocumentText.parse(source)
    Swag.require(Utf8.contains(content.text, "deep"))
}

// A link names its file through escapes, queries and folders, and a page reopens on its passage.
#test
{
    let root = Testing.tempFilePath("html link files-", "")
    let sub  = Path.combine(root, "guide")
    expect Directory.create(sub, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let index = Path.combine(sub, "index.html")
    let named = Path.combine(root, "été 1.html")
    let first = Path.combine(root, "first.html")
    var long: String
    for index in 80
    {
        long += Format.toString("<p>Passage % of the long page.</p>", index)
    }

    long += "<p id='café'>Destination</p><div style='height: 900px'></div>"
    expect File.writeAllText(index, "<p>Guide</p>")
    expect File.writeAllText(named, long.toString())
    expect File.writeAllText(first, "<p>First</p>")

    var host: Testing.HeadlessHost
    host.setup(400, 300)
    let view = HtmlView.createFile(ref host.root, first)
    view.resize(400, 300)
    view.applyLayout()
    Swag.require(Path.equals(view.localLinkFile("guide/"), index))
    Swag.require(Path.equals(view.localLinkFile("%C3%A9t%C3%A9%201.html?q=1#x"), named))
    Swag.require(view.localLinkFile("#x").isEmpty() and
                 view.localLinkFile("https://example.invalid/a").isEmpty() and
                 view.localLinkFile("mailto:a").isEmpty())
    Swag.require(not view.followLink("absent.html") and Path.equals(view.sourceFileName(), first))

    Swag.require(view.followLink("%C3%A9t%C3%A9%201.html#caf%C3%A9"))
    completeHtmlDocument(ref host, view)

    Swag.require(Path.equals(view.sourceFileName(), named) and view.scroll.scrollPosition().y > 1000)
    let place  = view.readingPosition()
    let scroll = view.scroll.scrollPosition().y
    Swag.require(view.followLink("guide/") and Path.equals(view.sourceFileName(), index))
    view.openFile(named, place)
    completeHtmlDocument(ref host, view)

    Swag.require(Math.abs(view.scroll.scrollPosition().y - scroll) < 1)
}
