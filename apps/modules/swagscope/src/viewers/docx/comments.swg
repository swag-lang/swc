#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Docx

using Core

private struct Comment
{
    id:        String
    author:    String
    html:      String
    date:      String     // As the document states it, without a time zone.
    paragraph: String     // The `w14:paraId` of its last paragraph, which its replies name.
    parent:    String     // The id of the comment it answers.
    resolved:  bool
    limited:   bool
}

struct CommentResult
{
    author:   String
    html:     String
    date:     String
    parent:   String
    found:    bool
    resolved: bool
    limited:  bool
}

struct CommentCatalog
{
    private comments: Array!{Comment}
}

private struct CommentReader
{
    catalog:     CommentCatalog
    paragraph:   String
    currentHtml: String
    currentId:   String
    author:      String
    date:        String
    paragraphId: String
    runFormat:   RunFormat
    theme:       Package.OfficeTheme
    inRun:       bool     // Inside the properties of a run.
    inComment:   bool
    inParagraph: bool
    inText:      bool
    limited:     bool
    equation:    EquationReader
}

private impl CommentReader
{
    mtd finishParagraph()
    {
        if not .inParagraph
        {
            return
        }

        .currentHtml += "<p>"
        .currentHtml += .paragraph
        .currentHtml += "</p>"
        .paragraph.clear()
        .inParagraph = false
    }

    mtd finishComment() fail
    {
        if not .inComment
        {
            return
        }

        .finishParagraph()
        for ref comment in .catalog.comments where comment.id == .currentId
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .catalog.comments.add(Comment{id: .currentId, author: .author, html: #move .currentHtml, date: .date, paragraph: .paragraphId, limited: .limited})
        if .catalog.comments.count > 4096
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        .currentHtml.clear()
        .currentId.clear()
        .author.clear()
        .date.clear()
        .paragraphId.clear()
        .limited   = false
        .inComment = false
    }
}

impl CommentCatalog
{
    // Reads a bounded comments part as escaped paragraphs; rich objects and fields stay inert.
    func parse(source: string)->CommentCatalog fail
    {
        var scan    = Package.Scanner.create(source)
        var token:  Package.Token
        var reader: CommentReader
        var sawRoot = false

        while scan.next(ref token)
        {
            if reader.equation.active()
            {
                if reader.equation.read(ref token)
                {
                    reader.paragraph += reader.equation.html()
                    reader.limited   = reader.limited or reader.equation.limited
                }

                continue
            }

            if reader.inComment and reader.inParagraph and opensEquation(ref token)
            {
                reader.equation.begin(ref token)
                continue
            }

            if token.kind == .Start
            {
                if not sawRoot
                {
                    if not token.isElement("comments")
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    sawRoot = true
                }

                if token.isElement("comment")
                {
                    if reader.inComment
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    let rawId = token.attribute("id") orelse ""
                    var idError: Swag.Error
                    let id    = catch StrConv.toS32(rawId) into idError orelse -1
                    if rawId.count == 0 or idError.value() != null or id < 0
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    reader.currentId = Format.toString("%", id)
                    reader.author    = token.attribute("author") orelse ""
                    if reader.author.count > 4096
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

                    let date = token.attribute("date") orelse ""
                    if date.count >= 16 and date.count <= 32 and date[10] == 'T'_u8
                    {
                        reader.date = Format.toString("% %", date[0 until 10], date[11 until 16])
                    }

                    reader.limited   = date.count != 0 and reader.date.isEmpty()
                    reader.inComment = true
                    if token.empty
                    {
                        try reader.finishComment()
                    }
                }
                else if reader.inComment and token.isElement("p")
                {
                    reader.inParagraph = true
                    reader.paragraphId = token.attribute("paraId") orelse ""
                    if token.empty
                    {
                        reader.finishParagraph()
                    }
                }
                else if reader.inComment and token.isElement("r")
                {
                    reader.runFormat = {}
                }
                else if reader.inComment and reader.inParagraph and token.isElement("rPr")
                {
                    reader.inRun = not token.empty
                }
                else if reader.inRun
                {
                    // The face, size and colors of the reading pane suit a comment better than those of the page.
                    if token.isElement("b") or
                       token.isElement("i") or
                       token.isElement("u") or
                       token.isElement("strike") or
                       token.isElement("vertAlign")
                    {
                        reader.runFormat.read(ref token, ref reader.theme)
                    }
                }
                else if reader.inComment and token.isElement("t")
                {
                    reader.inText = not token.empty
                }
                else if reader.inComment and reader.inParagraph and token.isElement("tab")
                {
                    reader.paragraph += "&emsp;"
                }
                else if reader.inComment and reader.inParagraph and token.isElement("br")
                {
                    reader.paragraph += "<br>"
                }
                else if reader.inComment and
                        (token.isElement("tbl") or
                         token.isElement("drawing") or
                         token.isElement("pict") or
                         token.isElement("fldChar") or
                         token.isElement("instrText") or
                         token.isElement("commentReference") or
                         token.isElement("commentRangeStart") or
                         token.isElement("commentRangeEnd"))
                {
                    reader.limited = true
                }
            }
            else if token.kind == .Text and reader.inComment and reader.inParagraph and reader.inText
            {
                var text: String
                Package.appendHtmlEscaped(ref text, token.text)
                reader.runFormat.appendHtml(ref reader.paragraph, text)
            }
            else if token.kind == .End
            {
                if token.isElement("t")
                {
                    reader.inText = false
                }
                else if token.isElement("rPr")
                {
                    reader.inRun = false
                }
                else if token.isElement("p")
                {
                    reader.finishParagraph()
                }
                else if token.isElement("comment")
                {
                    try reader.finishComment()
                }
            }
        }

        if scan.damaged or reader.inComment or reader.inParagraph or (source.count and not sawRoot)
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return #move reader.catalog
    }

    mtd const lookup(id: string)->CommentResult
    {
        for ref comment in .comments where comment.id == id
        {
            return {author: comment.author, html: comment.html, date: comment.date, parent: comment.parent, found: true, resolved: comment.resolved, limited: comment.limited}
        }

        return {}
    }

    // The ids of the comments that answer `id`, in the order of the document.
    mtd const replies(id: string)->Array!{String}
    {
        var result: #returntype
        for ref comment in .comments where comment.parent == id
        {
            result.add(comment.id)
        }

        return result
    }

    // Reads the threads of `word/commentsExtended.xml`: the comment each reply answers and the threads that are resolved.
    // Word keeps one level of replies, so the answer to a reply belongs to the comment that opened the thread.
    mtd readThreads(source: string) fail
        where ends .comments
    {
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("commentEx")
            {
                continue
            }

            let id     = token.attribute("paraId") orelse ""
            let answer = token.attribute("paraIdParent") orelse ""
            let done   = token.attribute("done") orelse "0"
            var parent: String
            for ref comment in .comments where answer.count and comment.paragraph == answer
            {
                parent = comment.parent.isEmpty() ? comment.id : comment.parent
            }

            for ref comment in .comments where id.count and comment.paragraph == id
            {
                comment.resolved = done == "1" or done == "true"
                if comment.id != parent
                {
                    comment.parent = parent
                }
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }
    }
}
