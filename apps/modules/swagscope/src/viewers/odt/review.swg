#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Odt

using Core

// One `text:changed-region`: who changed the text, when, and for a deletion the text that Writer took out of the body.
struct ChangeRegion
{
    id:     String
    kind:   Docx.ChangeKind
    author: String
    date:   String
    start:  u64     // Source byte offsets of the deleted content.
    end:    u64
    change: u64     // The change that the text opened for the region, counted from 1, or 0.
}

// What the review marks of a text need before it is read: its changed regions, and the comments that name a range.
struct ReviewIndex
{
    regions: Array!{ChangeRegion}
    byId:    HashTable!{String, u64}
    ranged:  HashTable!{String, bool}     // The names that an `office:annotation-end` closes.
}

private const MaxReviewMarks = 65_536
private const MaxReviewName  = 4096

impl ReviewIndex
{
    // Reads the marks of one part. Regions without an identifier are left out.
    func parse(source: string)->ReviewIndex fail
    {
        var result: #returntype
        if not Utf8.contains(source, "tracked-changes") and not Utf8.contains(source, "annotation-end")
        {
            return result
        }

        var scan     = Package.Scanner.create(source)
        var token:  Package.Token
        var region: ChangeRegion
        var depth    = 0_u64
        var regionAt = Swag.U64.Max     // The depth of the open region, and of its change information.
        var infoAt   = Swag.U64.Max
        var tokenAt  = 0_u64
        for
        {
            tokenAt = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start
            {
                depth += 1
                if token.isElement("annotation-end")
                {
                    let name = String.from(token.attribute("name") orelse "")
                    if not name.isEmpty() and
                       name.count <= MaxReviewName and
                       not result.ranged.tryFind(name)
                    {
                        result.ranged.add(name, true)
                    }
                }
                else if token.isElement("changed-region") and regionAt == Swag.U64.Max
                {
                    region    = {}
                    region.id = token.attribute("text:id") orelse token.attribute("xml:id") orelse ""
                    regionAt  = depth
                }
                else if regionAt != Swag.U64.Max and depth == regionAt + 1
                {
                    region.kind  = token.isElement("deletion") ? .Deletion : token.isElement("format-change") ? .RunFormat : .Insertion
                    region.start = scan.offset
                }
                else if regionAt != Swag.U64.Max and depth == regionAt + 2 and token.isElement("change-info")
                {
                    infoAt = depth
                }
                else if infoAt != Swag.U64.Max and depth == infoAt + 1 and not token.empty
                {
                    let author = token.isElement("creator")
                    if author or token.isElement("date")
                    {
                        if not scan.next(ref token)
                        {
                            break
                        }

                        if token.kind == .Text and token.text.count <= MaxReviewName
                        {
                            if author
                            {
                                region.author = token.text
                            }
                            else
                            {
                                region.date = token.text
                            }
                        }
                        else if token.kind == .Start
                        {
                            fail Errors.InvalidFormatError{texts().err_Invalid}
                        }
                        else if token.kind == .End
                        {
                            depth -= 1
                            continue
                        }
                    }
                }
            }

            if token.kind == .End or (token.kind == .Start and token.empty)
            {
                if depth == infoAt
                {
                    // The deleted content follows the change information.
                    infoAt       = Swag.U64.Max
                    region.start = scan.offset
                }
                else if regionAt != Swag.U64.Max and depth == regionAt + 1
                {
                    region.end = token.kind == .End ? tokenAt : region.start
                }
                else if depth == regionAt
                {
                    regionAt = Swag.U64.Max
                    if not region.id.isEmpty() and
                       region.id.count <= MaxReviewName and
                       not result.byId.tryFind(region.id)
                    {
                        result.byId.add(region.id, result.regions.count)
                        result.regions.add(#move region)
                    }
                }

                depth -= Math.min(depth, 1)
            }

            if result.regions.count > MaxReviewMarks or result.ranged.count > MaxReviewMarks
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }
}

enum AsideKind { Footnote, Endnote, Comment }

// Which attribution of an open aside the text belongs to.
enum AsideField { None, Citation, Author, Date }

// A note or a comment that the text refers to: its marker, its attribution and its projected body.
struct Aside
{
    kind:       AsideKind
    field:      AsideField
    depth:      u64
    index:      u64        // Its position among the asides of its kind, counted from 1.
    citation:   String     // The number or mark that Writer saved for a note.
    name:       String     // The name that a comment range closes with.
    author:     String
    date:       String
    reply:      bool     // The comment answers another one.
    resolved:   bool
    html:       String
    paragraphs: u64     // The paragraphs counted before the aside, whose own stay out of the count.

    // The marks open over the text that refers to the aside, which do not reach into its body.
    openChanges:  Array!{u64}
    openComments: Array!{String}
}

impl Aside
{
    // The fragment of the body, and of the place in the text that refers to it.
    mtd const anchor()->String
    {
        switch #complete .kind
        {
        case .Footnote: return Format.toString("odt-footnote-%", .index)
        case .Endnote:  return Format.toString("odt-endnote-%", .index)
        case .Comment:  return Format.toString("odt-comment-%", .index)
        }
    }

    mtd const reference()->String => Format.toString("%-ref", .anchor())

    // What the text shows for the aside: the saved mark of a note, or the number of a comment.
    mtd const mark()->String
    {
        var result: #returntype
        if .kind == .Comment
        {
            return Format.toString("[%]", .index)
        }

        Package.appendHtmlEscaped(ref result, .citation.isEmpty() ? Format.toString("%", .index) : .citation)
        return result
    }

    // The marker in the text, which leads to the body.
    mtd const referenceHtml()->String
    {
        var result = Format.toString("<a id=\"%\" href=\"#%\"", .reference(), .anchor())
        if .kind == .Comment and not .author.isEmpty()
        {
            result += " title=\""
            Package.appendHtmlEscaped(ref result, .author)
            result += "\""
        }

        result += "><sup>"
        result += .mark()
        result += "</sup></a>"
        return result
    }

    // The body, whose mark leads back to the text.
    mtd const bodyHtml()->String
    {
        let back = Format.toString("<a href=\"#%\" title=\"%\">%</a>",
                                   .reference(),
                                   .kind == .Comment ? texts().ui_CommentReturn : texts().ui_NoteReturn,
                                   .mark())
        if .kind == .Comment
        {
            var result = Format.toString("<div id=\"%\" class=\"odt-comment\" style=\"margin:0 0 8pt %pt;\"><p>% <strong>", .anchor(), .reply ? 24 : 0, back)
            Package.appendHtmlEscaped(ref result, .author.isEmpty() ? texts().ui_Unsigned : .author.toString())
            result += "</strong>"
            if not .date.isEmpty()
            {
                let change = Docx.Change{date: .date}
                result += " · "
                Package.appendHtmlEscaped(ref result, change.when())
            }

            if .resolved
            {
                result += " · "
                result += texts().ui_CommentResolved
            }

            result += "</p>"
            result += .html
            result += "</div>"
            return result
        }

        var result = Format.toString("<div id=\"%\" class=\"odt-note\">", .anchor())
        let body   = .html.toString()
        let tagEnd = Utf8.startsWith(body, "<p") ? Utf8.indexOf(body, ">") : Swag.U64.Max
        if tagEnd == Swag.U64.Max
        {
            result += Format.toString("<p>%</p>", back)
            result += body
        }
        else
        {
            result += body[until tagEnd + 1]
            result += back
            result += "&nbsp;"
            result += body[tagEnd + 1 to]
        }

        result += "</div>"
        return result
    }
}

// A titled section that holds the bodies of `asides`, or nothing when there are none.
func asidesHtml(asides: [..] const Aside, title: string)->String
{
    var result: #returntype
    if not asides.count
    {
        return result
    }

    result += Format.toString("<section class=\"odt-asides\"><h2>%</h2>", title)
    for ref aside in asides
    {
        result += aside.bodyHtml()
    }

    result += "</section>"
    return result
}
