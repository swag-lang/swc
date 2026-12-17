#global internal
#global namespace Viewers.Docx

using Core

// What a tracked change did, in the words of the document part that records it.
enum ChangeKind
{
    Insertion
    Deletion
    MovedFrom
    MovedTo
    ParagraphInserted
    ParagraphDeleted
    RowInserted
    RowDeleted
    RunFormat
    ParagraphFormat
    TableFormat
    SectionFormat
}

// One saved revision of a document: the container, mark or property record that Word wrote for it, the author and time
// it carries and the text it covers, which the paragraph counters place in the document.
struct Change
{
    kind:          ChangeKind
    id:            String     // The `w:id` of the revision.
    author:        String
    date:          String     // The `w:date` as written, an ISO 8601 time.
    authorIndex:   u32        // Position of the author among those of the document, in order of first appearance.
    text:          String     // The start of the text the revision covers.
    paragraph:     u64        // The paragraph the revision starts in, counted from 1, or 0 before the first.
    lastParagraph: u64        // The paragraph it ends in.
    inTable:       bool
}

// The colours of the authors of a document, in the order Writer assigns them to the people of a document.
private const AuthorColors: [12] string = ["C69200", "0646A2", "579D1C", "FF420E", "7E0021", "83CAFF",
                                           "314004", "AECF00", "4B1F6F", "FF950E", "C5000B", "0084D1"]

// The colour Writer gives text that moved, whoever moved it.
const MoveColor = "008000"

// The tint Writer gives the cells of an inserted or deleted table row.
const RowChangeTint = "E1F2FA"

// The most text of a change kept to tell it apart in a list.
private const ChangeTextLimit = 160

// The colour of the markup of the author at `index`, as RRGGBB.
func authorColor(index: u32)->string => AuthorColors[index % AuthorColors.count]

impl Change
{
    // The colour its markup is drawn in: moves share one colour, every other change takes its author's.
    mtd const color()->string
    {
        if .kind == .MovedFrom or .kind == .MovedTo
        {
            return MoveColor
        }

        return authorColor(.authorIndex)
    }

    // Whether the change removes what it covers from the accepted text.
    mtd const removes()->bool => .kind == .Deletion or .kind == .MovedFrom or .kind == .ParagraphDeleted or .kind == .RowDeleted

    // Whether the revision records a changed property and not content that was added or removed.
    mtd const isFormat()->bool => .kind == .RunFormat or
                                  .kind == .ParagraphFormat or
                                  .kind == .TableFormat or
                                  .kind == .SectionFormat

    // The localized name of what the change did.
    mtd const label()->string
    {
        let strings = texts()
        switch #complete .kind
        {
        case .Insertion:         return strings.ui_ChangeInserted
        case .Deletion:          return strings.ui_ChangeDeleted
        case .MovedFrom:         return strings.ui_ChangeMovedFrom
        case .MovedTo:           return strings.ui_ChangeMovedTo
        case .ParagraphInserted: return strings.ui_ChangeParagraphInserted
        case .ParagraphDeleted:  return strings.ui_ChangeParagraphDeleted
        case .RowInserted:       return strings.ui_ChangeRowInserted
        case .RowDeleted:        return strings.ui_ChangeRowDeleted
        case .RunFormat:         return strings.ui_ChangeRunFormat
        case .ParagraphFormat:   return strings.ui_ChangeParagraphFormat
        case .TableFormat:       return strings.ui_ChangeTableFormat
        case .SectionFormat:     return strings.ui_ChangeSectionFormat
        }
    }

    // Adds the text a revision covers, up to a short excerpt.
    mtd addText(value: string)
    {
        if .text.count >= ChangeTextLimit
        {
            if not Utf8.endsWith(.text, "…")
            {
                .text += "…"
            }

            return
        }

        .text += value
    }

    // The time of the revision without seconds, `2024-03-01 10:00` for `2024-03-01T10:00:00Z`.
    mtd const when()->String
    {
        var result: String
        let value = .date.toString()
        if value.count >= 16 and value[10] == 'T'_u8
        {
            result += value[0 until 10]
            result += " "
            result += value[11 until 16]
        }
        else
        {
            result += value
        }

        return result
    }
}

// The anchor id that a change carries in the reading projection and that its list entry links to.
func changeAnchor(index: u64)->String => Format.toString("docx-change-%", index + 1)

// The tracked changes of a document, in the order Word saved them, as a section that links each entry to its text.
func changesHtml(changes: [..] const Change)->String
{
    if not changes.count
    {
        return {}
    }

    var result: String = "<section class=\"docx-changes\"><h2>"
    result += texts().ui_ChangesTitle
    result += "</h2>"
    for ref change, index in changes
    {
        result += Format.toString("<p id=\"docx-change-entry-%\"><a href=\"#%\"><span style=\"color:#%\">%. ", index + 1, changeAnchor(index), change.color(), index + 1)
        Package.appendHtmlEscaped(ref result, change.label())
        result += "</span></a> · <strong>"
        Package.appendHtmlEscaped(ref result, change.author.toString())
        result += "</strong>"
        if not change.date.isEmpty()
        {
            result += " · "
            Package.appendHtmlEscaped(ref result, change.when().toString())
        }

        if change.paragraph
        {
            result += " · "
            result += Format.toString(change.inTable ? texts().ui_ChangeInTable : texts().ui_ChangeInParagraph, change.paragraph)
            if change.lastParagraph > change.paragraph
            {
                result += Format.toString(texts().ui_ChangeToParagraph, change.lastParagraph)
            }
        }

        let excerpt = Latin1.trim(change.text.toString())
        if excerpt.count
        {
            result += " · “"
            Package.appendHtmlEscaped(ref result, excerpt)
            result += "”"
        }

        result += "</p>"
    }

    result += "</section>"
    return result
}
