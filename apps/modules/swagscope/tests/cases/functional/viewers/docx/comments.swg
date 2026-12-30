#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Classic comment prose and author names are parsed as text, not trusted markup.
#test
{
    let comments = expect Docx.CommentCatalog.parse("""
        <w:comments>
        <w:comment w:id="1" w:author="R&amp;D &lt;Team&gt;"><w:p><w:r><w:t>First &lt;comment&gt; &amp; safe.</w:t></w:r></w:p>
        <w:p><w:r><w:t>More.</w:t></w:r></w:p></w:comment>
        <w:comment w:id="2" w:author="Équipe &lt;R&amp;D&gt;"><w:p><w:r><w:t>Second comment.</w:t></w:r></w:p></w:comment>
        </w:comments>
        """)
    let first    = comments.lookup("1")
    let second   = comments.lookup("2")
    Swag.require(first.found and first.author == "R&D <Team>")
    Swag.require(first.html == "<p>First &lt;comment&gt; &amp; safe.</p><p>More.</p>")
    Swag.require(second.found and second.author == "Équipe <R&D>" and second.html == "<p>Second comment.</p>")
    Swag.require(not comments.lookup("9").found)
}

// Invalid roots, duplicate IDs and negative comment IDs are rejected.
#test
{
    var rootError: Swag.Error
    discard catch Docx.CommentCatalog.parse("<document/>") into rootError
    Swag.require(rootError.value() is Errors.InvalidFormatError)

    var duplicateError: Swag.Error
    discard catch Docx.CommentCatalog.parse("<comments><comment id=\"1\"/><comment id=\"1\"/></comments>") into duplicateError
    Swag.require(duplicateError.value() is Errors.InvalidFormatError)

    var negativeError: Swag.Error
    discard catch Docx.CommentCatalog.parse("<comments><comment id=\"-1\"/></comments>") into negativeError
    Swag.require(negativeError.value() is Errors.InvalidFormatError)
}

// Referenced comments appear once in first-reference order, with escaped authors and text.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/comments.docx"))
    Swag.require(Utf8.contains(document.html, "Opening <a id=\"docx-comment-range-2\"></a><span class=\"docx-comment-range\"><span style=\"color:#000000;background-color:#FFEFC2;\"> second span </span></span><sup class=\"docx-comment-reference\"><a href=\"#docx-comment-2\">2</a></sup> middle <a id=\"docx-comment-range-1\"></a><span class=\"docx-comment-range\"><span style=\"color:#000000;background-color:#FFEFC2;\"> first span </span></span><sup class=\"docx-comment-reference\"><a href=\"#docx-comment-1\">1</a></sup>"))
    Swag.require(Utf8.contains(document.html, "repeated <sup class=\"docx-comment-reference\"><a href=\"#docx-comment-2\">2</a></sup> missing [Comment not shown]"))
    Swag.require(Utf8.contains(document.html, "<section class=\"docx-comments\"><h2>Comments</h2><div id=\"docx-comment-2\"><p class=\"docx-comment-author\"><strong>Équipe &lt;R&amp;D&gt;</strong></p><p>Second comment.</p><p><a href=\"#docx-comment-range-2\">Return to comment range</a></p></div>"), document.html)
    Swag.require(Utf8.contains(document.html, "<strong>R&amp;D &lt;Team&gt;</strong></p><p>First &lt;comment&gt; &amp; safe.</p><p>More.</p><p><a href=\"#docx-comment-range-1\">Return to comment range</a></p></div></section>"))
    Swag.require(document.commentsSimplified)
    Swag.require(Utf8.contains(document.details(), "some comments simplified"))
}

// A damaged optional comments part leaves body text readable and marks unresolved references.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/bad-comments.docx"))
    Swag.require(Utf8.contains(document.html, "Opening [Comment not shown]"))
    Swag.require(document.commentsSimplified)
}

// Ranges keep their own text: overlapping words are darker, a range runs on across paragraphs and into a cell, and a
// reply stands under the comment it answers instead of marking the text again.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/comments.docx"))
    let html     = document.html.toString()
    Swag.require(commentRangeText(html, "FFEFC2") == "first span |second only|A range that opens here |in bold|and closes here|A whole commented paragraph.|cell|", commentRangeText(html, "FFEFC2"))
    Swag.require(commentRangeText(html, "F6D98B") == "shared words |", commentRangeText(html, "F6D98B"))
    Swag.require(Utf8.contains(html, "<b><span style=\"background-color:#FFEFC2;\">in bold</span></b>"), html)
    Swag.require(Utf8.contains(html, "<strong>Alex</strong> · 2024-03-01 10:05 · Resolved</p><p>First comment.</p>"), html)
    Swag.require(Utf8.contains(html, "<p>Is this still right?</p><div id=\"docx-comment-3\" style=\"margin-left:24px;\"><p class=\"docx-comment-author\"><strong>Sam</strong> · 2024-03-02 09:00</p><p>Yes, checked.</p></div>"), html)
    Swag.require(not document.commentsSimplified)
}

// A thread names the last paragraph of the comment it answers, and a damaged thread part keeps the comments.
#test
{
    var comments = expect Docx.CommentCatalog.parse("""
        <comments><comment id="1" date="2024-03-01T10:05:00Z"><p paraId="0A"><r><t>First.</t></r></p><p paraId="0B"><r><rPr><b/></rPr><t>Bold</t></r></p></comment>
        <comment id="2"><p paraId="0C"><r><t>Reply.</t></r></p></comment><comment id="3"><p paraId="0D"><r><t>Second reply.</t></r></p></comment></comments>
        """)
    expect comments.readThreads("""<commentsEx><commentEx paraId="0B" done="1"/><commentEx paraId="0C" paraIdParent="0B" done="1"/><commentEx paraId="0D" paraIdParent="0C"/></commentsEx>""")
    let first = comments.lookup("1")
    Swag.require(first.date == "2024-03-01 10:05" and first.resolved and first.parent.isEmpty())
    Swag.require(first.html == "<p>First.</p><p><b>Bold</b></p>", first.html)
    Swag.require(comments.lookup("2").parent == "1" and comments.lookup("3").parent == "1")
    Swag.require(comments.replies("1").count == 2 and comments.replies("2").count == 0)

    var damaged: Swag.Error
    catch comments.readThreads("<commentsEx><commentEx paraId=") into damaged
    Swag.require(damaged.value() is Errors.InvalidFormatError)
    Swag.require(comments.lookup("1").found)
}

// The text painted with the comment color `fill`, one range piece after the other.
private func commentRangeText(html, fill: string)->String
{
    var result: String
    let mark = Format.toString("background-color:#%;", fill)
    var at   = Utf8.indexOf(html, "docx-comment-range\">")
    while at < html.count
    {
        let end   = Utf8.indexOf(html, "</span></span>", at)
        let piece = String.from(html[at until end])
        if Utf8.indexOf(piece, mark) < piece.count and Utf8.indexOf(piece, "docx-comment-reference") >= piece.count
        {
            var inside = true
            for byte in piece[Utf8.indexOf(piece, mark) + mark.count to]
            {
                inside = byte == '<'_u8 or inside and byte != '>'_u8
                if not inside and byte != '>'_u8
                {
                    result.append(byte)
                }
            }

            result += "|"
        }

        at = Utf8.indexOf(html, "docx-comment-range\">", end)
    }

    return result
}
